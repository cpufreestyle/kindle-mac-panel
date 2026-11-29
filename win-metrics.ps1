#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Windows 主机指标采集器 —— 把 CPU/内存/磁盘/网速 POST 到 Mac 的运维值班台面板。

.DESCRIPTION
    配合 kindle-panel/server.py 使用：server.py 暴露 POST /api/push/win，
    本脚本每 5 秒采集一次并推送 JSON；Mac 端超过 30s 没收到就判定离线。

    采集项：CPU 总占用、内存、磁盘（系统盘）、网络收发速率、CPU 温度（可读时）。

.EXAMPLE
    pwsh -NoProfile -File win-metrics.ps1 -MacIp 192.168.1.112
    # 前台跑一次看输出：
    pwsh -NoProfile -File win-metrics.ps1 -MacIp 192.168.1.112 -Once
#>
[CmdletBinding()]
param(
    # 接收端（Mac 的局域网 IP）。留空则自动发现（Mac 换网段时不会失联）
    [string]$MacIp = '',
    [int]$Port = 18866,
    # 采集间隔（秒）
    [int]$IntervalSec = 5,
    # 只采一次就退出（调试用）
    [switch]$Once,
    # 只做诊断：探测 Mac、跑一次采集、报告每项采集结果，不循环
    [switch]$Check,
    # 允许脚本自己从 Mac 拉新版覆盖自己（默认关闭）。见 Update-Self 的说明。
    [switch]$AutoUpdate,
    # 自更新检查间隔（分钟）
    [int]$UpdateCheckMinutes = 10
)

$ErrorActionPreference = 'Stop'

# Mac 发现顺序：显式 -MacIp → 缓存 → mDNS 主机名 → 常见候选 IP → 同网段扫网。
# Mac 的 en0 IP 由 DHCP 分配，会漂移；写死 IP 必失联，所以兜底必须能自己扫。
$MacHostnames = @('dvpack.local', 'macpanel.local')
$MacCandidates = @(
    '192.168.1.112', '192.168.15.201', '192.168.1.136', '192.168.1.191',
    '192.168.1.224', '192.168.15.244'
)
$CacheFile = "$env:LOCALAPPDATA\win-metrics\mac-ip.txt"
# 网卡计数器基线：进程重启后从磁盘恢复，否则网速要到第二次采样才有值
$NicStateFile = "$env:LOCALAPPDATA\win-metrics\nic-state.json"
$endpoint = ''

function Save-NicState {
    param($State)
    try {
        $dir = Split-Path $NicStateFile -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $State | ConvertTo-Json -Compress -Depth 4 | Set-Content -Path $NicStateFile
    } catch { }
}

function Load-NicState {
    try {
        if (-not (Test-Path $NicStateFile)) { return $null }
        $j = Get-Content $NicStateFile -Raw | ConvertFrom-Json
        if (-not $j -or -not $j.counters) { return $null }
        $h = @{}
        foreach ($p in $j.counters.PSObject.Properties) {
            $h[$p.Name] = @{ recv = [double]$p.Value.recv; sent = [double]$p.Value.sent }
        }
        return @{ counters = $h; ts = [double]$j.ts }
    } catch { return $null }
}

function Get-LocalSubnetPrefixes {
    # 本机所有局域网 IPv4 的 /24 前缀（跳过回环 / APIPA / VPN 段）
    $prefixes = New-Object System.Collections.Generic.List[string]
    try {
        [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | ForEach-Object {
            if ($_.OperationalStatus -ne 'Up') { return }
            $_.GetIPProperties().UnicastAddresses | ForEach-Object {
                if ($_.Address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return }
                $ip = $_.Address.IPAddressToString
                if ($ip -match '^(127\.|169\.254\.|198\.18\.|198\.19\.|0\.)') { return }
                $p = ($ip -split '\.')[0..2] -join '.'
                if (-not $prefixes.Contains($p)) { $prefixes.Add($p) }
            }
        }
    } catch { }
    return $prefixes
}

function Find-MacBySweep {
    # 同 /24 并发扫网：谁返回 /lan.txt 谁就是 Mac。分批 64 个，避免句柄爆掉。
    $prefixes = Get-LocalSubnetPrefixes
    if (-not $prefixes -or $prefixes.Count -eq 0) { return $null }
    $ips = New-Object System.Collections.Generic.List[string]
    foreach ($p in $prefixes) {
        for ($i = 1; $i -le 254; $i++) { $ips.Add("$p.$i") }
    }
    $handler = New-Object System.Net.Http.HttpClientHandler
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromMilliseconds(900)
    try {
        for ($start = 0; $start -lt $ips.Count; $start += 64) {
            $end = [Math]::Min($start + 63, $ips.Count - 1)
            $tasks = @{}
            for ($k = $start; $k -le $end; $k++) {
                $ip = $ips[$k]
                try { $tasks[$ip] = $client.GetStringAsync("http://${ip}:${Port}/lan.txt") } catch { }
            }
            foreach ($ip in $tasks.Keys) {
                try {
                    $r = $tasks[$ip].GetAwaiter().GetResult()
                    if ($r -and $r.Trim()) { return $ip }
                } catch { }
            }
        }
    } finally {
        $client.Dispose()
    }
    return $null
}

function Save-MacIpCache {
    param([string]$Ip)
    try {
        $dir = Split-Path $CacheFile -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Set-Content -Path $CacheFile -Value $Ip
    } catch { }
}

function Resolve-MacEndpoint {
    # 返回可达的 endpoint；顺序：显式 -MacIp → 缓存 → mDNS 主机名
    # → 常见候选 IP → 同网段扫网（最后手段，约 1–4 秒）
    $cands = @()
    if ($MacIp) { $cands += $MacIp }
    try {
        if (Test-Path $CacheFile) {
            $cached = (Get-Content $CacheFile -ErrorAction Stop | Select-Object -First 1)
            if ($cached) { $cands += $cached.Trim() }
        }
    } catch { }
    $cands += $MacHostnames
    $cands += $MacCandidates

    $seen = @{}
    foreach ($c in $cands) {
        if (-not $c -or $seen.ContainsKey($c)) { continue }
        $seen[$c] = $true
        $ep = "http://${c}:${Port}/api/push/win"
        try {
            # 用 /lan.txt 探活（Mac 侧必定返回本机 IP）
            $r = Invoke-WebRequest -Uri "http://${c}:${Port}/lan.txt" -TimeoutSec 2 -UseBasicParsing
            if ($r.StatusCode -eq 200 -and $r.Content) {
                # 命中主机名时改用 /lan.txt 返回的真实 IP，后续推送不再依赖 mDNS
                $real = (($r.Content -split "`n")[0]).Trim()
                if ($real -match '^\d+\.\d+\.\d+\.\d+$') {
                    $c = $real
                    $ep = "http://${c}:${Port}/api/push/win"
                }
                Save-MacIpCache $c
                return @{ endpoint = $ep; ip = $c }
            }
        } catch { }
    }

    # 全部失效：扫同网段，Mac 漂到任意 DHCP 地址都能重新收敛
    $hit = Find-MacBySweep
    if ($hit) {
        Save-MacIpCache $hit
        return @{ endpoint = "http://${hit}:${Port}/api/push/win"; ip = $hit }
    }
    return $null
}

# ── 采集工具函数 ────────────────────────────────────────────────────────────

function Get-CpuUsagePercent {
    # 首选 Get-Counter：自带 1 秒采样窗口，值总是准的。
    # WMI Formatted 类需要「两次采样」才准（第一次读可能是陈值/乱值），不能做首选。
    try {
        $c = Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval 1 -MaxSamples 1
        return [math]::Round($c.CounterSamples[0].CookedValue, 1)
    } catch { }
    # 回退：WMI Formatted（_Total 是 0–100 的整机占用，不是各核求和）
    try {
        $p = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
        if ($p) { return [math]::Round([double]$p.PercentProcessorTime, 1) }
    } catch { }
    # 兜底：LoadPercentage（部分机器不准，仅作保底）
    try {
        $s = Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average
        return [math]::Round($s.Average, 1)
    } catch { return $null }
}

function Get-MemInfo {
    # 必须自带 try/catch：脚本设了 $ErrorActionPreference='Stop'，
    # 裸的 Get-CimInstance 失败会直接终止整个采集循环。
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $total = [double]$os.TotalVisibleMemorySize * 1KB
        $free = [double]$os.FreePhysicalMemory * 1KB
        $used = $total - $free
        return @{
            usedGB  = [math]::Round($used / 1GB, 2)
            totalGB = [math]::Round($total / 1GB, 2)
            pct     = $(if ($total -gt 0) { [math]::Round($used / $total * 100, 1) } else { $null })
        }
    } catch { return @{} }
}

function Get-DiskInfo {
    # 系统盘（通常是 C:）
    $sysDrive = $env:SystemDrive
    if (-not $sysDrive) { $sysDrive = 'C:' }
    try {
        $d = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$sysDrive'" -ErrorAction Stop
        $total = [double]$d.Size
        $free = [double]$d.FreeSpace
        $used = $total - $free
        return @{
            usedGB  = [math]::Round($used / 1GB, 2)
            totalGB = [math]::Round($total / 1GB, 2)
            freeGB  = [math]::Round($free / 1GB, 2)
            pct     = $(if ($total -gt 0) { [math]::Round($used / $total * 100, 1) } else { $null })
        }
    } catch { return @{} }
}

function Get-CpuTempC {
    # CPU 温度：MSAcpi_ThermalZoneTemperature（很多机器读不到，读不到就返回 null）
    try {
        $t = Get-CimInstance -Namespace 'root/wmi' -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop |
            Select-Object -First 1
        if ($t) {
            # 温度以 1/10 K 表示，转换成摄氏度
            $c = ([double]$t.CurrentTemperature / 10.0) - 273.15
            if ($c -gt 0 -and $c -lt 120) { return [math]::Round($c, 1) }
        }
    } catch { }
    return $null
}

function Get-UptimeSeconds {
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        # 括号必须包住 .TotalSeconds —— 写成 [int](...).TotalSeconds 会先转型
        # TimeSpan（抛异常）再取属性
        return [int](((Get-Date) - $os.LastBootUpTime).TotalSeconds)
    } catch { return $null }
}

function Get-NicCounters {
    # 返回 @(counters, diag)。counters = @{ 网卡名 = @{ recv=累计字节; sent=累计字节 } }
    # diag = 排障用的原始现场（物理网卡名、perf 实例名、匹配结果）。
    #
    # 现场必须原样带出来：2026-11-29 排查「网速恒为 0.0」时，Mac 上没有任何手段
    # 知道 NUC9 上这两个名字到底长什么样、匹配上了没有 —— 不带现场就只能靠猜。
    $diag = [ordered]@{
        physical = @(); perf = @(); matched = @(); namesDiffer = $false
    }
    $counters = @{}
    try {
        $adapters = @(Get-CimInstance Win32_NetworkAdapter -Filter 'PhysicalAdapter=True AND NetEnabled=True' -ErrorAction Stop)
        $diag.physical = @($adapters | ForEach-Object { "$($_.NetConnectionID)|$($_.Name)|$($_.GUID)" })
        if ($adapters.Count -eq 0) { return @($counters, $diag) }

        $byConnId = @{}
        foreach ($a in $adapters) { $byConnId[$a.NetConnectionID] = $a }
        $names = @($adapters | ForEach-Object { $_.NetConnectionID })

        $perf = @(Get-CimInstance Win32_PerfRawData_Tcpip_NetworkInterface -ErrorAction Stop)
        $diag.perf = @($perf | ForEach-Object { "$($_.Name)|$($_.BytesReceivedPersec)|$($_.BytesSentPersec)" })

        foreach ($s in $perf) {
            # 先按连接名（NetConnectionID）匹配；匹配不上再退到设备名（Win32_NetworkAdapter.Name）。
            # perf 实例名用的是哪一种取决于机器/驱动，两种都试才稳。
            $hit = $null
            if ($byConnId.ContainsKey($s.Name)) {
                $hit = $byConnId[$s.Name]
            } else {
                $hit = $adapters | Where-Object { $_.Name -eq $s.Name } | Select-Object -First 1
                if ($hit) { $diag.namesDiffer = $true }
            }
            if ($hit) {
                $key = $hit.NetConnectionID
                $counters[$key] = @{
                    recv = [double]$s.BytesReceivedPersec
                    sent = [double]$s.BytesSentPersec
                }
                $diag.matched += "$($s.Name) -> $key"
            }
        }
    } catch {
        $diag.error = $_.Exception.Message
    }
    return @($counters, $diag)
}

function Get-NicRate {
    # 两次计数器快照 → @{ downKBs; upKBs }。第一次（无基线）返回两个 $null。
    param($Prev, $PrevTime, $Cur, $Now)
    # 必须判 .Count，不能用 -not $Cur：空哈希表在布尔上下文里是 True，
    # -not @{} 得 False —— 守卫拦不住空表，会照样算出 0 而不是 null
    # （「有读数但恒为 0.0」就是这么来的）。
    if (-not $Prev -or -not $PrevTime -or -not $Cur -or $Cur.Count -eq 0) {
        return @{ downKBs = $null; upKBs = $null }
    }
    $dt = ($Now - $PrevTime).TotalSeconds
    if ($dt -le 0) { return @{ downKBs = $null; upKBs = $null } }
    $d = 0.0; $u = 0.0
    foreach ($k in $Cur.Keys) {
        if ($Prev.ContainsKey($k)) {
            # BytesReceivedPersec/BytesSentPersec 是 32 位累计计数器，
            # 高速链路上会回绕（4GB）—— 差分为负说明回绕了，加回 2^32
            $dr = $Cur[$k].recv - $Prev[$k].recv
            if ($dr -lt 0) { $dr += 4294967296 }
            $ds = $Cur[$k].sent - $Prev[$k].sent
            if ($ds -lt 0) { $ds += 4294967296 }
            $d += $dr
            $u += $ds
        }
    }
    return @{ downKBs = [math]::Round($d / $dt / 1KB, 1); upKBs = [math]::Round($u / $dt / 1KB, 1) }
}

function Test-ScriptText {
    # 判断一段文本能不能当采集脚本用。返回 @{ ok; reason }。
    #
    # 这是自更新的唯一闸门 —— 过了它文件就会覆盖正在用的脚本，所以宁可严：
    #   · 必须是完整的脚本（有 param 块和主循环），不是半截下载或错误页
    #   · 必须能被 PowerShell 解析器无错解析
    #   · 关键函数必须都在（少一个循环就会在中途抛异常，采集彻底停摆）
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @{ ok = $false; reason = '内容为空' } }
    if ($Text.Length -lt 2000) { return @{ ok = $false; reason = "内容太短（$($Text.Length) 字符）" } }
    if ($Text -notmatch '(?m)^\s*param\s*\(') { return @{ ok = $false; reason = '没有 param 块' } }
    if ($Text -notmatch '(?m)^while \(\$true\)') { return @{ ok = $false; reason = '没有主循环' } }
    foreach ($fn in @('Get-CpuUsagePercent', 'Get-MemInfo', 'Get-NicCounters', 'Get-NicRate', 'Resolve-MacEndpoint')) {
        if ($Text -notmatch ('(?m)^function\s+' + [regex]::Escape($fn) + '\b')) {
            return @{ ok = $false; reason = "缺少函数 $fn" }
        }
    }
    $tokens = $null; $errors = $null
    try {
        [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errors) | Out-Null
    } catch {
        return @{ ok = $false; reason = "解析器异常: $($_.Exception.Message)" }
    }
    if ($errors -and $errors.Count -gt 0) {
        return @{ ok = $false; reason = ("语法错误 " + $errors.Count + " 处，首处: " + $errors[0].Message) }
    }
    return @{ ok = $true; reason = '' }
}

function Install-ScriptText {
    # 把校验过的脚本文本装到 $Target，覆盖旧文件。返回 @{ ok; reason }。
    #
    # 不能直接 Set-Content 覆盖：目标可能正被另一个 pwsh 进程读着（常驻采集），
    # 直接写会撞文件锁、或写出半截文件。做法是写到同目录临时文件再改名 ——
    # 同卷改名是原子的，读者要么看到旧文件要么看到新文件，不会看到半截。
    # 旧文件先留一份 .bak，新版有问题时能回滚。
    param([string]$Text, [string]$Target)
    if ([string]::IsNullOrWhiteSpace($Target)) { return @{ ok = $false; reason = '没有目标路径' } }
    $dir = Split-Path $Target -Parent
    if (-not (Test-Path -LiteralPath $dir)) { return @{ ok = $false; reason = "目录不存在: $dir" } }
    $tmp = Join-Path $dir ('.' + [System.IO.Path]::GetFileName($Target) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        # UTF-8 不带 BOM：带 BOM 的文件被 -File 以非 UTF-8 代码页读取时首行会乱
        $enc = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($tmp, $Text, $enc)
        $bak = $Target + '.bak'
        if (Test-Path -LiteralPath $Target) {
            Copy-Item -LiteralPath $Target -Destination $bak -Force
        }
        Move-Item -LiteralPath $tmp -Destination $Target -Force
        return @{ ok = $true; reason = '' }
    } catch {
        return @{ ok = $false; reason = $_.Exception.Message }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Update-Self {
    # 从 Mac 拉新版采集脚本覆盖自己。返回 @{ ok; updated; reason }。
    #
    # ⚠️ 这是个后门：Mac 面板服务下发的任何内容都会在这台 Windows 上执行。
    #    所以默认关闭（要 -AutoUpdate 才开），且面板的 /win/ 是白名单、
    #    只下发仓库里那两个脚本。局域网里能冒充 Mac 的人 = 能在这台机器跑脚本的人。
    #
    # 约束：
    #   · PowerShell 启动时已把脚本读进内存 —— 覆盖文件不影响当前进程，
    #     新代码要等进程下次启动才生效。本函数只换文件，不重启自己。
    #   · 内容与本地逐字节相同就不动（避免每轮都写盘）。
    #   · 校验不过就保留旧文件继续跑：宁可跑旧版，也不能让采集停摆。
    param([string]$Endpoint, [string]$SelfPath)
    $none = @{ ok = $true; updated = $false; reason = '' }
    if ([string]::IsNullOrWhiteSpace($SelfPath)) { return @{ ok = $false; updated = $false; reason = '不知道自己的路径' } }
    if (-not (Test-Path -LiteralPath $SelfPath)) { return @{ ok = $false; updated = $false; reason = "自己不存在: $SelfPath" } }

    # 推送端点 .../api/push/win → 下载端点 .../win/win-metrics.ps1（同一台 Mac、同一端口）
    $base = $Endpoint -replace '/api/push/win/?$', ''
    $url = "$base/win/win-metrics.ps1"
    $text = ''
    try {
        $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 15
        if ($resp.StatusCode -ne 200) { return @{ ok = $false; updated = $false; reason = "HTTP $($resp.StatusCode)" } }
        $text = [string]$resp.Content
    } catch {
        return @{ ok = $false; updated = $false; reason = "下载失败: $($_.Exception.Message)" }
    }

    # 逐字节比较（按 UTF-8 字节算哈希），相同就不动
    try {
        $localBytes = [System.IO.File]::ReadAllBytes($SelfPath)
        $newBytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($text)
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $localHash = [System.BitConverter]::ToString($sha.ComputeHash($localBytes))
        $newHash = [System.BitConverter]::ToString($sha.ComputeHash($newBytes))
        $sha.Dispose()
        if ($localHash -eq $newHash) { return @{ ok = $true; updated = $false; reason = '已是最新' } }
    } catch {
        return @{ ok = $false; updated = $false; reason = "读取本地失败: $($_.Exception.Message)" }
    }

    $check = Test-ScriptText -Text $text
    if (-not $check.ok) {
        # 下发的内容不能用 —— 绝不覆盖。这是「下载到半截 / 错误页 / 被改坏」时唯一的安全网。
        return @{ ok = $false; updated = $false; reason = "新版未通过校验，保留旧版: $($check.reason)" }
    }
    $inst = Install-ScriptText -Text $text -Target $SelfPath
    if (-not $inst.ok) { return @{ ok = $false; updated = $false; reason = "替换失败，保留旧版: $($inst.reason)" } }
    return @{ ok = $true; updated = $true; reason = '已替换，下次启动生效' }
}

# ── 主循环 ──────────────────────────────────────────────────────────────────

$prevBytes = $null
$prevTime = $null

# 恢复上次留下的网卡计数器基线（脚本重启后第一次采样就有网速）
$st = Load-NicState
if ($st -and $st.counters -and $st.ts) {
    $prevBytes = $st.counters
    try { $prevTime = [DateTime]::FromOADate([double]$st.ts) } catch { $prevTime = $null }
    if ($prevTime) {
        Write-Host "win-metrics: 已恢复网卡基线（$($prevTime.ToString('HH:mm:ss'))）"
    }
}

# 解析接收端（-MacIp 给死就用它，否则自动发现）
$mac = Resolve-MacEndpoint
if (-not $mac) {
    Write-Host "win-metrics: 找不到可达的 Mac（候选: $($MacCandidates -join ', ')）"
    Write-Host "win-metrics: 用 -MacIp <Mac的IP> 显式指定，或确认 Mac 上 server.py 在跑"
    if ($Check) { exit 2 }
    exit 1
}
$endpoint = $mac.endpoint
Write-Host "win-metrics: 推送到 $endpoint（每 ${IntervalSec}s，Ctrl+C 退出）"

# 自更新：默认关。开了也只影响「下次启动」—— 当前进程已把脚本读进内存。
$selfPath = $PSCommandPath
if ($AutoUpdate -and -not $Once -and -not $Check) {
    if ($selfPath) {
        Write-Host "win-metrics: 自更新已开启（每 ${UpdateCheckMinutes} 分钟检查一次；新版在下次启动时生效）"
    } else {
        Write-Host "win-metrics: 自更新已开启但拿不到自身路径，不会更新（要用 -File 方式运行）"
    }
}
$nextUpdateAt = (Get-Date).AddMinutes($UpdateCheckMinutes)   # 先稳定跑一阵再检查，别一启动就折腾

if ($Check) {
    # 诊断模式：把每项采集结果和推送结果都打出来，方便贴回来定位
    Write-Host "---- 诊断 ----"
    Write-Host ("主机名     : " + $env:COMPUTERNAME)
    Write-Host ("接收端     : " + $endpoint)
    Write-Host ("CPU        : " + (Get-CpuUsagePercent))
    $m = Get-MemInfo
    Write-Host ("内存       : total=$($m.totalGB)G used=$($m.usedGB)G pct=$($m.pct)")
    $d = Get-DiskInfo
    Write-Host ("磁盘       : total=$($d.totalGB)G used=$($d.usedGB)G free=$($d.freeGB)G pct=$($d.pct)")
    Write-Host ("温度       : " + (Get-CpuTempC))
    Write-Host ("运行时长   : " + (Get-UptimeSeconds))

    # 网卡现场：间隔 3 秒采两次，看计数器动没动、名字对没对上。
    # 「网速恒为 0.0」就是靠这段区分的：物理网卡/perf 实例一个都没有、
    # 两边名字对不上、或计数器本身不涨，是三种完全不同的病因。
    Write-Host "---- 网卡 ----"
    $s1 = Get-NicCounters
    $c1 = $s1[0]; $g1 = $s1[1]
    $t1 = Get-Date
    Start-Sleep -Seconds 3
    $s2 = Get-NicCounters
    $c2 = $s2[0]; $g2 = $s2[1]
    Write-Host ("物理网卡(已启用) : " + $(if ($g1.physical.Count) { $g1.physical -join ' ; ' } else { '(无)' }) + '   [连接名|设备名|GUID]')
    Write-Host ("perf 实例        : " + $(if ($g1.perf.Count) { $g1.perf -join ' ; ' } else { '(无)' }) + '   [实例名|累计收|累计发]')
    Write-Host ("匹配结果         : " + $(if ($g1.matched.Count) { $g1.matched -join ' ; ' } else { '(无)' }))
    # 「为什么没匹配上」分三种病因说，别一律说成名字对不上：
    #   没有启用的物理网卡 / perf 没有实例 / 两边都有但名字对不上
    if ($g1.matched.Count -eq 0) {
        if ($g1.error) { Write-Host "                   原因: $($g1.error)" }
        elseif ($g1.physical.Count -eq 0) { Write-Host "                   原因: 没有已启用的物理网卡（或该查询在此平台不可用）" }
        elseif ($g1.perf.Count -eq 0) { Write-Host "                   原因: perf 里没有任何网络接口实例" }
        else { Write-Host "                   原因: 两边都有，但 perf 实例名与物理网卡的连接名/设备名都对不上 —— 把上面两行贴回 Mac 侧" }
    }
    if ($g1.namesDiffer) { Write-Host "                   注：perf 实例名用的是设备名而不是连接名（已自动回退匹配）" }
    foreach ($k in $c2.Keys) {
        $recv2 = [double]$c2[$k].recv
        $sent2 = [double]$c2[$k].sent
        $dr = ''; $ds = ''
        if ($c1.ContainsKey($k)) {
            $dr = "  3s 内收 +$([math]::Round($recv2 - [double]$c1[$k].recv)) 字节"
            $ds = "  发 +$([math]::Round($sent2 - [double]$c1[$k].sent)) 字节"
        }
        Write-Host ("  $k : 收=$recv2 发=$sent2$dr$ds")
    }
    $rate = Get-NicRate -Prev $c1 -PrevTime $t1 -Cur $c2 -Now (Get-Date)
    Write-Host ("实测速率         : 下行=$($rate.downKBs) KB/s  上行=$($rate.upKBs) KB/s")
    if ($c2.Count -gt 0 -and $null -ne $rate.downKBs -and $rate.downKBs -eq 0 -and $rate.upKBs -eq 0) {
        Write-Host "                   ↑ 有网卡且算出来了但为 0：若此刻 NUC9 明明在收发数据，说明该计数器在这台机器上不涨（把这段贴回 Mac 侧）"
    }
    $payload = @{
        host = $env:COMPUTERNAME; cpu = (Get-CpuUsagePercent)
        memPct = $m.pct; memUsedGB = $m.usedGB; memTotalGB = $m.totalGB
        diskPct = $d.pct; diskUsedGB = $d.usedGB; diskTotalGB = $d.totalGB
        diskFreeGB = $d.freeGB; tempC = (Get-CpuTempC)
        uptimeSec = (Get-UptimeSeconds)
    }
    $clean = [ordered]@{}
    foreach ($k in $payload.Keys) { if ($null -ne $payload[$k]) { $clean[$k] = $payload[$k] } }
    $body = ConvertTo-Json -InputObject $clean -Compress -Depth 3
    Write-Host ("推送内容   : " + $body)
    try {
        $resp = Invoke-WebRequest -Uri $endpoint -Method Post -Body $body `
            -ContentType 'application/json' -TimeoutSec 5 -UseBasicParsing
        Write-Host ("推送结果   : HTTP " + $resp.StatusCode + " " + $resp.Content)
    } catch {
        Write-Host ("推送结果   : 失败 " + $_.Exception.Message)
        exit 3
    }
    exit 0
}

while ($true) {
    $now = Get-Date
    $cpu = Get-CpuUsagePercent
    $mem = Get-MemInfo
    $disk = Get-DiskInfo

    # 网速：本次累计字节数 - 上次累计字节数，再除以时间差（采集与差分都在函数里，
    # 与 -Check 诊断模式共用同一段逻辑 —— 诊断报出来的就是主循环真正走的路径）
    #
    # 每轮必须重新置 $null：采集失败时（网卡断开 / CIM 报错）要让本轮「没有读数」，
    # 否则会沿用上一轮的旧速率当新值推出去。
    $downKBs = $null
    $upKBs = $null
    $r1 = Get-NicCounters
    $cur = $r1[0]
    if ($cur.Count -gt 0) {
        $rate = Get-NicRate -Prev $prevBytes -PrevTime $prevTime -Cur $cur -Now $now
        $downKBs = $rate.downKBs
        $upKBs = $rate.upKBs
        $prevBytes = $cur
        $prevTime = $now
        # 基线落盘：脚本重启后网速不用等第二次采样
        Save-NicState -State @{ ts = $now.ToOADate(); counters = $cur }
    }

    $payload = @{
        host       = $env:COMPUTERNAME
        cpu        = $cpu
        memPct     = $mem.pct
        memUsedGB  = $mem.usedGB
        memTotalGB = $mem.totalGB
        diskPct    = $disk.pct
        diskUsedGB = $disk.usedGB
        diskTotalGB = $disk.totalGB
        diskFreeGB = $disk.freeGB
        netDownKBs = $downKBs
        netUpKBs   = $upKBs
        tempC      = Get-CpuTempC
        uptimeSec  = Get-UptimeSeconds
    }
    # 去掉空值（server.py 只收数值字段）
    $clean = [ordered]@{}
    foreach ($k in $payload.Keys) {
        if ($null -ne $payload[$k]) { $clean[$k] = $payload[$k] }
    }
    # 用 -InputObject 而不是管道：管道对 OrderedDictionary 的处理依赖版本行为
    $body = ConvertTo-Json -InputObject $clean -Compress -Depth 3

    try {
        Invoke-RestMethod -Uri $endpoint -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 5 | Out-Null
        if ($Once) { Write-Host "win-metrics: 已推送 $body" }
    } catch {
        Write-Host "win-metrics: 推送失败 $($_.Exception.Message)"
        if ($Once) { Write-Host "win-metrics: 本次采集 $body" }
        # 连不上就重新发现 Mac（Mac 换网段/IP 漂移时自愈）
        if (-not $Once) {
            $m2 = Resolve-MacEndpoint
            if ($m2 -and $m2.endpoint -ne $endpoint) {
                $endpoint = $m2.endpoint
                Write-Host "win-metrics: 已切换到 $endpoint"
            }
        }
    }

    if ($Once) { break }

    # 自更新检查（到点才做）。任何失败都只记一行、不影响采集 ——
    # 更新是锦上添花，不能因为它把上报搞断。
    if ($AutoUpdate -and $selfPath -and (Get-Date) -ge $nextUpdateAt) {
        $nextUpdateAt = (Get-Date).AddMinutes($UpdateCheckMinutes)
        try {
            $u = Update-Self -Endpoint $endpoint -SelfPath $selfPath
            if ($u.updated) {
                # 换完文件要让当前进程退出，新版才能接管。但计划任务只在
                # 「任务失败」时重启（官方文档：restarts the task if the task fails），
                # exit 0 属于正常完成、不会被拉起 —— 所以必须以非零码退出，
                # 让计划任务按 RestartCount 把我们重新拉起，跑的就是新版。
                Write-Host "win-metrics: $($u.reason)（旧版留在 $selfPath.bak）；退出以换新版（计划任务会在 1 分钟内拉起）"
                exit 7
            } elseif (-not $u.ok) {
                Write-Host "win-metrics: 自更新跳过 —— $($u.reason)"
            }
        } catch {
            Write-Host "win-metrics: 自更新异常 $($_.Exception.Message)"
        }
    }

    Start-Sleep -Seconds $IntervalSec
}

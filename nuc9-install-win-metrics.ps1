<#
.SYNOPSIS
    NUC9 (Windows) 一键接入 Mac 运维值班台（kindle-mac-panel）。

.DESCRIPTION
    在 NUC9 的「管理员」PowerShell 中运行此脚本，即可把 NUC9 的
    CPU/内存/磁盘/网速指标推送到 Mac 上的 kindle-mac-panel 面板。

    脚本会自己找 Mac（缓存 → mDNS → 常见候选 → 同网段扫网），
    所以 Mac 的 DHCP 地址漂移后也能直接跑，不需要手改 IP。

    前提：Mac 上 server.py 已在跑，且 NUC9 能访问 Mac 的 18866 端口（已实测可达）。

.EXAMPLE
    pwsh -NoProfile -ExecutionPolicy Bypass -File C:\path\to\nuc9-install-win-metrics.ps1
#>

$ErrorActionPreference = 'Stop'

$MacPort = 18866
$LocalInstaller = 'C:\iwm.ps1'

function Resolve-MacIp {
    # Mac 的 en0 是 DHCP，IP 会漂移。顺序：缓存 → mDNS → 常见候选 → 同网段扫网
    $cf = "$env:LOCALAPPDATA\win-metrics\mac-ip.txt"
    $cands = @()
    try {
        if (Test-Path $cf) {
            $cached = Get-Content $cf | Select-Object -First 1
            if ($cached) { $cands += $cached.Trim() }
        }
    } catch { }
    $cands += @('dvpack.local', 'macpanel.local', '192.168.1.112', '192.168.15.201')
    foreach ($c in $cands) {
        if (-not $c) { continue }
        try {
            $r = Invoke-WebRequest -Uri "http://${c}:${MacPort}/lan.txt" -UseBasicParsing -TimeoutSec 2
            if ($r.StatusCode -eq 200 -and $r.Content) {
                $real = (($r.Content -split "`n")[0]).Trim()
                if ($real -match '^\d+\.\d+\.\d+\.\d+$') { return $real }
            }
        } catch { }
    }
    # 兜底：扫同网段
    $prefixes = New-Object System.Collections.Generic.List[string]
    [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | ForEach-Object {
        if ($_.OperationalStatus -ne 'Up') { return }
        $_.GetIPProperties().UnicastAddresses | ForEach-Object {
            if ($_.Address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return }
            $ip = $_.Address.IPAddressToString
            if ($ip -match '^(127\.|169\.254\.|198\.18\.|198\.19\.)') { return }
            $p = ($ip -split '\.')[0..2] -join '.'
            if (-not $prefixes.Contains($p)) { $prefixes.Add($p) }
        }
    }
    $handler = New-Object System.Net.Http.HttpClientHandler
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromMilliseconds(900)
    try {
        foreach ($p in $prefixes) {
            for ($start = 1; $start -le 254; $start += 64) {
                $end = [Math]::Min($start + 63, 254)
                $tasks = @{}
                for ($i = $start; $i -le $end; $i++) {
                    $ip = "$p.$i"
                    try { $tasks[$ip] = $client.GetStringAsync("http://${ip}:${MacPort}/lan.txt") } catch { }
                }
                foreach ($ip in $tasks.Keys) {
                    try {
                        $r = $tasks[$ip].GetAwaiter().GetResult()
                        if ($r -and $r.Trim()) { return $ip }
                    } catch { }
                }
            }
        }
    } finally { $client.Dispose() }
    return $null
}

$MacIp = Resolve-MacIp
if (-not $MacIp) {
    Write-Host "✗ 找不到 Mac 面板服务（已试缓存 / dvpack.local / 常见 IP / 同网段扫网）" -ForegroundColor Red
    Write-Host "  确认 Mac 上 server.py 在跑，且 18866 端口可达" -ForegroundColor Yellow
    exit 1
}
try {
    $dir = Split-Path "$env:LOCALAPPDATA\win-metrics\mac-ip.txt" -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Set-Content -Path "$env:LOCALAPPDATA\win-metrics\mac-ip.txt" -Value $MacIp
} catch { }

$InstallerUrl = "http://${MacIp}:${MacPort}/win/install-win-metrics.ps1"

# 必须有 PowerShell 7：后面的语法校验（Parser::ParseInput）在 5.1 上也能跑，
# 但采集脚本和安装器都按 PS7 写和测的，不在 5.1 上冒险。
$pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
if (-not $pwshCmd) {
    Write-Host "✗ 找不到 pwsh（PowerShell 7）" -ForegroundColor Red
    Write-Host "  winget install --id Microsoft.PowerShell --source winget" -ForegroundColor Yellow
    exit 1
}
$pwshPath = $pwshCmd.Source

Write-Host "==== NUC9 win-metrics 一键安装 ====" -ForegroundColor Cyan
Write-Host "Mac 面板地址: http://${MacIp}:${MacPort}/panel.html" -ForegroundColor Gray
Write-Host ""

# 1. 从 Mac 下载安装器。
#    仓库是 PUBLIC（https://github.com/cpufreestyle/kindle-mac-panel），也可以 git clone；
#    走 Mac 下载只是为了省一步：NUC9 → Mac 的 18866 反正必须通（采集要走它）。
Write-Host "[1/4] 从 Mac 下载安装器 ..." -ForegroundColor Gray
try {
    Invoke-WebRequest -Uri $InstallerUrl -OutFile $LocalInstaller -UseBasicParsing -TimeoutSec 30
    Write-Host "    ✓ 已下载到 $LocalInstaller" -ForegroundColor Green
} catch {
    Write-Host "    ✗ 下载失败: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "    请确认 Mac 上 server.py 在运行，且 NUC9 能访问 http://${MacIp}:${MacPort}/lan.txt" -ForegroundColor Yellow
    exit 1
}

# 2. 校验下载到的安装器 —— 这一步不能省：
#    下载来源是「局域网里第一个应答 /lan.txt 的机器」。应答 /lan.txt 不需要认证，
#    所以任何同网段设备都能冒充 Mac。不校验就执行 = 让同网段任何人在这台机器跑任意脚本。
#    校验内容：能被解析器无错解析 + 含安装器应有的关键函数/参数 + 不是错误页。
Write-Host "[2/4] 校验安装器 ..." -ForegroundColor Gray
$instText = [System.IO.File]::ReadAllText($LocalInstaller)
$instBad = $null
if ([string]::IsNullOrWhiteSpace($instText)) { $instBad = '内容为空' }
elseif ($instText.Length -lt 2000) { $instBad = "内容太短（$($instText.Length) 字符）" }
elseif ($instText -notmatch '(?m)^\s*param\s*\(') { $instBad = '没有 param 块（不是脚本，可能是错误页）' }
elseif ($instText -notmatch 'Register-ScheduledTask') { $instBad = '不含 Register-ScheduledTask（不是安装器）' }
else {
    $t = $null; $e = $null
    [System.Management.Automation.Language.Parser]::ParseInput($instText, [ref]$t, [ref]$e) | Out-Null
    if ($e -and $e.Count -gt 0) { $instBad = "语法错误 $($e.Count) 处，首处: $($e[0].Message)" }
}
if ($instBad) {
    Write-Host "    ✗ 下载到的安装器不可用：$instBad" -ForegroundColor Red
    Write-Host "    拒绝执行。确认 $MacIp 确实是 Mac（不是局域网里别的设备），然后重试。" -ForegroundColor Yellow
    Remove-Item -LiteralPath $LocalInstaller -Force -ErrorAction SilentlyContinue
    exit 1
}
Write-Host "    ✓ 校验通过（$($instText.Length) 字符）" -ForegroundColor Green

# 3. 运行安装器（检查 PS7、下载采集脚本、注册开机自启计划任务、启动并自检）。
#    参数必须逐个成数组传。以前写成 `@($arg -split ' ', 2)`，实测会被拆成
#    `<-ExecutionPolicy Bypass -File "C>` 和 `<\iwm.ps1">` 两段 —— 安装器根本起不来。
Write-Host "[3/4] 运行安装器 ..." -ForegroundColor Gray
& $pwshPath "-NoProfile" "-ExecutionPolicy" "Bypass" "-File" $LocalInstaller
$code = $LASTEXITCODE

Write-Host ""
if ($code -eq 0) {
    Write-Host "[4/4] 安装完成 ✓" -ForegroundColor Green
    Write-Host "    验证：在浏览器打开 http://${MacIp}:${MacPort}/panel.html，面板应出现「WIN · NUC9 · 在线」" -ForegroundColor Gray
    Write-Host "    Mac 推送日志: /tmp/kindle-win.log（应有来自 .68 的记录）" -ForegroundColor Gray
    Write-Host "    本机任务信息: Get-ScheduledTask -TaskName win-metrics | Get-ScheduledTaskInfo" -ForegroundColor Gray
} else {
    Write-Host "[4/4] 安装完成，但自检未通过（退出码 $code）" -ForegroundColor Yellow
    Write-Host "    常见原因：找不到 Mac / Mac 上 server.py 未跑 / 防火墙拦 18866 出站" -ForegroundColor Yellow
    Write-Host "    排查: pwsh -NoProfile -File C:\win-metrics.ps1 -Check" -ForegroundColor Gray
}
exit $code

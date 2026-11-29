#!/usr/bin/env pwsh
<#
.SYNOPSIS
    验证 win-metrics.ps1 的网卡采集 / 网速差分逻辑（无需 Windows）。

.DESCRIPTION
    Get-NicCounters / Get-NicRate 是纯逻辑，只有 Get-CimInstance 依赖 Windows。
    这里把 Get-CimInstance 桩成假数据，覆盖真实机器上会出现的几种形态。

    背景：2026-11-29 发现 NUC9 的网速 15165 次推送恒为 0.0（不是 null）。
    在 Mac 上无法知道 NUC9 的网卡名长什么样，所以只能先把各种形态都验证对。

.EXAMPLE
    pwsh -NoProfile -File test-nic-rate.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$fails = 0
function Assert($cond, $msg) {
    if ($cond) { Write-Host "  ✓ $msg" }
    else { Write-Host "  ✗ $msg" -ForegroundColor Red; $script:fails++ }
}

# ── 只取 win-metrics.ps1 里的两个函数，不执行它的主循环 ──────────────────────
$src = Join-Path $PSScriptRoot 'win-metrics.ps1'
$ast = [System.Management.Automation.Language.Parser]::ParseFile($src, [ref]$null, [ref]$null)
foreach ($name in @('Get-NicCounters', 'Get-NicRate')) {
    $fn = $ast.Find({ param($n)
        $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name
    }, $true)
    if (-not $fn) { Write-Host "✗ win-metrics.ps1 里找不到函数 $name" -ForegroundColor Red; exit 1 }
    . ([scriptblock]::Create($fn.Extent.Text))
}

# ── 桩：按类名返回不同的假数据 ────────────────────────────────────────────
$global:ADAPTERS = @(); $global:PERF = @(); $global:CIM_FAIL = $false
function Get-CimInstance {
    param($ClassName, $Filter, [Parameter(ValueFromPipeline)]$InputObject)
    if ($global:CIM_FAIL) { throw 'CIM 不可用（模拟）' }
    if ($ClassName -eq 'Win32_NetworkAdapter') { return $global:ADAPTERS }
    if ($ClassName -eq 'Win32_PerfRawData_Tcpip_NetworkInterface') { return $global:PERF }
    return @()
}
function Adapter($connId, $name, $guid) {
    [pscustomobject]@{ NetConnectionID = $connId; Name = $name; GUID = $guid }
}
function Perf($instName, $recv, $sent) {
    [pscustomobject]@{ Name = $instName; BytesReceivedPersec = [uint32]$recv; BytesSentPersec = [uint32]$sent }
}

$t0 = Get-Date
$t1 = $t0.AddSeconds(5)          # 间隔 5 秒

Write-Host "== 网卡采集 / 网速差分 ==" -ForegroundColor Cyan

Write-Host "-- 场景 A：perf 实例名 = 连接名（英文系统常见）"
$global:ADAPTERS = @(Adapter 'Ethernet' 'Intel(R) I219-V' '{g1}')
$global:PERF = @(Perf 'Ethernet' 1000000 500000)
$r = Get-NicCounters; $c = $r[0]; $g = $r[1]
Assert ($c.Count -eq 1 -and $c.ContainsKey('Ethernet')) "匹配到 1 张网卡，key=Ethernet"
Assert ($c['Ethernet'].recv -eq 1000000 -and $c['Ethernet'].sent -eq 500000) "读出累计字节"
Assert (-not $g.namesDiffer) "namesDiffer=$($g.namesDiffer)"

Write-Host "-- 场景 B：perf 实例名 = 设备名，不是连接名（旧逻辑在这里会全丢）"
$global:ADAPTERS = @(Adapter '以太网' 'Intel(R) Ethernet Connection (7) I219-V' '{g2}')
$global:PERF = @(Perf 'Intel(R) Ethernet Connection (7) I219-V' 2000000 800000)
$r = Get-NicCounters; $c = $r[0]; $g = $r[1]
Assert ($c.Count -eq 1 -and $c.ContainsKey('以太网')) "回退按设备名匹配成功，key=连接名「以太网」"
Assert ($g.namesDiffer) "namesDiffer=$($g.namesDiffer)（诊断能报出来）"

Write-Host "-- 场景 C：两块网卡，其中一块没有 perf 实例"
$global:ADAPTERS = @(Adapter '以太网' 'Intel(R) I219-V' '{g1}'; Adapter 'WLAN' 'Intel(R) Wi-Fi 6 AX200' '{g2}')
$global:PERF = @(Perf 'Intel(R) I219-V' 1000000 500000)   # WLAN 没有 perf 实例
$r = Get-NicCounters; $c = $r[0]
Assert ($c.Count -eq 1 -and $c.ContainsKey('以太网')) "只匹配到有 perf 实例的那一块"
Assert (-not $c.ContainsKey('WLAN')) "没有 perf 实例的网卡不进 counters"

Write-Host "-- 场景 D：perf 里有虚拟网卡 / 总计实例（不能被算进去）"
$global:ADAPTERS = @(Adapter 'Ethernet' 'Intel(R) I219-V' '{g1}')
$global:PERF = @(Perf 'Ethernet' 1000000 500000; Perf 'Loopback Pseudo-Interface 1' 99999999 99999999; Perf '_Total' 999999999 999999999)
$r = Get-NicCounters; $c = $r[0]
Assert ($c.Count -eq 1) "只有 1 个计数器（回环 / _Total 被排除）"
Assert ($c['Ethernet'].recv -eq 1000000) "取的是物理网卡的值，不是 _Total"

Write-Host "-- 场景 E：没有任何启用的物理网卡"
$global:ADAPTERS = @(); $global:PERF = @(Perf 'Ethernet' 1 2)
$r = Get-NicCounters; $c = $r[0]
Assert ($c.Count -eq 0) "counters 为空"
Assert (@($r).Count -eq 2 -and $null -ne $r[1]) "仍返回 (counters, diag) 两元组，不会解包成 $null"

Write-Host "-- 场景 F：CIM 查询抛异常"
$global:ADAPTERS = @(Adapter 'Ethernet' 'Intel' '{g1}'); $global:PERF = @()
$global:CIM_FAIL = $true
$r = Get-NicCounters; $c = $r[0]; $g = $r[1]
Assert ($c.Count -eq 0) "异常被接住，counters 为空"
Assert ($g.error) "diag.error 带着异常信息：$($g.error)"
$global:CIM_FAIL = $false

Write-Host "-- 差分：正常"
$p = @{ 'E' = @{ recv = 1000.0; sent = 2000.0 } }
$q = @{ 'E' = @{ recv = 6000.0; sent = 2200.0 } }
$x = Get-NicRate -Prev $p -PrevTime $t0 -Cur $q -Now $t1
Assert ($x.downKBs -eq 1.0) "5 秒收 5000 字节 → 下行 1.0 KB/s（得 $($x.downKBs)）"
Assert ($x.upKBs -eq 0.0) "5 秒发 200 字节 → 上行 0.0 KB/s（0.04 取整，得 $($x.upKBs)）"

Write-Host "-- 差分：32 位计数器回绕（4294967000 → 2048，实际涨了 2344 字节）"
$p = @{ 'E' = @{ recv = [double]4294967000; sent = [double]0 } }
$q = @{ 'E' = @{ recv = [double]2048; sent = [double]0 } }
$x = Get-NicRate -Prev $p -PrevTime $t0 -Cur $q -Now $t1
# 期望值用算式写出来，不手算填数：
#   2048 - 4294967000 = -4294964952
#   加回 2^32(4294967296) =  2344
#   2344 / 5 / 1024     =  0.4578  → 0.5
$want = [math]::Round((2048 - 4294967000 + 4294967296) / 5 / 1KB, 1)
Assert ($want -eq 0.5) "期望值自检：算式得 $want（应为 0.5）"
Assert ($x.downKBs -eq $want) "回绕后按 2344 字节算 → $want KB/s（得 $($x.downKBs)；不回绕会是负数）"

Write-Host "-- 差分：回绕且流量大，确认不是碰巧"
$p = @{ 'E' = @{ recv = [double]4294966000; sent = [double]0 } }
$q = @{ 'E' = @{ recv = [double]1024000; sent = [double]0 } }
$x = Get-NicRate -Prev $p -PrevTime $t0 -Cur $q -Now $t1
# 期望值用算式写出来，不手算填数（这个用例的期望值之前连错两次）：
#   1024000 - 4294966000 = -4293942000
#   加回 2^32(4294967296)  =  1025296
#   1025296 / 5 / 1024    =  200.256  → 200.3
$want = [math]::Round((1024000 - 4294966000 + 4294967296) / 5 / 1KB, 1)
Assert ($want -eq 200.3) "期望值自检：算式得 $want（应为 200.3）"
Assert ($x.downKBs -eq $want) "回绕后按 1025296 字节算 → $want KB/s（得 $($x.downKBs)）"

Write-Host "-- 差分：无基线 / 基线过期 / 计数器为空"
$x = Get-NicRate -Prev $null -PrevTime $null -Cur $q -Now $t1
Assert ($null -eq $x.downKBs -and $null -eq $x.upKBs) "无基线 → null"
$x = Get-NicRate -Prev $p -PrevTime $t0 -Cur @{} -Now $t1
Assert ($null -eq $x.downKBs) "计数器为空 → null"
$x = Get-NicRate -Prev $p -PrevTime $t1 -Cur $q -Now $t1
Assert ($null -eq $x.downKBs) "时间差为 0 → null（不会除零）"

Write-Host "-- 差分：本轮多出一张上次没有的网卡（新增的没有基线，不该当 0 也不会炸）"
$p = @{ 'A' = @{ recv = 1000.0; sent = 1000.0 } }
$q = @{ 'A' = @{ recv = 6000.0; sent = 1000.0 }; 'B' = @{ recv = 999999.0; sent = 999999.0 } }
$x = Get-NicRate -Prev $p -PrevTime $t0 -Cur $q -Now $t1
Assert ($x.downKBs -eq 1.0) "只对有基线的 A 求差 → 1.0 KB/s（得 $($x.downKBs)）"

Write-Host "-- 事故回归：网卡名对不上导致计数器为空（2026-11-29 NUC9 网速恒为 0.0 的机制）"
# 物理网卡列表非空、perf 也有数据，但两边的名字完全对不上
$global:ADAPTERS = @(Adapter '以太网 3' 'Realtek Gaming GbE Family Controller' '{g9}')
$global:PERF = @(Perf 'Some Unrelated Instance Name' 5000000 4000000)
$r = Get-NicCounters; $c = $r[0]; $g = $r[1]
Assert ($c.Count -eq 0) "两边名字对不上 → counters 为空"
Assert ($g.physical.Count -eq 1 -and $g.perf.Count -eq 1 -and $g.matched.Count -eq 0) `
    "diag 原样带出双方名字，且匹配结果为空（能一眼看出是对不上）"
# 关键：空表必须产出 null，不能产出 0.0
$x = Get-NicRate -Prev @{} -PrevTime $t0 -Cur $c -Now $t1
Assert ($null -eq $x.downKBs -and $null -eq $x.upKBs) `
    "空表 → null（不是 0.0）—— 否则面板会把「没采到」显示成「网速为零」"

Write-Host ""
if ($fails -eq 0) { Write-Host "== 全部通过 ==" -ForegroundColor Green; exit 0 }
Write-Host "== 失败 $fails 项 ==" -ForegroundColor Red; exit 1

#!/usr/bin/env pwsh
<#
.SYNOPSIS
    在非 Windows 机器上演练 install-win-metrics.ps1 的完整流程（回归测试）。

.DESCRIPTION
    Windows 侧的安装器没法在 Mac 上真机跑，但它的逻辑（下载 → 复制 → 注册任务
    → 自检）可以在本机模拟。做法：桩掉 ScheduledTasks 模块的 7 个 cmdlet，
    绕过平台检查，然后跑真安装器并断言关键结果。

    这个演练抓到过 3 个真 bug（都不是"看起来像对"的问题）：
      1. 安装器 param 里没有 -Port，下载逻辑引用未定义的 $Port
         → URL 变成 http://192.168.1.112:/lan.txt 直接失败
      2. 采集脚本已下到 C:\win-metrics.ps1 时，Copy-Item 到同一路径报
         "Cannot overwrite the item ... with itself"（一行命令安装方式必然触发）
      3. 平台判断用 $IsWindows（PS6+ 独有变量），5.1 上是 $null → 误判非 Windows

.EXAMPLE
    pwsh -NoProfile -File test-install-sim.ps1
    pwsh -NoProfile -File test-install-sim.ps1 -MacIp 192.168.1.112
#>
[CmdletBinding()]
param(
    # 模拟安装目录
    [string]$InstallDir = '',
    # 要连的 Mac（面板服务要开着）
    [string]$MacIp = '',
    [int]$Port = 18866
)

$ErrorActionPreference = 'Stop'
$BASE = $PSScriptRoot
if (-not $InstallDir) {
    $InstallDir = Join-Path ([System.IO.Path]::GetTempPath()) ("win-install-sim-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
}
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null

# 面板服务必须在跑：安装器要从它下载采集脚本。不在跑就明确说，别让后面一堆断言莫名其妙地挂。
$panel = "http://127.0.0.1:$Port"
try {
    $probe = Invoke-WebRequest -Uri "$panel/lan.txt" -UseBasicParsing -TimeoutSec 5
} catch {
    Write-Host "✗ 面板服务不可达（$panel）：$($_.Exception.Message)" -ForegroundColor Red
    # 这条演练依赖两件事: 面板服务在跑 + 有 macOS 的 `id -u`。缺任何一件都
    # 不是脚本坏了, 而是前提不成立 —— 退出码 3 = "skip", 与 1(断言失败) 区分开。
    if ($IsWindows -or -not (Get-Command id -ErrorAction SilentlyContinue)) {
        Write-Host "  本机不是 macOS（或没有 id 命令）, 这条演练的前提不成立：SKIP" -ForegroundColor Yellow
        exit 3
    }
    Write-Host "  先启动：launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.kindle.panel.plist" -ForegroundColor Yellow
    exit 2
}
# 面板自报的局域网 IP —— 安装器自动发现时选的就是它（显式 -MacIp 时以参数为准）
$MacLanIp = if ($MacIp) { $MacIp } else { $probe.Content.Trim() }
if (-not $MacLanIp) { Write-Host "✗ 面板服务没有报出局域网 IP（/lan.txt 为空）" -ForegroundColor Red; exit 2 }

$fails = @()
function Assert($cond, $msg) {
    if ($cond) { Write-Host "  ✓ $msg" }
    else { Write-Host "  ✗ $msg" -ForegroundColor Red; $script:fails += $msg }
}

# ── 1. 桩掉 ScheduledTasks 的 cmdlet ─────────────────────────────────────────
$stub = @'
function New-ScheduledTaskAction { param($Execute, $Argument)
    [pscustomobject]@{ Execute = $Execute; Argument = $Argument } }
function New-ScheduledTaskTrigger { param([switch]$AtStartup)
    [pscustomobject]@{ AtStartup = $AtStartup } }
function New-ScheduledTaskPrincipal { param($UserId, $RunLevel)
    [pscustomobject]@{ UserId = $UserId; RunLevel = $RunLevel } }
function New-ScheduledTaskSettingsSet { param($ExecutionTimeLimit,
    [switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries,
    [switch]$StartWhenAvailable, [int]$RestartCount, $RestartInterval)
    [pscustomobject]@{ ExecutionTimeLimit = $ExecutionTimeLimit;
        RestartCount = $RestartCount; RestartInterval = $RestartInterval } }
function Register-ScheduledTask { param($TaskName, $Action, $Trigger, $Principal,
    $Settings, $Description, [switch]$Force)
    $global:REGISTERED = [pscustomobject]@{ TaskName = $TaskName; Action = $Action;
        Trigger = $Trigger; Principal = $Principal; Settings = $Settings }
    [pscustomobject]@{ TaskName = $TaskName } }
function Stop-ScheduledTask { param($TaskName) }
function Unregister-ScheduledTask { param($TaskName, $Confirm) }
function Start-ScheduledTask { param($TaskName) }
function Get-ScheduledTaskInfo { param($TaskName) }
'@
$stubPath = Join-Path $InstallDir 'sim-cmdlets.ps1'
Set-Content -Path $stubPath -Value $stub -Encoding UTF8
. $stubPath
$global:REGISTERED = $null

# ── 2. 绕过平台检查（$env:OS 在 Windows 上才是 Windows_NT）────────────────
$env:OS = 'Windows_NT'
$env:LOCALAPPDATA = Join-Path $InstallDir 'localapp'
New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force | Out-Null

# ── 3. 跑真安装器 ──────────────────────────────────────────────────────────
$installerSrc = Join-Path $BASE 'install-win-metrics.ps1'
if (-not (Test-Path $installerSrc)) { Write-Host "✗ 找不到 $installerSrc" -ForegroundColor Red; exit 1 }

# 按真用户路径跑：安装器单独待在一个「别的什么都没有」的目录里。
# 直接跑仓库原件的话，$PSScriptRoot 就是仓库，采集脚本本来就在旁边，
# 安装器会直接复制、从不进下载分支 —— 而下载分支恰恰是 NUC9 上唯一会走的那条。
$stage = Join-Path $InstallDir 'stage'
New-Item -ItemType Directory -Path $stage -Force | Out-Null
$installer = Join-Path $stage 'install-win-metrics.ps1'
Copy-Item -LiteralPath $installerSrc -Destination $installer -Force
if (Test-Path (Join-Path $stage 'win-metrics.ps1')) {
    Write-Host "✗ 暂存目录里不该有采集脚本" -ForegroundColor Red; exit 1
}

# 安装器的 Say() 用 Write-Host —— 不进管道，捕获不到。临时覆盖 Write-Host
# 把文本收集起来（覆盖期间只收集不打印，跑完立刻恢复 cmdlet）。
$global:SAID = @()
function Write-Host {
    param([Parameter(ValueFromPipeline = $true, Position = 0)]$Object,
          [string]$ForegroundColor)
    $global:SAID += "$Object"
}

# 注意：不要用 $args —— 那是 PowerShell 的保留自动变量（脚本参数），
# 拿它做参数数组会被当成位置参数传给安装器。
$installArgs = @{ InstallDir = $InstallDir; Port = $Port }
if ($MacIp) { $installArgs['MacIp'] = $MacIp }
try {
    $out = & $installer @installArgs 2>&1 | Out-String
    $code = $LASTEXITCODE
} finally {
    Remove-Item -Path Function:\Write-Host -ErrorAction SilentlyContinue
}
$allText = $global:SAID -join "`n"

Write-Host "== 演练 install-win-metrics.ps1 ==" -ForegroundColor Cyan
Write-Host "  安装目录: $InstallDir"
Write-Host "  Mac      : $(if ($MacIp) { $MacIp } else { '(自动发现)' })"
Write-Host ""
Write-Host "-- 安装器输出 --"
$global:SAID | ForEach-Object { Write-Host "  $_" }

# ── 4. 断言 ────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "-- 断言 --" -ForegroundColor Cyan

$collector = Join-Path $InstallDir 'win-metrics.ps1'
Assert (Test-Path $collector) "采集脚本已安装到 $collector"
if (Test-Path $collector) {
    $txt = Get-Content $collector -Raw
    Assert ($txt -match 'param\(') "采集脚本是完整脚本（含 param 块）"
    Assert ($txt -match 'Resolve-MacEndpoint') "采集脚本含 Mac 自动发现逻辑"
}

Assert ($null -ne $global:REGISTERED) "注册了计划任务"
if ($global:REGISTERED) {
    $r = $global:REGISTERED
    Assert ($r.TaskName -eq 'win-metrics') "任务名 = $($r.TaskName)"
    Assert ($r.Trigger.AtStartup) "触发器 = AtStartup（开机自启）"
    Assert ($r.Principal.UserId -eq 'SYSTEM') "运行账号 = $($r.Principal.UserId)"
    Assert ($r.Principal.RunLevel -eq 'Highest') "权限 = $($r.Principal.RunLevel)"
    Assert ($null -ne $r.Settings.ExecutionTimeLimit -and
        $r.Settings.ExecutionTimeLimit.TotalSeconds -eq 0) `
        "ExecutionTimeLimit=0（常驻脚本不能被默认时长掐掉）"
    # 自更新换文件后靠「失败退出 → 计划任务重启」换新版，这两个参数缺一不可：
    # 没有 RestartCount，exit 7 之后没人拉起，采集就永久停了（官方语义：只在任务失败时重启）
    Assert ($r.Settings.RestartCount -ge 1) "RestartCount=$($r.Settings.RestartCount)（失败后自动拉起）"
    Assert ($null -ne $r.Settings.RestartInterval -and
        $r.Settings.RestartInterval.TotalMinutes -ge 1) `
        "RestartInterval=$($r.Settings.RestartInterval)（≥1 分钟，schema 下限）"
    Assert ($r.Action.Argument -match '-File\s+"?[^"]*win-metrics\.ps1') `
        "任务参数含 -File win-metrics.ps1"
    Assert ($r.Action.Argument -match '-ExecutionPolicy Bypass') `
        "任务参数含 -ExecutionPolicy Bypass"
    Assert ($r.Action.Execute -match 'pwsh(\.exe)?$') "执行的是 pwsh（$($r.Action.Execute)）"
}

Assert ($allText -match '采集脚本已(安装|就位)') "安装器自己报告采集脚本已落地"

# 下载分支：必须真的「从 Mac 下载」才算过。
# 以前这条只断言「没有下载失败」—— 而采集脚本本来就在仓库里、安装器直接复制、
# 从不下载，那条断言永远是空的。真用户路径（NUC9 上只有安装器一个文件）
# 恰恰是没被测到的那条。
Assert ($allText -match '已从 Mac 下载采集脚本') "走了下载分支：从 Mac 拉到了采集脚本"
Assert ($allText -notmatch '下载失败|改试 GitHub') "没退回 GitHub，也没有下载失败"
# 探活命中的可能是主机名（dvpack.local）也可能是 IP，但括号里报的 Mac IP 一定是面板自报的那个
Assert ($allText -match "Mac IP\s+$([regex]::Escape($MacLanIp))") `
    "探活确认的是本机的面板服务（Mac IP $MacLanIp）"
# 端口参数要真的进到 URL 里（曾经因为 $Port 未定义导致 URL 变成 host:/path，
# 下载直接失败）—— 上面「已从 Mac 下载」这条断言能过，说明端口是对的

# 下载到的东西必须是仓库里那份，不能是半截或别的文件
$repoCollector = Join-Path $BASE 'win-metrics.ps1'
if ((Test-Path $collector) -and (Test-Path $repoCollector)) {
    $a = (Get-FileHash -LiteralPath $collector -Algorithm SHA256).Hash
    $b = (Get-FileHash -LiteralPath $repoCollector -Algorithm SHA256).Hash
    Assert ($a -eq $b) "下载到的采集脚本与仓库原件逐字节一致（SHA256 相同）"
} else {
    Assert $false "无法比对采集脚本（装好的或仓库原件缺失）"
}

Write-Host ""
if ($fails.Count -eq 0) {
    Write-Host "== 演练全部通过 ==" -ForegroundColor Green
    Remove-Item -Recurse -Force $InstallDir -ErrorAction SilentlyContinue
    exit 0
} else {
    Write-Host "== 演练失败 $($fails.Count) 项 ==" -ForegroundColor Red
    $fails | ForEach-Object { Write-Host "  - $_" }
    Write-Host "（临时目录保留在 $InstallDir 供排查）"
    exit 1
}

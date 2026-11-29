#!/usr/bin/env pwsh
# 自更新的校验与安装逻辑回归（无需 Windows）。
#
# 背景：Update-Self 允许 Mac 面板往 Windows 机器下发可执行内容并覆盖正在跑的
# 采集脚本。它的两道闸门必须分别锁死：
#   Test-ScriptText     —— 内容闸门：坏内容（半截/错误页/语法错/缺函数）绝不能过
#   Install-ScriptText  —— 落盘闸门：原子替换、坏 .bak、临时文件不留痕
#
# 跑法：pwsh -NoProfile -File test-selfupdate.ps1
param()

$ErrorActionPreference = 'Stop'
$fails = 0
function Assert($cond, $msg) {
    if ($cond) { Write-Host "  ✓ $msg" }
    else { Write-Host "  ✗ $msg" -ForegroundColor Red; $script:fails++ }
}

# ── 只提取被测函数，不执行主循环 ────────────────────────────────────────────
$src = Join-Path $PSScriptRoot 'win-metrics.ps1'
$ast = [System.Management.Automation.Language.Parser]::ParseFile($src, [ref]$null, [ref]$null)
foreach ($name in @('Test-ScriptText', 'Install-ScriptText')) {
    $fn = $ast.Find({ param($n)
        $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name
    }, $true)
    if (-not $fn) { Write-Host "✗ win-metrics.ps1 里找不到 $name" -ForegroundColor Red; exit 1 }
    . ([scriptblock]::Create($fn.Extent.Text))
}

# 构造一个"合法脚本"模板（满足 Test-ScriptText 的全部结构要求）。
# 用注释把体积撑过 2000 字符 —— 那道阈值拦的是半截下载，模板本身必须真的过线。
$good = @'
#!/usr/bin/env pwsh
[CmdletBinding()]
param(
    [string]$MacIp = '',
    [int]$Port = 18866
)
$ErrorActionPreference = 'Stop'
function Resolve-MacEndpoint { return $null }
function Get-CpuUsagePercent { return 1 }
function Get-MemInfo { return @{} }
function Get-NicCounters { return @() }
function Get-NicRate { return @{} }
# —— 以下为填充注释，保证模板超过 Test-ScriptText 的最短长度阈值 ——
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
# 填充行：采集脚本的真实实现远不止这些行，这里只是让测试模板满足同一道结构闸门。
while ($true) { Start-Sleep -Seconds 5 }
'@

Write-Host "== 内容闸门 Test-ScriptText ==" -ForegroundColor Cyan
$r = Test-ScriptText -Text $good
Assert ($r.ok) "合法脚本通过（reason='$($r.reason)'）"

foreach ($case in @(
    @{ name = '空内容';            text = '' },
    @{ name = '纯空白';            text = "   `n  " },
    @{ name = '半截下载（只有 param）'; text = "#!/usr/bin/env pwsh`nparam(`n)" },
    @{ name = 'HTTP 错误页';       text = "<html><body>404 Not Found</body></html>" * 50 },
    @{ name = '太短';              text = "param()`nwhile (`$true) {}" },
    @{ name = '缺主循环';          text = ($good -replace '(?s)while \(\$true\).*', '') },
    @{ name = '缺 Get-NicRate';    text = ($good -replace '(?s)function Get-NicRate.*?\n(?=while)', '') },
    @{ name = '缺 Resolve-MacEndpoint'; text = ($good -replace '(?s)function Resolve-MacEndpoint.*?\n(?=function)', '') },
    @{ name = '语法错误';          text = ($good -replace 'while \(\$true\)', 'while (') }
)) {
    $r = Test-ScriptText -Text $case.text
    Assert (-not $r.ok) "$($case.name) 被拒（$($r.reason)）"
}

Write-Host ""
Write-Host "== 落盘闸门 Install-ScriptText ==" -ForegroundColor Cyan
$dir = Join-Path ([System.IO.Path]::GetTempPath()) ("selfupdate-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$target = Join-Path $dir 'win-metrics.ps1'

# 首次安装：目标不存在
$r1 = Install-ScriptText -Text ($good + "`n# v1") -Target $target
Assert ($r1.ok) "首次安装成功（$($r1.reason)）"
Assert ((Get-Content $target -Raw).TrimEnd().EndsWith("# v1")) "内容是 v1"

# 覆盖：旧内容留 .bak
# （这条断言必须在后续覆盖用例之前做完 —— 后面的用例会再次覆盖 target 和 .bak）
Set-Content -LiteralPath $target -Value ($good + "`n# v2") -Encoding UTF8
$r2 = Install-ScriptText -Text ($good + "`n# v3") -Target $target
Assert ($r2.ok) "覆盖成功"
Assert ((Test-Path "$target.bak") -and (Get-Content "$target.bak" -Raw).TrimEnd().EndsWith("# v2")) "旧版留在 .bak（可回滚）"
Assert ((Get-Content $target -Raw).TrimEnd().EndsWith("# v3")) "新版生效"

# 临时文件不留痕（写入失败的兜底路径也要清）
$leftover = @(Get-ChildItem -LiteralPath $dir -Filter '*.tmp' -Force)
Assert ($leftover.Count -eq 0) "没有残留 .tmp 文件"

# 目标目录不存在
$r3 = Install-ScriptText -Text $good -Target (Join-Path $dir 'no-such-dir' 'x.ps1')
Assert (-not $r3.ok) "目录不存在 → 拒绝（$($r3.reason)）"

# 空目标路径
$r4 = Install-ScriptText -Text $good -Target ''
Assert (-not $r4.ok) "空路径 → 拒绝"

# 中文内容 + 无 BOM（5.1 用错代码页读会乱）
# 注意：这条会再次覆盖 target/.bak，必须放在 .bak 断言之后
$cn = $good + "`n# 中文注释测试"
$r5 = Install-ScriptText -Text $cn -Target $target
$bytes = [System.IO.File]::ReadAllBytes($target)
Assert ($r5.ok -and $bytes[0] -ne 0xEF) "中文内容写入且无 BOM（首字节 $($bytes[0])）"

Write-Host ""
if ($fails -eq 0) { Write-Host "== 全部通过 ==" -ForegroundColor Green; Remove-Item -Recurse -Force $dir; exit 0 }
Write-Host "== 失败 $fails 项 ==" -ForegroundColor Red
Write-Host "（现场保留在 $dir）"
exit 1

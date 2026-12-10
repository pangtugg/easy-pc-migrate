# unpack-ui.ps1 - Destination PC extractor WITH one unified Apple-style UI panel.
# ASCII source only. Wraps unpack.ps1 (verifier/extractor), parses [Un] phases.
# Does NOT write PATH/registry/system folders - core script red line intact.
# DEFAULT DRY RUN (verify only). -Apply extracts.
param(
    [string]$Pack = '', [string]$Target = '', [switch]$Apply,
    [string]$LocalName = ''
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent $here
$uiDir = Join-Path $root '_shared\ui'
. (Join-Path $uiDir 'ui-engine.ps1')

# HARD GATE: PowerShell 7.7 must be ready before anything runs.
$stateFile = Join-Path $uiDir 'panel-state.json'
$null = Require-PS77 -UiDir $uiDir -StateFile $stateFile -ToolName 'unpack-ui'

# All three tools share ONE panel / ONE state file.
$phaseNames = @(
    '读取文件清单','检查压缩包是否完整','检查单独放的安装包',
    '列出需要你手动做的事','解开压缩包','检查文件是否齐全','给出下一步提示'
)

$sw = [System.Diagnostics.Stopwatch]::StartNew()
function Elapsed { $sw.Elapsed.ToString('mm\:ss') }

$localPc = if ($LocalName) { $LocalName } else { '（打包那台电脑）' }

# Read origin info from the pack manifest, compare with this PC
$originText = '来源不明：找不到包的 manifest.json，无法核对来源'
if (-not $Pack) {
    if (Test-Path -LiteralPath (Join-Path $root 'manifest.json')) { $Pack = $root }
    elseif (Test-Path -LiteralPath (Join-Path $here 'manifest.json')) { $Pack = $here }
    else { $Pack = Select-Folder -Title '请选择移机包所在的文件夹（里层要有 manifest.json）' -StartAt $root }
}
if (-not $Pack) { throw 'No pack folder selected. Nothing unpacked.' }
$packRoot = (Resolve-Path -LiteralPath $Pack).Path
$mfPath = Join-Path $packRoot 'manifest.json'
if (Test-Path -LiteralPath $mfPath) {
    try {
        $mf0 = Get-Content -LiteralPath $mfPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($mf0.origin) {
            $o = $mf0.origin
            $originText = ("本包来自：`n电脑名：" + $o.computer + "`n用户：" + $o.user + "`n打包时间：" + $o.packedAt + "`n标记：" + $o.tag)
        } else {
            $originText = '来源不明：manifest 里没有 origin 字段，可能是旧包，请人工核对'
        }
    } catch { $originText = '来源不明：manifest 读取失败，请人工核对' }
}

Init-State -StateFile $stateFile `
    -Title '打包移机 · 目的电脑' `
    -Eyebrow '目的电脑 · 检查并解包' `
    -Subtitle '先确认文件没坏，再把文件放到这台电脑上' `
    -Steps $phaseNames `
    -Foot '只检查文件 · 不动 PATH、注册表、系统目录' `
    -LocalPc $localPc -RemotePc $env:COMPUTERNAME `
    -Attention '正在检查文件，不用你操作' -Detail '' -Origin $originText

Write-Host 'Panel opened. Verifying...' -ForegroundColor Cyan

$argsList = @('-NoProfile','-ExecutionPolicy','Bypass','-File', (Join-Path $here 'unpack.ps1'))
if ($Pack) { $argsList += @('-Pack', $Pack) }
if ($Target) { $argsList += @('-Target', $Target) }
if ($Apply) { $argsList += '-Apply' }

$pwsh = Resolve-Pwsh -UiDir $uiDir
if (-not $pwsh) { throw 'No PowerShell 7 found. Run bootstrap-ps77.ps1 -Setup first.' }

$proc = New-Object System.Diagnostics.Process
$proc.StartInfo.FileName = $pwsh
$proc.StartInfo.Arguments = ($argsList | ForEach-Object { '"' + $_ + '"' }) -join ' '
$proc.StartInfo.UseShellExecute = $false
$proc.StartInfo.RedirectStandardOutput = $true
$proc.StartInfo.RedirectStandardError = $true
$proc.StartInfo.CreateNoWindow = $true
$proc.Start() | Out-Null

$step = 0
$reader = $proc.StandardOutput
while (($line = $reader.ReadLine()) -ne $null) {
    $t = $line.Trim()
    if ($t -match '^\[U(\d+)\]') {
        $n = [int]$matches[1]
        if ($n -gt $step) { $step = $n }
        $nm = if ($n -ge 0 -and $n -lt $phaseNames.Count) { $phaseNames[$n] } else { '处理中' }
        Update-State -StateFile $stateFile -Status 'running' -Step $step `
            -Current ('正在' + $nm) `
            -Detail ('第 {0} 步，共 {1} 步' -f $step, $phaseNames.Count) `
            -AppendLog @($t) -Elapsed (Elapsed)
    } else {
        Update-State -StateFile $stateFile -AppendLog @($t) -Elapsed (Elapsed)
    }
}
$err = $proc.StandardError.ReadToEnd()
$proc.WaitForExit()
if ($err) { Update-State -StateFile $stateFile -AppendLog @($err) -Elapsed (Elapsed) }
$exit = $proc.ExitCode
if ($exit -eq 0) {
    Update-State -StateFile $stateFile -Status 'done' -Step $phaseNames.Count `
        -Current '文件都放好了' `
        -Detail ('一共 {0} 步，全部完成' -f $phaseNames.Count) `
        -Attention '文件准备好了，下一步可以装软件了' `
        -AppendLog @('=== DONE (exit 0) ===') -Elapsed (Elapsed)
} else {
    Update-State -StateFile $stateFile -Status 'error' `
        -Current ('检查没通过（错误码 {0}）' -f $exit) `
        -Detail '' -Attention '有文件没通过检查，请看下面记录' `
        -AppendLog @('=== FAILED exit {0} ===' -f $exit) -Elapsed (Elapsed)
}
Write-Host ('Panel final state: exit {0}' -f $exit)

# pack-ui.ps1 - Current PC pack builder WITH one unified Apple-style UI panel.
# ASCII source only. Wraps pack.ps1, parses [Pn] phase output, drives HTML panel.
# FLOW: gate -> full read-only scan -> user confirms in a dialog -> real pack.
# No change to pack.ps1 core logic (read-only/copy/archive/generate red line intact).
param(
    [switch]$Apply, [switch]$Force, [switch]$AllowMissing,
    [switch]$AllowSensitive, [switch]$SkipRehearsal,
    [switch]$Yes,
    [string]$Tag = (Get-Date -Format 'yyyyMMdd'),
    [string]$RemoteName = ''
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent $here
$shared = Join-Path $root '_shared'
$uiDir = Join-Path $shared 'ui'
. (Join-Path $uiDir 'ui-engine.ps1')

# HARD GATE: PowerShell 7.7 must be ready before anything runs.
$stateFile = Join-Path $uiDir 'panel-state.json'
$null = Require-PS77 -UiDir $uiDir -StateFile $stateFile -ToolName 'pack-ui'

# All three tools share ONE panel / ONE state file.
$phaseNames = @(
    '读取打包设置','检查电脑状态','检查隐私文件','准备文件夹',
    '把文件复制进包里','写使用说明','打包压缩','生成文件清单，确认文件没坏',
    '先试跑一遍','收尾汇总'
)

$sw = [System.Diagnostics.Stopwatch]::StartNew()
function Elapsed { $sw.Elapsed.ToString('mm\:ss') }

$remotePc = if ($RemoteName) { $RemoteName } else { '还没连上' }
$originText = ("本包将从这台电脑打包：`n电脑名：" + $env:COMPUTERNAME + "`n用户：" + $env:USERNAME + "`n时间：" + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + "`n（打包完成后信息会写进包内 manifest.json 和 打包来源.txt）")

$pwsh = Resolve-Pwsh -UiDir $uiDir
if (-not $pwsh) { throw 'No PowerShell 7 found. Run bootstrap-ps77.ps1 -Setup first.' }

function Invoke-PackCore {
    param([bool]$ApplyPack, [string]$ConfigPath = '', [string[]]$Extra = @())
    $a = @('-NoProfile','-ExecutionPolicy','Bypass','-File', (Join-Path $here 'pack.ps1'))
    if ($ConfigPath) { $a += @('-Config', $ConfigPath) }
    if ($ApplyPack) { $a += '-Apply' }
    if ($Force) { $a += '-Force' }
    if ($AllowMissing) { $a += '-AllowMissing' }
    if ($AllowSensitive) { $a += '-AllowSensitive' }
    if ($SkipRehearsal) { $a += '-SkipRehearsal' }
    $a += $Extra
    $a += @('-Tag', $Tag)

    $p = New-Object System.Diagnostics.Process
    $p.StartInfo.FileName = $pwsh
    $p.StartInfo.Arguments = ($a | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $p.StartInfo.UseShellExecute = $false
    $p.StartInfo.RedirectStandardOutput = $true
    $p.StartInfo.RedirectStandardError = $true
    $p.StartInfo.CreateNoWindow = $true
    $p.Start() | Out-Null
    $lines = New-Object System.Collections.Generic.List[string]
    $reader = $p.StandardOutput
    while (($line = $reader.ReadLine()) -ne $null) { $lines.Add($line.Trim()) }
    $err = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    return [pscustomobject]@{ Lines = $lines.ToArray(); Err = $err; Exit = $p.ExitCode }
}

# ---------- PHASE 1: full read-only scan -----------------------------------
Init-State -StateFile $stateFile `
    -Title '打包移机 · 当前电脑' `
    -Eyebrow '当前电脑 · 打包前全面检查' `
    -Subtitle '先全面扫描一遍，把结果给你看，确认没问题才开始打包' `
    -Steps $phaseNames `
    -Foot '只扫描 · 还没写任何文件' `
    -LocalPc $env:COMPUTERNAME -RemotePc $remotePc `
    -Attention '正在全面扫描，请稍等；扫完会让你确认' -Detail '第 1 步：只读检查，不改动任何东西' -Origin $originText

Write-Host 'Scanning (read-only)...' -ForegroundColor Cyan
$scan = Invoke-PackCore -ApplyPack $false
foreach ($l in $scan.Lines) {
    Update-State -StateFile $stateFile -Status 'running' -Step 2 `
        -Current '正在全面扫描电脑文件和设置' -Detail '只读检查，不会写入' `
        -AppendLog @($l) -Elapsed (Elapsed)
}

$missCount = @($scan.Lines | Where-Object { $_ -match '^\s*(MISS|.*MISS )' }).Count
$probLine = @($scan.Lines | Where-Object { $_ -match 'Preflight problems' }) | Select-Object -Last 1
$sensitiveLine = @($scan.Lines | Where-Object { $_ -match 'sensitive hit' }) | Select-Object -Last 1
$scanOk = ($scan.Exit -eq 0 -and $missCount -eq 0)

$scanSummary = ''
foreach ($l in $scan.Lines | Select-Object -Last 12) { $scanSummary += $l + "`n" }
if ($missCount -gt 0) { $scanSummary += "`n发现 $missCount 项缺件或问题，建议先处理后重跑。" }
else { $scanSummary += "`n扫描未发现问题。" }

if ($scanOk) {
    Update-State -StateFile $stateFile -Status 'running' -Step 3 `
        -Current '扫描完成，没发现问题，等你确认' -Detail ('缺件/问题：' + $missCount + ' 项') `
        -Attention '请在弹出的窗口点「是」，确认后才正式打包。点「否」可先退出处理。' `
        -AppendLog @('=== SCAN OK ===', $scanSummary) -Elapsed (Elapsed)
} else {
    Update-State -StateFile $stateFile -Status 'error' -Step 3 `
        -Current ('扫描发现问题，请人工介入（' + $missCount + ' 项）') -Detail ('退出码 ' + $scan.Exit) `
        -Attention '发现问题，先按下面记录处理；处理完再重跑。若确认可跳过，加 -AllowMissing 或 -AllowSensitive。' `
        -AppendLog @('=== SCAN ISSUES ===', $scanSummary) -Elapsed (Elapsed)
}

# ---------- PHASE 1.5: category checklist ---------------------------------
$configToUse = Join-Path $shared 'sources.json'
$selectionFile = Join-Path $uiDir 'pack-selection.json'
$listFile = Join-Path $uiDir 'bundles-list.json'

if (-not $Yes) {
    $cnt = Build-BundleList -SourcesPath (Join-Path $shared 'sources.json') -OutPath $listFile
    # Tell the user what was auto-excluded and why (security suites / not-ready files).
    $exclCount = 0; $exclText = ''
    try {
        $lo = Get-Content -LiteralPath $listFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $exclCount = @($lo.excluded).Count
    } catch {}
    if ($exclCount -gt 0) {
        $exclText = ('另有 ' + $exclCount + ' 项放在「强制排除」里（安全类软件一律不碰，或源文件还没备齐），窗口最底下能看到原因。')
    }
    Update-State -StateFile $stateFile -Status 'running' -Step 3 `
        -Current '请选择要打包的内容（窗口已弹出）' -Detail ('共 ' + $cnt + ' 项：运行库依赖和用户软件分两块，推荐的已默认勾好') `
        -Attention '请在弹出的窗口里确认勾选（分运行库 / 用户软件 / 其他三块，可切换页签和按标签筛选），点确认后继续。' `
        -AppendLog @('=== SELECT ===', ('清单已生成，共 ' + $cnt + ' 项'), $exclText) -Elapsed (Elapsed)
    $sel = Show-SelectWindow -UiDir $uiDir -OutFile $selectionFile -TimeoutSec 600
    if ($null -eq $sel) {
        Update-State -StateFile $stateFile -Status 'error' -Step 3 `
            -Current '没等到你的选择，已取消' -Detail '选择窗口超时或关闭' `
            -Attention '没收到选择结果，未打包。重跑 pack-ui.ps1 -Apply 再来一次。' `
            -AppendLog @('=== SELECT TIMEOUT ===') -Elapsed (Elapsed)
        Write-Host 'No selection received. Nothing packed.' -ForegroundColor Yellow
        return
    }
    # Build a temporary sources copy: disable every bundle not picked.
    $picked = @($sel.picked)
    $cfgObj = Get-Content -LiteralPath (Join-Path $shared 'sources.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($b in $cfgObj.bundles) {
        if ($picked -notcontains [string]$b.key) { $b.enabled = $false }
    }
    $configToUse = Join-Path $uiDir 'sources.selected.json'
    [System.IO.File]::WriteAllText($configToUse, ($cfgObj | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    # Remember where the user wants programs installed on the destination PC.
    $targetObj = [ordered]@{
        drive = [string]$sel.targetDrive
        rootFolder = [string]$sel.rootFolder
        note = '目的机程序统一装到此根目录，下面自动分子文件夹：运行库/软件/配置'
        by = $env:USERNAME
        time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    }
    [System.IO.File]::WriteAllText((Join-Path $uiDir 'pack-target.json'), ($targetObj | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
    $targetText = ([string]$sel.targetDrive) + '\' + ([string]$sel.rootFolder)
    Update-State -StateFile $stateFile -Status 'running' -Step 3 `
        -Current ('已按你的选择准备好：' + $picked.Count + ' 项') `
        -Detail ('跳过 ' + @($sel.skipped).Count + ' 项 · 装到 ' + $targetText) `
        -AppendLog @(('已选：' + ($picked -join ', ')), ('跳过：' + (@($sel.skipped) -join ', ')), ('目的机落盘：' + $targetText)) -Elapsed (Elapsed)
} else {
    Write-Host '-Yes: skipping selection window, using all enabled bundles.' -ForegroundColor Yellow
}

# ---------- PHASE 2: user confirmation ------------------------------------
if (-not $Apply) {
    Write-Host 'Scan only. Not packing. Use -Apply to pack after confirming.' -ForegroundColor Yellow
    return
}
if ($scan.Exit -ne 0 -and -not ($AllowMissing -or $AllowSensitive)) {
    Write-Host ('Scan failed (exit ' + $scan.Exit + '). Fix issues or pass -AllowMissing/-AllowSensitive.') -ForegroundColor Red
    return
}
if (-not $Yes) {
    $ok = Show-ConfirmDialog -Title '确认开始正式打包' -Seconds 300 `
        -Text ("打包前全面扫描已结束。`n`n" + $scanSummary + "`n`n确认一切就绪、现在正式打包吗？`n`n是 = 开始打包`n否 = 先退出处理")
    if (-not $ok) {
        Update-State -StateFile $stateFile -Status 'error' -Step 3 `
            -Current '你选择了取消，没有打包' -Detail '' `
            -Attention '已取消。确认无误后可重新运行 pack-ui.ps1 -Apply。' `
            -AppendLog @('=== USER CANCELLED ===') -Elapsed (Elapsed)
        Write-Host 'User cancelled. Nothing packed.' -ForegroundColor Yellow
        return
    }
}

# ---------- PHASE 3: real pack --------------------------------------------
Init-State -StateFile $stateFile `
    -Title '打包移机 · 当前电脑' `
    -Eyebrow '当前电脑 · 正在打包' `
    -Subtitle '你已确认，现在正式打包；进度实时可见' `
    -Steps $phaseNames `
    -Foot '只整理文件 · 不动系统设置' `
    -LocalPc $env:COMPUTERNAME -RemotePc $remotePc `
    -Attention '正在打包，不用你操作' -Detail '你已确认，开始正式打包' -Origin $originText

Write-Host 'User confirmed. Building pack...' -ForegroundColor Cyan
$build = Invoke-PackCore -ApplyPack $true -ConfigPath $configToUse
$step = 0
foreach ($l in $build.Lines) {
    $t = $l.Trim()
    if ($t -match '^\[P(\d+)\]') {
        $n = [int]$matches[1]
        if ($n -gt $step) { $step = $n }
        $nm = if ($n -ge 0 -and $n -lt $phaseNames.Count) { $phaseNames[$n] } else { '处理中' }
        Update-State -StateFile $stateFile -Status 'running' -Step $step `
            -Current ('正在' + $nm) -Detail ('第 {0} 步，共 {1} 步' -f $step, $phaseNames.Count) `
            -AppendLog @($t) -Elapsed (Elapsed)
    } else {
        Update-State -StateFile $stateFile -AppendLog @($t) -Elapsed (Elapsed)
    }
}
if ($build.Err) { Update-State -StateFile $stateFile -AppendLog @($build.Err) -Elapsed (Elapsed) }
$exit = $build.Exit
if ($exit -eq 0) {
    Update-State -StateFile $stateFile -Status 'done' -Step $phaseNames.Count `
        -Current '打包好了，文件都在包里' `
        -Detail ('一共 {0} 步，全部完成' -f $phaseNames.Count) `
        -Attention '包已经准备好，可以搬到目的电脑了' `
        -Origin ("本包来源已写入包内：`n电脑名：" + $env:COMPUTERNAME + "`n用户：" + $env:USERNAME + "`n打包时间：" + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + "`n标记：" + $Tag) `
        -AppendLog @('=== DONE (exit 0) ===') -Elapsed (Elapsed)
} else {
    Update-State -StateFile $stateFile -Status 'error' `
        -Current ('打包没成功（错误码 {0}）' -f $exit) `
        -Detail '' -Attention '打包没成功，请看下面记录，再试一次' `
        -AppendLog @('=== FAILED exit {0} ===' -f $exit) -Elapsed (Elapsed)
}
Write-Host ('Panel final state: exit {0}' -f $exit)

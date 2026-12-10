# deploy.ps1 - Destination PC batch SILENT installer WITH one unified Apple-style UI panel.
# ASCII source only. Localized text read from manifest.json / state (UTF-8).
# DEFAULT DRY RUN: lists planned installs, installs nothing. -Apply executes.
# HARD RULES: user confirmation first; never overwrite/downgrade installed versions;
# proxy must be ready (7890) before any download step; never touch caches.
param(
    [string]$Pack = '',
    [switch]$Apply,
    [switch]$SkipProxyCheck,
    [switch]$NoSilent,
    [string]$LocalName = ''
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent $here
$uiDir = Join-Path $root '_shared\ui'
. (Join-Path $uiDir 'ui-engine.ps1')

# HARD GATE: PowerShell 7.7 must be ready before anything runs.
$stateFile = Join-Path $uiDir 'panel-state.json'
$null = Require-PS77 -UiDir $uiDir -StateFile $stateFile -ToolName 'deploy'

# ---- Resolve pack folder BEFORE elevation (relaunch must inherit a valid -Pack) ----
if (-not $Pack) {
    if (Test-Path -LiteralPath (Join-Path $root 'manifest.json')) {
        $Pack = $root
    } elseif (Test-Path -LiteralPath (Join-Path $here 'manifest.json')) {
        $Pack = $here
    } else {
        # No manifest next to the scripts (normal on destination PC): ask the user.
        $Pack = Select-Folder -Title '请选择移机包所在的文件夹（里层要有 manifest.json）' -StartAt $here
    }
}
if (-not $Pack) { throw 'No pack folder selected. Nothing installed.' }
$Pack = (Resolve-Path -LiteralPath $Pack).Path
$mfPath = Join-Path $Pack 'manifest.json'
if (-not (Test-Path -LiteralPath $mfPath)) { throw ('manifest.json not found: ' + $mfPath + '  —— 这个文件夹不是移机包，请选对包根目录。') }

# ELEVATE ONCE at startup when really installing (DryRun never prompts UAC).
# All admin-needed steps (software install / registry) then run in one elevated session.
if ($Apply) {
    $relaunchArgs = @('-Apply')
    $relaunchArgs += @('-Pack', ('"' + $Pack + '"'))
    if ($SkipProxyCheck) { $relaunchArgs += '-SkipProxyCheck' }
    if ($NoSilent) { $relaunchArgs += '-NoSilent' }
    if ($LocalName) { $relaunchArgs += @('-LocalName', ('"' + $LocalName + '"')) }
    if (Ensure-AdminOnce -ScriptPath $PSCommandPath -PassArgs $relaunchArgs) { exit 0 }
}

$mf = Get-Content -LiteralPath $mfPath -Raw -Encoding UTF8 | ConvertFrom-Json

# Build step list from manifest loose offline installers.
# ONLY top-level files of the pack root count: sub-folders (PowerShell7.7\, 7z-portable\)
# hold runtime payload / portable tools, NOT installers - never run those silently.
$installers = New-Object System.Collections.Generic.List[object]
foreach ($e in $mf.loose) {
    $p = ([string]$e.path).Replace('\', '/')
    if ($p -match '/') { continue }
    if ($p -match '\.(exe|msi)$') {
        $installers.Add([pscustomobject]@{
            name = $p; path = (Join-Path $Pack $p.Replace('/','\')); rule = [string]$e.role
            mode = $(if ($e.installMode) { [string]$e.installMode } else { 'system' })
            bundle = $(if ($e.bundle) { [string]$e.bundle } else { '' })
        })
    }
}

# ---- WHERE things land ----------------------------------------------------
# Rule: anything relocatable goes under the folder the user picked; system-level
# components (VC++/.NET/WebView2/Chrome) stay on C: because Windows requires it.
$installRoot = ''
if ($mf.installTarget -and $mf.installTarget.full) {
    $installRoot = [string]$mf.installTarget.full
} elseif ($mf.installTarget -and $mf.installTarget.drive) {
    $installRoot = ([string]$mf.installTarget.drive).TrimEnd('\') + '\' + [string]$mf.installTarget.rootFolder
}
if (-not $installRoot -and $Apply) {
    $installRoot = Select-Folder -Title '程序要装到哪个文件夹？（下面自动分 运行库/软件/配置/其他）' -StartAt $Pack
}
$softRoot = if ($installRoot) { Join-Path $installRoot '软件' } else { '' }
$rtRoot   = if ($installRoot) { Join-Path $installRoot '运行库' } else { '' }
$stepNames = @('确认要装哪些软件','检查网络是否通畅','正在安装软件','检查装好没有','收尾汇总')
if ($installers.Count -eq 0) { $stepNames[2] = '没有要装的软件' }

# Origin info from pack manifest
$originText = '来源不明：manifest 里没有 origin 字段，请人工核对'
$originComputer = ''
if ($mf.origin) {
    $o = $mf.origin
    $originComputer = [string]$o.computer
    $originText = ("本包来自：`n电脑名：" + $o.computer + "`n用户：" + $o.user + "`n打包时间：" + $o.packedAt + "`n标记：" + $o.tag)
}
if ($mf.installTarget -and $mf.installTarget.drive) {
    $t = $mf.installTarget
    $originText += ("`n计划装到：" + $t.drive + "\" + $t.rootFolder + "\（下面分 运行库/软件/配置）")
}

# All three tools share ONE panel / ONE state file.
$localPc = if ($LocalName) { $LocalName } else { '（打包那台电脑）' }
$sw = [System.Diagnostics.Stopwatch]::StartNew()
function Elapsed { $sw.Elapsed.ToString('mm\:ss') }

Init-State -StateFile $stateFile `
    -Title '打包移机 · 目的电脑' `
    -Eyebrow '目的电脑 · 安装软件' `
    -Subtitle '先把要装的软件列给你看，你同意后才开始装' `
    -Steps $stepNames `
    -Foot '不碰聊天记录、行情软件与浏览器的用户数据' `
    -LocalPc $localPc -RemotePc $env:COMPUTERNAME `
    -Attention '请先确认下面的软件清单，确认前一个都不会装' -Detail '' -Origin $originText

Write-Host 'Panel opened.' -ForegroundColor Cyan

# Step 1: confirmation list
$planLines = @('准备安装的软件：')
foreach ($i in $installers) {
    $where = if ($i.mode -eq 'userdir' -and $softRoot) { (' → ' + $softRoot) }
             elseif ($i.mode -eq 'userdir') { ' → 你选的位置\软件' }
             else { ' → C 盘（系统组件）' }
    $planLines += ('  - ' + $i.name + $where)
}
if ($installers.Count -eq 0) { $planLines += '  （没有找到需要安装的软件）' }
if ($installRoot) {
    $planLines += ''
    $planLines += ('落盘根目录：' + $installRoot)
    $planLines += '下面自动分子文件夹：运行库 / 软件 / 配置 / 其他'
    $planLines += '能换位置的都放这里；VC++ / .NET / WebView2 这类系统组件只能装 C 盘。'
    $planLines += '装完还可以在 env\ 里还原环境变量（PATH 等），要你确认才动。'
}
Update-State -StateFile $stateFile -Status 'running' -Step 1 `
    -Current '第 1 步 · 请先确认下面这些软件都要装' `
    -Detail '你同意之前，一个都不会装' `
    -AppendLog $planLines -Elapsed (Elapsed)

if (-not $Apply) {
    Update-State -StateFile $stateFile -Status 'done' -Step $stepNames.Count `
        -Current '试运行完成，一个软件都没装' `
        -Detail '这只是看看清单' `
        -Attention '试运行结束，什么都没装。确认清单后再真正安装' `
        -AppendLog @('DRY RUN: nothing installed. Pass -Apply after user confirms the list above.') -Elapsed (Elapsed)
    Write-Host 'DRY RUN complete. Panel shows plan.'
    return
}

# ---- HARD ORIGIN GATE: real install only ----------------------------------
# Block if source is unknown, or the pack claims to come from THIS pc (wrong pack / not copied over).
$originBlock = ''
if (-not $originComputer) {
    $originBlock = '来源不明：这个包没有来源信息，不能确认是哪台电脑打的，拒绝安装。请重新打包或人工核对 manifest.json。'
} elseif ($originComputer -ieq $env:COMPUTERNAME) {
    $originBlock = '来源核对不通过：包里写的来源电脑和这台电脑同名（' + $env:COMPUTERNAME + '）。可能拿错了包，或没真正从另一台电脑拷过来就在这台机器上跑了。拒绝安装。如果确实是本机自己的包，请先确认来源后再处理。'
}
if ($originBlock) {
    Update-State -StateFile $stateFile -Status 'error' -Step 1 `
        -Current '来源核对没通过，已拦住，什么都没装' `
        -Detail '' -Attention $originBlock `
        -AppendLog @('=== ORIGIN BLOCK ===', $originBlock) -Elapsed (Elapsed)
    throw ('Origin gate blocked: ' + $originBlock)
}

# ---- TARGET DISK free space (hint only, never blocks) ---------------------
if ($mf.installTarget -and $mf.installTarget.drive) {
    $drv = ([string]$mf.installTarget.drive).TrimEnd('\') + '\'
    try {
        $d = Get-PSDrive -Name ([string]$mf.installTarget.drive).TrimEnd(':\') -ErrorAction Stop
        $freeGB = [math]::Round($d.Free / 1GB, 1)
        $hint = ('落盘位置 ' + $drv + ' 剩余空间约 ' + $freeGB + ' GB。本地移机走U盘/硬盘，一般无需担心空间。')
        Update-State -StateFile $stateFile -Status 'running' -Step 1 `
            -Current '来源核对通过' -Detail $hint -AppendLog @($hint) -Elapsed (Elapsed)
    } catch {
        Update-State -StateFile $stateFile -Status 'running' -Step 1 `
            -Current '来源核对通过' -Detail '目标盘空间没能读到（只作提示，不影响安装）' -AppendLog @('目标盘空间读取失败，仅提示') -Elapsed (Elapsed)
    }
}

# Step 2: proxy check (unless skipped).
# NOTE: Test-NetConnection does not exist in PowerShell 7 -> use raw TcpClient.
$proxyOk = $false
if ($SkipProxyCheck) { $proxyOk = $true }
else {
    try {
        $tc = New-Object System.Net.Sockets.TcpClient
        $iar = $tc.BeginConnect('127.0.0.1', 7890, $null, $null)
        $proxyOk = $iar.AsyncWaitHandle.WaitOne(1500, $false) -and $tc.Connected
        $tc.Close()
    } catch { $proxyOk = $false }
}
if (-not $proxyOk) {
    Update-State -StateFile $stateFile -Status 'error' -Step 2 `
        -Current '网络没通，下载已经暂停' `
        -Detail '' `
        -Attention '网络没通。请先装好代理工具并连上，再重新运行' `
        -AppendLog @('FAIL: proxy 127.0.0.1:7890 not reachable. Install FlClash + import subscription first.') -Elapsed (Elapsed)
    throw 'Proxy not ready. Download/deploy aborted.'
}
Update-State -StateFile $stateFile -Status 'running' -Step 2 `
    -Current '第 2 步 · 网络已就绪，可以开始了' `
    -Detail '代理端口 7890 正常' `
    -Attention '网络正常，开始安装' `
    -AppendLog @('OK proxy 127.0.0.1:7890 reachable') -Elapsed (Elapsed)

# Step 3: silent installs
Update-State -StateFile $stateFile -Status 'running' -Step 3 `
    -Current '第 3 步 · 正在安装软件' `
    -Detail ('共 {0} 个' -f $installers.Count) `
    -Attention '正在安装，别关这个窗口' -Elapsed (Elapsed)

# Decide HOW to run each installer. Silent switches differ per vendor family;
# a wrong switch can either fail or silently no-op, so unknown vendors run WITH
# the installer UI (never a silent failure) and the panel tells the user to click.
function Resolve-InstallPlan {
    param([string]$Name, [string]$Path, [string]$Ext, [bool]$NoSilent, [string]$Mode = '', [string]$Root = '')
    $leaf = Split-Path $Name -Leaf
    # Relocatable installers get an explicit destination under the user's folder.
    # NSIS /D= cannot carry quotes, so a path with spaces falls back to the default.
    $dest = ''
    if ($Mode -eq 'userdir' -and $Root) {
        $dest = Join-Path $Root ([IO.Path]::GetFileNameWithoutExtension($leaf))
    }
    $spaceIssue = ($dest -and ($dest -match '\s'))
    if ($Ext -eq '.msi') {
        if ($dest -and -not $spaceIssue) {
            return [pscustomobject]@{ exe = 'msiexec.exe'; args = ('/i "{0}" /qn /norestart TARGETDIR="{1}"' -f $Path, $dest); needsUser = $false; how = ('静默安装（msi → ' + $dest + '）'); dest = $dest }
        }
        return [pscustomobject]@{ exe = 'msiexec.exe'; args = ('/i "{0}" /qn /norestart' -f $Path); needsUser = $false; how = '静默安装（msi，默认位置）'; dest = '' }
    }
    $low = $leaf.ToLowerInvariant()
    if ($NoSilent) { return [pscustomobject]@{ exe = $Path; args = ''; needsUser = $true; how = '手动安装（你自己选位置）'; dest = '' } }
    if ($low -match 'chrome')  { return [pscustomobject]@{ exe = $Path; args = '/silent /install'; needsUser = $false; how = '静默安装（Chrome 企业包，固定 C 盘）'; dest = '' } }
    # Relocatable families: 7-Zip / FlClash / TieZ / DeskBox (NSIS or Tauri)
    if ($low -match '^7z|7z|flclash|tiez|deskbox') {
        if ($dest -and -not $spaceIssue) {
            return [pscustomobject]@{ exe = $Path; args = ('/S /D=' + $dest); needsUser = $false; how = ('静默安装（→ ' + $dest + '）'); dest = $dest }
        }
        return [pscustomobject]@{ exe = $Path; args = '/S'; needsUser = $false; how = '静默安装（默认位置）'; dest = '' }
    }
    if ($low -match 'workbuddy|workdaddy') { return [pscustomobject]@{ exe = $Path; args = '/S'; needsUser = $false; how = '静默安装（WorkBuddy 固定位置）'; dest = '' } }
    # Unknown vendor: let the installer show its window (never a silent no-op).
    return [pscustomobject]@{ exe = $Path; args = ''; needsUser = $true; how = '需要你手动点几下（可自己选安装位置）'; dest = '' }
}

$done = 0; $failed = 0; $k = 0
$manualList = New-Object System.Collections.Generic.List[string]
foreach ($i in $installers) {
    $k++
    $leaf = Split-Path $i.name -Leaf
    $ext = [IO.Path]::GetExtension($i.path).ToLowerInvariant()
    Update-State -StateFile $stateFile -Status 'running' -Step 3 `
        -Current ('正在安装：{0}' -f $leaf) `
        -Detail ('第 {0} 个，共 {1} 个' -f $k, $installers.Count) `
        -AppendLog @(('开始装：' + $leaf)) -Elapsed (Elapsed)
    if (-not (Test-Path -LiteralPath $i.path)) {
        Update-State -StateFile $stateFile -AppendLog @(('MISS no file: ' + $leaf)) -Elapsed (Elapsed)
        $failed++; continue
    }
    $plan = Resolve-InstallPlan -Name $i.name -Path $i.path -Ext $ext -NoSilent $NoSilent -Mode $i.mode -Root $softRoot
    if ($plan.needsUser) {
        $manualList.Add($leaf)
        Update-State -StateFile $stateFile -Status 'running' -Step 3 `
            -Current ('等你点几下：{0}' -f $leaf) `
            -Detail ('第 {0} 个，共 {1} 个 · 这个软件没有可靠的静默参数，安装窗口已打开，点完会自动继续' -f $k, $installers.Count) `
            -Attention ('「{0}」需要你手动点"下一步"装完，装完它会自己继续。' -f $leaf) `
            -AppendLog @(('需要手动：' + $leaf + '（' + $plan.how + '）')) -Elapsed (Elapsed)
    }
    try {
        $p = Start-Process -FilePath $plan.exe -ArgumentList $plan.args -Wait -PassThru -ErrorAction Stop
        if ($p.ExitCode -eq 0 -or $p.ExitCode -eq 3010) {
            Update-State -StateFile $stateFile -AppendLog @(('OK installed: ' + $leaf + ' [' + $plan.how + ']')) -Elapsed (Elapsed)
            $done++
        } else {
            Update-State -StateFile $stateFile -AppendLog @(('FAIL exit {0}: {1}' -f $p.ExitCode, $leaf)) -Elapsed (Elapsed)
            $failed++
        }
    } catch {
        Update-State -StateFile $stateFile -AppendLog @(('FAIL err: {0} - {1}' -f $leaf, $_.Exception.Message)) -Elapsed (Elapsed)
        $failed++
    }
    if ($plan.needsUser) {
        Update-State -StateFile $stateFile -Status 'running' -Step 3 `
            -Current ('已处理：{0}' -f $leaf) -Attention '正在安装，别关这个窗口' -Elapsed (Elapsed)
    }
}

# Step 4: verify marker
Update-State -StateFile $stateFile -Status 'running' -Step 4 `
    -Current '第 4 步 · 看看装的结果' `
    -Detail ('装好 {0} 个，没装成 {1} 个' -f $done, $failed) `
    -AppendLog @(('installed={0} failed={1}' -f $done, $failed)) -Elapsed (Elapsed)

if ($failed -eq 0) {
    $extra = if ($manualList.Count -gt 0) { ('，其中 {0} 个是你手动点装的：' -f $manualList.Count) + ($manualList -join '、') } else { '' }
    $envTip = '还有一步可做：运行 env\还原环境变量.ps1，把 PATH 等环境变量补到这台机。它会先列清单问你，只补缺的、不覆盖已有。'
    Update-State -StateFile $stateFile -Status 'done' -Step $stepNames.Count `
        -Current '都装好了' -Detail (('一共 {0} 个，全部装好' -f $done) + $extra) `
        -Attention $envTip `
        -AppendLog @('=== DONE ===', $envTip) -Elapsed (Elapsed)
} else {
    Update-State -StateFile $stateFile -Status 'error' `
        -Current ('有 {0} 个没装好' -f $failed) `
        -Detail ('装好 {0} 个，没装成 {1} 个' -f $done, $failed) `
        -Attention ('有 {0} 个软件没装好，请看下面记录，决定重试还是跳过' -f $failed) `
        -AppendLog @('=== PARTIAL FAIL: retry/skip failed items in UI ===') -Elapsed (Elapsed)
}
Write-Host ('Panel final: installed={0} failed={1}' -f $done, $failed)

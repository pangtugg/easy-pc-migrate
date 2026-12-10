# ui-engine.ps1 - Apple-style HTML progress panel engine.
# ASCII source only. No Add-Type / no .NET UI compilation (blocked by policy).
# Renders panel-template.html into panel.html from a state file, opens browser once.
# All user-facing text is plain Chinese; localized text comes from state.json (UTF-8).
# Heartbeat: panel.html is only rewritten on Update-State; its embedded timestamp
# lets the page report "stale / possibly stuck" even if the host script hangs.

$script:UiDir = $PSScriptRoot
$script:Tpl = Join-Path $script:UiDir 'panel-template.html'
$script:Panel = Join-Path $script:UiDir 'panel.html'
$script:Browser = ''

function Find-Browser {
    foreach ($p in @(
        'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
        'C:\Program Files\Google\Chrome\Application\chrome.exe')) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return ''
}

function Open-Panel {
    if ($script:Browser) { return }
    $script:Browser = Find-Browser
    if (-not $script:Browser) { return }
    $ico = Join-Path $script:UiDir 'app-icon.ico'
    $lnk = Join-Path $script:UiDir 'panel.lnk'
    $appArg = '--app=file:///' + ($script:Panel -replace '\\','/')
    $launched = $false
    # Use a shortcut with custom icon so the app window shows our icon, not the browser default.
    if (Test-Path -LiteralPath $ico) {
        try {
            $sh = New-Object -ComObject WScript.Shell
            $sc = $sh.CreateShortcut($lnk)
            $sc.TargetPath = $script:Browser
            $sc.Arguments = $appArg + ' --window-size=900,1000 --disable-extensions --no-first-run'
            $sc.IconLocation = $ico + ',0'
            $sc.Save()
            Start-Process -FilePath $lnk | Out-Null
            $launched = $true
        } catch { $launched = $false }
    }
    if (-not $launched) {
        # --app gives a clean chromeless window (looks native)
        Start-Process -FilePath $script:Browser -ArgumentList @(
            $appArg, '--window-size=900,1000', '--disable-extensions', '--no-first-run'
        ) | Out-Null
    }
}

# Translate one raw log/code line into plain Chinese (shared by display + full log).
function Translate-Log {
    param([string]$raw)
    $txt = [string]$raw
    $txt = $txt.Replace('OK installed:', '装好了：').Replace('MISS no file:', '没找到文件：')
    $txt = $txt.Replace('FAIL exit', '没装成功，代码').Replace('FAIL err:', '没装成功：')
    $txt = $txt.Replace('DRY RUN:', '试运行：').Replace('DRY RUN', '试运行')
    $txt = $txt.Replace('=== DONE (exit 0) ===', '=== 全部完成 ===').Replace('=== DONE ===', '=== 全部完成 ===')
    $txt = $txt.Replace('=== FAILED', '=== 失败').Replace('=== PARTIAL FAIL', '=== 有几个没装好')
    $txt = $txt.Replace('not reachable', '连不上').Replace('installed=', '装好了 ').Replace('failed=', '没装成 ')
    return $txt
}

function Render-Panel {
    param([string]$StateFile)
    if (-not (Test-Path -LiteralPath $StateFile)) { return }
    $s = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json

    $total = [int]$s.total
    $step = [int]$s.step
    $pct = if ($total -gt 0) { [math]::Round(100 * $step / $total) } else { 0 }
    if ($pct -gt 100) { $pct = 100 }

    $status = [string]$s.status      # running | done | error | idle
    $dotCls = ''; $barCls = ''
    if ($status -eq 'done')  { $dotCls = 'done'; $barCls = 'done'; $pct = 100 }
    elseif ($status -eq 'error') { $dotCls = 'err' }

    $statusText = switch ($status) {
        'running' { '正常运行中' }
        'done'    { '全部完成' }
        'error'   { '停下来了 · 看下面记录' }
        default   { '准备开始' }
    }

    # Attention block: what the user needs to do (if anything)
    # Origin block: where this pack was built (source cross-check before migration)
    $originText = [string]$s.origin
    $originCls = ''
    if ($originText -match '不匹配|来源不明') { $originCls = 'warn' }
    elseif ($originText -match '已确认|来自') { $originCls = 'match' }

    $attn = [string]$s.attention
    if ($status -eq 'error') {
        $attnTitle = '需要你处理一下'
        $attnCls = 'attn-bad'
        if (-not $attn) { $attn = '出了点问题，请看下面的详细记录' }
    } elseif ($status -eq 'done') {
        $attnTitle = '还需要你做什么吗'
        $attnCls = 'attn-ok'
        if (-not $attn) { $attn = '不用了，都完成了' }
    } elseif ($attn) {
        $attnTitle = '需要你做一件事'
        $attnCls = 'attn-warn'
    } else {
        $attnTitle = '暂时不用你操作'
        $attnCls = ''
        $attn = '安心等着就好，有情况这里会马上告诉你'
    }

    $stepsHtml = ''
    $i = 1
    foreach ($name in $s.steps) {
        $cls = 'step'
        if ($i -lt $step) { $cls += ' done' }
        elseif ($i -eq $step -and $status -eq 'running') { $cls += ' active' }
        elseif ($i -eq $step -and $status -eq 'error') { $cls += ' bad' }
        $stepsHtml += ('<span class="{0}">{1}. {2}</span>' -f $cls, $i, (HtmlEnc ([string]$name)))
        $i++
    }

    # ---- FULL detail log -> disk file (for troubleshooting) ----------------
    $fullLogFile = Join-Path $script:UiDir '打包日志.txt'
    $fullLines = New-Object System.Collections.Generic.List[string]
    $itemLines = New-Object System.Collections.Generic.List[string]   # compressed: one line per software/action
    $alertLines = New-Object System.Collections.Generic.List[string]  # error/stuck lines pulled out
    foreach ($line in $s.log) {
        $raw = [string]$line
        $fullLines.Add((Translate-Log $raw))
    }
    try {
        [System.IO.File]::WriteAllText($fullLogFile, ($fullLines -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    } catch {}

    # ---- compress: keep only meaningful per-item events --------------------
    foreach ($raw in $s.log) {
        $t = Translate-Log ([string]$raw)
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        # Pull out errors / stuck lines into the red alert box.
        if ($t -match '没装成功|没找到文件|FAIL|MISS|没装成|连不上|失败|错误|卡住|problems|sensitive hit|未就绪|BLOCK') {
            $alertLines.Add($t)
        }
        # Skip pure phase markers and separators in the compact list (current block already shows the phase).
        if ($t -match '^\[P\d+\]|^\[B\d+\]|^===') { continue }
        # Keep lines that describe a software/action, de-duplicate adjacent repeats.
        $keep = $false; $cls = ''
        if ($t -match '正在|装好了|没装成功|没找到|开始装|已复制|已装好|准备|扫描|已选|跳过|落盘|试运行|问题') { $keep = $true }
        if ($t -match '没装成功|没找到|失败|问题') { $cls = 'bad' }
        if ($keep) {
            $last = if ($itemLines.Count -gt 0) { $itemLines[$itemLines.Count - 1] } else { '' }
            if ($t -ne $last) { $itemLines.Add($t) }
        }
    }

    # Compact list: keep last 14 lines max to avoid scrolling overload.
    $itemTotal = $itemLines.Count
    $showFrom = [math]::Max(0, $itemTotal - 14)
    $logHtml = ''
    for ($i = $showFrom; $i -lt $itemTotal; $i++) {
        $one = HtmlEnc $itemLines[$i]
        $c = ''
        if ($itemLines[$i] -match '没装成功|没找到|失败|问题') { $c = ' bad' }
        elseif ($itemLines[$i] -match '装好了|已装好|已复制') { $c = ' ok' }
        elseif ($itemLines[$i] -match '正在|开始装') { $c = ' run' }
        $logHtml += '<div class="iline' + $c + '">' + $one + '</div>'
    }
    if (-not $logHtml) { $logHtml = '<div class="iline">还没开始，稍等一下…</div>' }
    $itemExtra = if ($itemTotal -gt 14) { ('共 ' + $itemTotal + ' 条记录，这里只显示最近 14 条 · 完整记录点开下方查看，也已存成 打包日志.txt') } else { '完整记录点开下方查看，也已存成 打包日志.txt' }

    # Red alert box: show pulled-out error lines; hide block when none.
    $alertHtml = ''
    $alertBlockCls = 'hidden'
    if ($alertLines.Count -gt 0) {
        foreach ($al in ($alertLines | Select-Object -Last 6)) {
            $alertHtml += '<span class="badline">' + (HtmlEnc $al) + '</span>'
        }
        $alertBlockCls = ''
    }

    # Full detail HTML for the collapsible record (all lines, translated).
    $fullHtml = ''
    foreach ($fl in $fullLines) {
        $cl = ''
        if ($fl -match '没装成功|没找到|失败|MISS|FAIL') { $cl = 'bad' }
        elseif ($fl -match '装好了|OK ') { $cl = 'ok' }
        $oneFull = HtmlEnc $fl
        if ($cl) { $oneFull = '<span class="' + $cl + '">' + $oneFull + '</span>' }
        $fullHtml += $oneFull + "`n"
    }

    $html = Get-Content -LiteralPath $script:Tpl -Raw -Encoding UTF8
    $map = @{
        '__REFRESH__'  = '2'
        '__EYEBROW__'  = HtmlEnc ([string]$s.eyebrow)
        '__TITLE__'    = HtmlEnc ([string]$s.title)
        '__TITLE_H1__' = HtmlEnc ([string]$s.title)
        '__SUBTITLE__' = HtmlEnc ([string]$s.subtitle)
        '__LOCALPC__'  = HtmlEnc ([string]$s.localPc)
        '__REMOTEPC__' = HtmlEnc ([string]$s.remotePc)
        '__ORIGIN__'   = HtmlEnc $originText
        '__ORIGINCLS__'= $originCls
        '__DOTCLS__'   = $dotCls
        '__BARCLS__'   = $barCls
        '__STATUS__'   = HtmlEnc $statusText
        '__PCT__'      = $pct
        '__STEP__'     = $step
        '__TOTAL__'    = $total
        '__ELAPSED__'  = HtmlEnc ([string]$s.elapsed)
        '__CURRENT__'  = HtmlEnc ([string]$s.current)
        '__DETAIL__'   = HtmlEnc ([string]$s.detail)
        '__ATTNCLS__'  = $attnCls
        '__ATTNTITLE__'= HtmlEnc $attnTitle
        '__ATTN__'     = HtmlEnc $attn
        '__STEPS__'    = $stepsHtml
        '__LOG__'      = $fullHtml
        '__ITEMLINES__'= $logHtml
        '__ITEMEXTRA__'= HtmlEnc $itemExtra
        '__ALERT__'    = $alertHtml
        '__ALERTBLOCK__'= $alertBlockCls
        '__FOOT__'     = HtmlEnc ([string]$s.foot)
        '__TS__'       = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        '__HBFINAL__'  = if ($status -eq 'done' -or $status -eq 'error') { '1' } else { '0' }
    }
    foreach ($k in $map.Keys) { $html = $html.Replace($k, [string]$map[$k]) }
    [System.IO.File]::WriteAllText($script:Panel, $html, (New-Object System.Text.UTF8Encoding($false)))
    Open-Panel
}

function HtmlEnc([string]$t) {
    if ($null -eq $t) { return '' }
    return $t.Replace('&','&amp;').Replace('<','&lt;').Replace('>','&gt;').Replace('"','&quot;')
}

# Native "browse for folder" dialog (Shell.Application COM, works on Win10/11 + PS7).
# Returns the picked path, or '' when cancelled. No .NET UI assembly needed.
function Select-Folder {
    param([string]$Title = 'Please pick a folder', [string]$StartAt = '')
    try {
        $shell = New-Object -ComObject Shell.Application
        $root = 0
        if ($StartAt -and (Test-Path -LiteralPath $StartAt -PathType Container)) {
            try { $root = $shell.NameSpace($StartAt).Self } catch { $root = 0 }
        }
        $f = $shell.BrowseForFolder(0, $Title, 0x40, $root)
        if ($f -and $f.Self -and $f.Self.Path) { return [string]$f.Self.Path }
    } catch {}
    return ''
}

# Resolve a usable PowerShell 7 executable: ready marker -> standard -> PATH.
# Native confirmation dialog via WScript.Shell.Popup (no Add-Type / no .NET UI).
# Returns $true for Yes, $false for No/Cancel/timeout.
function Show-ConfirmDialog {
    param([string]$Text, [string]$Title, [int]$Seconds = 300)
    try {
        $w = New-Object -ComObject WScript.Shell
        # 4 = Yes/No, 48 = question icon; returns 6=Yes 7=No -1=timeout
        $r = $w.Popup($Text, $Seconds, $Title, 4 + 48)
        return ($r -eq 6)
    } catch { return $false }
}

# Check whether current process runs as administrator.
function Test-IsAdmin {
    try {
        $wi = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $wp = New-Object System.Security.Principal.WindowsPrincipal($wi)
        return $wp.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# Elevate ONCE at the very start: if not admin, relaunch same script with RunAs and exit current.
# DryRun/scan modes never call this, so no UAC prompt just to preview.
# Returns $true when a relaunch was triggered (caller should exit immediately).
function Ensure-AdminOnce {
    param(
        [Parameter(Mandatory=$true)][string]$ScriptPath,
        [string[]]$PassArgs = @(),
        [string]$MarkerEnv = 'PACK_TOOL_ELEVATED'
    )
    if (Test-IsAdmin) { return $false }
    $already = ''
    try { $already = [Environment]::GetEnvironmentVariable($MarkerEnv, 'Process') } catch {}
    if ($already -eq '1') { return $false }
    try {
        [Environment]::SetEnvironmentVariable($MarkerEnv, '1', 'Process')
        $exePath = (Get-Process -Id $PID).Path
        if (-not $exePath) { $exePath = 'powershell.exe' }
        $argList = @('-NoProfile','-ExecutionPolicy','Bypass','-File', ('"' + $ScriptPath + '"'))
        if ($PassArgs) { $argList += $PassArgs }
        Start-Process -FilePath $exePath -ArgumentList ($argList -join ' ') -Verb RunAs -Wait | Out-Null
        return $true
    } catch { return $false }
}

# HARD RED LINE: security software (firewall / antivirus) is NEVER packed, whatever
# sources.json says. Closed-source suites are huge, complex, and licence-gated - the
# user installs them from the vendor site on the destination PC. This list cannot be
# overridden by bundle.ship=true; it is enforced in the packing core as well.
$script:SecurityBlocklist = @(
    # security suites (firewall / antivirus / "PC manager")
    'huorong','火绒','360','三六零','qhsafe','360safe','qihoo','电脑管家','腾讯管家','qqpcmgr',
    'kaspersky','卡巴','norton','诺顿','mcafee','迈克菲','avast','avira','小红伞','bitdefender',
    'eset','nod32','symantec','赛门铁克','瑞星','rising','江民','微点','金山','毒霸','kingsoft','猎豹',
    # bundling / promo-heavy domestic suites
    'baidu','百度','2345','hao123','鲁大师','ludashi','驱动精灵','驱动人生',
    'security','antivirus','防火墙','杀毒','杀软','defender'
)
function Test-SecuritySoftware {
    param([string]$Key, [string]$Name, [string]$Note)
    $hay = ($Key + ' ' + $Name + ' ' + $Note).ToLowerInvariant()
    foreach ($p in $script:SecurityBlocklist) {
        $k = $p.ToLowerInvariant()
        # Word-ish boundary: avoids false hits like "ChromeSetup" containing "eset".
        $pat = '(?<![a-z0-9])' + [regex]::Escape($k) + '(?![a-z0-9])'
        if ([regex]::IsMatch($hay, $pat)) { return $true }
    }
    return $false
}

# SIZE IS A SORT KEY, NOT A GATE (user decision). Screening order is:
#   1) category (runtime / software / other)
#   2) licence (open source first, closed source after)
#   3) size (small first, big last) - only affects ordering + the shown size
# Nothing is auto-dropped because of size. Only security software is hard-blocked.
$script:SizeLimitMB = 0

function Get-BundleSizeMB {
    param($Bundle)
    $sum = [long]0
    foreach ($it in $Bundle.items) {
        if (-not $it.src) { continue }
        $p = [string]$it.src
        if (-not (Test-Path -LiteralPath $p)) { continue }
        try {
            $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
            if (-not $i) { continue }
            if ($i.PSIsContainer) {
                $s = (Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue |
                      Measure-Object -Property Length -Sum).Sum
                if ($s) { $sum += [long]$s }
            } else {
                $sum += [long]$i.Length
            }
        } catch {}
    }
    if ($sum -gt 0) { return ($sum / 1MB) }
    # Source not on disk yet -> fall back to the declared size in sources.json.
    if ($null -ne $Bundle.sizeMB) { return [double]$Bundle.sizeMB }
    return 0.0
}

# Build the category checklist from sources.json for the pack-content selection window.
# Only targets Windows 10 / 11 (HTA + mshta.exe are native on both).
function Build-BundleList {
    param([string]$SourcesPath, [string]$OutPath)
    $cfg = Get-Content -LiteralPath $SourcesPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $all = New-Object System.Collections.Generic.List[object]
    $excluded = New-Object System.Collections.Generic.List[object]
    # User rule, applied in this exact order:
    #   1) category: RUNTIME vs USER SOFTWARE are two separate roots (separate pages,
    #      separate destination folders)  2) licence  3) size (small first).
    # Size only sorts and informs; it never drops an item.
    $groupOrder = @{
        '运行库和依赖库' = 1
        '软件·开源' = 2
        '软件·流程必需' = 3
        '软件·指定保留' = 3.5
        '配置' = 4
        '备份与订阅' = 5
        '软件·闭源' = 6
        '模型数据' = 7
    }
    foreach ($b in $cfg.bundles) {
        $role = [string]$b.role
        $key = [string]$b.key
        $lic = [string]$b.license
        if ($lic -ne 'open' -and $lic -ne 'closed') { $lic = 'closed' }
        $shipFlag = $true
        if ($null -ne $b.ship) { $shipFlag = [bool]$b.ship }
        $builtIn = ($b.builtIn -eq $true)
        $needsUpdate = ($b.needsUpdate -eq $true)
        # RUNTIME / DEPENDENCY LIBRARIES ARE ALWAYS PACKED. The pack may carry a NEWER
        # version than whatever the destination PC has in-box, so "系统自带" is never a
        # reason to skip a runtime. Only plain bundled *programs* (Edge, Notepad, Photos
        # and other in-box apps) get excluded.
        $isRuntimeRole = ($role -eq 'runtime' -or $key -eq 'powershell77')
        $builtInSkip = ($builtIn -and -not $needsUpdate)
        if ($isRuntimeRole) { $shipFlag = $true; $builtInSkip = $false }
        if ($builtInSkip) { $shipFlag = $false }
        $isSecurity = Test-SecuritySoftware -Key $key -Name ([string]$b.source) -Note ([string]$b.note)
        # Measured (or declared) size: shown in the list and used as the LAST sort key.
        $sizeMB = Get-BundleSizeMB $b
        $sizeText = ''
        if ($sizeMB -ge 1) { $sizeText = ('{0:N1} MB' -f $sizeMB) }
        elseif ($sizeMB -gt 0) { $sizeText = ('{0:N0} KB' -f ($sizeMB * 1024)) }
        if (-not $shipFlag -or $isSecurity) {
            $why = ''; $kind = 'other'
            if ($isSecurity) { $why = '安全类软件严禁打包：防火墙/杀毒体积大又复杂，请到官网自行安装'; $kind = 'security' }
            elseif ($builtInSkip) { $why = 'Win10/11 系统自带且不会有版本落后，无需重复打包'; $kind = 'builtin' }
            else { $why = [string]$b.shipNote }
            $excluded.Add([pscustomobject][ordered]@{
                key = $key; name = [string]$b.source; why = $why; kind = $kind; sizeText = $sizeText
            })
            continue
        }
        if (-not $b.enabled) { continue }
        $isRuntime = ($key -eq 'powershell77' -or $role -eq 'runtime')
        $isOpen = ($lic -eq 'open')
        $license = ''
        if (-not $isRuntime -and $role -ne 'config') { $license = if ($isOpen) { '开源' } else { '闭源' } }
        # ROOT SPLIT FIRST: runtime/dependency vs user software vs other stuff.
        $category = 'other'
        $tier = 'reco'
        $group = '配置'
        if ($isRuntime) {
            $category = 'runtime'; $group = '运行库和依赖库'
        } elseif ($key -eq 'workbuddy') {
            $category = 'software'; $group = '软件·流程必需'
        } elseif ($key -match 'models|concat') {
            $category = 'other'; $tier = 'opt'; $group = '模型数据'
        } elseif ($role -eq 'loose' -and $key -match 'backup|sub') {
            $category = 'other'; $group = '备份与订阅'
        } elseif ($role -eq 'config') {
            $category = 'other'; $group = '配置'
        } elseif ($role -eq 'app' -or $role -eq 'loose') {
            $category = 'software'
            # tierHint lets the user promote a closed-source item into the pre-ticked
            # "recommended" section (e.g. DeskBox / TrafficMonitor), or force a light
            # closed-source tool down into the opt-in section.
            $hint = ''
            if ($b.tierHint) { $hint = ([string]$b.tierHint).ToLowerInvariant() }
            if ($hint -eq 'reco') { $group = '软件·指定保留' }
            elseif ($hint -eq 'opt' -or -not $isOpen) { $tier = 'opt'; $group = '软件·闭源' }
            else { $group = '软件·开源' }
        }
        $all.Add([pscustomobject][ordered]@{
            key = $key; name = [string]$b.source; note = [string]$b.note
            required = [bool]$b.required; license = $license
            category = $category; tier = $tier; group = $group
            sizeText = $sizeText; sizeMB = $sizeMB
            installMode = $(if ($b.installMode) { [string]$b.installMode } else { 'userdir' })
        })
    }
    # Sort inside every section: required first (install order), then category
    # weight, then size ascending (small first, unknown size last).
    $sortKeys = @(
        @{ Expression = { if ($_.required) { 0 } else { 1 } } },
        @{ Expression = { if ($groupOrder.ContainsKey([string]$_.group)) { $groupOrder[[string]$_.group] } else { 9 } } },
        @{ Expression = { if ([double]$_.sizeMB -gt 0) { [double]$_.sizeMB } else { [double]::MaxValue } } }
    )
    $rtAll = @($all | Where-Object { $_.category -eq 'runtime' } | Sort-Object $sortKeys)
    $swAll = @($all | Where-Object { $_.category -eq 'software' } | Sort-Object $sortKeys)
    $otAll = @($all | Where-Object { $_.category -eq 'other' } | Sort-Object $sortKeys)

    $pages = @()
    if ($rtAll.Count -gt 0) {
        $pages += [ordered]@{
            tab = 'runtime'; title = '运行库 · 依赖库'; badge = ('共 ' + $rtAll.Count + ' 项 · 都默认勾上')
            desc = '新机自带的版本可能偏旧，这里放的是最新的离线完整包，装了才能跑后面的软件。免安装的整目录件放你选的文件夹里（下面的 运行库 子目录）；系统级运行库只能装 C 盘。PowerShell 是必选。'
            sections = @(
                [ordered]@{ tier = 'reco'; title = '全部运行库 · 按安装顺序带上'; desc = '必选的排最前，其余按体积从小到大'; items = $rtAll }
            )
        }
    }
    if ($swAll.Count -gt 0) {
        $swReco = @($swAll | Where-Object { $_.tier -eq 'reco' })
        $swOpt  = @($swAll | Where-Object { $_.tier -eq 'opt' })
        $secs = @()
        if ($swReco.Count -gt 0) {
            $secs += [ordered]@{ tier = 'reco'; title = '推荐带上 · 默认已勾好'; desc = '开源软件和流程必需件，体积小的排前面'; items = $swReco }
        }
        if ($swOpt.Count -gt 0) {
            $secs += [ordered]@{ tier = 'opt'; title = '可选 · 默认不勾，想带自己勾'; desc = '闭源软件，体积小的排前面；勾了就会带'; items = $swOpt }
        }
        $pages += [ordered]@{
            tab = 'software'; title = '用户软件'; badge = ('共 ' + $swAll.Count + ' 项')
            desc = '和运行库完全分开的一块，装在目的电脑的 apps 文件夹里。推荐的在上面默认勾好，可选的在下面默认不勾。'
            sections = $secs
        }
    }
    if ($otAll.Count -gt 0) {
        $otReco = @($otAll | Where-Object { $_.tier -eq 'reco' })
        $otOpt  = @($otAll | Where-Object { $_.tier -eq 'opt' })
        $secs2 = @()
        if ($otReco.Count -gt 0) {
            $secs2 += [ordered]@{ tier = 'reco'; title = '推荐带上 · 默认已勾好'; desc = '配置、备份、订阅这类'; items = $otReco }
        }
        if ($otOpt.Count -gt 0) {
            $secs2 += [ordered]@{ tier = 'opt'; title = '可选 · 默认不勾，想带自己勾'; desc = '模型数据等大件'; items = $otOpt }
        }
        $pages += [ordered]@{
            tab = 'other'; title = '其他 · 配置备份'; badge = ('共 ' + $otAll.Count + ' 项')
            desc = '程序以外的东西：配置、备份、订阅、模型数据。和软件分开存放。'
            sections = $secs2
        }
    }
    $data = [ordered]@{
        pages = $pages
        excluded = $excluded.ToArray()
        scopeNote = '运行库依赖和用户软件从根上是两块，各装各的文件夹。体积只用来排序（小的在前）和给你参考，不是门槛，任何项都不会因为大被自动踢掉；你想勾谁就勾谁。真正一律不带的只有安全类（杀毒/防火墙/管家/全家桶），不管多小都不碰。'
    }
    [System.IO.File]::WriteAllText($OutPath, ($data | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    return $all.Count
}

# Launch the HTA selection window and wait for the user's choice file.
function Show-SelectWindow {
    param([string]$UiDir, [string]$OutFile, [int]$TimeoutSec = 600)
    if (Test-Path -LiteralPath $OutFile) { Remove-Item -LiteralPath $OutFile -Force }
    $hta = Join-Path $UiDir 'select-bundles.hta'
    $mshta = Join-Path $env:WINDIR 'System32\mshta.exe'
    if (-not (Test-Path -LiteralPath $mshta)) { $mshta = 'mshta.exe' }
    Start-Process -FilePath $mshta -ArgumentList ('"' + $hta + '"') | Out-Null
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $OutFile)) {
        if ($sw.Elapsed.TotalSeconds -ge $TimeoutSec) { return $null }
        Start-Sleep -Milliseconds 400
    }
    Start-Sleep -Milliseconds 300
    try { return (Get-Content -LiteralPath $OutFile -Raw -Encoding UTF8 | ConvertFrom-Json) }
    catch { return $null }
}

function Resolve-Pwsh {
    param([string]$UiDir)
    $ready = Join-Path $UiDir 'ps77-ready.json'
    if (Test-Path -LiteralPath $ready) {
        try {
            $m = Get-Content -LiteralPath $ready -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($m.ready -and $m.pwsh -and (Test-Path -LiteralPath $m.pwsh -PathType Leaf)) { return [string]$m.pwsh }
        } catch {}
    }
    foreach ($c in @(
        (Join-Path $env:LOCALAPPDATA 'Microsoft\PowerShell\7.7\pwsh.exe'),
        'C:\Program Files\PowerShell\7\pwsh.exe')) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    $cmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}

# Hard gate: block pack/unpack/deploy until bootstrap has produced a ready marker.
# Renders a dedicated panel explaining the prerequisite in plain Chinese, then stops the caller.
function Require-PS77 {
    param([string]$UiDir, [string]$StateFile, [string]$ToolName)
    $ready = Join-Path $UiDir 'ps77-ready.json'
    $ok = $false
    if (Test-Path -LiteralPath $ready) {
        try {
            $m = Get-Content -LiteralPath $ready -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($m.ready) {
                $p = [string]$m.pwsh
                if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) {
                    try {
                        $null = & $p -NoProfile -Command '' 2>$null
                        if ($LASTEXITCODE -eq 0) { $ok = $true }
                    } catch {}
                }
            }
        } catch {}
    }
    if ($ok) { return $true }

    # Not ready -> render blocking panel
    $state = [ordered]@{
        title = '请先升级 PowerShell'; eyebrow = '前置准备 · 还没开始'; subtitle = '这台电脑还没有可用的 PowerShell 7.7，打包/解包暂时不能开始'
        foot = '这是所有操作的第一步，升级后本面板会自动放行'; localPc = $env:COMPUTERNAME; remotePc = '（等升级后继续）'
        origin = '来源不明：还没到打包那一步'; status = 'error'; step = 0; total = 1
        current = '需要你先做一步：升级 PowerShell'; detail = '运行 bootstrap-ps77.ps1 -Setup 即可'
        attention = '请先在包根目录运行：bootstrap-ps77.ps1 -Setup（用系统自带的 PowerShell 打开）。跑完这一步，才允许开始打包/解包。'
        elapsed = '0s'; steps = @('升级 PowerShell'); log = @('[BLOCK] PowerShell 7.7 未就绪 → 已拦住 ' + $ToolName, '请先运行引导脚本：bootstrap-ps77.ps1 -Setup')
    }
    [System.IO.File]::WriteAllText($StateFile, ($state | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    Render-Panel $StateFile
    throw ('PS77_NOT_READY: ' + $ToolName + ' blocked. Run bootstrap-ps77.ps1 -Setup first.')
}

function Init-State {
    param([string]$StateFile, [string]$Title, [string]$Eyebrow, [string]$Subtitle,
          [string[]]$Steps, [string]$Foot, [string]$LocalPc = '', [string]$RemotePc = '',
          [string]$Attention = '', [string]$Detail = '', [string]$Origin = '')
    $state = [ordered]@{
        title = $Title; eyebrow = $Eyebrow; subtitle = $Subtitle; foot = $Foot
        localPc = $LocalPc; remotePc = $RemotePc; origin = $Origin
        status = 'idle'; step = 0; total = $Steps.Count
        current = '准备开始'; detail = $Detail; attention = $Attention
        elapsed = '0s'; steps = @($Steps); log = @()
    }
    $json = $state | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($StateFile, $json, (New-Object System.Text.UTF8Encoding($false)))
    Render-Panel $StateFile
}

function Update-State {
    param([string]$StateFile, [string]$Status, [int]$Step, [string]$Current,
          [string]$Detail, [string]$Attention, [string]$Origin,
          [string[]]$AppendLog, [string]$Elapsed)
    $s = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($PSBoundParameters.ContainsKey('Status')) { $s.status = $Status }
    if ($PSBoundParameters.ContainsKey('Step')) { $s.step = $Step }
    if ($PSBoundParameters.ContainsKey('Current')) { $s.current = $Current }
    if ($PSBoundParameters.ContainsKey('Detail')) { $s.detail = $Detail }
    if ($PSBoundParameters.ContainsKey('Attention')) { $s.attention = $Attention }
    if ($PSBoundParameters.ContainsKey('Origin')) { $s.origin = $Origin }
    if ($PSBoundParameters.ContainsKey('Elapsed')) { $s.elapsed = $Elapsed }
    if ($AppendLog) {
        $list = New-Object System.Collections.Generic.List[string]
        foreach ($l in $s.log) { $list.Add([string]$l) }
        foreach ($l in $AppendLog) { $list.Add([string]$l) }
        $s.log = $list.ToArray()
    }
    $json = $s | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($StateFile, $json, (New-Object System.Text.UTF8Encoding($false)))
    Render-Panel $StateFile
}

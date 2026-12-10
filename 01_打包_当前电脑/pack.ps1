# pack.ps1 - Migration pack builder (preliminary / pre-run version).
# ASCII source only. All localized paths and text live in sources.json (UTF-8).
# DEFAULT IS DRY RUN: nothing is created, copied or deleted.
# Add -Apply to actually build the pack.
#
# Usage:
#   pwsh -NoProfile -File pack.ps1                      # preflight only
#   pwsh -NoProfile -File pack.ps1 -Apply               # build
#   pwsh -NoProfile -File pack.ps1 -Apply -Force        # archive old tar first
#   pwsh -NoProfile -File pack.ps1 -Apply -AllowMissing # build despite MISS items
param(
    [string]$Config = '',
    [switch]$Apply,
    [switch]$Force,
    [switch]$AllowMissing,
    [switch]$AllowSensitive,
    [switch]$SkipRehearsal,
    [string]$Tag = (Get-Date -Format 'yyyyMMdd')
)

if (-not $Config) { $Config = Join-Path (Split-Path -Parent $PSScriptRoot) '_shared\sources.json' }
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$problems = New-Object System.Collections.Generic.List[string]
$planned  = New-Object System.Collections.Generic.List[object]
$hits     = New-Object System.Collections.Generic.List[string]
$totalBytes = [long]0

function Phase($id, $msg) { Write-Host ("[{0}] {1}" -f $id, $msg) -ForegroundColor Cyan }
function Ok($msg)   { Write-Host ("       OK   {0}" -f $msg) -ForegroundColor Green }
function Miss($msg) { Write-Host ("       MISS {0}" -f $msg) -ForegroundColor Yellow }
function Info($msg) { Write-Host ("       {0}" -f $msg) -ForegroundColor Gray }
function Sha256($p) { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToUpperInvariant() }
function EnsureDir($p) { if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null } }
function WriteText($p, $t) { [System.IO.File]::WriteAllText($p, $t, $Utf8NoBom) }
function HumanSize($b) {
    if ($b -ge 1GB) { return ('{0:N2} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N1} MB' -f ($b / 1MB)) }
    return ('{0:N0} KB' -f ($b / 1KB))
}
function GetItemSize($p) {
    if (Test-Path -LiteralPath $p -PathType Leaf) { return [long](Get-Item -LiteralPath $p).Length }
    if (Test-Path -LiteralPath $p -PathType Container) {
        $m = Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
        if ($null -eq $m.Sum) { return [long]0 }
        return [long]$m.Sum
    }
    return [long]0
}
function DestDir($b) {
    if ($b.role -eq 'loose') {
        if ($b.target) { return (Join-Path $script:root $b.target) }
        return $script:root
    }
    return (Join-Path $script:stage $b.target)
}
function SameFile($src, $dst) {
    if (-not (Test-Path -LiteralPath $dst -PathType Leaf)) { return $false }
    $s = Get-Item -LiteralPath $src
    $d = Get-Item -LiteralPath $dst
    return ($d.Length -eq $s.Length -and $d.LastWriteTimeUtc -eq $s.LastWriteTimeUtc)
}

Write-Host '=== Migration Pack Builder (preliminary) ===' -ForegroundColor White
Write-Host ('Mode: {0}   Tag: {1}' -f $(if ($Apply) { 'APPLY' } else { 'DRY RUN' }), $Tag)

# ---- P0 load config -------------------------------------------------------
Phase 'P0' 'Load sources.json'
if (-not (Test-Path -LiteralPath $Config)) { throw "Config not found: $Config" }
$cfg = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
$root    = $cfg.root
$stage   = $cfg.stage
$archive = $cfg.archive
$tools   = $cfg.tools
Ok ("root  = {0}" -f $root)
Ok ("stage = {0}" -f $stage)

# ---- P1 preflight ---------------------------------------------------------
Phase 'P1' 'Preflight (read only)'
if ($cfg.baseline -and (Test-Path -LiteralPath $cfg.baseline)) { Ok 'baseline md found' }
else { Info 'baseline md not set or missing - skipped' }
if (Test-Path -LiteralPath $cfg.snapshotDir) { Ok 'snapshot dir found' }
else { Miss 'snapshot dir NOT found' }
$tarCmd = Get-Command tar -ErrorAction SilentlyContinue
if ($tarCmd) { Ok ('tar = ' + [string](& tar --version | Select-Object -First 1)) }
else { Miss 'tar NOT found'; $problems.Add('tar not found') }
$drvName = (Split-Path -Qualifier $root).TrimEnd(':')
$drv = Get-PSDrive -Name $drvName -ErrorAction SilentlyContinue
if ($drv) { Ok ("free space on {0}: = {1}" -f $drvName, (HumanSize $drv.Free)) }

foreach ($b in $cfg.bundles) {
    if (-not $b.enabled) { Info ("disabled: {0} ({1})" -f $b.key, $b.note); continue }
    # HARD RED LINE: security software (firewall / antivirus) is NEVER packed - huge,
    # complex, licence-gated. Install it from the vendor site on the destination PC.
    # Enforced here so it cannot be bypassed by editing sources.json by hand.
    $secHay = ((([string]$b.key) + ' ' + ([string]$b.source) + ' ' + ([string]$b.note)).ToLowerInvariant())
    foreach ($sec in @('huorong','火绒','360','三六零','qhsafe','360safe','qihoo','电脑管家','腾讯管家','qqpcmgr','kaspersky','卡巴','norton','诺顿','mcafee','avast','avira','bitdefender','eset','symantec','瑞星','金山','毒霸','kingsoft','猎豹','baidu','百度','2345','hao123','鲁大师','ludashi','驱动精灵','驱动人生','antivirus','防火墙','杀毒')) {
        # Word-ish boundary: "ChromeSetup" must not count as ESET.
        $secPat = '(?<![a-z0-9])' + [regex]::Escape($sec.ToLowerInvariant()) + '(?![a-z0-9])'
        if ([regex]::IsMatch($secHay, $secPat)) {
            Write-Host ('RED LINE: security software must NOT be packed -> {0}' -f $b.key) -ForegroundColor Red
            Write-Host 'Set bundle.enabled=false (or remove it) in sources.json; install it from the vendor site instead.' -ForegroundColor Yellow
            Write-Host 'RED LINE security software blocked' -ForegroundColor Red
            exit 2
        }
    }
    # HARD RED LINE 2: games / emulators are NEVER packed (user decision 12-10).
    # Enforced here too, so flipping enabled=true by hand still cannot ship them.
    foreach ($g in @('51switch','模拟器','模拟机','emulator','yuzu','ryujinx','citra')) {
        $gPat = '(?<![a-z0-9])' + [regex]::Escape($g.ToLowerInvariant()) + '(?![a-z0-9])'
        if ([regex]::IsMatch($secHay, $gPat)) {
            Write-Host ('RED LINE: games / emulators must NOT be packed -> {0}' -f $b.key) -ForegroundColor Red
            Write-Host 'Set bundle.enabled=false (or remove it) in sources.json.' -ForegroundColor Yellow
            Write-Host 'RED LINE game/emulator blocked' -ForegroundColor Red
            exit 2
        }
    }
    $dd = DestDir $b
    foreach ($it in $b.items) {
        $exists = Test-Path -LiteralPath $it.src
        $sz = if ($exists) { GetItemSize $it.src } else { [long]0 }
        if ($exists) {
            Ok ('{0,-18} {1,10}  {2}' -f $b.key, (HumanSize $sz), $it.src)
            $totalBytes += $sz
            if (-not $it.isDir -and $cfg.installerPolicy) {
                $fname = [System.IO.Path]::GetFileName([string]$it.src)
                $stubHit = $false
                foreach ($pat in $cfg.installerPolicy.stubNames) {
                    if ($fname -like [string]$pat) { $stubHit = $true; break }
                }
                $minMB = [double]0
                foreach ($prop in $cfg.installerPolicy.minSizeMB.PSObject.Properties) {
                    if ($prop.Name -eq [string]$b.key) { $minMB = [double]$prop.Value; break }
                }
                if ($stubHit) {
                    Miss ('{0,-18} ONLINE INSTALLER (stub) -> {1}' -f $b.key, $fname)
                    $problems.Add(('{0}: online installer forbidden -> {1}' -f $b.key, $fname))
                } elseif ($minMB -gt 0 -and ($sz / 1MB) -lt $minMB) {
                    Miss ('{0,-18} TOO SMALL for offline full package ({1} < {2} MB)' -f $b.key, (HumanSize $sz), $minMB)
                    $problems.Add(('{0}: package smaller than {1} MB -> likely stub' -f $b.key, $minMB))
                }
            }
        } else {
            Miss ('{0,-18} {1}' -f $b.key, $it.src)
            $problems.Add(('{0}: source missing -> {1}' -f $b.key, $it.src))
        }
        $planned.Add([pscustomobject]@{ Bundle = $b; Item = $it; DestDir = $dd; Exists = $exists; Size = $sz })
    }
}
Write-Host ''
Phase 'P1b' 'Pending inventory (not yet on disk)'
foreach ($p in $cfg.pending) { Info ('TODO: ' + $p) }

# ---- P2 sensitive scan ----------------------------------------------------
Phase 'P2' 'Sensitive scan on config sources'
$textExt = @('.ini', '.json', '.txt', '.cfg', '.yaml', '.yml', '.conf', '.xml')
foreach ($p in $planned) {
    if (-not $p.Exists) { continue }
    if ($p.Bundle.role -ne 'config') { continue }
    $files = @()
    if ($p.Item.isDir) {
        $files = @(Get-ChildItem -LiteralPath $p.Item.src -Recurse -File -Force -ErrorAction SilentlyContinue |
                   Where-Object { $textExt -contains $_.Extension.ToLower() } | Select-Object -First 80)
    } elseif ($textExt -contains ([System.IO.Path]::GetExtension($p.Item.src)).ToLower()) {
        $files = @(Get-Item -LiteralPath $p.Item.src)
    }
    foreach ($f in $files) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if (-not $txt) { continue }
        foreach ($pat in $cfg.sensitive) {
            if ($txt -match $pat) { $hits.Add(('{0} :: /{1}/' -f $f.FullName, $pat)) }
        }
    }
}
if ($hits.Count -eq 0) { Ok 'no sensitive pattern in config text files' }
else {
    foreach ($h in ($hits | Select-Object -Unique -First 20)) { Miss $h }
    $problems.Add(('{0} sensitive hit(s)' -f $hits.Count))
}

Write-Host ''
Write-Host ('Estimated staged size : {0}' -f (HumanSize $totalBytes)) -ForegroundColor White
Write-Host ('Preflight problems    : {0}' -f $problems.Count) -ForegroundColor $(if ($problems.Count -gt 0) { 'Yellow' } else { 'Green' })
foreach ($p in ($problems | Select-Object -First 15)) { Write-Host ('   - ' + $p) -ForegroundColor Yellow }

# ---- DRY RUN stops here ---------------------------------------------------
if (-not $Apply) {
    Write-Host ''
    Write-Host 'DRY RUN: nothing written. -Apply would run:' -ForegroundColor Cyan
    Info 'P3  create root / stage dirs; archive old pack-*.tar if -Force'
    Info 'P4  copy loose files; incremental sync apps/config/runtime into stage cache'
    Info 'P5  write guide text file + copy unpack.ps1 + optional baseline md'
    Info 'P6  tar -cf (stored, zero compression) -> pack-<TAG>.tar'
    Info 'P7  write manifest.json (per-file SHA-256) + pack-<TAG>.tar.sha256'
    Info 'P8  rehearsal: extract into temp dir, verify every hash, clean temp'
    Info 'P9  report. User copies the folder to USB manually. AI never copies/ejects.'
    Write-Host ''
    Write-Host 'Next: fix MISS items, then re-run with -Apply.' -ForegroundColor White
    return
}

# ---- guards ---------------------------------------------------------------
if ($problems.Count -gt 0 -and -not $AllowMissing) {
    throw ('{0} preflight problem(s). Fix them, or pass -AllowMissing for a partial pack.' -f $problems.Count)
}
if ($hits.Count -gt 0 -and -not $AllowSensitive) {
    throw ('{0} sensitive hit(s). Clean config or pass -AllowSensitive explicitly.' -f $hits.Count)
}

# ---- P3 dirs / old pack ---------------------------------------------------
Phase 'P3' 'Create dirs / archive old pack'
EnsureDir $root
EnsureDir $stage
foreach ($d in @('apps', 'config', 'runtime')) { EnsureDir (Join-Path $stage $d) }
EnsureDir $archive
$released = Join-Path $root '_released'
if (Test-Path -LiteralPath $released) {
    if (-not $Force) { throw 'Old _released dir exists. Use -Force to archive it (no deletion).' }
    $bakR = Join-Path $archive ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-released')
    EnsureDir $bakR
    Move-Item -LiteralPath $released -Destination (Join-Path $bakR '_released') -Force
    Ok ('archived old _released -> {0}' -f $bakR)
}
$oldTars = @(Get-ChildItem -LiteralPath $root -Filter 'pack-*.tar*' -File -ErrorAction SilentlyContinue)
if ($oldTars.Count -gt 0) {
    if (-not $Force) { throw ('Old pack files exist. Use -Force to archive them (no deletion).') }
    $bak = Join-Path $archive (Get-Date -Format 'yyyyMMdd-HHmmss')
    EnsureDir $bak
    foreach ($f in $oldTars) { Move-Item -LiteralPath $f.FullName -Destination (Join-Path $bak $f.Name) -Force }
    Ok ('archived {0} old file(s) -> {1}' -f $oldTars.Count, $bak)
}

# ---- P4 copy / incremental sync ------------------------------------------
Phase 'P4' 'Copy + incremental sync into stage cache'
$copied = 0; $unchanged = 0
foreach ($p in $planned) {
    if (-not $p.Exists) { continue }
    $b = $p.Bundle; $it = $p.Item; $dd = $p.DestDir
    EnsureDir $dd
    if ($it.isDir) {
        $srcRoot = $it.src.TrimEnd('\')
        foreach ($f in (Get-ChildItem -LiteralPath $srcRoot -Recurse -File -Force -ErrorAction SilentlyContinue)) {
            $rel = $f.FullName.Substring($srcRoot.Length).TrimStart('\')
            $dst = Join-Path $dd $rel
            EnsureDir (Split-Path -Parent $dst)
            if (SameFile $f.FullName $dst) { $unchanged++; continue }
            Copy-Item -LiteralPath $f.FullName -Destination $dst -Force
            $copied++
        }
    } else {
        $dst = Join-Path $dd $it.dst
        if (SameFile $it.src $dst) { $unchanged++; continue }
        Copy-Item -LiteralPath $it.src -Destination $dst -Force
        $copied++
    }
}
Ok ('copied={0}  unchanged={1} (stage cache reused)' -f $copied, $unchanged)

# ---- P5 guide / helper / baseline ----------------------------------------
Phase 'P5' 'Guide + helper + baseline copy'
$guideText = ($cfg.guide -join "`r`n")
$guideText = $guideText.Replace('__DEPLOY_ORDER__', ($cfg.deployOrder -join "`r`n"))
WriteText (Join-Path $root ([string]$cfg.guideFile)) ($guideText + "`r`n")
Ok 'guide text written'
if ($cfg.agentEntry -and $cfg.agentEntryFile) {
    $entryText = ($cfg.agentEntry -join "`r`n")
    WriteText (Join-Path $root ([string]$cfg.agentEntryFile)) ($entryText + "`r`n")
    Ok 'agent entry written'
} else { Miss 'agentEntry missing in sources.json' }
$notReady = Join-Path $root ([string]$cfg.notReadyFile)
if ($problems.Count -gt 0) {
    $nrText = ($cfg.notReadyText -join "`r`n").Replace('__MISSING_LIST__', ($problems -join "`r`n"))
    WriteText $notReady ($nrText + "`r`n")
    Miss ('{0} missing item(s) -> NOT-READY marker written' -f $problems.Count)
} else {
    if (Test-Path -LiteralPath $notReady) { Remove-Item -LiteralPath $notReady -Force }
    Ok 'no missing item(s) -> pack marked READY'
}
$unpackSrc = Join-Path $tools 'unpack.ps1'
if (Test-Path -LiteralPath $unpackSrc) {
    Copy-Item -LiteralPath $unpackSrc -Destination (Join-Path $root 'unpack.ps1') -Force
    Ok 'unpack.ps1 copied into pack root'
} else { Miss 'unpack.ps1 missing in tools dir' }
if ($cfg.baseline -and (Test-Path -LiteralPath $cfg.baseline)) {
    Copy-Item -LiteralPath $cfg.baseline -Destination (Join-Path $root '基线说明.md') -Force
    Ok 'baseline md copied into pack root'
} else { Info 'baseline md skipped' }
$snapDir = [string]$cfg.snapshotDir
if (Test-Path -LiteralPath $snapDir) {
    $snap = Join-Path $snapDir ('基线说明-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.md')
    Copy-Item -LiteralPath $cfg.baseline -Destination $snap -Force
    Ok ('baseline snapshot -> {0}' -f $snap)
}

# ---- origin marker (human readable, source trace for destination) ---------
$originTxt = @(
    '本包来源 · 移机前请核对',
    ('来源电脑：' + $env:COMPUTERNAME),
    ('Windows 用户：' + $env:USERNAME),
    ('打包时间：' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')),
    ('打包标记：' + $Tag),
    '',
    '开始移机前，先确认上面的电脑名和时间是不是你预期的来源。',
    '同样的信息也写在 manifest.json 的 origin 字段里。'
)
WriteText (Join-Path $root '打包来源.txt') (($originTxt -join "`r`n") + "`r`n")
Ok 'origin marker (打包来源.txt) written'

# ---- P5.5 environment variables snapshot ----------------------------------
# PATH 等环境变量是"依赖"的一部分：新机装完软件后 PATH 往往缺项，所以随包
# 导出快照 + 一个确认后才动的还原脚本（只增不覆盖，先备份原值）。
Phase 'P5.5' 'Env snapshot (PATH etc -> env\)'
if ($cfg.envCapture -and $cfg.envCapture.enabled -eq $true) {
    $envDir = Join-Path $root 'env'
    EnsureDir $envDir
    $vars = @($cfg.envCapture.vars)
    $snap = [ordered]@{
        capturedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        computer   = $env:COMPUTERNAME
        user       = $env:USERNAME
        vars       = $vars
        scopes     = [ordered]@{}
    }
    foreach ($sc in @('User','Machine')) {
        $vals = [ordered]@{}
        foreach ($v in $vars) {
            try {
                $x = [Environment]::GetEnvironmentVariable([string]$v, $sc)
                if ($x) { $vals[[string]$v] = $x }
            } catch {}
        }
        $snap.scopes[$sc] = $vals
    }
    WriteText (Join-Path $envDir 'env-snapshot.json') ($snap | ConvertTo-Json -Depth 6)
    $restoreLines = @(
        '# 还原环境变量（目的电脑用）',
        '# 用法：右键「用 PowerShell 运行」，或在 pwsh 里执行本脚本。',
        '# 规则：只补缺失项，不覆盖已有值；改之前先把原值备份到 env-snapshot.backup-<时间>.json。',
        '$ErrorActionPreference = ''Stop''',
        '$here = Split-Path -Parent $MyInvocation.MyCommand.Path',
        '$snapFile = Join-Path $here ''env-snapshot.json''',
        'if (-not (Test-Path -LiteralPath $snapFile)) { Write-Host ''找不到 env-snapshot.json，无法还原'' -ForegroundColor Red; return }',
        '$snap = Get-Content -LiteralPath $snapFile -Raw -Encoding UTF8 | ConvertFrom-Json',
        '$backup = Join-Path $here (''env-snapshot.backup-'' + (Get-Date -Format ''yyyyMMdd-HHmmss'') + ''.json'')',
        '$snap | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $backup -Encoding UTF8',
        'Write-Host (''原值已备份：'' + $backup) -ForegroundColor DarkGray',
        'Write-Host ''''',
        'Write-Host ''即将补进这些环境变量（只补缺的，不动已有的）：'' -ForegroundColor Cyan',
        '$plan = New-Object System.Collections.Generic.List[string]',
        'foreach ($sc in @(''User'',''Machine'')) {',
        '    $vals = $snap.scopes.$sc',
        '    if (-not $vals) { continue }',
        '    foreach ($v in $vals.PSObject.Properties) {',
        '        $name = $v.Name; $want = [string]$v.Value',
        '        $cur = [Environment]::GetEnvironmentVariable($name, $sc)',
        '        if ($name -ieq ''Path'') {',
        '            $missing = @()',
        '            foreach ($p in ($want -split '';'')) {',
        '                if (-not $p) { continue }',
        '                if (($cur -split '';'') -notcontains $p) { $missing += $p }',
        '            }',
        '            if ($missing.Count -gt 0) { $plan.Add(($sc + '' Path 补 '' + $missing.Count + '' 条：'' + ($missing -join '' | ''))) }',
        '        } elseif (-not $cur) {',
        '            $plan.Add(($sc + '' '' + $name + '' = '' + $want))',
        '        }',
        '    }',
        '}',
        'if ($plan.Count -eq 0) { Write-Host ''没有缺项，环境变量已经是齐的，不用改。'' -ForegroundColor Green; return }',
        'foreach ($l in $plan) { Write-Host (''  '' + $l) -ForegroundColor Gray }',
        'Write-Host ''''',
        '$ans = Read-Host ''确认补进去吗？输入 Y 继续，其它键取消''',
        'if ($ans -notmatch ''^[Yy]'') { Write-Host ''已取消，什么都没改。'' -ForegroundColor Yellow; return }',
        'foreach ($sc in @(''User'',''Machine'')) {',
        '    $vals = $snap.scopes.$sc',
        '    if (-not $vals) { continue }',
        '    foreach ($v in $vals.PSObject.Properties) {',
        '        $name = $v.Name; $want = [string]$v.Value',
        '        $cur = [Environment]::GetEnvironmentVariable($name, $sc)',
        '        if ($name -ieq ''Path'') {',
        '            $parts = @(); if ($cur) { $parts = @($cur -split '';'' | Where-Object { $_ }) }',
        '            foreach ($p in ($want -split '';'')) {',
        '                if ($p -and ($parts -notcontains $p)) { $parts += $p }',
        '            }',
        '            $new = ($parts -join '';'')',
        '        } elseif (-not $cur) { $new = $want } else { continue }',
        '        try { [Environment]::SetEnvironmentVariable($name, $new, $sc); Write-Host (''已写入 '' + $sc + '' '' + $name) -ForegroundColor Green }',
        '        catch { Write-Host (''写入失败（可能要管理员）：'' + $sc + '' '' + $name) -ForegroundColor Red }',
        '    }',
        '}',
        'Write-Host ''''',
        'Write-Host ''完成。新开一个窗口/重开程序才会生效。'' -ForegroundColor Cyan'
    )
    $restoreText = ($restoreLines -join "`r`n")
    [System.IO.File]::WriteAllText((Join-Path $envDir '还原环境变量.ps1'), $restoreText, (New-Object System.Text.UTF8Encoding($true)))
    Ok 'env snapshot + restore script written (env\)'
} else { Info 'env capture disabled in sources.json' }

# ---- P6 tar ---------------------------------------------------------------
Phase 'P6' 'Build tar (stored, zero compression)'
$tarName  = "pack-$Tag.tar"
$tarStage = Join-Path $stage $tarName
$tarFinal = Join-Path $root $tarName
$tarDirs  = @()
foreach ($d in @('apps', 'config', 'runtime')) {
    if (Test-Path -LiteralPath (Join-Path $stage $d)) { $tarDirs += $d }
}
$prevLoc = Get-Location
try {
    Set-Location -LiteralPath $stage
    $tarArgs = @('-cf', $tarName) + $tarDirs
    & tar @tarArgs
    if ($LASTEXITCODE -ne 0) { throw "tar failed with exit code $LASTEXITCODE" }
} finally { Set-Location -Path $prevLoc }
Move-Item -LiteralPath $tarStage -Destination $tarFinal -Force
$tarInfo = Get-Item -LiteralPath $tarFinal
$tarSha  = Sha256 $tarFinal
Ok ('{0}  {1}' -f $tarName, (HumanSize $tarInfo.Length))

# ---- P7 manifest + sha file ----------------------------------------------
Phase 'P7' 'Manifest (per-file SHA-256) + sha256 file'
$looseFiles = @()
# Map each loose file back to its bundle so the destination PC knows whether it may be
# relocated to the user-chosen folder (userdir) or must stay on the system drive (system).
$looseMeta = @{}
foreach ($b in $cfg.bundles) {
    foreach ($it in $b.items) {
        if (-not $it.dst) { continue }
        $dn = ([string]$it.dst).Replace('\','/').ToLowerInvariant()
        $looseMeta[$dn] = [ordered]@{ key = [string]$b.key; mode = [string]$b.installMode; target = [string]$b.target }
    }
}
foreach ($f in (Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue)) {
    $rel = $f.FullName.Substring($root.Length).TrimStart('\').Replace('\', '/')
    if ($rel -eq 'manifest.json') { continue }
    if ($rel -like 'pack-*.tar') { continue }
    if ($rel -like '*.sha256') { continue }
    if ($rel -like '_released/*') { continue }
    $meta = $looseMeta[$rel.ToLowerInvariant()]
    $looseFiles += [pscustomobject]@{
        path = $rel; sha256 = (Sha256 $f.FullName); size = $f.Length; role = 'loose'
        bundle = $(if ($meta) { $meta.key } else { '' })
        installMode = $(if ($meta) { $meta.mode } else { '' })
        target = $(if ($meta) { $meta.target } else { '' })
    }
}
$tarFiles = @()
foreach ($d in @('apps', 'config', 'runtime')) {
    $dp = Join-Path $stage $d
    if (-not (Test-Path -LiteralPath $dp)) { continue }
    foreach ($f in (Get-ChildItem -LiteralPath $dp -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        $rel = $d + '/' + $f.FullName.Substring($dp.Length).TrimStart('\').Replace('\', '/')
        $tarFiles += [pscustomobject]@{ path = $rel; sha256 = (Sha256 $f.FullName); size = $f.Length; role = 'tar' }
    }
}
$manifest = [ordered]@{
    schema      = 1
    generated   = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    origin      = [ordered]@{ computer = $env:COMPUTERNAME; user = $env:USERNAME; packedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); tag = $Tag }
    tag         = $Tag
    arch        = $cfg.arch
    frozen      = $true
    installer   = [ordered]@{ offlineOnly = $true; note = [string]$cfg.installerPolicy.note }
    note        = $cfg.manifestNote
    installTarget = (function Get-InstallTarget {
        $tf = Join-Path (Split-Path -Parent $PSScriptRoot) '_shared\ui\pack-target.json'
        if (Test-Path -LiteralPath $tf) {
            try {
                $t = Get-Content -LiteralPath $tf -Raw -Encoding UTF8 | ConvertFrom-Json
                return [ordered]@{ drive = [string]$t.drive; rootFolder = [string]$t.rootFolder; full = [string]$t.targetFull; note = [string]$t.note }
            } catch {}
        }
        return [ordered]@{ drive = ''; rootFolder = ''; full = ''; note = '用户未指定，目的机部署时再选' }
    })
    # Where each bundle may legally land: userdir = user-chosen folder (runtime/apps/...),
    # system = fixed on C: (system-level components that cannot be relocated).
    installMap = @(foreach ($b in $cfg.bundles) {
        if ($b.enabled -eq $false) { continue }
        [ordered]@{ key = [string]$b.key; mode = [string]$b.installMode; target = [string]$b.target; source = [string]$b.source }
    })
    envSnapshot = [ordered]@{
        file = 'env/env-snapshot.json'; restore = 'env/还原环境变量.ps1'
        note = 'PATH 等环境变量随包导出；目的机确认后运行还原脚本，只补缺失、不覆盖已有，先备份原值'
    }
    tar         = [ordered]@{ name = $tarName; sha256 = $tarSha; size = $tarInfo.Length }
    loose       = @($looseFiles)
    tarFiles    = @($tarFiles)
    hints       = @($cfg.hints)
    deployOrder = @($cfg.deployOrder)
}
$manifestPath = Join-Path $root 'manifest.json'
WriteText $manifestPath ($manifest | ConvertTo-Json -Depth 6)
$scanParts = @()
foreach ($e in $looseFiles) { $scanParts += [string]$e.path }
foreach ($e in $tarFiles)   { $scanParts += [string]$e.path }
foreach ($b in $cfg.bundles) { $scanParts += [string]$b.source }
$scanParts += [string]$cfg.manifestNote
$scanText = $scanParts -join "`n"
$mfHits = 0
foreach ($pat in $cfg.sensitive) {
    if ($scanText -match $pat) { $mfHits++; Miss ('manifest path/source hit /{0}/' -f $pat) }
}
if ($mfHits -eq 0) { Ok 'manifest paths/sources contain no sensitive pattern' }
WriteText (Join-Path $root ($tarName + '.sha256')) ($tarSha + '  ' + $tarName + "`r`n")
Ok ('{0} loose + {1} in-tar files recorded' -f $looseFiles.Count, $tarFiles.Count)

# ---- P8 rehearsal ---------------------------------------------------------
if (-not $SkipRehearsal) {
    Phase 'P8' 'Rehearsal (extract to temp + verify all hashes)'
    $tmp = Join-Path $env:TEMP ("pack-rehearsal-$PID")
    EnsureDir $tmp
    $prevLoc2 = Get-Location
    try {
        Set-Location -LiteralPath $root
        & tar @('-xf', $tarName, '-C', $tmp)
        if ($LASTEXITCODE -ne 0) { throw "extract failed with exit code $LASTEXITCODE" }
        Set-Location -Path $prevLoc2
        $bad = 0; $checked = 0
        foreach ($e in $tarFiles) {
            $fp = Join-Path $tmp ($e.path.Replace('/', '\'))
            if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { $bad++; continue }
            if ((Sha256 $fp) -ne $e.sha256) { $bad++ }
            $checked++
        }
        if ($bad -gt 0) { throw ("rehearsal found {0} bad/missing file(s)" -f $bad) }
        Ok ("verified {0} extracted file(s)" -f $checked)
    } finally {
        Set-Location -Path $prevLoc2
        if (Test-Path -LiteralPath $tmp) { [System.IO.Directory]::Delete($tmp, $true) }
    }
}

# ---- P9 done --------------------------------------------------------------
Phase 'P9' 'Done'
Ok ('Pack root  : {0}' -f $root)
Ok ('Tar SHA256: {0}' -f $tarSha)
Write-Host ''
if ($problems.Count -gt 0) {
    Write-Host '*** NOT READY: missing items listed in the marker file. DO NOT copy to USB. ***' -ForegroundColor Red
} else {
    Write-Host ('READY: copy the whole folder {0} to USB yourself.' -f $root) -ForegroundColor White
}
Write-Host 'AI does NOT copy to USB and does NOT eject the drive.' -ForegroundColor White
Write-Host 'On the new PC run unpack.ps1, then say the alignment phrase to WorkBuddy.' -ForegroundColor White

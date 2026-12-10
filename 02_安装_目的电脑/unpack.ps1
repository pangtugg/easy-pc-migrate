# unpack.ps1 - Migration pack verifier / extractor (preliminary version).
# ASCII source only. Localized text is read from manifest.json (UTF-8).
# DEFAULT IS DRY RUN: only verifies hashes. -Apply extracts into -Target.
# This script NEVER writes PATH, registry, startup entries or system folders.
#
# Usage (run from inside the copied pack folder on the new PC):
#   pwsh -NoProfile -File .\unpack.ps1            # verify only
#   pwsh -NoProfile -File .\unpack.ps1 -Apply     # verify + extract
param(
    [string]$Pack = '',
    [string]$Target = '',
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
if (-not $Pack) { $Pack = $PSScriptRoot }
$Pack = (Resolve-Path -LiteralPath $Pack).Path
$useRelativeTarget = $false
if (-not $Target) { $Target = Join-Path $Pack '_released'; $useRelativeTarget = $true }

function Phase($id, $msg) { Write-Host ("[{0}] {1}" -f $id, $msg) -ForegroundColor Cyan }
function Ok($msg)   { Write-Host ("       OK   {0}" -f $msg) -ForegroundColor Green }
function Bad($msg)  { Write-Host ("       FAIL {0}" -f $msg) -ForegroundColor Red }
function Info($msg) { Write-Host ("       {0}" -f $msg) -ForegroundColor Gray }
function Sha256($p) { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToUpperInvariant() }

Write-Host '=== Migration Pack Verifier (preliminary) ===' -ForegroundColor White
Write-Host ('Mode: {0}' -f $(if ($Apply) { 'APPLY' } else { 'DRY RUN (verify only)' }))
Write-Host ('Pack: {0}' -f $Pack)

# ---- U0 manifest ----------------------------------------------------------
Phase 'U0' 'Load manifest.json'
$mfPath = Join-Path $Pack 'manifest.json'
if (-not (Test-Path -LiteralPath $mfPath)) { throw ('manifest.json not found in {0}' -f $Pack) }
$mf = Get-Content -LiteralPath $mfPath -Raw -Encoding UTF8 | ConvertFrom-Json
Ok ('generated {0}  tag {1}  arch {2}' -f $mf.generated, $mf.tag, $mf.arch)

# ---- U1 tar hash ----------------------------------------------------------
Phase 'U1' 'Verify whole-tar SHA-256'
$tarPath = Join-Path $Pack $mf.tar.name
$fail = 0
if (-not (Test-Path -LiteralPath $tarPath)) { Bad ('tar missing: {0}' -f $mf.tar.name); $fail++ }
else {
    $actual = Sha256 $tarPath
    $shaFile = Join-Path $Pack ($mf.tar.name + '.sha256')
    $fileHash = ''
    if (Test-Path -LiteralPath $shaFile) {
        $fileHash = ((Get-Content -LiteralPath $shaFile -Raw -Encoding UTF8).Trim() -split '\s+')[0].ToUpperInvariant()
    } else { Bad 'sha256 sidecar file missing' }
    if ($actual -eq [string]$mf.tar.sha256) { Ok 'matches manifest.json' } else { Bad 'does NOT match manifest.json'; $fail++ }
    if ($fileHash -and $actual -eq $fileHash) { Ok 'matches .sha256 sidecar' } elseif ($fileHash) { Bad 'does NOT match .sha256 sidecar'; $fail++ }
    Write-Host ('       hash {0}' -f $actual) -ForegroundColor Gray
}

# ---- U2 loose files -------------------------------------------------------
Phase 'U2' 'Verify loose (scattered) files'
$looseBad = 0
foreach ($e in $mf.loose) {
    $fp = Join-Path $Pack ($e.path.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { Bad ('missing: ' + $e.path); $looseBad++; continue }
    if ((Sha256 $fp) -ne [string]$e.sha256) { Bad ('changed: ' + $e.path); $looseBad++ }
}
if ($looseBad -eq 0) { Ok ('{0} loose files verified' -f @($mf.loose).Count) }
else { $fail += $looseBad }

# ---- U3 manual steps (informational) -------------------------------------
Phase 'U3' 'Manual steps (AI guides these one by one)'
foreach ($line in $mf.deployOrder) { Info ([string]$line) }

if ($fail -gt 0) { throw ('{0} verification problem(s). Do not continue; re-copy the pack.' -f $fail) }

if (-not $Apply) {
    Write-Host ''
    Write-Host 'DRY RUN: nothing extracted. -Apply will:' -ForegroundColor Cyan
    Info ('extract {0} into {1}' -f $mf.tar.name, $Target)
    Info ('verify every one of {0} in-tar files against manifest.json' -f @($mf.tarFiles).Count)
    Info 'print config hints; never touch PATH / registry / system folders'
    Write-Host ''
    Write-Host 'Next: install the loose offline installers first, then run -Apply.' -ForegroundColor White
    return
}

# ---- U4 extract -----------------------------------------------------------
Phase 'U4' 'Extract tar (stored, zero compression)'
if (-not (Test-Path -LiteralPath $Target)) { New-Item -ItemType Directory -Path $Target -Force | Out-Null }
$tarArgTarget = if ($useRelativeTarget) { '_released' } else { $Target }
$prevLoc = Get-Location
try {
    Set-Location -LiteralPath $Pack
    & tar @('-xf', [string]$mf.tar.name, '-C', $tarArgTarget)
    if ($LASTEXITCODE -ne 0) { throw "tar extract failed with exit code $LASTEXITCODE" }
} finally { Set-Location -Path $prevLoc }
Ok ('extracted into {0}' -f $Target)

# ---- U5 per-file verify ---------------------------------------------------
Phase 'U5' 'Verify extracted files'
$bad = 0; $checked = 0
foreach ($e in $mf.tarFiles) {
    $fp = Join-Path $Target ($e.path.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { Bad ('missing: ' + $e.path); $bad++; continue }
    if ((Sha256 $fp) -ne [string]$e.sha256) { Bad ('changed: ' + $e.path); $bad++; continue }
    $checked++
}
if ($bad -gt 0) { throw ('{0} extracted file(s) bad or missing' -f $bad) }
Ok ('{0} extracted files verified' -f $checked)

# ---- U6 hints -------------------------------------------------------------
Phase 'U6' 'Config hints before restoring'
foreach ($h in $mf.hints) { Info ([string]$h) }
Write-Host ''
Write-Host 'Next: say the alignment phrase to WorkBuddy. AI restores config, PATH and startup.' -ForegroundColor White
Write-Host 'This script never writes PATH, registry or system folders.' -ForegroundColor White

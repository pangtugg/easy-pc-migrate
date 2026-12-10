# bootstrap-ps77.ps1 - PREREQUISITE bootstrap: make PowerShell 7.7 available on the destination PC.
# ASCII source only. Runs under Windows PowerShell 5.1 or 7.x (no PS7-only syntax).
# This MUST run before pack-ui/unpack-ui/deploy. It writes ui\ps77-ready.json only on success.
#
# MODES:
#   (default)          CHECK only: read-only detect, writes nothing, shows what would happen.
#   -Setup             DEPLOY: copy bundled PS7.7 dir to standard location, set default entries + right-click.
#   -SkipRightClick    (with -Setup) skip right-click registry edits.
#   -Force             (with -Setup) overwrite even if a same/newer 7.x already installed.
param(
    [switch]$Setup,
    [switch]$SkipRightClick,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent $here
$uiDir = Join-Path $root '_shared\ui'
$readyFile = Join-Path $uiDir 'ps77-ready.json'
$utf8 = New-Object System.Text.UTF8Encoding($false)

# ---- One-time UAC elevation for -Setup (registry writes need admin) --------
# Detect-only mode never prompts. RunAs once, then continue in one elevated session.
if ($Setup) {
    $isAdmin = $false
    try {
        $wi = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $wp = New-Object System.Security.Principal.WindowsPrincipal($wi)
        $isAdmin = $wp.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {}
    if (-not $isAdmin) {
        $already = ''
        try { $already = [Environment]::GetEnvironmentVariable('PACK_TOOL_ELEVATED','Process') } catch {}
        if ($already -ne '1') {
            try {
                [Environment]::SetEnvironmentVariable('PACK_TOOL_ELEVATED','1','Process')
                $exePath = (Get-Process -Id $PID).Path
                if (-not $exePath) { $exePath = 'powershell.exe' }
                $a = @('-NoProfile','-ExecutionPolicy','Bypass','-File', ('"' + $PSCommandPath + '"'), '-Setup')
                if ($SkipRightClick) { $a += '-SkipRightClick' }
                if ($Force) { $a += '-Force' }
                Start-Process -FilePath $exePath -ArgumentList ($a -join ' ') -Verb RunAs -Wait | Out-Null
                return
            } catch {
                Write-Host '  [X]  需要管理员权限才能配置右键和默认入口，但自动提权失败。请右键「以管理员身份运行」再执行 -Setup。' -ForegroundColor Red
                return
            }
        }
    }
}

# ---- helpers --------------------------------------------------------------
function Say($msg) { Write-Host $msg }
function Ok($msg)  { Write-Host ('  [OK] ' + $msg) -ForegroundColor Green }
function Miss($msg){ Write-Host ('  [.]  ' + $msg) -ForegroundColor Yellow }
function Fail($msg){ Write-Host ('  [X]  ' + $msg) -ForegroundColor Red }
function Phase($id,$msg){ Write-Host ''; Write-Host ('[' + $id + '] ' + $msg) -ForegroundColor Cyan }

function Test-Pwsh($p) {
    if (-not $p) { return $false }
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
    try {
        $v = & $p -NoProfile -Command '$PSVersionTable.PSVersion.ToString()' 2>$null
        if ($LASTEXITCODE -eq 0 -and $v) {
            $ver = [version]($v -join '')
            if ($ver.Major -ge 7) { return $true }
        }
    } catch { return $false }
    return $false
}

function Get-PwshVer($p) {
    try {
        $v = & $p -NoProfile -Command '$PSVersionTable.PSVersion.ToString()' 2>$null
        return ($v -join '')
    } catch { return 'unknown' }
}

# Candidate locations, in priority order (pack root first, then standard user location).
# $here may be the pack root itself OR the tools dir inside the pack.
$searchRoots = @($here, (Split-Path -Parent $here), (Join-Path $here '..'), $PWD.Path)
$packCandidate = ''
foreach ($r in $searchRoots) {
    if (-not $r) { continue }
    $c = Join-Path $r 'PowerShell7.7\pwsh.exe'
    if (Test-Path -LiteralPath $c -PathType Leaf) { $packCandidate = $c; break }
    $c2 = Join-Path $r 'PowerShell7.7.0\pwsh.exe'
    if (Test-Path -LiteralPath $c2 -PathType Leaf) { $packCandidate = $c2; break }
}
$stdCandidate = Join-Path $env:LOCALAPPDATA 'Microsoft\PowerShell\7.7\pwsh.exe'
$pfCandidate = 'C:\Program Files\PowerShell\7\pwsh.exe'

# ---- B0 report environment ------------------------------------------------
Phase 'B0' '正在检查这台电脑的 PowerShell'
$sysVer = $PSVersionTable.PSVersion.ToString()
Say ('  当前启动本脚本的 PowerShell 版本：' + $sysVer)
if ($PSVersionTable.PSVersion.Major -lt 5) {
    Fail '系统 PowerShell 太旧（低于 5.0），请先装 KB3192440 或 .NET Framework 4.5+。'
    return
}
Ok '可以继续执行'

# ---- B1 locate an existing PS7 --------------------------------------------
Phase 'B1' '正在查找已有的 PowerShell 7'
$targetPwsh = ''
$source = ''
if (Test-Pwsh $stdCandidate) { $targetPwsh = $stdCandidate; $source = 'standard' }
elseif (Test-Pwsh $pfCandidate) { $targetPwsh = $pfCandidate; $source = 'programfiles' }
else {
    $cmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Pwsh $cmd.Source)) { $targetPwsh = $cmd.Source; $source = 'path' }
}

if ($targetPwsh) {
    Ok ('找到可用的 PowerShell 7：' + $targetPwsh + '（版本 ' + (Get-PwshVer $targetPwsh) + '）')
} else {
    Miss '没找到已安装或包内散放的 PowerShell 7.7'
    if ($packCandidate -and (Test-Pwsh $packCandidate)) {
        Ok ('发现包内散放件：' + $packCandidate + '（版本 ' + (Get-PwshVer $packCandidate) + '）')
    } else {
        Fail '包内也没有找到 PowerShell7.7\pwsh.exe。请确认整目录已散放在包根，再重新运行。'
    }
}

# ---- B2 deploy (only with -Setup) -----------------------------------------
if (-not $Setup) {
    Phase 'B2' '部署预览（未加 -Setup，不会写入任何东西）'
    if ($targetPwsh) {
        Say '  已有可用 PowerShell 7，无需部署；加 -Setup 只会补配默认入口与右键。'
    } elseif ($packCandidate -and (Test-Pwsh $packCandidate)) {
        Say ('  将把包内目录复制到：' + (Split-Path -Parent $stdCandidate))
        Say '  将配置：Win+X/Win+R/开始菜单入口 + 桌面/文件夹/驱动器右键两项。'
        Say '  真正执行：bootstrap-ps77.ps1 -Setup'
    } else {
        Fail '无可部署来源。跳过。'
    }
    Phase 'B3' '检查结果'
    Fail '当前是检测模式，未生成就绪标记。打包/解包脚本仍会被门禁拦住。'
    return
}

Phase 'B2' '正在部署 PowerShell 7.7'
if (-not $targetPwsh) {
    if (-not ($packCandidate -and (Test-Pwsh $packCandidate))) {
        throw 'No PowerShell 7 source found. Cannot deploy.'
    }
    $bundleDir = Split-Path -Parent $packCandidate
    $stdDir = Split-Path -Parent $stdCandidate
    if (Test-Path -LiteralPath $stdCandidate) {
        $oldVer = Get-PwshVer $stdCandidate
        if (-not $Force) {
            Ok ('标准位置已有 PowerShell ' + $oldVer + '，不覆盖。若需强制替换请加 -Force。')
        } else {
            Move-Item -LiteralPath $stdDir -Destination ($stdDir + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force
            Copy-Item -LiteralPath $bundleDir -Destination $stdDir -Recurse -Force
            Ok ('已强制替换为包内版本（备份留在 ' + $stdDir + '.bak-*）')
        }
    } else {
        if (-not (Test-Path -LiteralPath $stdDir)) { New-Item -ItemType Directory -Path $stdDir -Force | Out-Null }
        $inside = Get-ChildItem -LiteralPath $bundleDir -Force
        foreach ($it in $inside) { Copy-Item -LiteralPath $it.FullName -Destination $stdDir -Recurse -Force }
        Ok ('已复制整目录到 ' + $stdDir)
    }
    $targetPwsh = $stdCandidate
    $source = 'deployed'
}

if (-not (Test-Pwsh $targetPwsh)) { throw 'Deployed pwsh.exe failed verification.' }
Ok ('PowerShell 可用：' + $targetPwsh + '（版本 ' + (Get-PwshVer $targetPwsh) + '）')

# ---- B3 default entries ---------------------------------------------------
Phase 'B3' '正在配置默认入口（Win+X / Win+R / 开始菜单）'
$exe = $targetPwsh
$k1 = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\CommandLine'
try { New-Item -Path $k1 -Force | Out-Null; Set-ItemProperty -Path $k1 -Name 'ExePath' -Value $exe -Force; Ok 'Win+X 命令行入口已指向 7.7' }
catch { Miss ('Win+X 入口设置失败：' + $_.Exception.Message) }
$k2 = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\powershell.exe'
try { New-Item -Path $k2 -Force | Out-Null; Set-Item -Path $k2 -Value $exe -Force; Ok 'Win+R 入口已指向 7.7' }
catch { Miss ('Win+R 入口设置失败：' + $_.Exception.Message) }
$smStart = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Windows PowerShell'
if (Test-Path -LiteralPath $smStart) {
    foreach ($lnkName in @('Windows PowerShell.lnk','Windows PowerShell (x86).lnk')) {
        $lnk = Join-Path $smStart $lnkName
        if (-not (Test-Path -LiteralPath $lnk)) { continue }
        try {
            $sh = New-Object -ComObject WScript.Shell
            $sc = $sh.CreateShortcut($lnk)
            $sc.TargetPath = $exe
            $sc.IconLocation = $exe + ',0'
            $sc.Save()
            Ok ('开始菜单快捷方式已改：' + $lnkName)
        } catch { Miss ('开始菜单快捷方式改不了：' + $lnkName) }
    }
}

# ---- B4 right-click -------------------------------------------------------
if ($SkipRightClick) {
    Phase 'B4' '跳过右键配置（按 -SkipRightClick）'
} else {
    Phase 'B4' '正在配置右键两项（桌面空白 / 文件夹 / 驱动器）'
    $roots = @(
        'HKCU:\Software\Classes\Directory\Background\shell',
        'HKCU:\Software\Classes\Directory\shell',
        'HKCU:\Software\Classes\Drive\shell'
    )
    foreach ($base in $roots) {
        foreach ($spec in @(
            @{ key='Pwsh77'; label='在此处打开 PowerShell 7.7'; admin=$false },
            @{ key='Pwsh77Admin'; label='以管理员身份打开 PowerShell 7.7'; admin=$true }
        )) {
            $leaf = Join-Path $base $spec.key
            $cmd = Join-Path $leaf 'command'
            try {
                New-Item -Path $leaf -Force | Out-Null
                Set-Item -Path $leaf -Value $spec.label -Force
                Set-ItemProperty -Path $leaf -Name 'Icon' -Value $exe -Force
                if ($spec.admin) { New-ItemProperty -Path $leaf -Name 'HasLUAShield' -Value '' -PropertyType String -Force | Out-Null }
                New-Item -Path $cmd -Force | Out-Null
                $arg = if ($base -like '*Background*') { ('"' + $exe + '" -NoExit -WorkingDirectory "%V"') } else { ('"' + $exe + '" -NoExit -WorkingDirectory "%1"') }
                if ($spec.admin) { $arg = $exe + ' -NoExit -WorkingDirectory "%V" -Verb RunAs' }
                Set-Item -Path $cmd -Value $arg -Force
            } catch { Miss ('右键写入失败：' + $leaf + ' - ' + $_.Exception.Message) }
        }
        Ok ('右键两项已写入：' + $base)
    }
    Ok '右键只保留 Pwsh77 + Pwsh77Admin（其余不动，以基线为准）'
}

# ---- B5 ready marker ------------------------------------------------------
Phase 'B5' '正在写就绪标记'
if (-not (Test-Path -LiteralPath $uiDir)) { New-Item -ItemType Directory -Path $uiDir -Force | Out-Null }
$marker = [ordered]@{
    ready   = $true
    pwsh    = $targetPwsh
    version = Get-PwshVer $targetPwsh
    source  = $source
    time    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    by      = $env:USERNAME
}
[System.IO.File]::WriteAllText($readyFile, ($marker | ConvertTo-Json -Depth 4), $utf8)
Ok ('就绪标记已写入：' + $readyFile)
Say ''
Say '=== 完成 ==='
Say ('PowerShell ' + $marker.version + ' 已就绪，打包/解包脚本现在可以运行。')

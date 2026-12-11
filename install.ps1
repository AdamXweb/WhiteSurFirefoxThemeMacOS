<#
.SYNOPSIS
    Installs or removes the WhiteSur Firefox theme on Windows (#27).

.DESCRIPTION
    Mirrors install.sh for Windows PowerShell (Windows PowerShell 5.1+ and PowerShell 7+).
    Installs into matching Firefox release and ESR profiles under
    %APPDATA%\Mozilla\Firefox\Profiles (or a custom -ProfilePath), configures
    required user_pref entries idempotently, and only removes theme-owned paths
    (WhiteSur, Monterey, userChrome.css, userContent.css).

.EXAMPLE
    .\install.ps1
    Installs the default WhiteSur theme.

.EXAMPLE
    .\install.ps1 -Theme github-dark -RoundedTabs -FaviconOverflow -WindowsNativeButtons
    Installs GitHub Dark with rounded tabs, Safari-style overflow favicons, and native Windows buttons.

.EXAMPLE
    .\install.ps1 -Remove
    Uninstalls the WhiteSur theme from matched Firefox profiles.
#>

[CmdletBinding()]
param(
    [Alias('c')] [switch]$TabSwap,
    [Alias('w')] [switch]$WindowSwap,
    [Alias('NativeButtons')] [switch]$WindowsNativeButtons,
    [Alias('p')] [switch]$CompactTabs,
    [Alias('Rounded')] [switch]$RoundedTabs,
    [Alias('FaviconOnly')] [switch]$FaviconOverflow,
    [Alias('Vibrancy')] [switch]$Translucent,
    [Alias('u')] [switch]$StandardUrlbar,
    [Alias('n')] [switch]$NoIdentity,
    [Alias('v')] [switch]$EnableTabView,
    [Alias('e')] [switch]$HideExtension,
    [Alias('s')] [switch]$SingleTabHidden,
    [Alias('a')] [switch]$HighlightTab,
    [Alias('i')] [switch]$IncreaseContrast,
    [Alias('m')] [switch]$Monterey,
    [Alias('t')] [string]$Theme = '',
    [Alias('f')] [string]$ProfilePath = (Join-Path $env:APPDATA 'Mozilla\Firefox\Profiles'),
    [Alias('r')] [switch]$Remove,
    [Alias('y')] [switch]$Yes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ThemeOwnedPaths = @('WhiteSur', 'Monterey', 'userChrome.css', 'userContent.css')

function Write-Info    ([string]$Msg) { Write-Host "[action]  $Msg" -ForegroundColor Yellow }
function Write-Success ([string]$Msg) { Write-Host "[success] $Msg" -ForegroundColor Green }
function Write-Warn    ([string]$Msg) { Write-Host "[warning] $Msg" -ForegroundColor Magenta }
function Write-Err     ([string]$Msg) { Write-Host "[error]   $Msg" -ForegroundColor Red }

function Get-TargetProfiles {
    $searchRoots = @()
    if (Test-Path -LiteralPath $ProfilePath -PathType Container) {
        $searchRoots += $ProfilePath
    } else {
        # Also detect Microsoft Store Firefox profiles when default %APPDATA% path is absent.
        $storeProfiles = @(Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Packages') -Directory -Filter 'Mozilla.Firefox_*' -ErrorAction SilentlyContinue | ForEach-Object {
            Join-Path $_.FullName 'LocalCache\Roaming\Mozilla\Firefox\Profiles'
        } | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
        if ($storeProfiles.Count -gt 0) {
            $searchRoots += $storeProfiles
        } else {
            Write-Err "Firefox profiles directory not found: $ProfilePath"
            exit 1
        }
    }

    $matched = @()
    foreach ($root in $searchRoots) {
        # Accept passing a direct single profile folder containing prefs.js.
        if (Test-Path -LiteralPath (Join-Path $root 'prefs.js') -PathType Leaf) {
            $matched += Get-Item -LiteralPath $root
            continue
        }
        $matched += @(Get-ChildItem -LiteralPath $root -Directory | Where-Object {
            $_.Name -match 'default-(release|esr)$'
        })
    }

    if ($matched.Count -eq 0) {
        Write-Err "No Firefox profile matching '*default-(release|esr)' in $($searchRoots -join ', ')"
        exit 1
    }
    return $matched
}

function Stop-FirefoxIfRunning {
    $procs = @(Get-Process -Name 'firefox' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }

    Write-Info 'Closing running Firefox processes...'
    foreach ($p in $procs) {
        try { [void]$p.CloseMainWindow() } catch { }
    }
    try { Wait-Process -Id ($procs | ForEach-Object Id) -Timeout 5 -ErrorAction SilentlyContinue } catch { }

    $remaining = @(Get-Process -Name 'firefox' -ErrorAction SilentlyContinue)
    if ($remaining.Count -gt 0) {
        $remaining | Stop-Process -Force -ErrorAction SilentlyContinue
        try { Wait-Process -Id ($remaining | ForEach-Object Id) -Timeout 5 -ErrorAction SilentlyContinue } catch { }
    }

    $stillRunning = @(Get-Process -Name 'firefox' -ErrorAction SilentlyContinue)
    if ($stillRunning.Count -gt 0) {
        Write-Err 'Firefox is still running and could not be closed. Please close Firefox manually and re-run install.ps1.'
        exit 1
    }
}

function Test-IsThemeUserChrome ([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    return ($null -ne $raw -and $raw -match '(WhiteSur|Monterey)/theme\.css')
}

function Remove-ThemeFromProfile ([System.IO.DirectoryInfo]$ProfileDir) {
    $chromeDir = Join-Path $ProfileDir.FullName 'chrome'
    if (-not (Test-Path -LiteralPath $chromeDir -PathType Container)) { return }

    $hasThemeDir = (Test-Path -LiteralPath (Join-Path $chromeDir 'WhiteSur')) -or
                   (Test-Path -LiteralPath (Join-Path $chromeDir 'Monterey'))
    $ucPath = Join-Path $chromeDir 'userChrome.css'
    $ownedByTheme = $hasThemeDir -or (Test-IsThemeUserChrome $ucPath)

    if (-not $ownedByTheme) {
        Write-Warn "Skipping removal in '$chromeDir': existing chrome/ does not appear to be WhiteSur."
        return
    }

    foreach ($rel in $ThemeOwnedPaths) {
        $target = Join-Path $chromeDir $rel
        if (-not (Test-Path -LiteralPath $target)) { continue }
        $item = Get-Item -LiteralPath $target -Force
        # Guard against PowerShell 5.1 Remove-Item -Recurse following junctions.
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            [System.IO.Directory]::Delete($target, $false)
        } else {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }

    if ((@(Get-ChildItem -LiteralPath $chromeDir -Force)).Count -eq 0) {
        Remove-Item -LiteralPath $chromeDir -Force
    }
}

function Copy-CustomSheet ([System.IO.DirectoryInfo[]]$Profiles, [string]$SheetName, [switch]$AllLayouts) {
    $src = Join-Path $RepoDir "custom\$SheetName"
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) {
        Write-Err "Custom stylesheet not found: $src"
        exit 1
    }

    foreach ($prof in $Profiles) {
        $layouts = if ($AllLayouts) { @('WhiteSur', 'Monterey') } else { @('WhiteSur') }
        foreach ($layout in $layouts) {
            $layoutDir = Join-Path $prof.FullName "chrome\$layout"
            if (-not (Test-Path -LiteralPath $layoutDir -PathType Container)) { continue }
            $customDir = Join-Path $layoutDir 'custom'
            New-Item -ItemType Directory -Path $customDir -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $customDir -Force
        }
    }
}

function Set-FirefoxPrefs ([System.IO.DirectoryInfo]$ProfileDir) {
    $prefsPath = Join-Path $ProfileDir.FullName 'prefs.js'
    $requiredPrefs = @(
        @{ Key = 'toolkit.legacyUserProfileCustomizations.stylesheets'; Val = 'true' }
        @{ Key = 'browser.tabs.inTitlebar'; Val = '1' }
        @{ Key = 'browser.tabs.drawInTitlebar'; Val = 'true' }
        @{ Key = 'browser.uidensity'; Val = '0' }
    )

    if (Test-Path -LiteralPath $prefsPath -PathType Leaf) {
        $backupPath = "$prefsPath.whitesur.bak"
        if (-not (Test-Path -LiteralPath $backupPath -PathType Leaf)) {
            Copy-Item -LiteralPath $prefsPath -Destination $backupPath -Force
        }
    }

    $lines = if (Test-Path -LiteralPath $prefsPath -PathType Leaf) {
        @(Get-Content -LiteralPath $prefsPath -Encoding UTF8)
    } else {
        @()
    }

    foreach ($pref in $requiredPrefs) {
        $pattern = '^\s*user_pref\("' + [regex]::Escape($pref.Key) + '"\s*,'
        $lines = @($lines | Where-Object { $_ -notmatch $pattern })
        $lines += ('user_pref("{0}", {1});' -f $pref.Key, $pref.Val)
    }

    # Write UTF-8 without BOM (PowerShell 5.1 Set-Content -Encoding UTF8 adds a BOM).
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($prefsPath, [string[]]$lines, $utf8NoBom)
}

# Validate colour theme before touching anything
if ($Theme -ne '') {
    $themeFile = Join-Path $RepoDir "custom\theme-$Theme.css"
    if (-not (Test-Path -LiteralPath $themeFile -PathType Leaf)) {
        Write-Err "Unknown colour theme: $Theme. Available themes:"
        Get-ChildItem -Path (Join-Path $RepoDir 'custom') -Filter 'theme-*.css' | ForEach-Object {
            $name = $_.BaseName -replace '^theme-', ''
            Write-Host "    $name"
        }
        exit 1
    }
}

if ($Monterey -and -not (Test-Path -LiteralPath (Join-Path $RepoDir 'chrome\Monterey') -PathType Container)) {
    Write-Err 'Monterey variant (chrome\Monterey) is not present in this checkout.'
    exit 1
}

Write-Host "`nWhiteSur Firefox theme — Windows installer`n" -ForegroundColor Green
Write-Warn 'Continuing will close Firefox. Make sure you save any open work first.'

if (-not $Yes) {
    $answer = Read-Host 'Press ENTER to continue or Ctrl+C to abort'
    if ($null -eq $answer) { exit 1 }
}

$profiles = Get-TargetProfiles
Stop-FirefoxIfRunning

Write-Info 'Removing previous WhiteSur theme files...'
foreach ($prof in $profiles) {
    Remove-ThemeFromProfile $prof
}
Write-Success 'Previous theme files removed.'

if ($Remove) {
    Write-Host 'Done.'
    exit 0
}

Write-Info ("Installing WhiteSur Firefox theme to: {0}" -f (($profiles | ForEach-Object FullName) -join ', '))

foreach ($prof in $profiles) {
    $chromeDir = Join-Path $prof.FullName 'chrome'
    New-Item -ItemType Directory -Path $chromeDir -Force | Out-Null

    # Back up unrelated userChrome.css / userContent.css before first install.
    foreach ($entry in @('userChrome.css', 'userContent.css')) {
        $existing = Join-Path $chromeDir $entry
        if ((Test-Path -LiteralPath $existing -PathType Leaf) -and -not (Test-IsThemeUserChrome (Join-Path $chromeDir 'userChrome.css'))) {
            $bak = "$existing.whitesur.bak"
            if (-not (Test-Path -LiteralPath $bak -PathType Leaf)) {
                Copy-Item -LiteralPath $existing -Destination $bak -Force
                Write-Warn "Backed up existing $entry to $bak"
            }
        }
    }

    Get-ChildItem -LiteralPath (Join-Path $RepoDir 'chrome') -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $chromeDir -Recurse -Force
    }

    $configSrc = Join-Path $RepoDir 'configuration'
    if (Test-Path -LiteralPath $configSrc -PathType Container) {
        $configDst = Join-Path $prof.FullName 'configuration'
        New-Item -ItemType Directory -Path $configDst -Force | Out-Null
        Get-ChildItem -LiteralPath $configSrc -Force | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $configDst -Recurse -Force
        }
    }

    if ($Monterey) {
        $uc = Join-Path $prof.FullName 'chrome\userChrome.css'
        if (Test-Path -LiteralPath $uc -PathType Leaf) {
            $content = Get-Content -LiteralPath $uc -Raw -Encoding UTF8
            $content = $content -replace 'WhiteSur/theme\.css', 'Monterey/theme.css'
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::WriteAllText($uc, $content, $utf8NoBom)
        }
    }

    Set-FirefoxPrefs $prof
}

if ($TabSwap)              { Copy-CustomSheet $profiles 'tabs-swapclose.css' }
if ($WindowSwap)           { Copy-CustomSheet $profiles 'windows-swapclose.css' }
if ($WindowsNativeButtons) { Copy-CustomSheet $profiles 'windows-native-buttons.css' }
if ($CompactTabs)          { Copy-CustomSheet $profiles 'compact-tabs.css' }
if ($RoundedTabs)          { Copy-CustomSheet $profiles 'rounded-tabs.css' }
if ($FaviconOverflow)      { Copy-CustomSheet $profiles 'favicon-only-overflow.css' }
if ($Translucent)          { Copy-CustomSheet $profiles 'translucent.css' }
if ($StandardUrlbar)       { Copy-CustomSheet $profiles 'standard-urlbar.css' }
if ($NoIdentity)           { Copy-CustomSheet $profiles 'noidentity.css' }
if ($EnableTabView)        { Copy-CustomSheet $profiles 'enabletabview.css' }
if ($HideExtension)        { Copy-CustomSheet $profiles 'hideextension.css' }
if ($SingleTabHidden)      { Copy-CustomSheet $profiles 'singletabhidden.css' }
if ($Theme -ne '')         { Copy-CustomSheet $profiles "theme-$Theme.css" -AllLayouts }
if ($IncreaseContrast)     { Copy-CustomSheet $profiles 'increase-contrast.css' -AllLayouts }
if ($HighlightTab)         { Copy-CustomSheet $profiles 'highlight-tab.css' -AllLayouts }

Write-Success 'WhiteSur Firefox theme installed!'
Write-Info 'Restart Firefox to apply the theme.'

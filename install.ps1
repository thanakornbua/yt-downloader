<#
.SYNOPSIS
    Installs the YouTube downloader (the `ytdl` command) for the current Windows user.

.DESCRIPTION
    1. Installs uv and ffmpeg with winget, if they are missing.
         uv     runs the program and brings its own Python and yt-dlp
         ffmpeg joins video and audio, makes mp3s, checks finished files
    2. Installs this folder as a uv tool, which creates ytdl.exe.
    3. Makes sure the folder holding ytdl.exe is on your user PATH.
    4. Puts a "YouTube Downloader" shortcut on your desktop (opens the menu).

    No administrator rights needed. Run it again after changing or pulling
    new files to update the installed copy.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
#>
param(
    [switch]$NoPath,            # don't touch PATH
    [switch]$NoShortcut,        # no desktop shortcut
    [switch]$SkipDependencies,  # don't install uv/ffmpeg (they must already exist)
    [switch]$Uninstall          # remove ytdl and the desktop shortcut
)

$ErrorActionPreference = 'Stop'
$Source = Split-Path -Parent $MyInvocation.MyCommand.Path
$Package = 'yt-downloader'
$Shortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'YouTube Downloader.lnk'

function Step([string]$Text) { Write-Host "`n==> $Text" -ForegroundColor Cyan }
function Ok([string]$Text) { Write-Host "    $Text" -ForegroundColor Green }
function Note([string]$Text) { Write-Host "    $Text" -ForegroundColor Yellow }

function Get-UserPath { [string][Environment]::GetEnvironmentVariable('Path', 'User') }
function Test-OnPath([string]$Dir) {
    [bool]((Get-UserPath) -split ';' | Where-Object { $_ -and $_.TrimEnd('\') -ieq $Dir.TrimEnd('\') })
}

function Find-Exe([string]$Name, [string[]]$Extra) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in $Extra) { if ($p -and (Test-Path $p)) { return $p } }
    return $null
}
function Find-Uv { Find-Exe 'uv' @("$HOME\.local\bin\uv.exe", "$env:LOCALAPPDATA\Microsoft\WinGet\Links\uv.exe") }
function Find-Ffmpeg {
    $found = Find-Exe 'ffmpeg' @("$env:LOCALAPPDATA\Microsoft\WinGet\Links\ffmpeg.exe")
    if ($found) { return $found }
    $pkg = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    $exe = Get-ChildItem $pkg -Recurse -Filter ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($exe) { return $exe.FullName } else { return $null }
}

function Install-WithWinget([string]$Id, [string]$What) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw "winget is not available, so $What can't be installed automatically. Install $What yourself, then run this again."
    }
    Write-Host "    installing $What with winget ($Id)..."
    winget install --id $Id --exact --silent --accept-source-agreements --accept-package-agreements | Out-Host
    # winget's exit code is unreliable ("already installed" is non-zero); the caller re-checks
}

$uv = Find-Uv

# --------------------------------------------------------------------- uninstall
if ($Uninstall) {
    Step 'Removing ytdl'
    if ($uv) {
        # (no 2>&1: Windows PowerShell turns uv's stderr progress lines into errors)
        & $uv tool uninstall $Package
        if ($LASTEXITCODE -eq 0) { Ok 'removed ytdl' } else { Note 'ytdl was not installed as a uv tool' }
    } else {
        Note 'uv not found, so the ytdl tool could not be removed'
    }
    if (Test-Path $Shortcut) { Remove-Item -Force $Shortcut; Ok 'removed desktop shortcut' }
    Note 'uv and ffmpeg were left installed (other programs may use them).'
    Note 'Your downloads (Downloads\YouTube) were not touched.'
    exit 0
}

# ---------------------------------------------------------------------- install
foreach ($f in 'ytdl.py', 'pyproject.toml') {
    if (-not (Test-Path (Join-Path $Source $f))) { throw "$f is missing next to install.ps1 - run this from the project folder." }
}

if (-not $SkipDependencies) {
    Step 'Checking uv'
    if (-not $uv) { Install-WithWinget 'astral-sh.uv' 'uv'; $uv = Find-Uv }
    if (-not $uv) { throw 'uv still not found after installing. Open a new terminal and run this again.' }
    Ok "uv: $uv"

    Step 'Checking ffmpeg'
    $ff = Find-Ffmpeg
    if (-not $ff) { Install-WithWinget 'Gyan.FFmpeg' 'ffmpeg'; $ff = Find-Ffmpeg }
    if (-not $ff) { throw 'ffmpeg still not found after installing. Open a new terminal and run this again.' }
    Ok "ffmpeg: $ff"

    # signed-in (private / members-only) downloads need a JavaScript runtime
    Step 'Checking JavaScript runtime'
    $js = Get-Command deno, node, bun -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $js) {
        Install-WithWinget 'DenoLand.Deno' 'Deno'
        $js = Get-Command deno -ErrorAction SilentlyContinue
    }
    if ($js) { Ok "JavaScript: $($js.Source)" }
    else { Write-Warning 'No JavaScript runtime found; private videos may fail. Open a new terminal and run this again.' }
} elseif (-not $uv) {
    throw 'uv not found (and -SkipDependencies was given).'
}

Step 'Installing ytdl (fetches Python and yt-dlp the first time, ~30 s)'
& $uv tool install --force --reinstall --quiet $Source
if ($LASTEXITCODE -ne 0) { throw "uv tool install failed (exit $LASTEXITCODE)." }
$bin = (& $uv tool dir --bin).Trim()
$exe = Join-Path $bin 'ytdl.exe'
if (-not (Test-Path $exe)) { throw "install finished but $exe is missing." }
Ok $exe

if (-not $NoPath) {
    Step 'Checking PATH'
    if (Test-OnPath $bin) {
        Ok "$bin is already on PATH"
    } else {
        $parts = @((Get-UserPath) -split ';' | Where-Object { $_ }) + $bin
        [Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'User')
        Ok "added $bin - open a NEW terminal before typing ytdl"
    }
}

if (-not $NoShortcut) {
    Step 'Creating desktop shortcut'
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut($Shortcut)
    $lnk.TargetPath = $exe
    $lnk.WorkingDirectory = [Environment]::GetFolderPath('UserProfile')
    $lnk.Description = 'Download YouTube videos, audio and livestreams'
    $lnk.IconLocation = "$env:SystemRoot\System32\imageres.dll,184"
    $lnk.Save()
    Ok $Shortcut
}

Write-Host "`nDone." -ForegroundColor Green
Write-Host '  Double-click "YouTube Downloader" on the desktop, or in a new terminal:'
Write-Host '    ytdl                 step-by-step menu'
Write-Host '    ytdl "<link>"        download'
Write-Host '    ytdl --help          all options'
Write-Host '    ytdl update          newest yt-dlp'

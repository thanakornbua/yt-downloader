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
$Source = $PSScriptRoot   # the folder this script is in, however it was started
$Package = 'yt-downloader'
$Shortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'YouTube Downloader.lnk'

function Step([string]$Text) { Write-Host "`n==> $Text" -ForegroundColor Cyan }
function Ok([string]$Text) { Write-Host "    $Text" -ForegroundColor Green }
function Note([string]$Text) { Write-Host "    $Text" -ForegroundColor Yellow }

function Get-UserPath { [string][Environment]::GetEnvironmentVariable('Path', 'User') }
function Get-MachinePath { [string][Environment]::GetEnvironmentVariable('Path', 'Machine') }
function Test-OnPath([string]$Dir, [string]$PathList = (Get-UserPath)) {
    [bool](@(($PathList -split ';') | Where-Object { $_ -and $_.TrimEnd('\') -ieq $Dir.TrimEnd('\') }).Count)
}
function Set-UserPath([string]$Value) {
    # [Environment]::SetEnvironmentVariable would rewrite the user Path as REG_SZ,
    # so any %VARS% in it would stop expanding. Keep the kind the value already has.
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try {
        $kind = [Microsoft.Win32.RegistryValueKind]::String
        if ($key.GetValueNames() -contains 'Path' -and
            $key.GetValueKind('Path') -eq [Microsoft.Win32.RegistryValueKind]::ExpandString) {
            $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        }
        $key.SetValue('Path', $Value, $kind)
    } finally { $key.Close() }
}

# winget edits PATH, but that only reaches NEW processes. It also installs
# portable tools under Packages\<id>\... (not always as a Links shim), so look
# in both places when a command is missing from the current session.
function Find-WingetExe([string]$Name) {
    $links = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'
    if (Test-Path (Join-Path $links $Name)) { return (Join-Path $links $Name) }
    $pkg = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    $exe = Get-ChildItem $pkg -Recurse -Depth 3 -Filter $Name -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($exe) { return $exe.FullName } else { return $null }
}
function Update-SessionPath {
    # pick up what winget just installed, without making the user reopen the terminal
    $parts = @((Get-MachinePath) -split ';' | Where-Object { $_ }) +
             @((Get-UserPath) -split ';' | Where-Object { $_ })
    $env:Path = $parts -join ';'
}

function Find-Exe([string]$Name, [string[]]$Extra) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in $Extra) { if ($p -and (Test-Path $p)) { return $p } }
    return $null
}
function Find-Uv {
    $found = Find-Exe 'uv' @("$HOME\.local\bin\uv.exe")
    if ($found) { return $found } else { return (Find-WingetExe 'uv.exe') }
}
function Find-Deno {
    $found = Find-Exe 'deno' @("$HOME\.deno\bin\deno.exe", "$env:LOCALAPPDATA\Deno\bin\deno.exe")
    if ($found) { return $found } else { return (Find-WingetExe 'deno.exe') }
}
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
    Write-Host "    installing $What with winget ($Id)... (this can take a minute)"
    # cmd does the redirection on purpose: piping winget's stderr through PowerShell
    # turns it into error records, and $ErrorActionPreference='Stop' would kill the
    # script. winget's exit code is unreliable ("already installed" is non-zero), so
    # keep the text and let the caller decide whether the tool actually appeared.
    $log = Join-Path ([IO.Path]::GetTempPath()) "ytdl-winget-$PID.log"
    Remove-Item $log -Force -ErrorAction SilentlyContinue
    & cmd /c "winget install --id $Id --exact --silent --accept-source-agreements --accept-package-agreements > `"$log`" 2>&1"
    $script:WingetCode = $LASTEXITCODE
    $text = ''
    if (Test-Path $log) {
        $text = [string](Get-Content $log -Raw)
        Remove-Item $log -Force -ErrorAction SilentlyContinue
    }
    $script:WingetLog = $text.Trim()
    foreach ($line in (($text -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 6)) {
        Write-Host "    $line"
    }
    Update-SessionPath
}

# Turns the last winget attempt into something the user can act on, instead of
# "still not found after installing" (which hides a broken winget behind a
# misleading hint to open a new terminal).
function Get-InstallHint([string]$What, [string]$Id, [string]$Manual) {
    $log = [string]$script:WingetLog
    $out = @()
    $wingetBroke = $false
    if ($log -match '0x8a15000f|Data required by the source is missing|Failed when searching source') {
        $wingetBroke = $true
        $out += "winget itself is broken - its package sources are damaged (0x8a15000f)."
        $out += "$What cannot be installed until winget works again. Repair it:"
        $out += '    winget source reset --force'
        $out += '    winget source update'
        $out += "    winget search --id $Id --exact"
        $out += "If that still fails: update 'App Installer' from the Microsoft Store,"
        $out += 'check that the PC date and time are correct, and check any proxy or'
        $out += 'firewall that inspects HTTPS.'
    } elseif ($log -match 'No packages? (were )?found|No package found') {
        $wingetBroke = $true
        $out += "winget could not find $What ($Id) in its sources."
        $out += 'Refresh the sources, then run this installer again:'
        $out += '    winget source update'
    } elseif ($script:WingetCode -eq 0 -or -not $log) {
        $out += "winget reported success, but $What is not visible in this session."
        $out += 'Open a NEW terminal and run this installer again.'
    } else {
        $wingetBroke = $true
        $out += "winget could not install $What ($Id) - the message above is winget's."
        $out += 'Refreshing the sources, then running this installer again, usually helps:'
        $out += '    winget source update'
    }
    if ($wingetBroke) {
        $out += ''
        $out += "You can also install $What by hand, then run this installer again:"
        $out += "    $Manual"
    }
    return ($out -join [Environment]::NewLine)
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
    if (-not $uv) {
        throw (Get-InstallHint 'uv' 'astral-sh.uv' 'powershell -ExecutionPolicy Bypass -c "irm https://astral.sh/uv/install.ps1 | iex"')
    }
    Ok "uv: $uv"

    Step 'Checking ffmpeg'
    $ff = Find-Ffmpeg
    if (-not $ff) { Install-WithWinget 'Gyan.FFmpeg' 'ffmpeg'; $ff = Find-Ffmpeg }
    if (-not $ff) {
        throw (Get-InstallHint 'ffmpeg' 'Gyan.FFmpeg' 'https://www.gyan.dev/ffmpeg/builds/ (unzip it, then add its bin folder to PATH)')
    }
    Ok "ffmpeg: $ff"

    # signed-in (private / members-only) downloads need a JavaScript runtime
    Step 'Checking JavaScript runtime'
    $js = (Get-Command deno, node, bun -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $js) { $js = Find-Deno }   # installed, but not on this session's PATH
    if (-not $js) {
        Install-WithWinget 'DenoLand.Deno' 'Deno'
        $js = Find-Deno   # winget's PATH change does not reach this session on its own
    }
    if ($js) { Ok "JavaScript: $js" }
    else {
        Write-Warning 'No JavaScript runtime found. Only private/members-only downloads need one.'
        (Get-InstallHint 'Deno' 'DenoLand.Deno' 'https://deno.land/#installation') -split "`r?`n" |
            ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
    }
} elseif (-not $uv) {
    throw 'uv not found (and -SkipDependencies was given).'
}

Step 'Installing ytdl (fetches Python and yt-dlp the first time, ~30 s)'
& $uv tool install --force --reinstall --quiet $Source
if ($LASTEXITCODE -ne 0) { throw "uv tool install failed (exit $LASTEXITCODE)." }
$bin = (& $uv tool dir --bin | Out-String).Trim()
if (-not $bin) { throw 'uv tool install succeeded but "uv tool dir --bin" returned nothing.' }
$exe = Join-Path $bin 'ytdl.exe'
if (-not (Test-Path $exe)) { throw "install finished but $exe is missing." }
Ok $exe

if (-not $NoPath) {
    Step 'Checking PATH'
    if (Test-OnPath $bin (Get-MachinePath)) {
        Ok "$bin is already on the system PATH"
    } elseif (Test-OnPath $bin) {
        Ok "$bin is already on PATH"
    } else {
        $parts = @((Get-UserPath) -split ';' | Where-Object { $_ }) + $bin
        Set-UserPath ($parts -join ';')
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

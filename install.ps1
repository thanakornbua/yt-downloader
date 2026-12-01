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

    Everything is written to a log file (by default
    %LOCALAPPDATA%\yt-downloader\install.log), so a failed run can be
    diagnosed from that file alone. Use -LogFile to put it elsewhere.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1 -LogFile C:\Users\me\Desktop\ytdl-install.log
#>
param(
    [switch]$NoPath,            # don't touch PATH
    [switch]$NoShortcut,        # no desktop shortcut
    [switch]$SkipDependencies,  # don't install uv/ffmpeg (they must already exist)
    [switch]$Uninstall,         # remove ytdl and the desktop shortcut
    [string]$LogFile = ''       # where to write the log (default: %LOCALAPPDATA%\yt-downloader\install.log)
)

$ErrorActionPreference = 'Stop'
$Source = $PSScriptRoot   # the folder this script is in, however it was started
$Package = 'yt-downloader'
$Shortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'YouTube Downloader.lnk'

# ---------------------------------------------------------------------- logging
$script:LogFile = if ($LogFile) { $LogFile } else { Join-Path (Join-Path $env:LOCALAPPDATA 'yt-downloader') 'install.log' }
$script:Logging = $false
try {
    $logDir = Split-Path -Parent $script:LogFile
    if ($logDir -and -not (Test-Path $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
    Set-Content -Path $script:LogFile -Value "# yt-downloader installer log" -Encoding UTF8
    $script:Logging = $true
} catch {
    Write-Warning "Could not write the log file $($script:LogFile): $($_.Exception.Message)"
}

function Write-Log([string]$Text, [string]$Color = '') {
    if ($Color) { Write-Host $Text -ForegroundColor $Color } else { Write-Host $Text }
    if ($script:Logging) {
        try { Add-Content -Path $script:LogFile -Value $Text -Encoding UTF8 }
        catch { $script:Logging = $false }   # never let logging break the install
    }
}

# A failed install must leave a usable log, including the error that stopped it.
trap {
    Write-Log "`nINSTALLER FAILED: $($_.Exception.Message)" Red
    if ($script:Logging) { Write-Log "Log file: $($script:LogFile)" Red }
    else { Write-Log 'No log file could be written.' Red }
    exit 1
}

function Step([string]$Text) { Write-Log "`n==> $Text" Cyan }
function Ok([string]$Text) { Write-Log "    $Text" Green }
function Note([string]$Text) { Write-Log "    $Text" Yellow }

Write-Log ("{0}  PowerShell {1}  {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $PSVersionTable.PSVersion, [Environment]::OSVersion.VersionString) DarkGray
Write-Log ("user: {0}  script: {1}" -f $env:USERNAME, $Source) DarkGray
Write-Log ("PATH: " + (($env:Path -split ';' | Where-Object { $_ }) -join ';')) DarkGray
if ($script:Logging) { Write-Log "Installer log: $($script:LogFile)" DarkGray }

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

# Runs a program, shows its output and puts it in the log. Native tools write to
# stderr, which Windows PowerShell turns into error records under
# $ErrorActionPreference='Stop', so the preference is relaxed while it runs.
function Invoke-Captured([scriptblock]$Command) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $lines = @(& $Command 2>&1 | ForEach-Object { "$_" }) }
    finally { $script:LastExitCode = $LASTEXITCODE; $ErrorActionPreference = $previous }
    $kept = @($lines | Where-Object { $_ -and $_.Trim() })
    foreach ($line in $kept) { Write-Log "    $line" }
    $script:LastOutput = ($kept -join "`n")
    return $script:LastExitCode
}

function Install-WithWinget([string]$Id, [string]$What) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw "winget is not available, so $What can't be installed automatically. Install $What yourself, then run this again."
    }
    Write-Log "    installing $What with winget ($Id)... (this can take a minute)"
    # winget's exit code is unreliable ("already installed" is non-zero), so the
    # caller decides by checking whether the tool actually appeared.
    $script:WingetCode = Invoke-Captured {
        winget install --id $Id --exact --silent --accept-source-agreements --accept-package-agreements
    }
    $script:WingetLog = $script:LastOutput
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
        $code = Invoke-Captured { & $uv tool uninstall $Package }
        if ($code -eq 0) { Ok 'removed ytdl' } else { Note 'ytdl was not installed as a uv tool' }
    } else {
        Note 'uv not found, so the ytdl tool could not be removed'
    }
    if (Test-Path $Shortcut) { Remove-Item -Force $Shortcut; Ok 'removed desktop shortcut' }
    Note 'uv and ffmpeg were left installed (other programs may use them).'
    Note 'Your downloads (Downloads\YouTube) were not touched.'
    Write-Log "`nLog file: $($script:LogFile)" DarkGray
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
        Write-Log 'WARNING: No JavaScript runtime found. Only private/members-only downloads need one.' Yellow
        (Get-InstallHint 'Deno' 'DenoLand.Deno' 'https://deno.land/#installation') -split "`r?`n" |
            ForEach-Object { Write-Log "    $_" Yellow }
    }
} elseif (-not $uv) {
    throw 'uv not found (and -SkipDependencies was given).'
}

Step 'Installing ytdl (fetches Python and yt-dlp the first time, ~30 s)'
$code = Invoke-Captured { & $uv tool install --force --reinstall --quiet $Source }
if ($code -ne 0) { throw "uv tool install failed (exit $code) - the messages above (and in the log) say why." }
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

Write-Log "`nDone." Green
Write-Log '  Double-click "YouTube Downloader" on the desktop, or in a new terminal:'
Write-Log '    ytdl                 step-by-step menu'
Write-Log '    ytdl "<link>"        download'
Write-Log '    ytdl --help          all options'
Write-Log '    ytdl update          newest yt-dlp'
Write-Log "`nLog file: $($script:LogFile)" DarkGray

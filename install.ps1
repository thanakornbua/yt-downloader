<#
.SYNOPSIS
    Installs yt-downloader (the `ytdl` command), which downloads from YouTube and
    Facebook, for the current Windows user.

.DESCRIPTION
    1. Installs uv and ffmpeg with winget, if they are missing.
         uv     runs the program and brings its own Python and yt-dlp
         ffmpeg joins video and audio, makes mp3s, checks finished files
    2. Installs this folder as a uv tool, which creates ytdl.exe.
    3. Makes sure the folder holding ytdl.exe is on your user PATH.
    4. Puts a "YouTube Downloader" shortcut on your desktop (opens the menu).
    5. Optionally saves a cookies.txt for videos that need a sign-in (private,
       friends-only or members-only). ytdl uses that file automatically, so the
       menu works with it too.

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
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1 -CookiesFile C:\Users\me\Downloads\cookies.txt
#>
param(
    [switch]$NoPath,            # don't touch PATH
    [switch]$NoShortcut,        # no desktop shortcut
    [switch]$SkipDependencies,  # don't install uv/ffmpeg (they must already exist)
    [switch]$Uninstall,         # remove ytdl, the shortcut and the saved cookies
    [string]$CookiesFile = '',  # cookies.txt to save for sign-in-only videos
    [switch]$NoCookies,         # don't ask for a cookies file
    [string]$LogFile = ''       # where to write the log (default: %LOCALAPPDATA%\yt-downloader\install.log)
)

$ErrorActionPreference = 'Stop'
$Source = $PSScriptRoot   # the folder this script is in, however it was started
$Package = 'yt-downloader'
$Shortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'YouTube Downloader.lnk'
$script:CookieFile = Join-Path (Join-Path $env:LOCALAPPDATA 'yt-downloader') 'cookies.txt'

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

function Ask-Yes([string]$Question) {
    return ((Read-Host "$Question (y/N)") -match '^(y|yes)$')
}

function Select-CookiesFile {
    try {
        # A real file picker is friendlier than typing a path. PowerShell 7 and
        # Windows PowerShell 5.1 both have WinForms; if the dialog can't run
        # (no GUI, wrong apartment), fall back to a typed path.
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Choose the cookies.txt file'
        $dialog.Filter = 'Cookies files (*.txt)|*.txt|All files (*.*)|*.*'
        $dialog.CheckFileExists = $true
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            return $dialog.FileName
        }
        return ''
    } catch {
        return (Read-Host '    Path to cookies.txt (Enter to skip)')
    }
}

function Protect-CookiesFile([string]$Path) {
    # Remove inherited access so other accounts on the PC can't read the
    # cookies. If the filesystem can't do it, say so but keep going.
    try {
        $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        $acl = New-Object System.Security.AccessControl.FileSecurity
        $acl.SetAccessRuleProtection($true, $false)
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $user, 'FullControl', 'Allow')
        $acl.AddAccessRule($rule)
        Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
    } catch {
        Note "could not restrict who can read $Path ($($_.Exception.Message))"
    }
}

function Save-CookiesFile([string]$Source) {
    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) {
        throw "Cookies file not found: $Source"
    }
    if ((Get-Item -LiteralPath $Source).Length -eq 0) {
        throw "Cookies file is empty: $Source"
    }
    $looksLikeCookies = Get-Content -LiteralPath $Source -TotalCount 30 -ErrorAction SilentlyContinue |
        Where-Object { $_ -match 'Netscape|HTTP Cookie File|^\S+\t' } | Select-Object -First 1
    if (-not $looksLikeCookies) {
        Note "warning: $Source does not look like a cookies.txt export (continuing anyway)"
    }
    $dir = Split-Path -Parent $script:CookieFile
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $resolved = (Resolve-Path -LiteralPath $Source).Path
    if ($resolved -ne $script:CookieFile) {
        Copy-Item -LiteralPath $resolved -Destination $script:CookieFile -Force
    }
    Protect-CookiesFile $script:CookieFile
    Ok "saved cookies: $($script:CookieFile)"
    Note 'used automatically only when a video needs a sign-in'
    Note 'treat it like a password: anyone with it can use that account'
}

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
    # Tools installed after this terminal opened are on the registry PATH but not
    # in $env:Path. Merge rather than replace, so a PATH the user set for this
    # window is never thrown away.
    $parts = @($env:Path -split ';' | Where-Object { $_ })
    foreach ($entry in @((Get-MachinePath) -split ';') + @((Get-UserPath) -split ';')) {
        if (-not $entry) { continue }
        if ($parts -notcontains $entry) { $parts += $entry }
    }
    $env:Path = $parts -join ';'
}

function Find-Exe([string]$Name, [string[]]$Extra) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in $Extra) { if ($p -and (Test-Path $p)) { return $p } }
    return $null
}
function Find-Uv {
    $script:UvSearched = @()
    $cmd = Get-Command uv -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }            # on this window's PATH
    $script:UvSearched += 'PATH'
    # other ways people end up with uv: the astral installer, cargo, scoop, choco, pip
    foreach ($p in "$HOME\.local\bin\uv.exe", "$HOME\.cargo\bin\uv.exe",
                     "$HOME\scoop\shims\uv.exe", "$env:ProgramData\chocolatey\bin\uv.exe") {
        if (-not $p) { continue }
        $script:UvSearched += $p
        if (Test-Path $p) { return $p }
    }
    foreach ($root in "$env:APPDATA\Python", "$env:LOCALAPPDATA\Programs\Python") {
        if (-not (Test-Path $root)) { continue }
        $script:UvSearched += (Join-Path $root '*\Scripts\uv.exe')
        $exe = Get-ChildItem $root -Recurse -Depth 3 -Filter uv.exe -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($exe) { return $exe.FullName }
    }
    $script:UvSearched += 'the winget package folder'
    return (Find-WingetExe 'uv.exe')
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

# Runs a program, shows its output as it arrives and puts it in the log. Native
# tools write to stderr, which Windows PowerShell turns into error records under
# $ErrorActionPreference='Stop', so the preference is relaxed while it runs.
function Invoke-Captured([scriptblock]$Command) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $Command 2>&1 | ForEach-Object {
            $line = "$_"
            if ($line.Trim()) { Write-Log "    $line" }
            $line
        })
    } finally { $script:LastExitCode = $LASTEXITCODE; $ErrorActionPreference = $previous }
    $script:LastOutput = (@($lines | Where-Object { $_ -and $_.Trim() }) -join "`n")
    return $script:LastExitCode
}

# Like Invoke-Captured, but for programs that can take minutes and print nothing
# for long stretches (winget). It runs through cmd so the output lands in a file
# that can be polled, which means the lines still appear as they arrive, a
# reminder is printed every so often, and a run that goes silent for too long is
# stopped instead of leaving the user staring at a frozen window.
function Invoke-WithProgress([string]$FilePath, [string[]]$Arguments, [string]$What = 'this step', [int]$StallSeconds = 600) {
    $outFile = Join-Path ([IO.Path]::GetTempPath()) "ytdl-$PID-out.txt"
    Remove-Item $outFile -Force -ErrorAction SilentlyContinue
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $env:ComSpec
    $startInfo.Arguments = '/c ""{0}" {1} > "{2}" 2>&1"' -f $FilePath, ($Arguments -join ' '), $outFile
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    try { $process = [System.Diagnostics.Process]::Start($startInfo) }
    catch { return (Invoke-Captured { & $FilePath @Arguments }) }   # do not fail because of this nicer path

    $started = Get-Date
    $lastBeat = $started
    $lastOutput = $started
    $shown = 0
    while (-not $process.HasExited) {
        Start-Sleep -Milliseconds 500
        if (Test-Path $outFile) {
            try { $lines = @(Get-Content $outFile -ErrorAction SilentlyContinue) } catch { $lines = @() }
            for ($i = $shown; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -and $lines[$i].Trim()) { Write-Log "    $($lines[$i])" }
            }
            if ($lines.Count -gt $shown) { $shown = $lines.Count; $lastOutput = Get-Date }
        }
        $now = Get-Date
        if (($now - $lastOutput).TotalSeconds -ge $StallSeconds) {
            $previous = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            # cmd owns the real program, so take the whole tree down (/T), then the
            # wrapper itself in case taskkill is not allowed to
            try { & taskkill.exe /T /F /PID $process.Id 2>&1 | Out-Null } catch { }
            finally { $ErrorActionPreference = $previous }
            try { if (-not $process.HasExited) { $process.Kill() } } catch { }
            Remove-Item $outFile -Force -ErrorAction SilentlyContinue
            throw ("$What said nothing for $([int]($StallSeconds / 60)) minutes, so it was stopped (it looked stuck). If this was winget, run 'winget source reset --force' and try again; the log has what it did print.")
        }
        if (($now - $lastBeat).TotalSeconds -ge 15) {
            Write-Log ("    ... {0} is still running ({1:N0} s)" -f $What, ($now - $started).TotalSeconds) DarkGray
            $lastBeat = $now
        }
    }
    $process.WaitForExit()
    $text = ''
    if (Test-Path $outFile) {
        try { $text = [string](Get-Content $outFile -Raw) } catch { }
        $lines = @($text -split "`r?`n")
        for ($i = $shown; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -and $lines[$i].Trim()) { Write-Log "    $($lines[$i])" }
        }
        Remove-Item $outFile -Force -ErrorAction SilentlyContinue
    }
    $script:LastOutput = ([string]$text).Trim()
    $script:LastExitCode = $process.ExitCode
    return $process.ExitCode
}

function Install-WithWinget([string]$Id, [string]$What) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw "winget is not available, so $What can't be installed automatically. Install $What yourself, then run this again."
    }
    Write-Log "    installing $What with winget ($Id)... (this can take a few minutes; press Ctrl+C to stop)"
    # winget's exit code is unreliable ("already installed" is non-zero), so the
    # caller decides by checking whether the tool actually appeared.
    $script:WingetCode = Invoke-WithProgress -FilePath (Get-Command winget).Source -What "winget install $What" `
        -Arguments @('install', '--id', $Id, '--exact', '--silent', '--accept-source-agreements', '--accept-package-agreements')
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
    } elseif ($script:WingetCode -eq 0 -or -not $log -or $log -match 'already installed|Successfully installed|No applicable update') {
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

$script:LastOutput = ''
# A uv installed after this window opened is on the registry PATH, not in this
# process's PATH, so refresh before deciding that it is missing.
Update-SessionPath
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
    if (Test-Path -LiteralPath $Shortcut) {
        try { Remove-Item -LiteralPath $Shortcut -Force -ErrorAction Stop; Ok 'removed desktop shortcut' }
        catch { Note "could not remove the desktop shortcut ($($_.Exception.Message)); delete it yourself" }
    }
    if (Test-Path -LiteralPath $script:CookieFile) {
        try { Remove-Item -LiteralPath $script:CookieFile -Force -ErrorAction Stop; Ok 'removed saved cookies file' }
        catch { Note "could not remove the saved cookies file ($($_.Exception.Message)); delete it yourself: $($script:CookieFile)" }
    }
    Note 'uv and ffmpeg were left installed (other programs may use them).'
    Note 'Your downloads (Downloads\YouTube and Downloads\Facebook) were not touched.'
    Write-Log "`nLog file: $($script:LogFile)" DarkGray
    exit 0
}

# ---------------------------------------------------------------------- install
foreach ($f in 'ytdl.py', 'pyproject.toml') {
    if (-not (Test-Path (Join-Path $Source $f))) { throw "$f is missing next to install.ps1 - run this from the project folder." }
}
if ($NoCookies -and $CookiesFile) { throw 'Use -CookiesFile <path> or -NoCookies, not both.' }
if ($CookiesFile -and -not (Test-Path -LiteralPath $CookiesFile -PathType Leaf)) {
    throw "Cookies file not found: $CookiesFile"
}

if (-not $SkipDependencies) {
    Step 'Checking uv'
    if (-not $uv) { Install-WithWinget 'astral-sh.uv' 'uv'; $uv = Find-Uv }
    if (-not $uv) {
        Write-Log ("    uv was looked for in: " + ($script:UvSearched -join '; ')) DarkGray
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

    # signed-in YouTube (private / members-only) downloads need a JavaScript runtime
    Step 'Checking JavaScript runtime'
    $js = (Get-Command deno, node, bun -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $js) { $js = Find-Deno }   # installed, but not on this session's PATH
    if (-not $js) {
        Install-WithWinget 'DenoLand.Deno' 'Deno'
        $js = Find-Deno   # winget's PATH change does not reach this session on its own
    }
    if ($js) { Ok "JavaScript: $js" }
    else {
        Write-Log 'WARNING: No JavaScript runtime found. Only signed-in YouTube downloads need one.' Yellow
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

# -------------------------------------------------------------------- cookies
Step 'Cookies for videos that need a sign-in (optional)'
$canPrompt = $false
try { $canPrompt = -not [Console]::IsInputRedirected -and [Environment]::UserInteractive } catch { }
if ($CookiesFile) {
    Save-CookiesFile $CookiesFile
} elseif ($NoCookies) {
    Note 'skipped (-NoCookies)'
} elseif (-not $canPrompt) {
    Note 'skipped (no prompt in this non-interactive run); use -CookiesFile <path> to save one'
} else {
    if (Test-Path -LiteralPath $script:CookieFile) {
        Note "a cookies file is already saved: $($script:CookieFile)"
    }
    Note 'export one from your browser with a "Get cookies.txt" extension first'
    if (Ask-Yes 'Save a cookies.txt file for private YouTube/Facebook videos?') {
        $picked = Select-CookiesFile
        if ($picked) { Save-CookiesFile $picked } else { Note 'no cookies file saved' }
    } elseif (Test-Path -LiteralPath $script:CookieFile) {
        Note 'keeping the existing cookies file'
    } else {
        Note 'no cookies file saved'
    }
}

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
    $lnk.Description = 'Download YouTube and Facebook videos, audio and livestreams'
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
Write-Log '    ytdl --cookies <file>  use a different cookies file for one run'
if (Test-Path -LiteralPath $script:CookieFile) {
    Write-Log "  Saved cookies: $($script:CookieFile)  (update any time: ytdl cookies <file>)" DarkGray
}
Write-Log "`nLog file: $($script:LogFile)" DarkGray

# yt-downloader

A fast YouTube and Facebook downloader for Windows: videos, whole playlists,
audio-only mp3s, livestream recordings, and private or members-only videos you
can watch while signed in. It is a small wrapper around
[yt-dlp](https://github.com/yt-dlp/yt-dlp) with settings tuned for speed and a
check that every file came out complete.

Facebook videos, Reels, Watch links, `fb.watch` and share links work too, using
your browser's Facebook sign-in or a Facebook `cookies.txt` when the video isn't
public.

Use it for videos you own or have permission to download. Downloading other
people's videos can break the site's Terms of Service.

## What it does

- **Fast.** On YouTube, each video is fetched in chunks over 8 connections, and up
  to 4 videos download at once. A 2-hour 1080p video takes about 12 seconds in
  total on a fast connection (plain yt-dlp: about a minute, because YouTube
  throttles single connections).
- **Checks every file.** After a download, ffprobe confirms that every audio and video
  track is readable and as long as the site says the video is. A broken file is deleted,
  retried once, and reported as `FAILED` instead of `done`.
- **Livestreams.** It records until the stream ends, you press Ctrl+C, or a time limit
  you set, and can also record from the start of the stream.
- **Private, friends-only, members-only and age-restricted videos.** It uses your YouTube
  or Facebook sign-in from your browser, or from a `cookies.txt` file.
- **Facebook.** Public videos, Reels, Watch links, `fb.watch` and `share/v` links
  download like any other video. A private or friends-only video uses the Facebook
  sign-in you already have in a browser, or a Facebook cookies file.
- **Menu or command line.** Double-click for a menu that asks as little as possible, or
  type `ytdl <link>`.

### Detected for you

| What | How it's handled |
|---|---|
| Livestream | Recorded instead of downloaded; the menu asks only the live questions |
| Scheduled stream that hasn't started | Waited for, then recorded |
| Video that needs a sign-in (private, friends-only, members-only, age-restricted) | The cookies file saved by the installer is tried first, then your browsers' YouTube or Facebook sign-in is tried in turn: Firefox, Edge, Chrome, Brave, Opera, Vivaldi, Chromium. In the menu you can paste a cookies.txt path instead. It says which one worked, and that sign-in is used for the rest of the run. This happens only when a video needs it. |
| YouTube Music link | Saved as mp3 (`--video` for the video) |
| Video link that is also in a playlist (`watch?v=…&list=…`) | Just that video. The menu asks and shows the playlist's size; on the command line use `--playlist` for all of it. (Plain yt-dlp would fetch the whole playlist.) |
| Facebook video, Reel, Watch, `fb.watch` or `share/v` link | Downloaded as a normal video; yt-dlp follows the redirect to the real video page. If the video needs your account, your browser's Facebook sign-in is tried. |
| A link you copied | The menu offers it: press Enter to use it |

Quality (best), file type (.mkv) and folder are preferences, so they have defaults
that you can change. The default folder follows the link: `Downloads\YouTube` for
YouTube links and `Downloads\Facebook` for Facebook links (`Downloads\Video` when
you give links from both sites in one run).

## Install

You need Windows 10 or 11 with `winget` (built in on current Windows). Nothing needs
administrator rights.

1. Get the files: `git clone https://github.com/thanakornbua/yt-downloader`, or
   download the ZIP from GitHub and unzip it.
2. In that folder, run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File install.ps1
   ```

The installer:

| Step | What happens |
|---|---|
| uv | Installed with winget if missing. uv runs the program and brings its own Python and yt-dlp, so you don't need to install Python. |
| ffmpeg | Installed with winget if missing. It joins video and audio, makes mp3s, and checks finished files. |
| JavaScript runtime | Deno is installed with winget if none of Node.js, Deno or Bun is found. YouTube requires it for signed-in (private, members-only) downloads. |
| `ytdl` command | `uv tool install` turns this folder into `ytdl.exe` (in `%USERPROFILE%\.local\bin`). Python and yt-dlp are fetched now (about 30 s). |
| PATH | That folder is added to your user PATH if needed, so `ytdl` works in any **new** terminal. |
| Shortcut | A **YouTube Downloader** shortcut on your desktop opens the menu. |
| Cookies (optional) | After installing, it asks whether to save a `cookies.txt`, and opens a file picker if you say yes. The file is copied to `%LOCALAPPDATA%\yt-downloader\cookies.txt`, protected so only your Windows account can read it (it warns if that isn't possible), and `ytdl` uses it automatically only when a video needs a sign-in. |
| Log | Everything the installer does, including winget's and uv's own messages, is written to `%LOCALAPPDATA%\yt-downloader\install.log`. |

Run the installer again after changing or pulling new files, to update the installed
copy. Options: `-NoPath`, `-NoShortcut`, `-SkipDependencies`, `-LogFile <path>`,
`-CookiesFile <path>` (save that cookies.txt without asking), `-NoCookies` (skip the
cookies question). When the installer runs without a terminal (input redirected), it
skips the question automatically; pass `-CookiesFile` to save one.

If an install fails, the last lines of the log say why. To get help, send that file
(`%LOCALAPPDATA%\yt-downloader\install.log`); it is plain text and stays on your PC.
It does contain your user name, PATH and the tool versions, so glance at it before
sharing. The installer never writes the contents of a cookies file to the log.

To uninstall: `powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall`. This
removes `ytdl`, the desktop shortcut and the saved cookies file. It keeps uv, ffmpeg,
the PATH entry (other uv tools share that folder) and your downloads.

## Easy mode: the menu

Copy a YouTube or Facebook link, then double-click **YouTube Downloader** on the
desktop (or type `ytdl` in a terminal). Usually you press Enter twice and it
downloads:

```
  Copied link: https://www.youtube.com/watch?v=dQw4w9WgXcQ
Link(s) - press Enter to use the copied link:
Looking up...
  video (0:03:33): Rick Astley - Never Gonna Give You Up
1 video, 2 audio only (mp3)? [1]
Change quality, file type or folder? (y/N)
```

It asks more only when it matters:
- **Video that needs a sign-in:** it shows a `Cookies.txt path` prompt. Paste an
  exported cookies.txt to use that file for this run, or press Enter to use the saved
  file / your browsers. It offers to save the pasted file for future runs.
- **Livestream:** for how many minutes to record (Enter = until it ends), and whether to
  start from the beginning.
- **Video that is also in a playlist:** just the video, or the whole playlist (it shows
  how many videos).
- **"Change quality, file type or folder?"** answered `y`: maximum quality, .mp4
  instead of .mkv, and the folder.

You can also paste or type several links, separated by spaces. When it finishes, it
offers to open the folder and to download something else. If you type something that
isn't a number where a number is needed, it asks again.

The menu keeps YouTube and Facebook links apart for you: with only Facebook links the
"Save to" default is `Downloads\Facebook`, and with a mix it is `Downloads\Video`.

If you saved a cookies file during install, nothing extra to do: the menu uses it
automatically when a video needs a sign-in, before trying your browsers. You can also
paste a different cookies.txt at the prompt; it is used for that run and the menu offers
to save it for next time.

## Command line

```powershell
ytdl "https://www.youtube.com/watch?v=VIDEO_ID"
ytdl "https://www.facebook.com/reel/VIDEO_ID"
```

Without installing, you can also run the script directly from the project folder:
`uv run ytdl.py <link>`.

| Goal | Command |
|---|---|
| Best quality video (.mkv) | `ytdl <link>` |
| Facebook video, Reel, `fb.watch` or share link | `ytdl <link>` |
| Private or friends-only Facebook video | `ytdl --browser firefox <link>` (or `--cookies facebook-cookies.txt`) |
| Video as .mp4 | `ytdl --mp4 <link>` |
| At most 720p | `ytdl -q 720 <link>` |
| Audio only, mp3 | `ytdl -a <link>` (automatic for music.youtube.com) |
| Video from a YouTube Music link | `ytdl --video <music link>` |
| Whole playlist or channel | `ytdl <playlist link>` |
| Whole playlist from a `watch?v=…&list=…` link | `ytdl --playlist <link>` |
| Several links | `ytdl <link1> <link2> <link3>` |
| Choose the folder | `ytdl -o D:\Videos <link>` |
| More videos at once | `ytdl -j 8 <playlist link>` (default 4) |
| More connections per video | `ytdl -n 16 <link>` (default 8; more rarely helps) |
| Show the saved cookies file | `ytdl cookies` |
| Save or replace the saved cookies file | `ytdl cookies cookies.txt` (no reinstall) |
| Remove the saved cookies file | `ytdl cookies --clear` |
| See every option | `ytdl --help` |
| Update yt-dlp | `ytdl update` |

`ytdl update` refreshes yt-dlp only. It does not update this app's code or your
cookies; use `ytdl cookies cookies.txt` for cookies, and re-run the installer to
update the app.

Put links in quotes. Playlist and Facebook watch links can contain `&`, which
PowerShell treats as an operator if the link isn't quoted.

**Why .mkv by default?** Joining video and audio into .mp4 is slow for long videos
(14 s vs 2.7 s for a 2-hour video). .mkv plays in VLC and in Windows Media Player.
Use `--mp4` for phones, iPads and most video editors.

## Livestreams

The script detects YouTube live links on its own. A live link in a list with normal
videos is recorded while the others download in the background.

| Goal | Command |
|---|---|
| Record from now until it ends, or until you press Ctrl+C | `ytdl <live link>` |
| Stop after 4 hours (240 minutes) | `ytdl -t 240 <live link>` |
| Record from the beginning of the stream | `ytdl --from-start <live link>` |

- **Scheduled streams are waited for.** Give the link before the stream starts: it
  checks again every 15 s to 5 min and starts recording when it goes live. Ctrl+C
  cancels the wait.
- **Ctrl+C keeps the recording.** It stops cleanly and saves a playable file.
- **`--from-start`** first catches up on what was already streamed (about 16× real time
  in testing), then continues live. On a 24/7 stream "the start" means the last 120
  hours, which YouTube keeps, so pair it with `-t`. In this mode `-t` counts minutes of
  recording, not minutes of video, and stopping takes 10–20 s to finish up.
- **Already over?** A finished stream becomes a normal video. Downloading it afterwards
  is much faster than recording live (minutes instead of hours).
- **Keep the PC awake.** Set Windows sleep to "Never" while recording, or a long stream
  will be cut off.

### What a recording costs (measured at 1080p)

| | Record from now | `--from-start` |
|---|---|---|
| Memory | about 110 MB, flat | about 650 MB on a 24/7 stream, creeping up about 1.5 MB per minute |
| Disk per hour | about 0.5 GB for a calm stream, about 2 GB for normal 1080p, up to about 4 GB for fast 1080p60 | the same |
| CPU | close to none (the stream is saved as is, not re-encoded) | the same |

A 4-hour recording therefore needs roughly 2–16 GB of free disk, depending on the stream.

## Private, members-only and friends-only videos

Usually nothing to do: be signed in to YouTube or Facebook in a browser on this PC.
When a video needs a sign-in, the script tries the cookies file saved by the installer
first, then your browsers' sign-in, and tells you which one it used. Public videos are
looked up without your sign-in first.

To choose yourself:

```powershell
ytdl --browser firefox <link>
```

- **Saved by the installer.** If you answered yes to the installer's cookies question
  (or passed `-CookiesFile`), that file is at
  `%LOCALAPPDATA%\yt-downloader\cookies.txt` and is used automatically. In the menu, a
  sign-in prompt lets you paste a different cookies.txt path for that run; it offers to
  save it for next time. To replace the saved file directly, export fresh cookies and run
  `ytdl cookies cookies.txt` - no reinstall needed. `ytdl cookies` shows the path and
  sites, and `ytdl cookies --clear` removes it. It is only tried when a video needs a
  sign-in, so public downloads stay cookie-free.
- **Firefox works best.** Recent Chrome and Edge versions encrypt their cookies in a way
  yt-dlp often can't read on Windows, so the automatic search may skip them. If you use
  them, close the browser completely first and try `--browser chrome` / `--browser edge`.
  If that fails, use a cookies file.
- **Cookies belong to one site.** A YouTube cookies file can't open a private Facebook
  video, and a Facebook one can't open a private YouTube video. Use the browser, or the
  cookies file, that is signed in to the site the video is on. (A file exported with
  *all* cookies can contain both.)
- **Cookies file for one run:** sign in to YouTube or Facebook, export cookies with a
  "Get cookies.txt" browser extension, then run `ytdl --cookies cookies.txt <link>`.
  yt-dlp refreshes that file after each run; an explicit `--cookies` or `--browser`
  takes priority over the installer's saved file. If one run contains links from both
  sites and both need a sign-in, use `--browser` instead (a browser can be signed in to
  both), or run the sites separately with their own cookies file.
- **Private Facebook videos also need to be shared with you.** A friends-only video opens
  only for the account that is friends with the poster; being logged in isn't enough.
- **Treat cookies like a password.** Anyone with your cookies can use your Google or
  Facebook account. Never share the file or commit it (`.gitignore` already excludes
  `cookies*.txt`). The installer restricts the saved file to your Windows account, and
  warns if Windows does not allow that.

## Troubleshooting

| Problem | Fix |
|---|---|
| Downloads suddenly fail, or `Sign in to confirm you're not a bot` | Run `ytdl update`. YouTube changes often and yt-dlp follows quickly. |
| `Could not read: <link>` with "This video is unavailable" | The link is wrong, or the video was removed. |
| Facebook link plays in your browser, but `ytdl` says "No video found" | It isn't public. Use the browser you are signed in to Facebook with: `ytdl --browser firefox <link>`, or a Facebook cookies file. |
| "No sign-in worked" | Sign in to the site (YouTube or Facebook) in Firefox (most reliable) and try again, or use `--cookies cookies.txt` exported from that site. |
| Saved cookies stop working after a few weeks | Cookies expire. Export fresh ones and run `ytdl cookies cookies.txt`. |
| `FAILED` after a download | The file was incomplete twice (usually a bad connection). Run the same command again: unfinished parts resume. |
| `Requested format is not available` or `No supported JavaScript runtime` (usually with a YouTube sign-in) | Signed-in YouTube downloads need a JavaScript runtime: Node.js, Deno or Bun. The installer adds Deno if none is found; otherwise `winget install DenoLand.Deno`, then open a new terminal. |
| `ytdl` is not recognised | Open a **new** terminal after installing (PATH changes don't reach terminals that were already open). |
| The installer fails, or you want help | Read the end of `%LOCALAPPDATA%\yt-downloader\install.log` - it has the exact error. Send that file when asking for help. |
| The installer sits at `installing ... with winget` | winget's own output appears as it arrives, with a "still running" note every 15 s. If winget says nothing for 10 minutes it is stopped and reported (that is winget hanging - usually the damaged-source error below). |
| The installer says `winget itself is broken` / `0x8a15000f` / `Data required by the source is missing` | winget's own package sources are damaged, so it cannot install uv or ffmpeg. Repair it, then run the installer again: `winget source reset --force`, then `winget source update`, then `winget search --id astral-sh.uv --exact` (that should list uv). If it still fails, update **App Installer** from the Microsoft Store. |
| Download is slow | YouTube sometimes throttles one video. Try again later, or use `-n 16`. |

## Running on a server (VPS)

Not recommended. YouTube blocks most data-centre IP addresses with a "sign in to
confirm you're not a bot" check, even for public videos. Every download from a server
would need your account's cookies, Google may flag the account, and recordings stop
when the cookies expire. If you must, use a separate YouTube account just for this.

## How it works

Everything is in one Python file, `ytdl.py`. It works two ways:

- **Installed:** `pyproject.toml` declares the `ytdl` command, and `uv tool install`
  builds a real `ytdl.exe` from it. A real exe matters: a `.cmd` or `.bat` launcher would
  cut links at `&`, because cmd.exe treats it as a command separator.
- **Not installed:** the dependency is also declared at the top of the file
  ([PEP 723](https://peps.python.org/pep-0723/)), so `uv run ytdl.py` works from a plain
  copy of the folder.

For YouTube, the speed comes from three yt-dlp settings: `youtube:formats=dashy`
(split each stream into chunks), `concurrent_fragment_downloads=8`, and a thread pool
for several videos. Livestreams are recorded in the main thread, so Ctrl+C reaches
yt-dlp, which then stops ffmpeg cleanly.

The menu recognises YouTube and Facebook links (`SITES` in `ytdl.py`), passes
`fb.watch` and `share/v` links to yt-dlp unchanged (it follows their redirect to the
video), and picks the default download folder from the site. `--browser` and
`--cookies` pass cookies to every site, so the same sign-in options work for private
Facebook videos. A cookies file saved by the installer is tried first when a video
needs a sign-in; an explicit `--browser` or `--cookies` takes priority over it.
`ytdl cookies` shows or replaces that file, and `ytdl cookies --clear` removes it.

| File | What it is |
|---|---|
| `ytdl.py` | the downloader, the menu and `ytdl update` |
| `pyproject.toml` | package definition that creates the `ytdl` command |
| `install.ps1` | installer and uninstaller |

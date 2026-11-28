# yt-downloader

A fast YouTube downloader for Windows: videos, whole playlists, audio-only mp3s,
livestream recordings, and private or members-only videos you can watch while
signed in. It is a small wrapper around [yt-dlp](https://github.com/yt-dlp/yt-dlp)
with settings tuned for speed and a check that every file came out complete.

Use it for videos you own or have permission to download. Downloading other
people's videos can break YouTube's Terms of Service.

## What it does

- **Fast.** Each video is fetched in chunks over 8 connections, and up to 4 videos
  download at once. A 2-hour 1080p video takes about 12 seconds in total on a fast
  connection (plain yt-dlp: about a minute, because YouTube throttles single
  connections).
- **Checks every file.** After a download, ffprobe confirms that every audio and video
  track is readable and as long as YouTube says the video is. A broken file is deleted,
  retried once, and reported as `FAILED` instead of `done`.
- **Livestreams.** It detects live links by itself and records until the stream ends,
  you press Ctrl+C, or a time limit you set. It can also record from the start of the
  stream, or wait for a scheduled stream to begin.
- **Private and members-only videos.** It uses your YouTube sign-in from your browser,
  or from a `cookies.txt` file.
- **Menu or command line.** Double-click for a step-by-step menu, or type `ytdl <link>`.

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
| `ytdl` command | `uv tool install` turns this folder into `ytdl.exe` (in `%USERPROFILE%\.local\bin`). Python and yt-dlp are fetched now (about 30 s). |
| PATH | That folder is added to your user PATH if needed, so `ytdl` works in any **new** terminal. |
| Shortcut | A **YouTube Downloader** shortcut on your desktop opens the menu. |

Run the installer again after changing or pulling new files, to update the installed
copy. Options: `-NoPath`, `-NoShortcut`, `-SkipDependencies`.

To uninstall: `powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall`. This
removes `ytdl` and the desktop shortcut. It keeps uv, ffmpeg, the PATH entry (other uv
tools share that folder) and your downloads.

## Easy mode: the menu

Double-click **YouTube Downloader** on the desktop, or type `ytdl` in a terminal.
It asks, one step at a time:

1. the link (or several, separated by spaces),
2. what you want: best video, video up to a chosen quality, mp3, or a livestream recording,
3. for livestreams: how long to record, from the start or from now, and whether to wait
   for a stream that hasn't started,
4. whether you want .mp4 instead of .mkv,
5. whether it's private (and which browser you're signed in with),
6. where to save (default `Downloads\YouTube`).

When it finishes, it offers to open the folder and to download something else. If you
type something that isn't a number where a number is needed, it asks again.

## Command line

```powershell
ytdl "https://www.youtube.com/watch?v=VIDEO_ID"
```

Without installing, you can also run the script directly from the project folder:
`uv run ytdl.py <link>`.

| Goal | Command |
|---|---|
| Best quality video (.mkv) | `ytdl <link>` |
| Video as .mp4 | `ytdl --mp4 <link>` |
| At most 720p | `ytdl -q 720 <link>` |
| Audio only, mp3 | `ytdl -a <link>` |
| Whole playlist or channel | `ytdl <playlist link>` |
| Several links | `ytdl <link1> <link2> <link3>` |
| Choose the folder | `ytdl -o D:\Videos <link>` |
| More videos at once | `ytdl -j 8 <playlist link>` (default 4) |
| More connections per video | `ytdl -n 16 <link>` (default 8; more rarely helps) |
| See every option | `ytdl --help` |
| Update yt-dlp | `ytdl update` |

Put links in quotes. Playlist links often contain `&` (`watch?v=…&list=…`), which
PowerShell treats as an operator if the link isn't quoted.

**Why .mkv by default?** Joining video and audio into .mp4 is slow for long videos
(14 s vs 2.7 s for a 2-hour video). .mkv plays in VLC and in Windows Media Player.
Use `--mp4` for phones, iPads and most video editors.

## Livestreams

The script detects live links on its own. A live link in a list with normal videos is
recorded while the others download in the background.

| Goal | Command |
|---|---|
| Record from now until it ends, or until you press Ctrl+C | `ytdl <live link>` |
| Stop after 4 hours (240 minutes) | `ytdl -t 240 <live link>` |
| Record from the beginning of the stream | `ytdl --from-start <live link>` |
| Wait for a scheduled stream, then record | `ytdl --wait <live link>` |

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

## Private and members-only videos

The script borrows your YouTube sign-in from your browser:

```powershell
ytdl --browser firefox <link>
```

- **Firefox works best.** Recent Chrome and Edge versions encrypt their cookies in a way
  yt-dlp often can't read on Windows. If you use them, close the browser completely first
  and try `--browser chrome` / `--browser edge`. If that fails, use a cookies file.
- **Cookies file:** sign in to YouTube, export cookies with a "Get cookies.txt" browser
  extension, then run `ytdl --cookies cookies.txt <link>`. yt-dlp refreshes that file
  after each run.
- **Treat cookies like a password.** Anyone with your cookies can use your Google
  account. Never share the file or commit it (`.gitignore` already excludes
  `cookies*.txt`).

## Troubleshooting

| Problem | Fix |
|---|---|
| Downloads suddenly fail, or `Sign in to confirm you're not a bot` | Run `ytdl update`. YouTube changes often and yt-dlp follows quickly. |
| `Could not read: <link>` | The link is wrong, or the video is private: add `--browser firefox`. |
| `FAILED` after a download | The file was incomplete twice (usually a bad connection). Run the same command again: unfinished parts resume. |
| `WARNING: No supported JavaScript runtime could be found` | Harmless for most videos. If some formats are missing, install Deno: `winget install DenoLand.Deno`. (Everything here was tested without it.) |
| `ytdl` is not recognised | Open a **new** terminal after installing (PATH changes don't reach terminals that were already open). |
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

The speed comes from three yt-dlp settings: `youtube:formats=dashy` (split each stream
into chunks), `concurrent_fragment_downloads=8`, and a thread pool for several videos.
Livestreams are recorded in the main thread, so Ctrl+C reaches yt-dlp, which then stops
ffmpeg cleanly.

| File | What it is |
|---|---|
| `ytdl.py` | the downloader, the menu and `ytdl update` |
| `pyproject.toml` | package definition that creates the `ytdl` command |
| `install.ps1` | installer and uninstaller |

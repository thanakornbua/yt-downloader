# /// script
# requires-python = ">=3.10"
# dependencies = ["yt-dlp"]
# ///
"""Fast YouTube downloader (wraps yt-dlp).

Installed (see install.ps1) it is the `ytdl` command; without installing,
run it as `uv run ytdl.py ...`.

Usage:
    ytdl                            step-by-step menu
    ytdl URL [URL ...]              best video+audio as .mkv (fastest)
    ytdl --mp4 URL                  save as .mp4 instead (slower to finish)
    ytdl -a URL                     audio only as .mp3
    ytdl -q 720 URL                 cap resolution at 720p
    ytdl -o D:\\Videos URL           choose output folder
    ytdl -j 6 PLAYLIST_URL          6 videos at once (default 4)
    ytdl -n 16 URL                  connections per video (default 8)
    ytdl update                     fetch the newest yt-dlp

Livestreams (detected automatically; recorded until the stream ends or Ctrl+C):
    ytdl LIVE_URL                   record from now
    ytdl -t 30 LIVE_URL             stop after 30 minutes
    ytdl --from-start LIVE_URL      record from the start of the stream
                                    (24/7 streams: YouTube keeps the last 120 h)
    ytdl --wait LIVE_URL            wait for a scheduled stream to begin

Private / members-only videos you can watch while signed in:
    ytdl --browser firefox URL      use your browser's YouTube sign-in
    ytdl --cookies cookies.txt URL

Speed: each video is split into chunks fetched over several connections,
and playlists / multiple URLs download several videos at the same time.
"""
import _thread
import argparse
import json
import os
import shutil
import subprocess
import sys
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

import yt_dlp

LIVE = ("is_live", "is_upcoming")


def expand(urls: list[str], base: dict) -> list[tuple[str, bool]]:
    """Turn playlist URLs into individual video URLs, each marked live or not."""
    out = []
    with yt_dlp.YoutubeDL({**base, "extract_flat": "in_playlist", "quiet": True,
                           "ignoreerrors": True}) as ydl:
        for url in urls:
            info = ydl.extract_info(url, download=False)
            if not info:
                print(f"Could not read: {url}", file=sys.stderr)
                continue
            entries = info.get("entries")
            if entries is None:
                out.append((url, info.get("live_status") in LIVE))
            else:
                for e in entries:
                    if e and (e.get("url") or e.get("id")):
                        out.append((e.get("url") or f"https://www.youtube.com/watch?v={e['id']}",
                                    e.get("live_status") in LIVE))
    return out


def _seconds(s) -> float | None:
    """Parse ffprobe durations: '7273.16' or mkv tag '02:01:13.161000000'."""
    try:
        if ":" in str(s):
            h, m, sec = str(s).split(":")
            return int(h) * 3600 + int(m) * 60 + float(sec)
        return float(s)
    except (TypeError, ValueError):
        return None


def check_complete(path: Path, expected: float | None) -> str | None:
    """Return a problem description, or None if the file looks complete.

    Every audio/video track must be readable and (when YouTube reports the
    length) last as long as the video, within 3 seconds.
    """
    if not path.exists() or path.stat().st_size == 0:
        return "file missing or empty"
    try:
        r = subprocess.run(
            ["ffprobe", "-v", "error", "-of", "json", "-show_entries",
             "format=duration:stream=codec_type,duration:stream_tags=DURATION",
             str(path)],
            capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"could not check file ({e})"
    if r.returncode != 0:
        return "file is unreadable: " + r.stderr.strip()[:200]
    data = json.loads(r.stdout or "{}")
    streams = [s for s in data.get("streams", [])
               if s.get("codec_type") in ("audio", "video")]
    if not streams:
        return "no audio or video in file"
    if expected:
        fmt = _seconds(data.get("format", {}).get("duration"))
        for s in streams:
            d = _seconds(s.get("duration")) or _seconds(s.get("tags", {}).get("DURATION")) or fmt
            if d is None or d < expected - 3:
                got = "unknown" if d is None else f"{d:.0f}s"
                return f"{s['codec_type']} track is {got}, expected {expected:.0f}s"
    return None


DEFAULT_OUT = Path.home() / "Downloads" / "YouTube"


def find_ffmpeg() -> bool:
    """Make sure ffmpeg/ffprobe are on PATH. winget installs ffmpeg, but a
    terminal (or shortcut) started before that doesn't see it yet."""
    if shutil.which("ffmpeg") and shutil.which("ffprobe"):
        return True
    pkgs = Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "WinGet" / "Packages"
    for exe in pkgs.glob("*FFmpeg*/**/bin/ffmpeg.exe"):
        os.environ["PATH"] = str(exe.parent) + os.pathsep + os.environ.get("PATH", "")
        return True
    return False


def update() -> int:
    """Upgrade yt-dlp in the environment this script runs in."""
    uv = shutil.which("uv")
    if not uv:
        print("error: uv not found; reinstall with install.ps1", file=sys.stderr)
        return 1
    print("Fetching the newest yt-dlp...")
    before = yt_dlp.version.__version__
    r = subprocess.run([uv, "pip", "install", "--quiet", "--upgrade",
                        "--python", sys.executable, "yt-dlp"])
    if r.returncode != 0:
        return r.returncode
    after = subprocess.run([sys.executable, "-c", "import yt_dlp.version as v; print(v.__version__)"],
                           capture_output=True, text=True).stdout.strip()
    print(f"yt-dlp {before} -> {after}" if after != before else f"yt-dlp {after} is the newest.")
    return 0


def ask(question: str, default: str = "") -> str:
    suffix = f" [{default}]" if default else ""
    try:
        answer = input(f"{question}{suffix} ").replace("﻿", "").strip()
    except EOFError:
        return default
    return answer or default


def ask_number(question: str, default: str = "") -> str:
    """Ask until the answer is blank (if allowed) or a positive number."""
    while True:
        answer = ask(question, default)
        if not answer:
            return answer
        try:
            if float(answer) > 0:
                return answer
        except ValueError:
            pass
        print("  Please type a number, e.g. 720 or 30.")


def ask_yes(question: str) -> bool:
    return ask(f"{question} (y/N)").lower() in ("y", "yes")


def menu() -> int:
    """Step-by-step questions for people who'd rather not remember options."""
    print("\n  YouTube downloader")
    print("  Paste a video, playlist or livestream link. Several links: separate with spaces.\n")
    code = 0
    while True:
        urls = ask("Link(s):").split()
        if not urls:
            print("No link given.")
            return code
        print("\n  1  Video, best quality")
        print("  2  Video, choose a maximum quality (1080, 720, 480...)")
        print("  3  Audio only (mp3)")
        print("  4  Record a livestream")
        mode = ask("Choose 1-4:", "1")
        argv: list[str] = []
        if mode == "2":
            argv += ["-q", str(int(float(ask_number("Maximum height in pixels:", "720"))))]
        elif mode == "3":
            argv.append("-a")
        elif mode == "4":
            minutes = ask_number("Stop after how many minutes? (blank = until it ends or you press Ctrl+C)")
            if minutes:
                argv += ["-t", minutes]
            if ask_yes("Record from the start of the stream instead of from now?"):
                argv.append("--from-start")
            if ask_yes("Wait if the stream has not started yet?"):
                argv.append("--wait")
        if mode != "3" and ask_yes("Save as .mp4 instead of .mkv? (mp4 plays on phones, finishes slower)"):
            argv.append("--mp4")
        if ask_yes("Is it private or members-only?"):
            argv += ["--browser", ask("Browser you are signed in to YouTube with:", "firefox")]
        out = ask("Save to:", str(DEFAULT_OUT))
        argv += ["-o", out]
        print()
        try:
            code = main(argv + urls)
        except SystemExit as e:  # argparse rejected an answer, e.g. "-t abc"
            code = e.code if isinstance(e.code, int) else 2
        print()
        if code == 0:
            print("Finished.")
            if os.name == "nt" and ask_yes("Open the folder?"):
                os.startfile(out)
        else:
            print('Something failed (see above). "ytdl update" fixes most sudden failures.')
        if not ask_yes("\nDownload something else?"):
            return code
        print()


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(
        prog="ytdl", description="Download YouTube videos, audio or livestreams, fast.",
        epilog='Run "ytdl" with nothing after it for a step-by-step menu, '
               'or "ytdl update" to fetch the newest yt-dlp.')
    p.add_argument("urls", nargs="+", help="video, playlist, channel /streams or live URL(s)")
    p.add_argument("-a", "--audio", action="store_true", help="audio only (mp3)")
    p.add_argument("--mp4", action="store_true",
                   help="save as .mp4 instead of .mkv (slower to finish, plays everywhere)")
    p.add_argument("-q", "--quality", type=int, help="max height, e.g. 1080, 720, 480")
    p.add_argument("-o", "--out", default=str(DEFAULT_OUT),
                   help="output folder (default: ~/Downloads/YouTube)")
    p.add_argument("-j", "--jobs", type=int, default=4, help="videos at once (default 4)")
    p.add_argument("-n", "--connections", type=int, default=8,
                   help="parallel connections per video (default 8)")
    live = p.add_argument_group("livestreams (recorded until the stream ends or Ctrl+C)")
    live.add_argument("-t", "--time", type=float, metavar="MIN",
                      help="stop recording after MIN minutes")
    live.add_argument("--from-start", action="store_true",
                      help="record from the start of the stream, not from now")
    live.add_argument("--wait", action="store_true",
                      help="if the stream has not started yet, wait for it")
    auth = p.add_argument_group("private / members-only videos")
    auth.add_argument("--browser", metavar="NAME",
                      help="use your YouTube sign-in from this browser: firefox, chrome, edge...")
    auth.add_argument("--cookies", metavar="FILE", help="use a cookies.txt file instead")
    args = p.parse_args(argv)

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    auth_opts = {}
    if args.browser:
        auth_opts["cookiesfrombrowser"] = (args.browser.lower(),)
    if args.cookies:
        if not Path(args.cookies).is_file():
            print(f"error: cookies file not found: {args.cookies}", file=sys.stderr)
            return 1
        auth_opts["cookiefile"] = args.cookies

    opts = {
        **auth_opts,
        "outtmpl": str(out / "%(title)s [%(id)s].%(ext)s"),
        "windowsfilenames": True,
        "concurrent_fragment_downloads": args.connections,
        # split YouTube streams into chunks so they download in parallel
        "extractor_args": {"youtube": {"formats": ["dashy"]}},
        # a stalled chunk is retried after 6s instead of the default 20s
        "socket_timeout": 6,
        "fragment_retries": 20,
        "retries": 20,
        # yt-dlp's default silently skips a chunk that keeps failing, which
        # leaves a file with a hole in it; fail the download instead
        "skip_unavailable_fragments": False,
    }
    if args.audio:
        opts["format"] = "bestaudio/best"
        opts["postprocessors"] = [{"key": "FFmpegExtractAudio",
                                   "preferredcodec": "mp3", "preferredquality": "192"}]
    else:
        h = f"[height<={args.quality}]" if args.quality else ""
        opts["format"] = f"bestvideo{h}+bestaudio/best{h}"
        # mkv merges ~2x faster than mp4 on long videos (mp4 muxing is slow)
        opts["merge_output_format"] = "mp4" if args.mp4 else "mkv"

    try:
        videos = expand(args.urls, auth_opts)
    except yt_dlp.utils.DownloadError as e:  # e.g. browser cookies unreadable
        print(f"error: {e}", file=sys.stderr)
        return 1
    if not videos:
        if not auth_opts:
            print("If it's private or members-only, add --browser firefox "
                  "(or whichever browser you're signed in to YouTube with).", file=sys.stderr)
        return 1
    normal = [u for u, is_live in videos if not is_live]
    lives = [u for u, is_live in videos if is_live]
    jobs = max(1, min(args.jobs, len(normal)))

    vod_opts = dict(opts)
    if jobs > 1:
        # several videos at once: per-video progress bars would interleave
        vod_opts.update(quiet=True, noprogress=True)
    # On Ctrl+C yt-dlp stops fetching chunks and treats the ones in flight as
    # missing; it must be allowed to skip those, or the recording is thrown away
    live_opts = dict(opts, live_from_start=args.from_start, skip_unavailable_fragments=True)
    if args.time and not args.from_start:
        # ffmpeg (which records live streams) stops by itself after this long
        # and closes the file properly
        live_opts["external_downloader_args"] = {"ffmpeg_o": ["-t", f"{args.time * 60:g}"]}
    if args.wait:
        live_opts["wait_for_video"] = (15, 300)  # re-check every 15s..5min

    parts = []
    if normal:
        parts.append(f"{len(normal)} video(s), {jobs} at a time")
    if lives:
        parts.append(f"recording {len(lives)} livestream(s)"
                     + (f" for {args.time:g} min" if args.time else " - Ctrl+C to stop"))
    print(f"{'; '.join(parts)} -> {out}")

    def grab(url: str) -> tuple[str, bool]:
        for attempt in (1, 2):  # one automatic retry if the file is broken
            try:
                with yt_dlp.YoutubeDL(vod_opts) as ydl:
                    info = ydl.extract_info(url, download=True)
            except Exception as e:  # keep going if one video fails
                print(f"  error: {e}", file=sys.stderr)
                info = None
            if not info:
                problem = "download error"
            else:
                path = Path(info["requested_downloads"][0]["filepath"])
                problem = check_complete(path, info.get("duration"))
                if not problem:
                    return url, True
                path.unlink(missing_ok=True)  # don't leave a broken file behind
            print(f"  {url}: {problem}" + ("; retrying" if attempt == 1 else ""),
                  file=sys.stderr)
        return url, False

    def record(url: str) -> tuple[str, bool]:
        """Record a livestream in the main thread. On Ctrl+C the terminal also
        signals ffmpeg, which closes the file properly, and yt-dlp keeps it."""
        timer = None
        if args.time and args.from_start:
            # --from-start doesn't use ffmpeg; yt-dlp fetches chunks itself and
            # checks for Ctrl+C often, so a timed stop is a Ctrl+C we send ourselves
            timer = threading.Timer(args.time * 60, _thread.interrupt_main)
            timer.start()
        try:
            with yt_dlp.YoutubeDL(live_opts) as ydl:
                info = ydl.extract_info(url, download=True)
        except KeyboardInterrupt:
            print("  stopped before recording started", file=sys.stderr)
            return url, False
        except Exception as e:
            print(f"  error: {e}", file=sys.stderr)
            return url, False
        finally:
            if timer:
                timer.cancel()
        if not info or not info.get("requested_downloads"):
            return url, False
        path = Path(info["requested_downloads"][0]["filepath"])
        # a recording has no "expected" length, so only check it's readable
        problem = check_complete(path, None)
        if problem:
            print(f"  {url}: {problem}", file=sys.stderr)
            return url, False
        print(f"  saved {path.name}")
        return url, True

    failed, n = [], 0

    def report(url: str, ok: bool) -> None:
        nonlocal n
        n += 1
        print(f"[{n}/{len(videos)}] {'done' if ok else 'FAILED'}  {url}")
        if not ok:
            failed.append(url)

    pool = ThreadPoolExecutor(jobs)
    futures = [pool.submit(grab, u) for u in normal]  # these run in the background
    for u in lives:
        report(*record(u))
    for fut in as_completed(futures):
        report(*fut.result())
    pool.shutdown()

    # retried chunks can leave stray "*.part-FragN.part" files behind
    for f in out.glob("*.part-Frag*"):
        try:
            f.unlink()
        except OSError:
            pass

    print(f"\nSaved to: {out}" + (f"  ({len(failed)} failed)" if failed else ""))
    return 1 if failed else 0


def run() -> None:
    """Entry point of the `ytdl` command."""
    argv = sys.argv[1:]
    if not find_ffmpeg():
        print("warning: ffmpeg not found; joining video+audio and mp3 will fail. "
              "Run install.ps1.", file=sys.stderr)
    try:
        if argv == ["update"]:
            code = update()
        elif not argv:
            code = menu()
            ask("\nPress Enter to close.")  # keeps a double-clicked window open
        else:
            code = main(argv)
    except KeyboardInterrupt:
        # Ctrl+C outside a livestream: stop everything now, background
        # downloads included (unfinished ones resume on the next run)
        print("\nStopped.", file=sys.stderr)
        sys.stderr.flush()
        os._exit(130)
    sys.exit(code)


if __name__ == "__main__":
    run()

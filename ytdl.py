# /// script
# requires-python = ">=3.10"
# dependencies = ["yt-dlp[default]"]
# ///
"""Fast YouTube downloader (wraps yt-dlp), which also downloads Facebook videos.

Installed (see install.ps1) it is the `ytdl` command; without installing,
run it as `uv run ytdl.py ...`.

Detected automatically: livestreams (recorded), scheduled streams (waited for),
videos that need a sign-in (your browser's YouTube or Facebook sign-in is
tried), YouTube Music links (saved as mp3), and video links that are also in a
playlist (just the video, unless --playlist).

Facebook links work too: public videos, Reels, Watch links, fb.watch and share
links. A private or friends-only video uses your browser's Facebook sign-in,
or a cookies.txt exported from Facebook (the same options as YouTube cookies).

The installer can save a cookies.txt for you. When a video needs a sign-in,
that file is tried first, so the menu works with it too. In the menu you can
also paste a cookies.txt path for that run, and choose to save it.

Usage:
    ytdl                            menu; offers a link you have copied
    ytdl URL [URL ...]              best video+audio as .mkv (fastest)
    ytdl --playlist "watch?v=..&list=.."   the whole playlist, not just the video
    ytdl --mp4 URL                  save as .mp4 instead (slower to finish)
    ytdl -a URL                     audio only as .mp3
    ytdl -q 720 URL                 cap resolution at 720p
    ytdl -o D:\\Videos URL           choose output folder
    ytdl -j 6 PLAYLIST_URL          6 videos at once (default 4)
    ytdl -n 16 URL                  connections per video (default 8)
    ytdl update                     fetch the newest yt-dlp
    ytdl cookies                    show the saved cookies file
    ytdl cookies cookies.txt        save or replace it (no reinstall needed)
    ytdl cookies --clear            remove it

Livestreams (detected automatically; recorded until the stream ends or Ctrl+C):
    ytdl LIVE_URL                   record from now
    ytdl -t 30 LIVE_URL             stop after 30 minutes
    ytdl --from-start LIVE_URL      record from the start of the stream
                                    (24/7 streams: YouTube keeps the last 120 h)

Private / members-only / friends-only / age-restricted videos: automatic. To choose instead:
    ytdl --browser firefox URL      use this browser's YouTube or Facebook sign-in
    ytdl --cookies cookies.txt URL  use a cookies.txt exported from that site

Speed: each video is split into chunks fetched over several connections,
and playlists / multiple URLs download several videos at the same time.
"""
import _thread
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import yt_dlp

LIVE = ("is_live", "is_upcoming")
# sites the menu recognises; anything else still works when given its full URL
SITES = (("YouTube", ("youtube.com", "youtu.be")),
         ("Facebook", ("facebook.com", "fb.watch")))
# YouTube hides the video links of signed-in sessions behind a JavaScript
# puzzle. yt-dlp only looks for Deno by default; also use Node or Bun when
# installed (whichever is missing is simply skipped).
JS_RUNTIMES = {"deno": {}, "node": {}, "bun": {}}
# tried in this order when a video needs a sign-in and none was given
BROWSERS = ("firefox", "edge", "chrome", "brave", "opera", "vivaldi", "chromium")
# yt-dlp error messages that mean "this needs a signed-in account"
NEEDS_LOGIN = re.compile(r"sign in|log ?in|logged[- ]?in|private video|members|"
                         r"join this channel|confirm your age|age.restricted|cookies|"
                         r"registered users|requires authentication", re.I)


def site(url: str) -> str:
    """The site a link is on, for messages: 'YouTube', 'Facebook' or the host."""
    host = (urlparse(url).hostname or "").lower()
    for name, domains in SITES:
        if any(host == d or host.endswith("." + d) for d in domains):
            return name
    return host or "this site"


def saved_cookies_path() -> Path:
    """The cookies.txt saved by install.ps1 (Windows: %LOCALAPPDATA%)."""
    base = os.environ.get("LOCALAPPDATA")
    root = Path(base) if base else Path.home() / ".local" / "share"
    return root / "yt-downloader" / "cookies.txt"


def saved_cookies() -> Path | None:
    """The saved cookies file, if one is installed and not empty."""
    path = saved_cookies_path()
    try:
        return path if path.is_file() and path.stat().st_size else None
    except OSError:
        return None


def _cookie_domains(path: Path) -> list[str]:
    """The sites a Netscape cookies.txt has cookies for (never names or values)."""
    domains = set()
    try:
        with path.open(encoding="utf-8-sig", errors="replace") as f:
            for line in f:
                line = line.rstrip("\r\n")
                if not line or (line.startswith("#") and not line.startswith("#HttpOnly_")):
                    continue
                if line.startswith("#HttpOnly_"):
                    line = line[len("#HttpOnly_"):]
                fields = line.split("\t")
                if len(fields) >= 7:
                    domains.add(fields[0].lstrip(".").lower())
    except OSError:
        pass
    return sorted(d for d in domains if d)


def _cookies_problem(path: Path) -> str | None:
    """Why a file can't be saved as the cookies.txt, or None if it looks usable."""
    if not path.exists():
        return f"not found: {path}"
    if not path.is_file():
        return f"not a file: {path}"
    try:
        if path.stat().st_size == 0:
            return f"file is empty: {path}"
        with path.open(encoding="utf-8-sig", errors="replace") as f:
            head = f.read(4096)
    except OSError as e:
        return f"could not read {path} ({e})"
    if head.lstrip().startswith(("{", "[")):
        return ('that is a JSON export; yt-dlp needs the Netscape cookies.txt '
                'format (a "Get cookies.txt" extension exports that)')
    if not _cookie_domains(path):
        return "no cookie lines found; is this a Netscape cookies.txt export?"
    return None


def _restrict_cookies(path: Path) -> None:
    """Best effort: make a saved cookies file readable only by this user."""
    if os.name != "nt":
        try:
            path.chmod(0o600)
        except OSError:
            pass
        return
    icacls = shutil.which("icacls")
    user = os.environ.get("USERNAME", "")
    domain = os.environ.get("USERDOMAIN", "")
    account = f"{domain}\\{user}" if domain and user else user
    if not icacls or not account:
        return
    try:
        r = subprocess.run([icacls, str(path), "/inheritance:r",
                            "/grant:r", f"{account}:(F)"],
                           capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return
    if r.returncode != 0:
        print(f"  warning: could not restrict who can read {path}; "
              "treat it like a password", file=sys.stderr)


def _short_domains(domains: list[str], limit: int = 8) -> str:
    shown = ", ".join(domains[:limit])
    more = len(domains) - limit
    return shown + (f" (+{more} more)" if more > 0 else "")


def show_cookies() -> int:
    """`ytdl cookies`: say where the saved file is and which sites it covers."""
    path = saved_cookies_path()
    print(f"Saved cookies file: {path}")
    if not path.is_file():
        print("  not set. Save one with: ytdl cookies cookies.txt")
        return 0
    try:
        st = path.stat()
    except OSError as e:
        print(f"  could not read it: {e}", file=sys.stderr)
        return 1
    when = time.strftime("%Y-%m-%d %H:%M", time.localtime(st.st_mtime))
    print(f"  {st.st_size:,} bytes, saved {when}")
    domains = _cookie_domains(path)
    if domains:
        print(f"  sites: {_short_domains(domains)}")
    else:
        print("  warning: no cookie lines found; replace it with a fresh export")
    print("  used automatically when a video needs a sign-in")
    print("  replace with: ytdl cookies cookies.txt")
    return 0


def save_cookies(source: Path) -> int:
    """`ytdl cookies FILE`: validate and save a fresh cookies.txt, on the go."""
    problem = _cookies_problem(source)
    if problem:
        print(f"error: {problem}", file=sys.stderr)
        return 1
    dest = saved_cookies_path()
    try:
        dest.parent.mkdir(parents=True, exist_ok=True)
        if source.resolve() != dest.resolve():
            shutil.copyfile(source, dest)
    except (OSError, shutil.Error) as e:
        print(f"error: could not save cookies to {dest} ({e})", file=sys.stderr)
        return 1
    _restrict_cookies(dest)
    print(f"Saved cookies: {dest}")
    domains = _cookie_domains(dest)
    if domains:
        print(f"  sites: {_short_domains(domains)}")
    print("  used automatically when a video needs a sign-in")
    return 0


def clear_cookies() -> int:
    """`ytdl cookies --clear`: forget the saved cookies file."""
    path = saved_cookies_path()
    if not path.is_file():
        print(f"No saved cookies file: {path}")
        return 0
    try:
        path.unlink()
    except OSError as e:
        print(f"error: could not remove {path} ({e})", file=sys.stderr)
        return 1
    print(f"Removed saved cookies: {path}")
    print("Private videos will use your browser sign-in again.")
    return 0


def cookies_command(argv: list[str]) -> int:
    """`ytdl cookies`: show, replace or clear the saved cookies.txt."""
    if not argv:
        return show_cookies()
    if argv in (["--help"], ["-h"]):
        print("usage: ytdl cookies                 show the saved cookies file\n"
              "       ytdl cookies cookies.txt     save or replace it\n"
              "       ytdl cookies --clear         remove it")
        return 0
    if argv in (["--clear"], ["clear"]):
        return clear_cookies()
    if len(argv) == 1:
        return save_cookies(Path(argv[0]))
    print("usage: ytdl cookies [FILE] | ytdl cookies --clear", file=sys.stderr)
    return 2


class _Silent:
    """yt-dlp logger that prints nothing but keeps warnings (probes report
    errors themselves; cookie problems arrive as warnings)."""
    def __init__(self): self.warnings = []
    def debug(self, msg): pass
    def info(self, msg): pass
    def warning(self, msg): self.warnings.append(msg)
    def error(self, msg): pass


def probe(url: str, auth: dict, noplaylist: bool,
          log: _Silent | None = None) -> tuple[dict | None, str]:
    """Look a link up without downloading. Returns (info, "") or (None, error)."""
    opts = {**auth, "extract_flat": "in_playlist", "noplaylist": noplaylist,
            "js_runtimes": JS_RUNTIMES,
            "quiet": True, "logger": log or _Silent()}
    try:
        with yt_dlp.YoutubeDL(opts) as ydl:
            return ydl.extract_info(url, download=False), ""
    except Exception as e:  # DownloadError, or a browser whose cookies can't be read
        msg = re.sub(r"^ERROR:\s*(\[\w+\]\s*\S+:\s*)?", "", str(e)).strip()
        # drop yt-dlp's trailing advice ("Use --cookies-from-browser ... See https://...")
        msg = re.split(r"\s+(?:use --cookies|see\s+https?://)", msg, flags=re.I)[0]
        # "If it is not, then use --cookies..." leaves a dangling condition
        msg = re.sub(r",?\s*then$", "", msg, flags=re.I)
        msg = re.sub(r"\s*If it is not$", "", msg, flags=re.I)
        return None, msg.rstrip(" ,;.")


def why_not(name: str, err: str, warnings: list[str], label: str) -> str | None:
    """Explain in plain words why a browser's sign-in didn't work.
    None means the browser isn't installed (not worth mentioning)."""
    text = " ".join([err, *warnings])
    if re.search(r"could not find .*(cookies|profile)|no such file|not installed", text, re.I):
        return None
    if re.search(r"could not copy|permission denied|database is locked|being used", text, re.I):
        return "it is open, and it locks its cookies while open: close it completely (also from the tray) and try again"
    if re.search(r"decrypt|DPAPI|app.bound|v20", text, re.I):
        return "its cookies are encrypted in a way yt-dlp can't read (newer Chrome/Edge)"
    if NEEDS_LOGIN.search(err):
        return (f"not signed in to {label}, or signed in to an account that "
                "can't see this video")
    return err[:150] or "unknown problem"


def browser_login(url: str, noplaylist: bool) -> tuple[dict, dict | None, list[str]]:
    """Find a browser on this PC whose sign-in can open the link.
    Returns (sign-in options, info, reasons the other browsers failed)."""
    label = site(url)
    reasons = []
    for name in BROWSERS:
        auth = {"cookiesfrombrowser": (name,)}
        log = _Silent()
        info, err = probe(url, auth, noplaylist, log)
        if info:
            return auth, info, reasons
        reason = why_not(name, err, log.warnings, label)
        if reason:
            reasons.append(f"{name.title()}: {reason}")
    return {}, None, reasons


def describe(info: dict) -> str:
    title = info.get("title") or info.get("id") or "?"
    if info.get("entries") is not None:
        n = info.get("playlist_count") or len(info["entries"])
        return f"playlist: {title} ({n} videos)"
    status = info.get("live_status")
    if status == "is_live":
        return f"livestream (live now): {title}"
    if status == "is_upcoming":
        ts = info.get("release_timestamp")
        when = time.strftime(" at %Y-%m-%d %H:%M", time.localtime(ts)) if ts else ""
        return f"scheduled livestream{when} (will wait for it): {title}"
    d = info.get("duration")
    length = f" ({int(d // 3600)}:{int(d % 3600 // 60):02d}:{int(d % 60):02d})" if d else ""
    return f"video{length}: {title}"


def expand(urls: list[str], auth: dict, noplaylist: bool,
           show: bool = True) -> tuple[list[tuple[str, bool]], dict]:
    """Look up every link: turn playlists into their videos, mark livestreams,
    and when a video needs a sign-in and none was given, try the saved cookies
    file and then the browsers on this PC.
    Returns ([(video url, is live)], sign-in options)."""
    out = []
    for url in urls:
        info, err = probe(url, auth, noplaylist)
        if not info and not auth and NEEDS_LOGIN.search(err):
            # A cookies file saved by the installer is tried before the browsers:
            # it is fast, and it is how the menu gets cookies (the menu takes no
            # --cookies argument). A browser's sign-in is still the fallback.
            label = site(url)
            reasons = []
            saved = saved_cookies()
            if saved:
                print(f"  {url} needs a {label} sign-in; trying your saved cookies file...")
                trial = {"cookiefile": str(saved)}
                info, saved_err = probe(url, trial, noplaylist)
                if info:
                    auth = trial
                    print("  using your saved cookies file")
                else:
                    reasons.append(f"Cookies file: {saved_err[:150] or 'did not work'}")
                    print("  saved cookies file did not work; looking for one in your browsers...")
            if not info:
                if not saved:
                    print(f"  {url} needs a {label} sign-in; looking for one in your browsers...")
                found, info, browser_reasons = browser_login(url, noplaylist)
                reasons += browser_reasons
                if info:
                    auth = found
                    print(f"  using your {auth['cookiesfrombrowser'][0].title()} sign-in")
                else:
                    tried = "".join(f"\n    - {r}" for r in reasons) or "\n    - no supported browser found"
                    err += (f"\n  No sign-in worked:{tried}"
                            f"\n  Fix: sign in to {label} in Firefox with the account that can see "
                            "the video, use --cookies cookies.txt, or save one with "
                            "ytdl cookies cookies.txt (see README).")
        if not info:
            print(f"Could not read: {url}\n  {err}", file=sys.stderr)
            continue
        if info.get("entries") is not None:
            info["entries"] = list(info["entries"])  # may be a one-pass generator
        if show:
            print(f"  {describe(info)}")
        entries = info.get("entries")
        if entries is None:
            out.append((url, info.get("live_status") in LIVE))
        else:
            for e in entries:
                if e and (e.get("url") or e.get("id")):
                    out.append((e.get("url") or f"https://www.youtube.com/watch?v={e['id']}",
                                e.get("live_status") in LIVE))
    return out, auth


def in_playlist(url: str) -> bool:
    """A single-video link that also names a playlist (watch?v=...&list=...)."""
    q = parse_qs(urlparse(url).query)
    return "v" in q and "list" in q


def is_music(url: str) -> bool:
    return urlparse(url).hostname == "music.youtube.com"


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

    Every audio/video track must be readable and (when the site reports the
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
DEFAULT_OUT_FACEBOOK = Path.home() / "Downloads" / "Facebook"
DEFAULT_OUT_MIXED = Path.home() / "Downloads" / "Video"


def default_out(urls: list[str]) -> Path:
    """The folder used when -o is not given: one folder per site."""
    sites = {site(u) for u in urls}
    if sites == {"Facebook"}:
        return DEFAULT_OUT_FACEBOOK
    if sites == {"YouTube"}:
        return DEFAULT_OUT
    return DEFAULT_OUT_MIXED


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
                        "--python", sys.executable, "yt-dlp[default]"])
    if r.returncode != 0:
        return r.returncode
    after = subprocess.run([sys.executable, "-c", "import yt_dlp.version as v; print(v.__version__)"],
                           capture_output=True, text=True).stdout.strip()
    print(f"yt-dlp {before} -> {after}" if after != before else f"yt-dlp {after} is the newest.")
    cookies = saved_cookies()
    if cookies:
        print(f"Saved cookies: {cookies} (replace with: ytdl cookies cookies.txt)")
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


def ask_cookies_file() -> str | None:
    """Ask for a cookies.txt path; blank means use the saved file/browsers."""
    while True:
        answer = ask("Cookies.txt path (paste it, Enter = saved file/browsers):")
        answer = answer.strip().strip('"').strip("'")
        if not answer:
            return None
        path = Path(os.path.expandvars(os.path.expanduser(answer)))
        problem = _cookies_problem(path)
        if not problem:
            return str(path.resolve())
        print(f"  {problem}")


VIDEO_LINK = re.compile(
    r"https?://(?:[\w-]+\.)?(?:youtube\.com|youtu\.be|facebook\.com|fb\.watch)/\S+", re.I)


def clipboard_links() -> list[str]:
    """YouTube and Facebook links currently on the Windows clipboard, if any."""
    if os.name != "nt":
        return []
    try:
        import ctypes
        from ctypes import wintypes
        user32, kernel32 = ctypes.windll.user32, ctypes.windll.kernel32
        user32.GetClipboardData.restype = wintypes.HANDLE
        kernel32.GlobalLock.argtypes = [wintypes.HGLOBAL]
        kernel32.GlobalLock.restype = wintypes.LPVOID
        kernel32.GlobalUnlock.argtypes = [wintypes.HGLOBAL]
        if not user32.OpenClipboard(None):
            return []
        try:
            handle = user32.GetClipboardData(13)  # CF_UNICODETEXT
            if not handle:
                return []
            ptr = kernel32.GlobalLock(handle)
            text = ctypes.wstring_at(ptr) if ptr else ""
            kernel32.GlobalUnlock(handle)
        finally:
            user32.CloseClipboard()
    except Exception:
        return []
    return find_links(text)[:20]


def find_links(text: str) -> list[str]:
    return [u.rstrip(".,;:!?)]}>'\"") for u in VIDEO_LINK.findall(text)]


def menu() -> int:
    """As few questions as possible: everything that can be detected is."""
    print("\n  YouTube and Facebook downloader")
    print("  Paste a video, playlist, livestream or YouTube Music link "
          "(several: separate with spaces).\n")
    code = 0
    while True:
        copied = clipboard_links()
        if copied:
            shown = copied[0] + (f" (+{len(copied) - 1} more)" if len(copied) > 1 else "")
            print(f"  Copied link: {shown}")
            urls = ask("Link(s) - press Enter to use the copied link:").split() or copied
        else:
            urls = ask("Link(s):").split()
        urls = [u for u in urls if u]
        if not urls:
            print("No link given.")
            return code

        print("\nLooking up...")
        live = needs_signin = False
        argv: list[str] = []
        for u in urls:
            info, err = probe(u, {}, noplaylist=True)
            if not info:
                if NEEDS_LOGIN.search(err):
                    needs_signin = True
                    print(f"  {u}: needs a {site(u)} sign-in (you can paste a cookies.txt)")
                else:
                    print(f"  {u}: could not read it ({err})")
                continue
            print(f"  {describe(info)}")
            live = live or info.get("live_status") in LIVE
            if in_playlist(u) and "--playlist" not in argv:
                whole, _ = probe(u, {}, noplaylist=False)
                if whole and whole.get("entries") is not None:
                    whole["entries"] = list(whole["entries"])
                    print(f"  It is also part of a {describe(whole)}")
                    if ask("  1 just this video, 2 the whole playlist?", "1") == "2":
                        argv.append("--playlist")
        cookie_file = None
        if needs_signin:
            cookie_file = ask_cookies_file()
            if cookie_file:
                argv += ["--cookies", cookie_file]
                print("  using that cookies file for this run")
                if ask_yes("Save it for future runs too?"):
                    save_cookies(Path(cookie_file))
        print()

        music = all(is_music(u) for u in urls)
        kind = ask("1 video, 2 audio only (mp3)?", "2" if music else "1")
        argv.append("-a" if kind == "2" else "--video")

        if live:
            minutes = ask_number("Record for how many minutes? (Enter = until it ends or Ctrl+C)")
            if minutes:
                argv += ["-t", minutes]
            if ask_yes("Record from the start of the stream instead of from now?"):
                argv.append("--from-start")

        out = str(default_out(urls))
        if ask_yes("Change quality, file type or folder?"):
            if kind != "2":
                quality = ask_number("Maximum height in pixels (Enter = best):")
                if quality:
                    argv += ["-q", str(int(float(quality)))]
                if ask_yes("Save as .mp4 instead of .mkv? (mp4 plays on phones, finishes slower)"):
                    argv.append("--mp4")
            out = ask("Save to:", out)
        argv += ["-o", out]
        print()
        try:
            code = main(argv + urls, looked_up=True)
        except SystemExit as e:  # argparse rejected an answer, e.g. "-t abc"
            code = e.code if isinstance(e.code, int) else 2
        print()
        if code == 0:
            print("Finished.")
            if os.name == "nt" and ask_yes("Open the folder?"):
                os.startfile(out)
        else:
            print('Something failed (see above). "ytdl update" fixes most sudden failures.')
            if cookie_file:
                print("  If you pasted a cookies.txt, check it was exported from the "
                      "site the video is on (and is still logged in).")
        if not ask_yes("\nDownload something else?"):
            return code
        print()


def main(argv: list[str] | None = None, looked_up: bool = False) -> int:
    """looked_up: the menu already showed what each link is, so don't repeat it."""
    p = argparse.ArgumentParser(
        prog="ytdl", description="Download YouTube or Facebook videos, audio or "
                                 "livestreams, fast.",
        epilog='Run "ytdl" with nothing after it for a step-by-step menu, '
               '"ytdl cookies --help" for the saved cookies file, or '
               '"ytdl update" to fetch the newest yt-dlp.')
    p.add_argument("urls", nargs="+",
                   help="YouTube or Facebook video, playlist, channel /streams or live URL(s)")
    p.add_argument("-a", "--audio", action="store_true",
                   help="audio only (mp3); automatic for music.youtube.com links")
    p.add_argument("--video", action="store_true",
                   help="video even for music.youtube.com links")
    p.add_argument("--playlist", action="store_true",
                   help="for a video link that is also in a playlist (&list=...), "
                        "get the whole playlist instead of just that video")
    p.add_argument("--mp4", action="store_true",
                   help="save as .mp4 instead of .mkv (slower to finish, plays everywhere)")
    p.add_argument("-q", "--quality", type=int, help="max height, e.g. 1080, 720, 480")
    p.add_argument("-o", "--out", default=None,
                   help="output folder (default: ~/Downloads/YouTube, "
                        "~/Downloads/Facebook for Facebook links)")
    p.add_argument("-j", "--jobs", type=int, default=4, help="videos at once (default 4)")
    p.add_argument("-n", "--connections", type=int, default=8,
                   help="parallel connections per video (default 8)")
    live = p.add_argument_group("livestreams (recorded until the stream ends or Ctrl+C)")
    live.add_argument("-t", "--time", type=float, metavar="MIN",
                      help="stop recording after MIN minutes")
    live.add_argument("--from-start", action="store_true",
                      help="record from the start of the stream, not from now")
    # waiting for a scheduled stream is automatic now; flag kept so old commands work
    live.add_argument("--wait", action="store_true", help=argparse.SUPPRESS)
    auth = p.add_argument_group(
        "private / members-only / friends-only / age-restricted videos",
        "Normally automatic: a cookies.txt saved by install.ps1 is tried first, "
        "then your browser's YouTube or Facebook sign-in. Use these to choose instead.")
    auth.add_argument("--browser", metavar="NAME",
                      help="use your sign-in from this browser instead of the saved "
                           "file: firefox, chrome, edge...")
    auth.add_argument("--cookies", metavar="FILE",
                      help="use this cookies.txt for this run instead of the saved file")
    args = p.parse_args(argv)

    if not args.audio and not args.video and all(is_music(u) for u in args.urls):
        print("YouTube Music link: saving audio (mp3). Add --video for the video.")
        args.audio = True

    out = Path(args.out) if args.out else default_out(args.urls)
    out.mkdir(parents=True, exist_ok=True)

    auth_opts = {}
    if args.browser:
        auth_opts["cookiesfrombrowser"] = (args.browser.lower(),)
    if args.cookies:
        if not Path(args.cookies).is_file():
            print(f"error: cookies file not found: {args.cookies}", file=sys.stderr)
            return 1
        auth_opts["cookiefile"] = args.cookies

    noplaylist = not args.playlist
    opts = {
        "outtmpl": str(out / "%(title)s [%(id)s].%(ext)s"),
        # a watch?v=...&list=... link means that one video unless --playlist
        "noplaylist": noplaylist,
        "windowsfilenames": True,
        "concurrent_fragment_downloads": args.connections,
        # split YouTube streams into chunks so they download in parallel
        "extractor_args": {"youtube": {"formats": ["dashy"]}},
        "js_runtimes": JS_RUNTIMES,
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

    if not looked_up:
        print("Looking up...")
    videos, auth_opts = expand(args.urls, auth_opts, noplaylist, show=not looked_up)
    if not videos:
        return 1
    opts.update(auth_opts)  # a sign-in found (or given) for one link is used for all
    if noplaylist:
        for u in args.urls:
            if in_playlist(u):
                print(f"  note: that link is also part of a playlist; getting just the video. "
                      f"Add --playlist for all of it.")
                break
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
    # ffmpeg records live streams; keep its output to errors plus one progress line
    # (by default it prints every signed stream URL, which includes your IP address)
    # (yt-dlp places "ffmpeg_i1" args before the first -i; -loglevel is global)
    live_opts["external_downloader_args"] = {"ffmpeg_i1": ["-loglevel", "error", "-stats"]}
    if args.time and not args.from_start:
        # ffmpeg (which records live streams) stops by itself after this long
        # and closes the file properly
        live_opts["external_downloader_args"]["ffmpeg_o"] = ["-t", f"{args.time * 60:g}"]
    # a stream that hasn't started yet is waited for (re-checked every 15 s..5 min)
    live_opts["wait_for_video"] = (15, 300)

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


def _fix_console_encoding() -> None:
    """Never crash on a title the output can't encode (emoji, other scripts).

    Windows uses the ANSI code page, not UTF-8, when output is redirected to a
    file or a pipe, so printing a Facebook title with an emoji would otherwise
    raise UnicodeEncodeError. The console itself is UTF-8 and is unaffected.
    """
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(errors="replace")
        except (AttributeError, ValueError, OSError):
            pass


def run() -> None:
    """Entry point of the `ytdl` command."""
    argv = sys.argv[1:]
    _fix_console_encoding()
    try:
        if argv[:1] == ["cookies"]:
            code = cookies_command(argv[1:])
        elif argv == ["update"]:
            code = update()
        else:
            if not find_ffmpeg():
                print("warning: ffmpeg not found; joining video+audio and mp3 will fail. "
                      "Run install.ps1.", file=sys.stderr)
            if not argv:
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

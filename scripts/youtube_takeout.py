"""nowfrog: YouTube watch history from Google Takeout → the Worker (Life Clock › Time Spent › YouTube & Shorts).

Run: `python -I -X utf8 scripts/youtube_takeout.py` (or double-click `scripts/youtube-takeout.cmd`; the scheduled task
"nowfrog YouTube Takeout" runs `youtube-takeout.cmd --no-pause`). See `scripts/youtube_takeout.md` for setup and
scheduling.

What it does, every run (idempotent: safe to run as often as you like):
1. Stops at once if the photo pipeline (nfphotos) is running: it never competes with it.
2. Finds the Takeout zips (config `takeout_dir`, else folders under the Drive root named like
   `*Backups*/Google Takeout*` or `Takeout`) and opens only the ones it has not read yet (name, size, date).
3. From each zip reads only the YouTube watch-history member (`.../YouTube e YouTube Music/cronologia/
   cronologia visualizzazioni.json|html` or `.../YouTube and YouTube Music/history/watch-history.json|html`). The
   archive is never extracted, changed or deleted.
4. Keeps one row per (video id, watched-at second): video ids and timestamps only, plus a flag for /shorts/ links.
   Ads ("From Google Ads"), removed videos (no link) and YouTube Music are skipped. Every export holds the whole
   history, so the rows already sent (`sent.txt`) are not sent again.
5. POSTs the new rows to the Worker (`/youtube/history`, the app's bearer token) and asks it to look up the missing
   durations (`/youtube/fill`) until none is left or the YouTube API says no.

Local state (never in the repo): `%LOCALAPPDATA%\\nowfrog-youtube\\` — `config.toml`, `state.json` (zips read),
`sent.txt`, `token.json` (the Worker token, 90 days), `last-run.log` (what the last run printed, rewritten every run).
The password and the token are never printed nor logged.

Exit codes: 0 done (also: nothing new, or skipped because nfphotos is running), 1 error (no password, Worker
unreachable or refusing the login, unexpected failure), 2 wrong arguments.
"""
from __future__ import annotations

import argparse
import fnmatch
import traceback
import html
import io
import json
import os
import re
import subprocess
import sys
import tomllib
import urllib.error
import urllib.request
import zipfile
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DEFAULT_DRIVE = Path("G:/Il mio Drive")
CHUNK = 4000
LOG_NAME = "last-run.log"
EXIT_OK, EXIT_ERROR, EXIT_USAGE = 0, 1, 2
MAX_FILL_ROUNDS = 80
USER_AGENT = "nowfrog-youtube-takeout/1"

# Member names of the watch history, Italian and English exports.
HISTORY_NAMES = re.compile(
    r"(?:^|/)(?:cronologia(?: delle)? visualizzazioni|watch[- ]history)\.(json|html)$", re.IGNORECASE)
VIDEO_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")
ADS = re.compile(r"google ads|annunci google", re.IGNORECASE)


class TakeoutError(Exception):
    pass


# MARK: Config and state


def state_dir() -> Path:
    base = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    return Path(base) / "nowfrog-youtube"


@dataclass
class Config:
    takeout_dirs: list[Path]
    url: str | None
    credentials: Path | None
    state: Path


def load_config(path: Path | None = None, state: Path | None = None) -> Config:
    state = state or state_dir()
    path = path or state / "config.toml"
    data: dict = {}
    if path.is_file():
        with open(path, "rb") as f:
            data = tomllib.load(f)
    drive = Path(data.get("drive_root") or DEFAULT_DRIVE)
    if data.get("takeout_dir"):
        dirs = [Path(data["takeout_dir"])]
    else:
        dirs = find_takeout_dirs(drive)
    url = os.environ.get("NOWFROG_URL") or data.get("url") or services_url(data.get("services_json"))
    creds = data.get("credentials")
    return Config(takeout_dirs=dirs, url=url, credentials=Path(creds) if creds else None, state=state)


def find_takeout_dirs(drive: Path) -> list[Path]:
    """Folders under the Drive root named `*Backups*/Google Takeout*`, `Google Takeout*` or `Takeout`."""
    out: list[Path] = []
    try:
        top = [p for p in drive.iterdir() if p.is_dir()]
    except OSError:
        return out
    for p in top:
        if fnmatch.fnmatch(p.name.lower(), "google takeout*") or p.name.lower() == "takeout":
            out.append(p)
        if fnmatch.fnmatch(p.name.lower(), "*backups*"):
            try:
                out += [q for q in p.iterdir() if q.is_dir() and (fnmatch.fnmatch(q.name.lower(), "google takeout*") or q.name.lower() == "takeout")]
            except OSError:
                pass
        else:
            try:
                out += [q for q in p.iterdir() if q.is_dir() and q.name.lower() == "takeout"]
            except OSError:
                pass
    return sorted(set(out))


def services_url(explicit: str | None) -> str | None:
    """The Worker base URL from the app's (git-ignored) App/Config/services.json."""
    candidates = [Path(explicit)] if explicit else []
    candidates += [REPO / "App/Config/services.json", Path.home() / "dev/nowfrog/App/Config/services.json"]
    for c in candidates:
        try:
            url = json.loads(c.read_text(encoding="utf-8")).get("nowfrog")
        except (OSError, ValueError):
            continue
        if isinstance(url, str) and url.startswith("https://"):
            return url
    return None


def load_state(state: Path) -> dict:
    try:
        return json.loads((state / "state.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"zips": {}}


def save_state(state: Path, s: dict) -> None:
    state.mkdir(parents=True, exist_ok=True)
    tmp = state / "state.json.tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        json.dump(s, f, indent=1, sort_keys=True)
    os.replace(tmp, state / "state.json")


def load_sent(state: Path) -> set[tuple[str, int]]:
    out: set[tuple[str, int]] = set()
    try:
        with open(state / "sent.txt", encoding="utf-8") as f:
            for line in f:
                parts = line.split()
                if len(parts) == 2 and parts[1].isdigit():
                    out.add((parts[0], int(parts[1])))
    except OSError:
        pass
    return out


def append_sent(state: Path, rows: list[tuple[str, int, int]]) -> None:
    state.mkdir(parents=True, exist_ok=True)
    with open(state / "sent.txt", "a", encoding="utf-8", newline="\n") as f:
        for vid, t, _ in rows:
            f.write(f"{vid} {t}\n")


# MARK: nfphotos


def nfphotos_running() -> bool:
    """True when a process of the photo pipeline is running (its command line mentions nfphotos)."""
    if os.name != "nt":
        try:
            out = subprocess.run(["ps", "-eo", "args"], capture_output=True, text=True, timeout=30).stdout
        except (OSError, subprocess.SubprocessError):
            return False
        return any("nfphotos" in l and "youtube_takeout" not in l for l in out.splitlines())
    cmd = ["powershell", "-NoProfile", "-NonInteractive", "-Command",
           "Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'nfphotos|Elabora foto' -and $_.CommandLine -notmatch 'Get-CimInstance' } | "
           "ForEach-Object { $_.ProcessId }"]
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    me = {str(os.getpid()), str(os.getppid())}
    return any(l.strip() and l.strip() not in me for l in out.splitlines())


# MARK: Parsing


def video_from_url(url: str | None) -> tuple[str, int] | None:
    """(video id, 1 for a /shorts/ link) from a watch, shorts or youtu.be link; None for anything else (music,
    channels, posts)."""
    if not url:
        return None
    url = html.unescape(url).replace("\\u003d", "=")
    m = re.match(r"^https?://(?:www\.|m\.)?(youtube\.com|youtu\.be|music\.youtube\.com)(/[^?#]*)?(?:\?([^#]*))?", url)
    if not m:
        return None
    host, path, query = m.group(1), m.group(2) or "", m.group(3) or ""
    if url.startswith(("https://music.", "http://music.")):
        return None
    vid = None
    shorts = 0
    if host == "youtu.be":
        vid = path.strip("/")
    elif path.startswith("/shorts/"):
        vid, shorts = path[len("/shorts/"):].strip("/"), 1
    elif path == "/watch":
        for kv in query.split("&"):
            if kv.startswith("v="):
                vid = kv[2:]
    if vid and VIDEO_ID.match(vid):
        return vid, shorts
    return None


def _is_music(header: str | None, products: list | None) -> bool:
    h = (header or "").strip().lower()
    return h == "youtube music" or any(str(p).strip().lower() == "youtube music" for p in (products or [])) and h != "youtube"


def parse_iso(s: str) -> int | None:
    try:
        d = datetime.fromisoformat(s.replace("Z", "+00:00"))
    except (ValueError, AttributeError):
        return None
    if d.tzinfo is None:
        d = d.replace(tzinfo=timezone.utc)
    return int(d.timestamp())


@dataclass
class Parsed:
    rows: list[tuple[str, int, int]] = field(default_factory=list)
    ads: int = 0
    removed: int = 0
    music: int = 0
    other: int = 0
    bad_dates: int = 0


def parse_json(data: list) -> Parsed:
    p = Parsed()
    for item in data if isinstance(data, list) else []:
        if not isinstance(item, dict):
            p.other += 1
            continue
        if any(ADS.search(str(d.get("name", ""))) for d in item.get("details") or [] if isinstance(d, dict)):
            p.ads += 1
            continue
        url = item.get("titleUrl")
        if _is_music(item.get("header"), item.get("products")) or (url or "").startswith("https://music."):
            p.music += 1
            continue
        v = video_from_url(url)
        if not v:
            if url:
                p.other += 1
            else:
                p.removed += 1
            continue
        t = parse_iso(str(item.get("time", "")))
        if t is None:
            p.bad_dates += 1
            continue
        p.rows.append((v[0], t, v[1]))
    return p


MONTHS = {
    "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10,
    "nov": 11, "dec": 12,
    "gen": 1, "mag": 5, "giu": 6, "lug": 7, "ago": 8, "set": 9, "ott": 10, "dic": 12,
}
ZONES = {"UTC": 0, "GMT": 0, "CET": 60, "CEST": 120, "WET": 0, "WEST": 60, "BST": 60, "EET": 120, "EEST": 180,
         "EST": -300, "EDT": -240, "CST": -360, "CDT": -300, "MST": -420, "MDT": -360, "PST": -480, "PDT": -420}


def parse_activity_date(text: str) -> int | None:
    """My Activity HTML dates: "Dec 20, 2026, 11:00:00 AM CET" (English) or "20 dic 2026, 11:00:00 CET"
    (Italian); zones as abbreviations or "GMT+01:00"."""
    s = text.replace("\u202f", " ").replace("\xa0", " ").strip()
    m = re.match(r"^(?:([A-Za-z]{3,4})\.? (\d{1,2})|(\d{1,2}) ([A-Za-z]{3,4})\.?),? (\d{4}),? (\d{1,2}):(\d{2}):(\d{2})"
                 r"(?: ?([AaPp])\.? ?[Mm]\.?)? ?([A-Za-z]{2,5})?([+-]\d{1,2}(?::?\d{2})?)?$", s)
    if not m:
        return None
    mon_name = (m.group(1) or m.group(4) or "").lower()
    day = int(m.group(2) or m.group(3))
    month = MONTHS.get(mon_name)
    if not month:
        return None
    year, hour, minute, sec = int(m.group(5)), int(m.group(6)), int(m.group(7)), int(m.group(8))
    ampm = (m.group(9) or "").lower()
    if ampm == "p" and hour < 12:
        hour += 12
    if ampm == "a" and hour == 12:
        hour = 0
    zone, extra = (m.group(10) or "").upper(), m.group(11)
    if zone not in ZONES:
        return None
    offset = ZONES[zone]
    if extra:
        sign = -1 if extra[0] == "-" else 1
        digits = extra[1:].replace(":", "")
        hh, mm = (int(digits[:-2]), int(digits[-2:])) if len(digits) > 2 else (int(digits), 0)
        offset += sign * (hh * 60 + mm)
    try:
        local = datetime(year, month, day, hour, minute, sec, tzinfo=timezone(timedelta(minutes=offset)))
    except ValueError:
        return None
    return int(local.timestamp())


_CELL = re.compile(r'<div class="outer-cell[^"]*"[^>]*>(.*?)(?=<div class="outer-cell|\Z)', re.DOTALL)
_TITLE = re.compile(r'<p class="mdl-typography--title"[^>]*>(.*?)<', re.DOTALL)
_BODY = re.compile(r'<div class="content-cell[^"]*mdl-typography--body-1(?![^"]*text-right)[^"]*"[^>]*>(.*?)</div>', re.DOTALL)
_CAPTION = re.compile(r'<div class="content-cell[^"]*mdl-typography--caption[^"]*"[^>]*>(.*?)</div>', re.DOTALL)
_HREF = re.compile(r'<a href="([^"]+)"')
_TAG = re.compile(r"<[^>]+>")


def parse_html(text: str) -> Parsed:
    p = Parsed()
    for cell in _CELL.findall(text):
        header = html.unescape(_TAG.sub("", (_TITLE.search(cell) or [None, ""])[1])).strip()
        body_m = _BODY.search(cell)
        if not body_m:
            continue
        body = body_m.group(1)
        caption = " ".join(_CAPTION.findall(cell))
        if ADS.search(html.unescape(_TAG.sub(" ", caption))):
            p.ads += 1
            continue
        hrefs = _HREF.findall(body)
        url = html.unescape(hrefs[0]) if hrefs else None
        products = re.findall(r"&emsp;([^<]+)<", caption)
        if _is_music(header, [html.unescape(x) for x in products]) or (url or "").startswith("https://music."):
            p.music += 1
            continue
        v = video_from_url(url)
        if not v:
            if url:
                p.other += 1
            else:
                p.removed += 1
            continue
        parts = [html.unescape(_TAG.sub("", x)).strip() for x in re.split(r"<br\s*/?>", body)]
        parts = [x for x in parts if x]
        t = parse_activity_date(parts[-1]) if parts else None
        if t is None:
            p.bad_dates += 1
            continue
        p.rows.append((v[0], t, v[1]))
    return p


def history_members(names: list[str]) -> list[str]:
    """The watch-history members of a Takeout zip (JSON first when both are there)."""
    found = [n for n in names if HISTORY_NAMES.search(n) and "youtube" in n.lower()]
    return sorted(found, key=lambda n: (0 if n.lower().endswith(".json") else 1, n))


def read_zip(path: Path) -> tuple[Parsed | None, str | None]:
    """Parses the watch history of one zip, reading only that member; (None, None) when the zip has none."""
    with zipfile.ZipFile(path) as zf:
        members = history_members(zf.namelist())
        if not members:
            return None, None
        name = members[0]
        with zf.open(name) as raw:
            if name.lower().endswith(".json"):
                return parse_json(json.load(io.TextIOWrapper(raw, encoding="utf-8-sig"))), name
            return parse_html(io.TextIOWrapper(raw, encoding="utf-8-sig").read()), name


def find_zips(dirs: list[Path]) -> list[Path]:
    out: list[Path] = []
    for d in dirs:
        for root, _subdirs, files in os.walk(d):
            if Path(root).relative_to(d).parts.__len__() > 3:
                continue
            out += [Path(root) / f for f in files if f.lower().endswith(".zip") and "takeout" in f.lower()]
    return sorted(set(out))


def zip_key(p: Path) -> tuple[str, dict]:
    st = p.stat()
    return p.name, {"size": st.st_size, "mtime": int(st.st_mtime)}


# MARK: Worker


class Worker:
    def __init__(self, url: str, state: Path, password: callable):
        self.base = url.rstrip("/")
        self.state = state
        self._password = password
        self._token: str | None = None

    def _cached_token(self) -> str | None:
        try:
            t = json.loads((self.state / "token.json").read_text(encoding="utf-8"))
            exp = datetime.fromisoformat(t["expiresAt"].replace("Z", "+00:00"))
            if exp - datetime.now(timezone.utc) > timedelta(days=1):
                return t["token"]
        except (OSError, ValueError, KeyError, TypeError):
            pass
        return None

    def _login(self) -> str:
        body = self._raw("POST", "/auth/login", {"password": self._password()}, auth=False)
        self.state.mkdir(parents=True, exist_ok=True)
        tmp = self.state / "token.json.tmp"
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            json.dump({"token": body["token"], "expiresAt": body["expiresAt"]}, f)
        os.replace(tmp, self.state / "token.json")
        return body["token"]

    def _raw(self, method: str, path: str, payload=None, auth: bool = True) -> dict:
        data = json.dumps(payload, separators=(",", ":")).encode() if payload is not None else None
        req = urllib.request.Request(self.base + path, data=data, method=method)
        req.add_header("Content-Type", "application/json")
        req.add_header("Accept", "application/json")
        req.add_header("User-Agent", USER_AGENT)
        if auth:
            req.add_header("Authorization", "Bearer " + (self._token or ""))
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                return json.loads(r.read().decode("utf-8") or "{}")
        except urllib.error.HTTPError as e:
            if e.code == 401:
                raise PermissionError("401") from None
            raise TakeoutError(f"The Worker answered {e.code} on {path}") from None
        except urllib.error.URLError as e:
            raise TakeoutError(f"Cannot reach the Worker ({e.reason})") from None

    def call(self, method: str, path: str, payload=None) -> dict:
        try:
            if not self._token:
                self._token = self._cached_token() or self._login()
            try:
                return self._raw(method, path, payload)
            except PermissionError:
                self._token = self._login()
                return self._raw(method, path, payload)
        except PermissionError:
            raise TakeoutError("The Worker refused the login (wrong password?)") from None


def password_from(config: Config):
    def read() -> str:
        if os.environ.get("NOWFROG_PASSWORD"):
            return os.environ["NOWFROG_PASSWORD"]
        if not config.credentials:
            raise TakeoutError("No password: set `credentials` in config.toml (the nowfrog server credentials file) "
                               "or NOWFROG_PASSWORD")
        try:
            text = config.credentials.read_text(encoding="utf-8")
        except OSError:
            raise TakeoutError(f"Cannot read the credentials file set in config.toml") from None
        m = re.search(r"Password[^\n]*\n(?:\s*\n)*[ \t]{4,}(\S+)", text)
        if not m:
            raise TakeoutError("The credentials file has no indented password line after 'Password'")
        return m.group(1)
    return read


# MARK: Run


def dedupe(rows: list[tuple[str, int, int]]) -> list[tuple[str, int, int]]:
    by: dict[tuple[str, int], int] = {}
    for vid, t, f in rows:
        by[(vid, t)] = by.get((vid, t), 0) | f
    return sorted(((v, t, f) for (v, t), f in by.items()), key=lambda r: (r[1], r[0]))


def run_id(now: datetime | None = None) -> str:
    """Tags every POST of one run, so the Worker counts its chunks as one import (Today's "N views" card)."""
    now = now or datetime.now(timezone.utc)
    return f"{now.strftime('%Y%m%dT%H%M%SZ')}-{os.getpid()}"


def run(config: Config, worker: Worker | None, out=print, check_photos=nfphotos_running, resend: bool = False) -> dict:
    if check_photos():
        out("The photo pipeline (nfphotos) is running: nothing done. Run this again when it has finished.")
        return {"skipped": "nfphotos"}
    state = load_state(config.state)
    zips = find_zips(config.takeout_dirs)
    out(f"Takeout folders: {len(config.takeout_dirs)} · zip files found: {len(zips)}")
    new: list[tuple[Path, str, dict]] = []
    for z in zips:
        try:
            name, sig = zip_key(z)
        except OSError:
            continue
        if state["zips"].get(name, {}).get("size") == sig["size"] and state["zips"][name].get("mtime") == sig["mtime"]:
            continue
        new.append((z, name, sig))
    rows: list[tuple[str, int, int]] = []
    histories = 0
    totals = Parsed()
    read_ok: list[tuple[str, dict]] = []
    for z, name, sig in new:
        try:
            parsed, member = read_zip(z)
        except (OSError, zipfile.BadZipFile, ValueError) as e:
            out(f"  Could not read {name} yet ({type(e).__name__}): it will be tried again next time.")
            continue
        if parsed is None:
            read_ok.append((name, {**sig, "history": False}))
            continue
        histories += 1
        rows += parsed.rows
        for k in ("ads", "removed", "music", "other", "bad_dates"):
            setattr(totals, k, getattr(totals, k) + getattr(parsed, k))
        read_ok.append((name, {**sig, "history": True, "views": len(parsed.rows)}))
    rows = dedupe(rows)
    sent = set() if resend else load_sent(config.state)
    fresh = [r for r in rows if (r[0], r[1]) not in sent]
    out(f"New zips read: {len(new)} · with a watch history: {histories} · views: {len(rows)} "
        f"({len({r[0] for r in rows})} videos) · new for the Worker: {len(fresh)}")
    if histories:
        out(f"  Skipped: ads {totals.ads}, removed videos {totals.removed}, YouTube Music {totals.music}, "
            f"other {totals.other}, unreadable dates {totals.bad_dates}")
    report = {"zips": len(zips), "newZips": len(new), "histories": histories, "views": len(rows), "sent": 0}
    if worker is None:
        out("Dry run: nothing sent.")
        return report
    rid = run_id()
    for i in range(0, len(fresh), CHUNK):
        chunk = fresh[i:i + CHUNK]
        r = worker.call("POST", "/youtube/history", {"entries": [list(x) for x in chunk], "run": rid})
        append_sent(config.state, chunk)
        report["sent"] += len(chunk)
        report["workerViews"] = r.get("views")
        report["pending"] = r.get("pending")
    for name, info in read_ok:
        state["zips"][name] = info
    save_state(config.state, state)
    for _ in range(MAX_FILL_ROUNDS):
        r = worker.call("POST", "/youtube/fill")
        report["pending"] = r.get("pending", 0)
        if r.get("error"):
            out(f"Durations: {r['error']} ({report['pending']} videos still waiting; the next run goes on).")
            break
        if not r.get("pending") or not r.get("looked"):
            break
    out(f"Sent: {report['sent']} views · durations still to look up: {report.get('pending', 0)}")
    return report


class RunLog:
    """Prints and keeps every line; `last-run.log` gets them at the end of the run (rewritten each time)."""

    def __init__(self, echo=print):
        self.echo = echo
        self.started = datetime.now(timezone.utc)
        self.lines: list[str] = []

    def __call__(self, line: str = "") -> None:
        self.lines.append(line)
        try:
            self.echo(line)
        except (OSError, ValueError):
            pass  # no console (scheduled task)

    def write(self, state: Path, code: int) -> None:
        ended = datetime.now(timezone.utc)
        text = "\n".join([f"nowfrog YouTube Takeout · started {self.started.isoformat(timespec='seconds')}",
                          *self.lines,
                          f"Exit code {code} · ended {ended.isoformat(timespec='seconds')}", ""])
        try:
            state.mkdir(parents=True, exist_ok=True)
            tmp = state / (LOG_NAME + ".tmp")
            with open(tmp, "w", encoding="utf-8", newline="\n") as f:
                f.write(text)
            os.replace(tmp, state / LOG_NAME)
        except OSError:
            pass


def main(argv: list[str] | None = None, check_photos=nfphotos_running) -> int:
    ap = argparse.ArgumentParser(description="Import the YouTube watch history from Google Takeout into nowfrog.")
    ap.add_argument("--config", type=Path, help="config.toml (default: %%LOCALAPPDATA%%\\nowfrog-youtube\\config.toml)")
    ap.add_argument("--takeout-dir", type=Path, action="append", help="a Takeout folder (overrides config.toml)")
    ap.add_argument("--dry-run", action="store_true", help="read and count, send nothing, remember nothing")
    ap.add_argument("--resend", action="store_true", help="send every view again (the Worker dedupes)")
    ap.add_argument("--no-pause", action="store_true",
                    help="unattended run (scheduled task): youtube-takeout.cmd does not wait for a key at the end")
    ap.add_argument("--state-dir", type=Path, help=argparse.SUPPRESS)
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return EXIT_OK if e.code in (0, None) else EXIT_USAGE
    state = args.state_dir or state_dir()
    log = RunLog()
    code = EXIT_OK
    try:
        config = load_config(args.config, state)
        if args.takeout_dir:
            config.takeout_dirs = args.takeout_dir
        worker = None
        if not args.dry_run:
            if not config.url:
                raise TakeoutError("No Worker address: set `url` in config.toml (or App/Config/services.json)")
            worker = Worker(config.url, config.state, password_from(config))
        run(config, worker, out=log, check_photos=check_photos, resend=args.resend)
    except TakeoutError as e:
        log(f"Error: {e}")
        code = EXIT_ERROR
    except Exception as e:  # noqa: BLE001 - an unattended run must leave a trace in the log
        log(f"Unexpected error ({type(e).__name__}): it will be tried again next time.")
        log("".join(traceback.format_exception_only(type(e), e)).strip())
        code = EXIT_ERROR
    log.write(state, code)
    return code


if __name__ == "__main__":
    sys.exit(main())

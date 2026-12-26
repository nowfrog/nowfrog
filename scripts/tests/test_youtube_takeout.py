"""Tests for scripts/youtube_takeout.py (synthetic fixtures only: fake video ids, never real history).

Run: python -I -X utf8 scripts/tests/test_youtube_takeout.py -v
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
import threading
import unittest
import zipfile
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import youtube_takeout as yt  # noqa: E402

FIX = HERE / "fixtures" / "youtube-takeout"


def ts(y, mo, d, h=0, mi=0, s=0) -> int:
    return int(datetime(y, mo, d, h, mi, s, tzinfo=timezone.utc).timestamp())


def make_zip(path: Path, members: dict[str, bytes]) -> Path:
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in members.items():
            z.writestr(name, data)
    return path


class ParsingTests(unittest.TestCase):
    def test_json_keeps_views_and_skips_ads_removed_music_and_posts(self):
        p = yt.parse_json(json.loads((FIX / "watch-history.json").read_text(encoding="utf-8")))
        self.assertEqual(p.rows, [
            ("FAKEvid0001", ts(2026, 12, 20, 10), 0),
            ("FAKEshort01", ts(2026, 12, 20, 10, 5), 1),
            ("FAKEvid0001", ts(2026, 12, 21, 20), 0),
        ])
        self.assertEqual((p.ads, p.removed, p.music, p.other), (1, 1, 1, 1))

    def test_italian_html_with_dates_and_zones(self):
        p = yt.parse_html((FIX / "cronologia visualizzazioni.html").read_text(encoding="utf-8"))
        self.assertEqual(p.rows, [
            ("FAKEvid0001", ts(2026, 12, 20, 10), 0),
            ("FAKEvid0002", ts(2026, 6, 30, 22, 30), 0),
        ])
        self.assertEqual((p.ads, p.removed, p.music), (1, 1, 1))

    def test_english_activity_dates(self):
        self.assertEqual(yt.parse_activity_date("Dec 20, 2026, 11:00:00 AM CET"), ts(2026, 12, 20, 10))
        self.assertEqual(yt.parse_activity_date("Dec 20, 2026, 12:30:00\u202fAM GMT"), ts(2026, 12, 20, 0, 30))
        self.assertEqual(yt.parse_activity_date("Jul 1, 2026, 3:04:05 PM GMT+02:00"), ts(2026, 7, 1, 13, 4, 5))
        self.assertEqual(yt.parse_activity_date("20 dic 2026, 11:00:00 CET"), ts(2026, 12, 20, 10))
        self.assertIsNone(yt.parse_activity_date("20 dic 2026, 11:00:00 XYZT"))
        self.assertIsNone(yt.parse_activity_date("nonsense"))

    def test_links(self):
        self.assertEqual(yt.video_from_url("https://www.youtube.com/watch?v=FAKEvid0001&t=10s"), ("FAKEvid0001", 0))
        self.assertEqual(yt.video_from_url("https://youtu.be/FAKEvid0001"), ("FAKEvid0001", 0))
        self.assertEqual(yt.video_from_url("https://m.youtube.com/shorts/FAKEshort01"), ("FAKEshort01", 1))
        self.assertIsNone(yt.video_from_url("https://music.youtube.com/watch?v=FAKEsong001"))
        self.assertIsNone(yt.video_from_url("https://www.youtube.com/channel/UCx"))
        self.assertIsNone(yt.video_from_url("https://example.com/watch?v=FAKEvid0001"))
        self.assertIsNone(yt.video_from_url(None))

    def test_history_members_italian_and_english_json_first(self):
        names = [
            "Takeout/YouTube e YouTube Music/cronologia/cronologia delle ricerche.html",
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.html",
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json",
            "Takeout/YouTube and YouTube Music/history/watch-history.json",
            "Takeout/Chrome/History.json",
        ]
        self.assertEqual(yt.history_members(names), [
            "Takeout/YouTube and YouTube Music/history/watch-history.json",
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json",
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.html",
        ])

    def test_dedupe_merges_the_shorts_hint(self):
        self.assertEqual(yt.dedupe([("b", 2, 0), ("a", 1, 0), ("a", 1, 1), ("a", 3, 0)]),
                         [("a", 1, 1), ("b", 2, 0), ("a", 3, 0)])


class FakeWorker(BaseHTTPRequestHandler):
    log: list = []
    store: set = set()
    password = "fixture-password"  # secrets-ok
    pending = 2

    def log_message(self, *a):
        pass

    def _send(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(n) or b"{}")
        cls = type(self)
        if self.path == "/auth/login":
            if body.get("password") != cls.password:
                return self._send(401, {"error": "Wrong password"})
            return self._send(200, {"token": "tok-1", "expiresAt": "2099-01-01T00:00:00.000Z"})
        if self.headers.get("Authorization") != "Bearer tok-1":
            return self._send(401, {"error": "Unauthorized"})
        cls.log.append((self.path, body))
        if self.path == "/youtube/history":
            before = len(cls.store)
            cls.store |= {(e[0], e[1]) for e in body["entries"]}
            return self._send(200, {"added": len(cls.store) - before, "views": len(cls.store), "pending": cls.pending})
        if self.path == "/youtube/fill":
            cls.pending = max(0, cls.pending - 1)
            return self._send(200, {"looked": 50, "pending": cls.pending})
        self._send(404, {})


class RunTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.drive = root / "Drive"
        self.takeout = self.drive / "5 - Backups" / "Google Takeout"
        self.takeout.mkdir(parents=True)
        (self.drive / "0 - Fix" / "Takeout").mkdir(parents=True)
        self.state = root / "state"
        history = (FIX / "watch-history.json").read_bytes()
        make_zip(self.takeout / "takeout-20261225T000000Z-001.zip", {"Takeout/Chrome/History.json": b"{}"})
        make_zip(self.takeout / "takeout-20261225T000000Z-002.zip", {
            "Takeout/YouTube and YouTube Music/history/watch-history.json": history,
            "Takeout/YouTube and YouTube Music/history/search-history.json": b"[]",
        })
        FakeWorker.log, FakeWorker.store, FakeWorker.pending = [], set(), 2
        self.server = HTTPServer(("127.0.0.1", 0), FakeWorker)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        self.lines: list[str] = []

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def config(self) -> yt.Config:
        return yt.Config(takeout_dirs=yt.find_takeout_dirs(self.drive), url=self.url, credentials=None, state=self.state)

    def worker(self) -> yt.Worker:
        return yt.Worker(self.url, self.state, lambda: FakeWorker.password)

    def test_default_folders_are_found_under_the_drive(self):
        self.assertEqual(yt.find_takeout_dirs(self.drive), sorted([self.drive / "0 - Fix" / "Takeout", self.takeout]))

    def test_config_takeout_dir_wins_and_is_not_hardcoded(self):
        cfg = Path(self.tmp.name) / "config.toml"
        cfg.write_text(f'takeout_dir = "{self.takeout.as_posix()}"\nurl = "https://w.example/"\n', encoding="utf-8")
        c = yt.load_config(cfg, self.state)
        self.assertEqual(c.takeout_dirs, [self.takeout])
        self.assertEqual(c.url, "https://w.example/")

    def test_imports_once_idempotent_and_never_touches_the_zips(self):
        before = {p.name: (p.stat().st_size, p.stat().st_mtime) for p in self.takeout.iterdir()}
        r = yt.run(self.config(), self.worker(), out=self.lines.append, check_photos=lambda: False)
        self.assertEqual(r["zips"], 2)
        self.assertEqual(r["histories"], 1)
        self.assertEqual(r["views"], 3)
        self.assertEqual(r["sent"], 3)
        self.assertEqual(r["pending"], 0)
        self.assertEqual(len(FakeWorker.store), 3)
        sent = [b for p, b in FakeWorker.log if p == "/youtube/history"]
        self.assertEqual(sent[0]["entries"][1], ["FAKEshort01", ts(2026, 12, 20, 10, 5), 1])
        self.assertRegex(sent[0]["run"], r"^\d{8}T\d{6}Z-\d+$")  # one id per run: the Worker counts it as one import
        self.assertTrue(all(len(e) == 3 for e in sent[0]["entries"]))  # ids and times only: no titles
        # nothing was extracted next to the zips, nothing changed
        self.assertEqual({p.name: (p.stat().st_size, p.stat().st_mtime) for p in self.takeout.iterdir()}, before)
        # the token is cached, never printed
        self.assertTrue((self.state / "token.json").is_file())
        self.assertFalse(any("tok-1" in l or FakeWorker.password in l for l in self.lines))

        # second run: nothing new
        FakeWorker.log = []
        r2 = yt.run(self.config(), self.worker(), out=self.lines.append, check_photos=lambda: False)
        self.assertEqual((r2["newZips"], r2["sent"]), (0, 0))
        self.assertEqual([p for p, _ in FakeWorker.log], ["/youtube/fill"])

        # a new export with the whole history plus one more view: only that one is sent
        more = json.loads((FIX / "watch-history.json").read_text(encoding="utf-8"))
        more.append({"header": "YouTube", "titleUrl": "https://www.youtube.com/watch?v=FAKEvid0003",
                     "time": "2027-02-01T08:00:00Z", "products": ["YouTube"]})
        make_zip(self.takeout / "takeout-20270225T000000Z-001.zip", {
            "Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json": json.dumps(more).encode()})
        r3 = yt.run(self.config(), self.worker(), out=self.lines.append, check_photos=lambda: False)
        self.assertEqual((r3["newZips"], r3["views"], r3["sent"]), (1, 4, 1))
        self.assertEqual(len(FakeWorker.store), 4)

    def test_nothing_is_done_while_nfphotos_runs(self):
        r = yt.run(self.config(), self.worker(), out=self.lines.append, check_photos=lambda: True)
        self.assertEqual(r, {"skipped": "nfphotos"})
        self.assertEqual(FakeWorker.log, [])
        self.assertFalse(self.state.exists())

    def test_dry_run_sends_and_remembers_nothing(self):
        r = yt.run(self.config(), None, out=self.lines.append, check_photos=lambda: False)
        self.assertEqual((r["views"], r["sent"]), (3, 0))
        self.assertFalse((self.state / "state.json").exists())

    def test_unattended_main_logs_and_returns_exit_codes(self):
        cfg = Path(self.tmp.name) / "config.toml"
        cfg.write_text(f'takeout_dir = "{self.takeout.as_posix()}"\nurl = "{self.url}"\n', encoding="utf-8")
        os.environ["NOWFROG_PASSWORD"] = FakeWorker.password
        try:
            args = ["--config", str(cfg), "--state-dir", str(self.state), "--no-pause"]
            self.assertEqual(yt.main(args, check_photos=lambda: False), yt.EXIT_OK)
            log = (self.state / yt.LOG_NAME).read_text(encoding="utf-8")
            self.assertIn("Sent: 3 views", log)
            self.assertIn("Exit code 0", log)
            self.assertNotIn(FakeWorker.password, log)
            self.assertNotIn("tok-1", log)

            # nfphotos running: skipped quietly, still exit 0, and the log says why
            self.assertEqual(yt.main(args, check_photos=lambda: True), yt.EXIT_OK)
            self.assertIn("nfphotos", (self.state / yt.LOG_NAME).read_text(encoding="utf-8"))

            # the Worker refuses the password: exit 1, logged
            os.environ["NOWFROG_PASSWORD"] = "wrong"  # secrets-ok
            (self.state / "token.json").unlink()
            make_zip(self.takeout / "takeout-20270225T000000Z-001.zip", {
                "Takeout/YouTube and YouTube Music/history/watch-history.json": b'[{"header": "YouTube", '
                b'"titleUrl": "https://www.youtube.com/watch?v=FAKEvid0009", "time": "2027-02-01T08:00:00Z"}]'})
            self.assertEqual(yt.main(args, check_photos=lambda: False), yt.EXIT_ERROR)
            log = (self.state / yt.LOG_NAME).read_text(encoding="utf-8")
            self.assertIn("refused the login", log)
            self.assertIn("Exit code 1", log)
        finally:
            os.environ.pop("NOWFROG_PASSWORD", None)

        # wrong arguments: exit 2, nothing written
        self.assertEqual(yt.main(["--bogus"], check_photos=lambda: False), yt.EXIT_USAGE)

    def test_password_from_the_credentials_file(self):
        creds = Path(self.tmp.name) / "creds.md"
        creds.write_text("# server\n\nPassword for the app:\n\n    fixture-password\n\nOther\n", encoding="utf-8")  # secrets-ok
        c = yt.Config(takeout_dirs=[], url=None, credentials=creds, state=self.state)
        os.environ.pop("NOWFROG_PASSWORD", None)
        self.assertEqual(yt.password_from(c)(), "fixture-password")  # secrets-ok


if __name__ == "__main__":
    unittest.main()

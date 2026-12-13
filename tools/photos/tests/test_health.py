from datetime import datetime
from pathlib import Path

from nfphotos import health
from nfphotos.config import make_config
from nfphotos.models import FACE_MODELS

ACC = "0123456789abcdef0123456789abcdef"
LOGGED = f"""
 \x1b[33m⛅️ wrangler 4.173.1\x1b[0m
Getting User settings...
👋 You are logged in with an OAuth Token, associated with the email someone@example.com.
┌──────────────────┬──────────────────────────────────┐
│ Account Name     │ Account ID                       │
├──────────────────┼──────────────────────────────────┤
│ Someone's Account │ {ACC} │
└──────────────────┴──────────────────────────────────┘
"""
NOT_LOGGED = "Getting User settings...\nYou are not authenticated. Please run `wrangler login`.\n"


class R:
    def __init__(self, rc=0, out="", err=""):
        self.returncode, self.stdout, self.stderr = rc, out, err


def test_parse_version():
    assert health.parse_version("Python 3.12.4") == (3, 12, 4)
    assert health.parse_version("v20.11.1\n") == (20, 11, 1)
    assert health.parse_version("3.14") == (3, 14)
    assert health.parse_version("Python was not found; run without arguments to install") is None
    assert health.parse_version("") is None


def test_version_at_least():
    assert health.version_at_least("Python 3.12.0", (3, 12))
    assert health.version_at_least("Python 3.14.2", (3, 12))
    assert not health.version_at_least("Python 3.11.9", (3, 12))
    assert not health.version_at_least("v18.20.0", (20,))
    assert health.version_at_least("v24.19.0", (20,))
    assert not health.version_at_least("garbage", (3, 12))


def test_parse_whoami_logged_in():
    w = health.parse_whoami(LOGGED)
    assert w.logged_in is True and w.email == "someone@example.com"
    assert w.accounts == [("Someone's Account", ACC)]


def test_parse_whoami_not_logged_in():
    w = health.parse_whoami(NOT_LOGGED)
    assert w.logged_in is False and w.accounts == []


def test_parse_whoami_unknown_is_none():
    assert health.parse_whoami("fetch failed: getaddrinfo ENOTFOUND api.cloudflare.com").logged_in is None


def test_configured_account_id(tmp_path):
    assert health.configured_account_id(tmp_path) is None
    (tmp_path / "wrangler.jsonc").write_text('{\n  // "account_id": "' + ACC + '"\n  "name": "x"\n}\n')
    assert health.configured_account_id(tmp_path) is None
    (tmp_path / "wrangler.jsonc").write_text(f'{{\n  "account_id": "{ACC}",\n}}\n')
    assert health.configured_account_id(tmp_path) == ACC
    (tmp_path / "wrangler.jsonc").unlink()
    (tmp_path / "wrangler.toml").write_text(f'name = "x"\naccount_id = "{ACC}"\n')
    assert health.configured_account_id(tmp_path) == ACC


def test_account_check():
    w = health.parse_whoami(LOGGED)
    assert health.account_ok(w, None) and health.account_ok(w, ACC)
    assert not health.account_ok(w, "f" * 32)
    assert not health.account_ok(health.parse_whoami(NOT_LOGGED), None)


def _cfg(tmp_path, upload=True):
    root = tmp_path / "Photos Archive"
    root.mkdir(exist_ok=True)
    cfg = make_config(root, state_dir=tmp_path / "st", upload=upload)
    cfg.models_dir.mkdir(parents=True, exist_ok=True)
    for n in FACE_MODELS:
        (cfg.models_dir / n).write_bytes(b"x")
    return cfg


def _worker(tmp_path):
    w = tmp_path / "worker"
    (w / "node_modules" / "wrangler").mkdir(parents=True)
    (w / "node_modules" / "wrangler" / "package.json").write_text("{}")
    return w


def test_preflight_all_good(tmp_path):
    cfg = _cfg(tmp_path)
    probs = health.preflight(cfg, runner=lambda cmd, **kw: R(0, LOGGED), which=lambda n: "C:/node/npx.cmd",
                             find_spec=lambda n: object(), worker_dir=_worker(tmp_path), say=lambda s: None)
    assert probs == []


def test_preflight_missing_packages(tmp_path):
    cfg = _cfg(tmp_path, upload=False)
    probs = health.preflight(cfg, find_spec=lambda n: None if n == "torch" else object(), say=lambda s: None)
    assert len(probs) == 1 and "torch" in probs[0]


def test_preflight_missing_face_models(tmp_path):
    cfg = _cfg(tmp_path, upload=False)
    for n in FACE_MODELS:
        (cfg.models_dir / n).unlink()
    probs = health.preflight(cfg, find_spec=lambda n: object(), say=lambda s: None)
    assert len(probs) == 1 and "modelli" in probs[0]


def test_preflight_upload_off_skips_wrangler(tmp_path):
    cfg = _cfg(tmp_path, upload=False)
    called = []
    probs = health.preflight(cfg, runner=lambda *a, **k: called.append(a), which=lambda n: None,
                             find_spec=lambda n: object(), say=lambda s: None)
    assert probs == [] and called == []


def test_preflight_no_node(tmp_path):
    cfg = _cfg(tmp_path)
    probs = health.preflight(cfg, which=lambda n: None, find_spec=lambda n: object(),
                             worker_dir=_worker(tmp_path), say=lambda s: None)
    assert len(probs) == 1 and "Node.js" in probs[0]


def test_preflight_no_worker_deps(tmp_path):
    cfg = _cfg(tmp_path)
    probs = health.preflight(cfg, runner=lambda cmd, **kw: R(0, LOGGED), which=lambda n: "npx",
                             find_spec=lambda n: object(), worker_dir=tmp_path / "worker", say=lambda s: None)
    assert len(probs) == 1 and "wrangler" in probs[0]


def test_preflight_not_logged_in(tmp_path):
    cfg = _cfg(tmp_path)
    probs = health.preflight(cfg, runner=lambda cmd, **kw: R(1, NOT_LOGGED), which=lambda n: "npx",
                             find_spec=lambda n: object(), worker_dir=_worker(tmp_path), say=lambda s: None)
    assert len(probs) == 1 and "Cloudflare" in probs[0]


def test_preflight_whoami_offline_only_warns(tmp_path):
    cfg = _cfg(tmp_path)
    said = []
    probs = health.preflight(cfg, runner=lambda cmd, **kw: R(1, "", "fetch failed"), which=lambda n: "npx",
                             find_spec=lambda n: object(), worker_dir=_worker(tmp_path), say=said.append)
    assert probs == [] and any("Cloudflare" in s for s in said)


def test_preflight_runner_exception_only_warns(tmp_path):
    cfg = _cfg(tmp_path)

    def boom(*a, **k):
        raise OSError("timeout")

    said = []
    probs = health.preflight(cfg, runner=boom, which=lambda n: "npx", find_spec=lambda n: object(),
                             worker_dir=_worker(tmp_path), say=said.append)
    assert probs == [] and said


def test_report_crash_writes_log(tmp_path):
    try:
        raise ValueError("kaboom")
    except ValueError:
        log = health.report_crash(tmp_path / "st", ["process"], now=datetime(2026, 12, 13, 9, 0, 0))
    text = log.read_text(encoding="utf-8")
    assert log.name == "errori.log" and "2026-12-13 09:00:00" in text
    assert "ValueError: kaboom" in text and "Traceback" in text and "process" in text


def test_report_crash_rotates_big_log(tmp_path):
    st = tmp_path / "st"
    st.mkdir()
    (st / "errori.log").write_text("x" * (health.LOG_MAX + 1), encoding="utf-8")
    try:
        raise ValueError("again")
    except ValueError:
        log = health.report_crash(st, [])
    assert (st / "errori.log.1").stat().st_size > health.LOG_MAX
    assert "again" in log.read_text(encoding="utf-8") and log.stat().st_size < 10_000


def test_report_crash_unwritable_state_still_returns(tmp_path):
    blocker = tmp_path / "file"
    blocker.write_text("not a dir")
    try:
        raise ValueError("x")
    except ValueError:
        assert health.report_crash(blocker / "st", []) is None

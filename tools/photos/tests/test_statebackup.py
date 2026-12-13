import json
import os
import sqlite3
from datetime import datetime
from pathlib import Path

import pytest

from nfphotos import statebackup as sb
from nfphotos.store import Store


def _state(tmp_path: Path, photos: int = 2, uploaded: str = "p0001.bin\nvocab:abc\n") -> Path:
    st = tmp_path / "st"
    with Store(st / "index.db") as s:
        for i in range(photos):
            s.db.execute("INSERT INTO photos(id, src_hash, rel_path, kind) VALUES(?,?,?,?)",
                         (f"id{i}", f"h{i}", f"2020/{i}.jpg", "photo"))
            s.db.execute("INSERT INTO thumbs(id, pack, off, len) VALUES(?,?,?,?)", (f"id{i}", "p0001.bin", i, 1))
        s.db.commit()
    (st / "config.toml").write_text('parent = "X:/Backups"\nname_prefix = "Photos Archive"\nupload = false\n',
                                    encoding="utf-8")
    (st / "export").mkdir()
    (st / "export" / "uploaded.txt").write_text(uploaded, encoding="utf-8")
    return st


def _count(db: Path) -> int:
    c = sqlite3.connect(db)
    try:
        return c.execute("SELECT count(*) FROM photos").fetchone()[0]
    finally:
        c.close()


def test_backup_copies_db_config_and_ledger(tmp_path):
    st = _state(tmp_path)
    root = tmp_path / "Photos Archive"
    root.mkdir()
    written = sb.backup_state(st, root, now=datetime(2026, 12, 13, 10, 0, 0))
    dest = root / ".nowfrog"
    assert written == ["index.db", "config.toml", "export/uploaded.txt"]
    assert _count(dest / "index.db") == 2
    assert (dest / "config.toml").read_text(encoding="utf-8").startswith('parent = "X:/Backups"')
    assert (dest / "export" / "uploaded.txt").read_text(encoding="utf-8") == "p0001.bin\nvocab:abc\n"
    meta = json.loads((dest / "backup.json").read_text(encoding="utf-8"))
    assert meta["time"] == "2026-12-13T10:00:00" and meta["photos"] == 2
    assert set(meta["files"]) == {"index.db", "config.toml", "export/uploaded.txt"}
    assert not list(dest.rglob("*.tmp")) and not list(st.glob("*.tmp"))


def test_backup_is_consistent_while_the_db_is_open(tmp_path):
    st = _state(tmp_path)
    root = tmp_path / "lib"
    root.mkdir()
    with Store(st / "index.db") as s:
        s.db.execute("INSERT INTO photos(id, src_hash, rel_path, kind) VALUES('x','hx','2020/x.jpg','photo')")
        s.db.commit()
        sb.backup_state(st, root)
    assert _count(root / ".nowfrog" / "index.db") == 3


def test_unchanged_state_is_not_copied_again(tmp_path):
    st = _state(tmp_path)
    root = tmp_path / "lib"
    root.mkdir()
    sb.backup_state(st, root, now=datetime(2026, 12, 13, 10, 0, 0))
    copied = []
    written = sb.backup_state(st, root, now=datetime(2026, 12, 14, 10, 0, 0),
                              copy=lambda s, d: copied.append(d.name))
    assert written == [] and copied == []
    meta = json.loads((root / ".nowfrog" / "backup.json").read_text(encoding="utf-8"))
    assert meta["time"] == "2026-12-13T10:00:00"  # time of the last change


def test_only_changed_files_are_copied(tmp_path):
    st = _state(tmp_path)
    root = tmp_path / "lib"
    root.mkdir()
    sb.backup_state(st, root, now=datetime(2026, 12, 13, 10, 0, 0))
    (st / "export" / "uploaded.txt").write_text("p0001.bin\np0002.bin\n", encoding="utf-8")
    written = sb.backup_state(st, root, now=datetime(2026, 12, 14, 10, 0, 0))
    assert written == ["export/uploaded.txt"]
    meta = json.loads((root / ".nowfrog" / "backup.json").read_text(encoding="utf-8"))
    assert meta["time"] == "2026-12-14T10:00:00"


def test_missing_copy_is_rewritten_even_if_hash_known(tmp_path):
    st = _state(tmp_path)
    root = tmp_path / "lib"
    root.mkdir()
    sb.backup_state(st, root)
    (root / ".nowfrog" / "config.toml").unlink()
    assert sb.backup_state(st, root) == ["config.toml"]


def test_failed_copy_leaves_previous_backup_intact(tmp_path):
    st = _state(tmp_path)
    root = tmp_path / "lib"
    root.mkdir()
    sb.backup_state(st, root, now=datetime(2026, 12, 13, 10, 0, 0))
    before = (root / ".nowfrog" / "index.db").read_bytes()
    with Store(st / "index.db") as s:
        s.db.execute("INSERT INTO photos(id, src_hash, rel_path, kind) VALUES('x','hx','2020/x.jpg','photo')")
        s.db.commit()

    def broken(src: Path, dst: Path) -> None:  # dst is atomic_copy's temp file
        dst.write_bytes(b"half")
        raise OSError("disk full")

    with pytest.raises(OSError):
        sb.backup_state(st, root, copy=lambda s, d: sb.atomic_copy(s, d, _copy=broken))
    assert (root / ".nowfrog" / "index.db").read_bytes() == before
    assert not list((root / ".nowfrog").rglob("*.tmp"))
    meta = json.loads((root / ".nowfrog" / "backup.json").read_text(encoding="utf-8"))
    assert meta["time"] == "2026-12-13T10:00:00"


def test_atomic_copy_replaces_in_one_step(tmp_path):
    src = tmp_path / "a"
    src.write_bytes(b"new")
    dst = tmp_path / "out" / "a"
    dst.parent.mkdir()
    dst.write_bytes(b"old")
    sb.atomic_copy(src, dst)
    assert dst.read_bytes() == b"new" and not (dst.parent / "a.tmp").exists()


def test_backup_after_run_never_raises(tmp_path, capsys):
    st = _state(tmp_path)
    assert sb.backup_after_run(st, tmp_path / "missing-root") is False
    assert "copia di sicurezza" in capsys.readouterr().out


# --- restore -------------------------------------------------------------------------------------

def _backup_of(tmp_path: Path, photos: int = 3, when=datetime(2026, 12, 13, 10, 0, 0), **kw) -> Path:
    src = _state(tmp_path / "old", photos=photos, **kw)
    root = tmp_path / "lib"
    root.mkdir(exist_ok=True)
    sb.backup_state(src, root, now=when)
    return root / ".nowfrog"


def test_plan_without_backup_does_nothing(tmp_path):
    assert sb.plan_restore(tmp_path / "st", tmp_path / "lib" / ".nowfrog").action == "none"


def test_plan_restores_when_no_local_db(tmp_path):
    bdir = _backup_of(tmp_path)
    p = sb.plan_restore(tmp_path / "new", bdir)
    assert p.action == "restore" and p.backup_photos == 3


def test_plan_keeps_a_newer_local_db(tmp_path):
    bdir = _backup_of(tmp_path, when=datetime(2026, 12, 1, 10, 0, 0))
    st = _state(tmp_path / "here", photos=5)
    os.utime(st / "index.db", (datetime(2026, 12, 13).timestamp(),) * 2)
    p = sb.plan_restore(st, bdir)
    assert p.action == "keep" and p.local_photos == 5


def test_plan_asks_when_backup_is_newer(tmp_path):
    bdir = _backup_of(tmp_path, when=datetime(2026, 12, 13, 10, 0, 0))
    st = _state(tmp_path / "here", photos=1)
    os.utime(st / "index.db", (datetime(2026, 12, 1).timestamp(),) * 2)
    p = sb.plan_restore(st, bdir)
    assert p.action == "ask" and p.local_photos == 1 and p.backup_photos == 3


def test_restore_on_a_new_pc(tmp_path):
    bdir = _backup_of(tmp_path)
    new = tmp_path / "new"
    new.mkdir()
    (new / "config.toml").write_text('parent = "D:/Drive/Backups"\nname_prefix = "Photos Archive"\n',
                                     encoding="utf-8")
    asked = []
    assert sb.restore_state(new, bdir, ask=lambda q: asked.append(q) or False, say=lambda s: None) == "restored"
    assert asked == []
    assert _count(new / "index.db") == 3
    assert (new / "export" / "uploaded.txt").read_text(encoding="utf-8") == "p0001.bin\nvocab:abc\n"
    cfg = (new / "config.toml").read_text(encoding="utf-8")
    assert 'parent = "D:/Drive/Backups"' in cfg and "X:/Backups" not in cfg and "upload = false" in cfg


def test_restore_never_overwrites_without_asking(tmp_path):
    bdir = _backup_of(tmp_path, when=datetime(2026, 12, 13, 10, 0, 0))
    st = _state(tmp_path / "here", photos=1)
    os.utime(st / "index.db", (datetime(2026, 12, 1).timestamp(),) * 2)
    asked = []
    assert sb.restore_state(st, bdir, ask=lambda q: asked.append(q) or False, say=lambda s: None) == "kept"
    assert len(asked) == 1 and _count(st / "index.db") == 1


def test_restore_over_local_when_confirmed_keeps_the_old_copy(tmp_path):
    bdir = _backup_of(tmp_path, when=datetime(2026, 12, 13, 10, 0, 0))
    st = _state(tmp_path / "here", photos=1)
    os.utime(st / "index.db", (datetime(2026, 12, 1).timestamp(),) * 2)
    assert sb.restore_state(st, bdir, ask=lambda q: True, say=lambda s: None) == "restored"
    assert _count(st / "index.db") == 3
    assert _count(st / "index.db.prima-del-ripristino") == 1


def test_restore_refuses_a_corrupt_backup(tmp_path):
    bdir = _backup_of(tmp_path)
    (bdir / "index.db").write_bytes(b"SQLite format 3\x00" + b"\x00" * 200)
    new = tmp_path / "new"
    new.mkdir()
    msgs = []
    assert sb.restore_state(new, bdir, ask=lambda q: True, say=msgs.append) == "failed"
    assert not (new / "index.db").exists()
    assert any("non è leggibile" in m for m in msgs)


def test_restore_drops_thumbs_of_packs_that_never_reached_r2(tmp_path):
    src = _state(tmp_path / "old", photos=2, uploaded="")  # p0001.bin built but never uploaded
    root = tmp_path / "lib"
    root.mkdir()
    sb.backup_state(src, root)
    new = tmp_path / "new"
    new.mkdir()
    assert sb.restore_state(new, root / ".nowfrog", ask=lambda q: True, say=lambda s: None) == "restored"
    with Store(new / "index.db") as s:
        assert len(s.without_thumb()) == 2


def test_restore_keeps_thumbs_of_uploaded_packs(tmp_path):
    bdir = _backup_of(tmp_path)
    new = tmp_path / "new"
    new.mkdir()
    sb.restore_state(new, bdir, ask=lambda q: True, say=lambda s: None)
    with Store(new / "index.db") as s:
        assert s.without_thumb() == []


def test_merge_config_keeps_machine_keys_and_comments():
    backup = '# mine\nparent = "X:/B"\nname_prefix = "Photos Archive"\nupload = false\nroot = "X:/B/P"\n'
    local = 'parent = "G:/Il mio Drive/5 - Backups"\nname_prefix = "Photos Archive"\n'
    out = sb.merge_config(local, backup)
    assert out.splitlines()[0] == 'parent = "G:/Il mio Drive/5 - Backups"'
    assert "# mine" in out and "upload = false" in out and "X:/B" not in out


def test_set_key_replaces_or_adds():
    assert sb.set_key('parent = "A"\nupload = true\n', "parent", "B:/x") == 'parent = "B:/x"\nupload = true\n'
    assert sb.set_key('upload = true\n', "parent", 'C:\\a "b"') == 'parent = "C:\\\\a \\"b\\""\nupload = true\n'
    import tomllib
    assert tomllib.loads(sb.set_key("", "parent", 'C:\\a "b"'))["parent"] == 'C:\\a "b"'

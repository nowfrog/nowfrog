"""The console: phases, bars, notes, the end summary."""
import io
import sys

import pytest

from nfphotos import ui
from nfphotos.ingest import Summary


class Tty(io.StringIO):
    encoding = "utf-8"

    def isatty(self):
        return True


def test_phases_are_numbered_and_say_when_there_is_nothing_to_do(capsys):
    ui.start(2)
    ui.phase("Prima")
    assert list(ui.track([], str)) == []
    ui.phase("Seconda")
    assert list(ui.track([1, 2, 3], str, "file")) == [1, 2, 3]
    out = capsys.readouterr().out
    assert "[1/2] Prima" in out and "nothing new" in out
    assert "[2/2] Seconda" in out and "✓ 3 file in 0 s" in out


def test_without_a_console_one_line_every_tenth(capsys):
    list(ui.track(range(200), str))
    out = capsys.readouterr().out.splitlines()
    assert len(out) == 10 and "20/200  10%" in out[0] and "\r" not in "".join(out)


def test_the_bar_is_redrawn_in_place_and_cleared_for_a_note(monkeypatch, capsys):
    tty = Tty()
    monkeypatch.setattr(sys, "stdout", tty)
    for x in ui.track(["a.jpg", "b.jpg"], str):
        if x == "b.jpg":
            ui.note("damaged photo: b.jpg")
    out = tty.getvalue()
    assert "1/2  50%" in out and "b.jpg" in out
    assert out.endswith("✓ 2 photos in 0 s\n")
    assert "\n" not in out[: out.rindex("\r")], "one line, rewritten"


def test_time_left_follows_the_pace():
    b = ui.Bar(100, live=False)
    b.n = 10
    assert "10/100  10%  about 9 min left" in b.line(b.t0 + 60)
    b.n = 1
    assert "40 s so far" in b.line(b.t0 + 40)


def test_an_old_code_page_never_breaks_the_run(monkeypatch):
    raw = io.BytesIO()
    monkeypatch.setattr(sys, "stdout", io.TextIOWrapper(raw, encoding="cp1252"))
    list(ui.track(range(10), str))
    sys.stdout.flush()
    assert b"OK 10 photos" in raw.getvalue() and b"#" in raw.getvalue()


def test_silent_shows_only_notes(capsys):
    with ui.silent():
        ui.phase("x")
        list(ui.track(range(30), str))
        ui.note("problema")
    cap = capsys.readouterr()
    assert cap.out == "" and "problema" in cap.err


def test_a_failure_inside_is_not_reported_as_done(capsys):
    with pytest.raises(ValueError):
        for _ in ui.track([1, 2], str):
            raise ValueError
    assert "✓" not in capsys.readouterr().out and ui._bar is None


@pytest.mark.parametrize("s,text", [(4, "4 s"), (90, "2 min"), (3700, "1 h 02 min")])
def test_durations(s, text):
    assert ui.duration(s) == text


def test_the_end_shows_only_what_happened():
    out = Summary(processed=334, converted=12, damaged=["2017/x_2.jpg"]).screen(1700)
    assert "DONE in 28 min" in out and "334" in out and "2017/x_2.jpg" in out
    assert "Duplicates" not in out and "rror" not in out
    assert "Nothing new" in Summary().screen(2)
    assert "with errors: 1" in Summary(errors=["a"]).screen(2)


def test_one_is_singular(capsys):
    list(ui.track([1], str, "damaged photos checked"))
    assert "✓ 1 damaged photo checked in" in capsys.readouterr().out


def test_a_big_file_shows_how_much_has_arrived(tmp_path, monkeypatch):
    from nfphotos import driveread

    monkeypatch.setattr(driveread, "BIG", 1)
    f = tmp_path / "film.mp4"
    f.write_bytes(b"x" * (5 << 20))
    seen = []
    with ui.bar(3) as b:
        b.show("film.mp4")
        driveread.Reader()._chunks(f, lambda chunk: seen.append(b.part))
        assert seen[2].startswith("2 of 5 MB from Drive")
        assert b.part == ""
    ui.reading(1, 2, 5)  # no bar: nothing


def test_a_resized_window_never_leaves_a_copy_of_the_bar(monkeypatch):
    import os
    import re
    tty = Tty()
    monkeypatch.setattr(sys, "stdout", tty)
    monkeypatch.setattr(ui, "_vt", lambda: True)
    cols, now = [120], [100.0]
    monkeypatch.setattr(ui.shutil, "get_terminal_size", lambda *a: os.terminal_size((cols[0], 30)))
    b = ui.Bar(10, live=True)
    b._clock = lambda: now[0]
    b.show("a long name of a photo that is being worked on right now.jpg")
    wide = b._width
    assert wide > 50
    # While the window is being resized nothing is drawn: the terminal is still rewrapping the old line.
    for c in (100, 70, 40):
        cols[0] = c
        start = len(tty.getvalue())
        b.show("next.jpg")
        assert tty.getvalue()[start:] == ""
        now[0] += 0.1
    # Once the size holds for half a second: up to where the old line starts (rewrapped on two rows at 40),
    # everything from there down erased, then one line no wider than the window.
    now[0] += 0.5
    start = len(tty.getvalue())
    b.show("next.jpg")
    out = tty.getvalue()[start:]
    assert out.startswith("\r" + "\x1b[1A" * (-(-wide // 40) - 1) + "\x1b[J")
    text = re.sub(r"\x1b\[[0-9]*[A-Za-z]", "", out).split("\r")[-1]
    assert len(text) < 40 and text.strip()
    # Then, at the same size, the line is rewritten in place.
    start = len(tty.getvalue())
    b.show("again.jpg")
    assert tty.getvalue()[start:].startswith("\r\x1b[J")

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
    assert "[1/2] Prima" in out and "niente di nuovo" in out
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
            ui.note("foto rovinata: b.jpg")
    out = tty.getvalue()
    assert "1/2  50%" in out and "b.jpg" in out
    assert out.endswith("✓ 2 foto in 0 s\n")
    assert "\n" not in out[: out.rindex("\r")], "one line, rewritten"


def test_time_left_follows_the_pace():
    b = ui.Bar(100, live=False)
    b.n = 10
    assert "10/100  10%  circa 9 min" in b.line(b.t0 + 60)
    b.n = 1
    assert "da 40 s" in b.line(b.t0 + 40)


def test_an_old_code_page_never_breaks_the_run(monkeypatch):
    raw = io.BytesIO()
    monkeypatch.setattr(sys, "stdout", io.TextIOWrapper(raw, encoding="cp1252"))
    list(ui.track(range(10), str))
    sys.stdout.flush()
    assert b"OK 10 foto" in raw.getvalue() and b"#" in raw.getvalue()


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
    assert "FINITO in 28 min" in out and "334" in out and "2017/x_2.jpg" in out
    assert "Doppioni" not in out and "Errori" not in out
    assert "Niente di nuovo" in Summary().screen(2)
    assert "con errori: 1" in Summary(errors=["a"]).screen(2)

"""What the console shows while the script works: numbered phases, a bar with the time left, plain notes.

    [4/8] Making thumbnails
          ██████░░░░░░░░░░░░░░  102/334  30%  about 6 min left  ⠹ 2019-08-14_183205.jpg
          ✓ 334 photos in 9 min

The bar turns even while one big file is being read, so a slow download does not look like a hang. Without a console
(output in a file) there is no moving bar: one line every tenth of the work.
"""
from __future__ import annotations

import re
import os
import shutil
import sys
import threading
import time
from contextlib import contextmanager
from typing import Callable, Iterable, Iterator, TypeVar

T = TypeVar("T")
INDENT = " " * 6
BAR = 20
_SPIN = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"

_phase = 0
_phases = 0
_silent = False
_bar: "Bar | None" = None
_lock = threading.RLock()


def start(phases: int) -> None:
    """A run of `phases` numbered phases begins."""
    global _phase, _phases
    _phase, _phases = 0, phases


def duration(seconds: float) -> str:
    s = int(round(seconds))
    if s < 60:
        return f"{s} s"
    m = int(round(s / 60))
    return f"{m} min" if m < 60 else f"{m // 60} h {m % 60:02d} min"


def _one(what: str) -> str:
    return re.sub(r"\b(photo|file)s\b", r"\1", what)


def _tty() -> bool:
    try:
        return sys.stdout.isatty()
    except (AttributeError, ValueError):
        return False


_VT: bool | None = None


def _vt() -> bool:
    """The console understands escape codes (clear line, cursor up): on Windows they are switched on once."""
    global _VT
    if _VT is None:
        _VT = True
        if os.name == "nt":
            try:
                import ctypes
                k = ctypes.windll.kernel32
                h = k.GetStdHandle(-11)
                mode = ctypes.c_uint32()
                _VT = bool(k.GetConsoleMode(h, ctypes.byref(mode))) and \
                    (bool(mode.value & 4) or bool(k.SetConsoleMode(h, mode.value | 4)))
            except Exception:
                _VT = False
    return _VT


def _plain(text: str) -> str:
    """The text with what the console can't write replaced (an old code page)."""
    enc = getattr(sys.stdout, "encoding", None) or "utf-8"
    try:
        text.encode(enc)
        return text
    except UnicodeEncodeError:
        text = text.replace("█", "#").replace("░", "-").replace("✓", "OK").replace("…", "...")
        return text.encode(enc, "replace").decode(enc)


def say(text: str = "") -> None:
    if _silent:
        return
    with _lock:
        if _bar:
            _bar.clear()
        print(_plain(text), flush=True)


def note(text: str) -> None:
    """A problem with one file: on its own line, above the bar."""
    with _lock:
        if _bar:
            _bar.clear()
        print(f"{INDENT}! {text}", file=sys.stderr, flush=True)


def reading(done: int, size: int, seconds: float) -> None:
    """How much of a big file Drive has delivered, next to the bar (done >= size: nothing more to show)."""
    b = _bar
    if b:
        mb = 1 << 20
        b.part = "" if done >= size else (f"{done // mb} of {size // mb} MB from Drive"
                                          + (f" at {done / mb / seconds:.1f} MB/s" if seconds >= 2 else "") + ", ")


def phase(title: str) -> None:
    global _phase
    if _silent:
        return
    _phase += 1
    say()
    say(f"[{_phase}/{_phases}] {title}" if _phases else title)


def done(text: str) -> None:
    say(f"{INDENT}✓ {text}")


@contextmanager
def silent() -> Iterator[None]:
    """Phases and bars inside show nothing (notes still do)."""
    global _silent
    before, _silent = _silent, True
    try:
        yield
    finally:
        _silent = before


# Seconds the window's width must hold before the bar is drawn again after a resize.
SETTLE = 0.5


class Bar:
    def __init__(self, total: int, live: bool | None = None):
        self.total, self.n, self.detail = total, 0, ""
        self.part = ""  # what is being read of a big file
        self.t0 = time.monotonic()
        self.live = _tty() if live is None else live
        self._width = 0
        self._cols = 0  # the window's width at the last look
        self._still = 0.0  # when the width last changed
        self._clock = time.monotonic
        self._tenth = 0
        self._stop = threading.Event()

    def line(self, now: float | None = None) -> str:
        spent = (time.monotonic() if now is None else now) - self.t0
        full = BAR * self.n // self.total
        out = (f"{INDENT}{'█' * full}{'░' * (BAR - full)}  {self.n}/{self.total}  {100 * self.n // self.total}%"
               f"  {self._left(spent)}")
        if self.live:
            out += f"  {_SPIN[int(spent * 5) % len(_SPIN)]} {self.part}{self.detail}"
        return out

    def _left(self, spent: float) -> str:
        """Time left at the pace so far; the time spent until there is a pace."""
        if self.n < 3 or spent < 5:
            return f"{duration(spent)} so far"
        return f"about {duration(spent / self.n * (self.total - self.n))} left"

    def over(self, items: Iterable[T], name: Callable[[T], str]) -> Iterator[T]:
        """The items one by one, each shown while it is worked on and counted after."""
        for x in items:
            self.show(name(x))
            yield x
            self.step()

    def show(self, detail: str) -> None:
        self.detail = detail
        self._draw()

    def step(self) -> None:
        self.n = min(self.n + 1, self.total)
        tenth = 10 * self.n // self.total
        if not self.live and not _silent and tenth > self._tenth and self.n < self.total:
            print(_plain(self.line()), flush=True)
        self._tenth = tenth
        self._draw()

    def _draw(self) -> None:
        if not self.live or _silent:
            return
        with _lock:
            if self._stop.is_set():
                return
            cols = shutil.get_terminal_size().columns
            # While the window is being resized the terminal keeps rewrapping the old line: drawing then raced it
            # (rows counted at one width, written at another) and left copies of the bar. Wait until the width
            # holds for half a second, then draw once over the whole old line.
            if cols != self._cols:
                first = self._cols == 0
                self._cols = cols
                self._still = self._clock() - (SETTLE if first else 0)
                if not first:
                    return
            if self._clock() - self._still < SETTLE:
                return
            text = _plain(self.line())[: max(20, cols - 1)]
            sys.stdout.write(self._erase(cols) + text)
            sys.stdout.flush()
            self._width = len(text)

    def _erase(self, cols: int) -> str:
        """Back to the start of the bar's line, emptied. Never wider than the window: padding the old line with
        spaces wrapped once the window was made narrower, and every redraw then added a line. A line wider than the
        window now was wrapped by the console: its extra rows are cleared too."""
        if not _vt():
            return "\r" + " " * min(self._width, max(0, cols - 1)) + "\r"
        rows = -(-self._width // cols) if self._width >= cols else 1
        return "\r" + "\x1b[1A" * (rows - 1) + "\x1b[J"

    def clear(self) -> None:
        if self._width:
            sys.stdout.write(self._erase(shutil.get_terminal_size().columns))
            sys.stdout.flush()
            self._width = 0

    def _turn(self) -> None:
        while not self._stop.wait(0.2):
            self._draw()


@contextmanager
def bar(total: int, what: str = "photos") -> Iterator[Bar]:
    """A bar over `total` things, then "✓ n what in 3 min". Nothing to do: says so."""
    global _bar
    if total <= 0:
        done("nothing new")
        yield Bar(1, live=False)
        return
    b = Bar(total)
    outer, _bar = _bar, b
    turning = threading.Thread(target=b._turn, daemon=True) if b.live and not _silent else None
    if turning:
        turning.start()
    ok = False
    try:
        b._draw()
        yield b
        ok = True
    finally:
        with _lock:
            b._stop.set()
            b.clear()
            _bar = outer
        if ok:
            done(f"{total} {_one(what) if total == 1 else what} in {duration(time.monotonic() - b.t0)}")


def track(items: Iterable[T], name: Callable[[T], str], what: str = "photos") -> Iterator[T]:
    """The items one by one under a bar that shows the name of the one being worked on."""
    items = list(items)
    with bar(len(items), what) as b:
        yield from b.over(items, name)

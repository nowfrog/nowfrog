import sys


def _run() -> int:
    """`python -m nfphotos`: an incomplete environment (a package missing) gets a message, not a traceback."""
    try:
        from .cli import main
    except ImportError:
        from .config import default_state_dir
        from .health import crash

        return crash(default_state_dir(), sys.argv[1:])
    return main()


if __name__ == "__main__":
    raise SystemExit(_run())

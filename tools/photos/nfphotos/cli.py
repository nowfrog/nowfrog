"""Command line: `python -m nfphotos process [paths...] [--dry-run]`."""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

from datetime import date

from .config import Config, ConfigError, ensure_marker, load_config, load_state_dir, rename_root
from .ingest import Summary, ingest


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="nfphotos", description="nowfrog Photos: process new photos in the library root.")
    p.add_argument("--config", type=Path, default=None, help="config.toml (default: %%LOCALAPPDATA%%\\nowfrog-photos\\config.toml)")
    sub = p.add_subparsers(dest="cmd")
    pr = sub.add_parser("process", help="rename, convert, index and publish photos")
    pr.add_argument("paths", nargs="*", type=Path, help="files or folders (default: new files loose in the library root)")
    pr.add_argument("--dry-run", action="store_true", help="report what would happen, change nothing")
    sub.add_parser("models", help="download the face models into the state folder")
    return p


def run_process(cfg: Config, paths: list[Path], dry_run: bool, today: date | None = None,
                publish: bool = True, models=None, upload: bool = True,
                runner=None) -> tuple[Summary, Path]:
    """Ingest -> index -> export/upload -> dated rename of the root. Returns the final root.

    publish=False stops after ingest (tests); models injects fake ML models.
    """
    if not dry_run:
        ensure_marker(cfg)
    summary = ingest(cfg, paths, dry_run)
    if publish and not dry_run:
        from .index_ml import index_pending
        from .store import Store

        from .export import export
        from .upload import UploadError, upload as put

        with Store(cfg.db_path) as store:
            n = index_pending(cfg, store, models=models)
            if n:
                print(f"Indicizzate: {n}", flush=True)
            changed = export(cfg, store)
        if upload:
            try:
                if runner is None:
                    put(cfg, changed)
                else:
                    put(cfg, changed, runner=runner)
                print("Pubblicato su R2.", flush=True)
            except UploadError as e:
                summary.errors.append(str(e))
    root = cfg.root
    if not dry_run and summary.processed + summary.no_date > 0:
        root = rename_root(cfg, today)
    return summary, root


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    # Drag-and-drop on the launcher passes bare paths: treat them as `process <paths>`.
    if argv and argv[0] not in ("process", "models", "-h", "--help", "--config"):
        argv = ["process", *argv]
    args = build_parser().parse_args(argv)
    if args.cmd is None:
        args = build_parser().parse_args([*argv, "process"])
    if args.cmd == "models":
        from . import models

        models.ensure_models(load_state_dir(args.config) / "models")
        return 0
    try:
        cfg = load_config(args.config)
    except ConfigError as e:
        print(f"Errore: {e}", flush=True)
        return 2
    print(f"Libreria: {cfg.root}" + ("  (prova: nessuna modifica)" if args.dry_run else ""), flush=True)
    summary, _ = run_process(cfg, args.paths, args.dry_run, upload=cfg.upload)
    if args.dry_run:
        for old, new in summary.renames[:20]:
            print(f"  {old}  ->  {new}")
        if len(summary.renames) > 20:
            print(f"  … e altri {len(summary.renames) - 20}")
    print(summary.text(), flush=True)
    return 1 if summary.errors else 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Command line: `python -m nfphotos process [paths...] [--dry-run]`, `models`, `vocab`."""
from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

from datetime import date

from . import ui
from .config import (Config, ConfigError, ensure_marker, load_config, load_export_config, load_state_dir,
                     write_last_update)
from .ingest import Summary, ingest


PHASES = 9  # the numbered phases of a run that publishes (see run_process and export)


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="nfphotos", description="nowfrog Photos: process new photos in the library root.")
    p.add_argument("--config", type=Path, default=None, help="config.toml (default: %%LOCALAPPDATA%%\\nowfrog-photos\\config.toml)")
    sub = p.add_subparsers(dest="cmd")
    pr = sub.add_parser("process", help="rename, convert, index and publish photos")
    pr.add_argument("paths", nargs="*", type=Path, help="files or folders (default: new files loose in the library root)")
    pr.add_argument("--dry-run", action="store_true", help="report what would happen, change nothing")
    pr.add_argument("--delete-damaged", choices=("copies", "all"), default=None,
                    help="delete damaged photos without asking: only those with an intact copy, or all")
    mo = sub.add_parser("models", help="download the face models into the state folder")
    mo.add_argument("--all", action="store_true", help="also fetch the CLIP and OCR weights (installer)")
    sub.add_parser("vocab", help="export (and upload) the search vocabulary only; the library is not touched")
    return p


def run_process(cfg: Config, paths: list[Path], dry_run: bool, today: date | None = None,
                publish: bool = True, models=None, upload: bool = True,
                runner=None, choose=None) -> tuple[Summary, Path]:
    """Ingest -> index -> export/upload -> `Ultimo aggiornamento.txt` in the root when files changed.
    Returns the root (its name never changes).

    publish=False stops after ingest (tests); models injects fake ML models (also used for the
    vocabulary's text embeddings, so one CLIP model serves both).
    choose(damaged path -> intact copy or None) says what to delete of the damaged photos ("copies", "all" or
    None); it is asked once everything is published, so a question left unanswered holds nothing up.
    """
    if not dry_run:
        ensure_marker(cfg)
    ui.start(PHASES if publish and not dry_run else 3)
    ui.phase("Controllo la libreria")
    pruned = _prune(cfg, dry_run)
    ui.done("pronta" + (f", {pruned.removed} foto cancellate nell'app tolte dall'indice" if pruned.removed else ""))
    ui.phase("Metto le foto nuove nelle cartelle")
    summary = ingest(cfg, paths, dry_run)
    summary.removed = pruned.removed
    if pruned.error:
        summary.errors.insert(0, pruned.error)
    ui.phase("Applico le modifiche fatte nell'app")
    edited = _edits(cfg, dry_run)
    summary.edited = edited.pending if dry_run else edited.changed
    summary.errors += edited.errors
    summary.renames += edited.renames
    ui.done(f"{summary.edited} foto" if summary.edited else "niente di nuovo")
    if publish and not dry_run:
        from .index_ml import RealModels, index_pending
        from .store import Store

        from .export import export

        models = models or RealModels(cfg.models_dir)
        with Store(cfg.db_path) as store:
            ui.phase("Guardo cosa c'è nelle foto: cose, testi, volti, luoghi")
            index_pending(cfg, store, models=models)
            stats: dict = {}
            changed = export(cfg, store, embed_texts=models.embed_texts, stats=stats)
            summary.exported = True
            summary.waiting, summary.damaged = store.waiting(), store.damaged()
            summary.labelled, summary.colored = stats.get("labelled", 0), stats.get("colored", 0)
        ui.phase("Pubblico per l'app")
        if upload:
            _upload(cfg, changed, runner, summary)
        else:
            ui.done("pubblicazione disattivata")
        if choose and summary.damaged:
            _delete_damaged(cfg, choose, models, upload, runner, summary)
    if not dry_run and summary.processed + summary.no_date + summary.duplicates + summary.live + summary.removed \
            + summary.edited + len(summary.deleted) > 0:
        write_last_update(cfg, summary.text(), today)
    return summary, cfg.root


def _upload(cfg: Config, changed, runner, summary: Summary) -> None:
    from .upload import UploadError, upload as put

    try:
        if runner is None:
            put(cfg, changed)
        else:
            put(cfg, changed, runner=runner)
        ui.done("l'app vede le novità alla prossima apertura di Photos")
    except UploadError as e:
        summary.errors.append(str(e))


def _delete_damaged(cfg: Config, choose, models, upload: bool, runner, summary: Summary) -> None:
    """Damaged photos deleted if the user wants (see damaged.py), then the index published without them."""
    from .damaged import delete_damaged, with_copies
    from .export import export
    from .store import Store

    ui.say("\nCi sono foto rovinate: cerco se ne hai anche la copia intera.")
    with Store(cfg.db_path) as store:
        which = choose(with_copies(cfg, store))
        if which is None:
            return
        done = delete_damaged(cfg, store, which)
        summary.deleted = done.paths
        summary.errors += done.errors
        summary.damaged = store.damaged()
        if not done.paths:
            return
        ui.say(f"{ui.INDENT}Aggiorno l'elenco dell'app senza le foto eliminate.")
        with ui.silent():
            changed = export(cfg, store, embed_texts=models.embed_texts)
    if upload:
        _upload(cfg, changed, runner, summary)


def _prune(cfg: Config, dry_run: bool):
    """Photos deleted in the app (their file left the library) leave the index (see prune.py)."""
    from .prune import PruneResult, prune_missing
    from .store import Store

    if not cfg.db_path.exists():
        return PruneResult()
    with Store(cfg.db_path, readonly=dry_run) as store:
        return prune_missing(cfg, store, dry_run=dry_run)


def _edits(cfg: Config, dry_run: bool):
    """Edits made in the app (.nowfrog/edits/ in the library) applied to the files (see edits.py)."""
    from .edits import EditsResult, apply_edits
    from .store import Store

    if not cfg.db_path.exists():
        return EditsResult()
    with Store(cfg.db_path, readonly=dry_run) as store:
        return apply_edits(cfg, store, dry_run=dry_run)


def run_vocab(cfg: Config, embed_texts=None, runner=None, upload: bool = True,
              concepts_path: Path | None = None) -> int:
    """Export the search vocabulary and upload it if it changed or was never uploaded. Exit code."""
    from .upload import UploadError, upload as put
    from .vocab import pending_vocab

    files = pending_vocab(cfg.export_dir, embed_texts=embed_texts, concepts_path=concepts_path)
    if not files:
        print("Vocabolario di ricerca già aggiornato.", flush=True)
        return 0
    print(f"Vocabolario di ricerca esportato in {cfg.export_dir}.", flush=True)
    if not upload:
        return 0
    try:
        if runner is None:
            put(cfg, files)
        else:
            put(cfg, files, runner=runner)
    except UploadError as e:
        print(f"Errore: {e}", flush=True)
        return 1
    print("Vocabolario pubblicato su R2.", flush=True)
    return 0


def main(argv: list[str] | None = None) -> int:
    """_main with a friendly message (and the traceback in state_dir/errori.log) for anything unexpected."""
    argv = list(sys.argv[1:] if argv is None else argv)
    try:
        return _main(argv)
    except KeyboardInterrupt:
        print("\nInterrotto.", flush=True)
        return 130
    except Exception:
        from . import health

        return health.crash(_state_dir_for(argv), argv)


def _state_dir_for(argv: list[str]) -> Path:
    try:
        i = argv.index("--config")
        return load_state_dir(Path(argv[i + 1]))
    except Exception:
        try:
            return load_state_dir()
        except Exception:
            from .config import default_state_dir

            return default_state_dir()


def _chooser(args):
    """What to do with damaged photos: the flag, else the question when someone is at the keyboard."""
    if args.delete_damaged:
        return lambda copies: args.delete_damaged
    if sys.stdin is not None and sys.stdin.isatty():
        from .damaged import ask

        return ask
    return None


def _main(argv: list[str]) -> int:
    # Drag-and-drop on the launcher passes bare paths: treat them as `process <paths>`.
    if argv and argv[0] not in ("process", "models", "vocab", "-h", "--help", "--config"):
        argv = ["process", *argv]
    args = build_parser().parse_args(argv)
    if args.cmd is None:
        args = build_parser().parse_args([*argv, "process"])
    if args.cmd == "models":
        from . import models

        models.ensure_models(load_state_dir(args.config) / "models")
        if args.all:
            models.prefetch_ml(load_state_dir(args.config) / "models")
        return 0
    if args.cmd == "vocab":
        cfg = load_export_config(args.config)
        return run_vocab(cfg, upload=cfg.upload)
    try:
        cfg = load_config(args.config)
    except ConfigError as e:
        from .health import HINT

        print(f"Errore: {e}\n{HINT}", flush=True)
        return 2
    if not args.dry_run:
        from . import health

        problems = health.preflight(cfg)
        if problems:
            print(health.problems_text(problems), flush=True)
            return 3
    print(f"Libreria: {cfg.root}" + ("  (prova: nessuna modifica)" if args.dry_run else ""), flush=True)
    began = time.monotonic()
    summary, root = run_process(cfg, args.paths, args.dry_run, upload=cfg.upload, choose=_chooser(args))
    if not args.dry_run:
        from . import statebackup

        ui.phase("Faccio la copia di sicurezza dell'indice")
        statebackup.backup_after_run(cfg.state_dir, root)
    if args.dry_run:
        for old, new in summary.renames[:20]:
            print(f"  {old}  ->  {new}")
        if len(summary.renames) > 20:
            print(f"  … e altri {len(summary.renames) - 20}")
    ui.say(summary.screen(time.monotonic() - began))
    return 1 if summary.errors else 0


if __name__ == "__main__":
    raise SystemExit(main())

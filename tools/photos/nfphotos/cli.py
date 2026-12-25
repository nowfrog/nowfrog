"""Command line: `python -m nfphotos process [paths...] [--dry-run]`, `models`, `vocab`, `atlas [--no-upload]`."""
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


PHASES = 10  # the numbered phases of a run that publishes (see run_process and export)


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="nfphotos", description="nowfrog Photos: process new photos in the library root.")
    p.add_argument("--config", type=Path, default=None, help="config.toml (default: %%LOCALAPPDATA%%\\nowfrog-photos\\config.toml)")
    sub = p.add_subparsers(dest="cmd")
    pr = sub.add_parser("process", help="rename, convert, index and publish photos")
    pr.add_argument("paths", nargs="*", type=Path, help="files or folders (default: new files loose in the library root)")
    pr.add_argument("--dry-run", action="store_true", help="report what would happen, change nothing")
    pr.add_argument("--delete-damaged", choices=("copies", "all"), default=None,
                    help="delete damaged photos without asking: only those with an intact copy, or all")
    pr.add_argument("--delete-copies", action="store_true", help="delete the copies of a photo without asking")
    at = sub.add_parser("atlas", help="place the indexed photos on the Atlas map and export (and upload) it")
    at.add_argument("--no-upload", action="store_true", help="export locally only")
    mo = sub.add_parser("models", help="download the face models into the state folder")
    mo.add_argument("--all", action="store_true", help="also fetch the CLIP and OCR weights (installer)")
    sub.add_parser("vocab", help="export (and upload) the search vocabulary only; the library is not touched")
    return p


def run_process(cfg: Config, paths: list[Path], dry_run: bool, today: date | None = None,
                publish: bool = True, models=None, upload: bool = True,
                runner=None, choose=None, choose_copies=None, atlas=None) -> tuple[Summary, Path]:
    """Ingest -> index -> export/upload -> `Ultimo aggiornamento.txt` in the root when files changed.
    Returns the root (its name never changes).

    publish=False stops after ingest (tests); models injects fake ML models (also used for the
    vocabulary's text embeddings, so one CLIP model serves both).
    choose(damaged path -> intact copy or None) says what to delete of the damaged photos ("copies", "all" or
    None); it is asked once everything is published, so a question left unanswered holds nothing up.
    choose_copies(how many likely copies) says whether to compare and delete them (see copies.py).
    atlas injects the Atlas boundaries (tests); False skips the Atlas step.
    """
    if not dry_run:
        ensure_marker(cfg)
    ui.start(PHASES if publish and not dry_run else 3)
    ui.phase("Checking the library")
    pruned = _prune(cfg, dry_run)
    ui.done("ready" + (f", {pruned.removed} photos deleted in the app dropped from the index" if pruned.removed else "")
            + (f", {pruned.back} restored from the trash" if pruned.back else ""))
    ui.phase("Filing new photos into folders")
    summary = ingest(cfg, paths, dry_run)
    summary.removed, summary.restored = pruned.removed, pruned.back
    if pruned.error:
        summary.errors.insert(0, pruned.error)
    ui.phase("Applying the edits made in the app")
    edited = _edits(cfg, dry_run)
    summary.edited = edited.pending if dry_run else edited.changed
    summary.errors += edited.errors
    summary.renames += edited.renames
    ui.done(f"{summary.edited} photos" if summary.edited else "nothing new")
    if publish and not dry_run:
        from .index_ml import RealModels, index_pending
        from .store import Store

        from .export import export

        models = models or RealModels(cfg.models_dir)
        with Store(cfg.db_path) as store:
            ui.phase("Looking at the photos: things, text, faces, places")
            index_pending(cfg, store, models=models)
            stats: dict = {}
            changed = export(cfg, store, embed_texts=models.embed_texts, stats=stats)
            changed = [*changed, *_atlas(cfg, store, summary, atlas)]
            summary.exported = True
            summary.waiting, summary.damaged = store.waiting(), store.damaged()
            summary.labelled, summary.colored = stats.get("labelled", 0), stats.get("colored", 0)
        ui.phase("Publishing for the app")
        if upload:
            _upload(cfg, changed, runner, summary)
        else:
            ui.done("publishing is off")
        if choose and summary.damaged:
            _delete_damaged(cfg, choose, models, upload, runner, summary)
        if choose_copies:
            _delete_copies(cfg, choose_copies, models, upload, runner, summary)
    if not dry_run and summary.processed + summary.no_date + summary.duplicates + summary.live + summary.removed + summary.restored \
            + summary.edited + len(summary.deleted) + len(summary.copies) > 0:
        write_last_update(cfg, summary.text(), today)
    return summary, cfg.root


def _atlas(cfg: Config, store, summary: Summary, boundaries=None) -> list[Path]:
    """New photos onto the Atlas map (see atlas.py). A failure is reported and the photos are published anyway."""
    ui.phase("Placing photos on the map")
    if boundaries is False:
        ui.done("skipped")
        return []
    try:
        import shapely  # noqa: F401
    except ImportError:
        ui.done("skipped: run the installer again to add the map libraries")
        return []
    from .atlas import run_atlas, summary as atlas_summary

    try:
        n, data, files = run_atlas(cfg, store, boundaries)
    except Exception as e:
        summary.errors.append(f"Atlas not updated: {e}")
        return []
    summary.placed = n
    summary.atlas = atlas_summary(data)
    a = summary.atlas
    ui.done(f"{a['countries']} countries, {a['regions']} regions, {a['units']} places")
    return files


def _upload(cfg: Config, changed, runner, summary: Summary) -> None:
    from .upload import UploadError, upload as put

    try:
        if runner is None:
            put(cfg, changed)
        else:
            put(cfg, changed, runner=runner)
        ui.done("the app picks them up next time you open Photos")
    except UploadError as e:
        summary.errors.append(str(e))


def _delete_damaged(cfg: Config, choose, models, upload: bool, runner, summary: Summary) -> None:
    """Damaged photos deleted if the user wants (see damaged.py), then the index published without them."""
    from .damaged import delete_damaged, with_copies
    from .export import export
    from .store import Store

    ui.say("\nSome photos are damaged: checking whether you also have an intact copy.")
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
        ui.say(f"{ui.INDENT}Updating the app's list without the deleted photos.")
        with ui.silent():
            changed = export(cfg, store, embed_texts=models.embed_texts)
    if upload:
        _upload(cfg, changed, runner, summary)


def _delete_copies(cfg: Config, choose, models, upload: bool, runner, summary: Summary) -> None:
    """Copies of the same photo deleted if the user wants (see copies.py), then the index published without them."""
    from .copies import count, delete_copies, likely
    from .export import export
    from .store import Store

    with Store(cfg.db_path) as store:
        groups = likely(store)
        if not groups or not choose(count(groups)):
            return
        done = delete_copies(cfg, store, groups)
        summary.copies, summary.freed = done.paths, done.freed
        summary.errors += done.errors
        if not done.paths:
            ui.say(f"{ui.INDENT}No real copies among them: nothing was deleted.")
            return
        ui.say(f"{ui.INDENT}Updating the app's list without the copies.")
        with ui.silent():
            changed = export(cfg, store, embed_texts=models.embed_texts)
    if upload:
        _upload(cfg, changed, runner, summary)


def _prune(cfg: Config, dry_run: bool):
    """Photos deleted in the app (their file left the library) leave the index (see prune.py)."""
    from .prune import PruneResult, prune_missing
    from .restored import expire, take_back
    from .store import Store

    if not cfg.db_path.exists():
        return PruneResult()
    with Store(cfg.db_path, readonly=dry_run) as store:
        if not dry_run:
            expire(store)
        res = prune_missing(cfg, store, dry_run=dry_run)
        if res.error is None and not (dry_run and not store.has_gone):
            res.back = take_back(cfg, store, dry_run=dry_run)
        return res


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
        print("Search vocabulary already up to date.", flush=True)
        return 0
    print(f"Search vocabulary exported to {cfg.export_dir}.", flush=True)
    if not upload:
        return 0
    try:
        if runner is None:
            put(cfg, files)
        else:
            put(cfg, files, runner=runner)
    except UploadError as e:
        print(f"Error: {e}", flush=True)
        return 1
    print("Vocabulary published to R2.", flush=True)
    return 0


def run_atlas_only(cfg: Config, upload: bool = True, runner=None, boundaries=None) -> int:
    """`nfphotos atlas`: assign the indexed photos (all of them the first time: the backfill) and export the
    Atlas files; the library is not touched. Exit code."""
    from .store import Store
    from .upload import UploadError, upload as put

    if not cfg.db_path.exists():
        print("No index yet: run `process` first.", flush=True)
        return 2
    summary = Summary()
    with Store(cfg.db_path) as store:
        files = _atlas(cfg, store, summary, boundaries)
    if summary.errors:
        print(f"Error: {summary.errors[0]}", flush=True)
        return 1
    a = summary.atlas or {}
    print(f"Atlas: {summary.placed} photos placed; {a.get('countries', 0)} countries, {a.get('regions', 0)} regions, "
          f"{a.get('units', 0)} places ({a.get('comuni', 0)} comuni). Exported to {cfg.export_dir / 'atlas'}.", flush=True)
    if not upload or not files:
        return 0
    try:
        if runner is None:
            put(cfg, files)
        else:
            put(cfg, files, runner=runner)
    except UploadError as e:
        print(f"Error: {e}", flush=True)
        return 1
    print("Atlas published to R2.", flush=True)
    return 0


def main(argv: list[str] | None = None) -> int:
    """_main with a friendly message (and the traceback in state_dir/errori.log) for anything unexpected."""
    argv = list(sys.argv[1:] if argv is None else argv)
    try:
        return _main(argv)
    except KeyboardInterrupt:
        print("\nStopped.", flush=True)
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


def _copies_chooser(args):
    if args.delete_copies:
        return lambda n: True
    if sys.stdin is not None and sys.stdin.isatty():
        from .copies import ask

        return ask
    return None


def _main(argv: list[str]) -> int:
    # Drag-and-drop on the launcher passes bare paths: treat them as `process <paths>`.
    if argv and argv[0] not in ("process", "models", "vocab", "atlas", "-h", "--help", "--config"):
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
    if args.cmd == "atlas":
        cfg = load_export_config(args.config)
        return run_atlas_only(cfg, upload=cfg.upload and not args.no_upload)
    try:
        cfg = load_config(args.config)
    except ConfigError as e:
        from .health import HINT

        print(f"Error: {e}\n{HINT}", flush=True)
        return 2
    if not args.dry_run:
        from . import health

        problems = health.preflight(cfg)
        if problems:
            print(health.problems_text(problems), flush=True)
            return 3
    print(f"Library: {cfg.root}" + ("  (dry run: nothing is changed)" if args.dry_run else ""), flush=True)
    began = time.monotonic()
    summary, root = run_process(cfg, args.paths, args.dry_run, upload=cfg.upload, choose=_chooser(args),
                                choose_copies=_copies_chooser(args))
    if not args.dry_run:
        from . import statebackup

        ui.phase("Backing up the index")
        statebackup.backup_after_run(cfg.state_dir, root)
    if args.dry_run:
        for old, new in summary.renames[:20]:
            print(f"  {old}  ->  {new}")
        if len(summary.renames) > 20:
            print(f"  … and more: {len(summary.renames) - 20}")
    ui.say(summary.screen(time.monotonic() - began))
    return 1 if summary.errors else 0


if __name__ == "__main__":
    raise SystemExit(main())

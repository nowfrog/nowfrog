"""Photos deleted in the app leave the index.

The app moves a deleted photo's original to the Google Drive trash, so its file disappears from the
library folder. At the start of every `process` run the photos whose file is gone (and that no
interrupted move is about to file) are dropped from index.db (their row is kept 30 days: see restored.py) with everything indexed for them
(embeddings, faces, text, place, camera, pixels, labels, thumbnail range). Face clusters are
counted again but never renumbered (a cluster left with no face stays, so a new photo of that
person rejoins its number and name). The export that follows writes a manifest without them;
the deleted thumbnails stop being referenced and are blanked after those 30 days.

Safety: when most of the library looks missing (Drive not synced, wrong folder), nothing is
removed and the run reports why.
"""
from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime

from .config import Config
from .store import Store

MAX_SHARE = 0.5  # refuse when more than this share of the library is missing…
MIN_GUARD = 20  # …and at least this many files


@dataclass
class PruneResult:
    removed: int = 0
    back: int = 0  # photos restored from the trash, in the index again
    error: str | None = None


def missing_photos(cfg: Config, store: Store) -> list[dict]:
    pending = store.pending()
    busy_ids = {p["id"] for p in pending}
    busy_paths = {p["rel_path"] for p in pending}
    return [r for r in store.all_photos()
            if r["id"] not in busy_ids and r["rel_path"] not in busy_paths
            and not (cfg.root / r["rel_path"]).exists()]


def prune_missing(cfg: Config, store: Store, dry_run: bool = False, max_share: float = MAX_SHARE,
                  min_guard: int = MIN_GUARD) -> PruneResult:
    gone = missing_photos(cfg, store)
    if not gone:
        return PruneResult()
    total = len(store.all_photos())
    if len(gone) >= min_guard and len(gone) > max_share * total:
        return PruneResult(error=f"{len(gone)} photos of {total} are not in the library: not dropped from the index. "
                                 "Check that Google Drive is in sync and that this is the right folder.")
    if dry_run:
        return PruneResult(removed=len(gone))
    for r in gone:
        store.add_gone(r, datetime.now())
        store.delete_photo(r["id"])
    store.recount_clusters()
    return PruneResult(removed=len(gone))

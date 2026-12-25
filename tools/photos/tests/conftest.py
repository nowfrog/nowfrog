import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parent))


@pytest.fixture(autouse=True)
def _no_real_clip(request, monkeypatch):
    """Only tests marked `ml` may load the real CLIP model (slow, GBs of RAM)."""
    if request.node.get_closest_marker("ml"):
        return
    from nfphotos.index_ml import RealModels

    def boom(self):
        pytest.fail("the real CLIP model was loaded in a test not marked ml")

    monkeypatch.setattr(RealModels, "_load_clip", boom)


@pytest.fixture(autouse=True)
def _no_real_atlas(request, monkeypatch):
    """Outside test_atlas the Atlas step never downloads boundaries: it places nothing."""
    if request.module.__name__ == "test_atlas":
        return
    import nfphotos.atlas as atlas

    monkeypatch.setattr(atlas, "run_atlas", lambda cfg, store, boundaries=None, generated=None:
                        (0, {"countries": [], "regions": [], "units": []}, []))

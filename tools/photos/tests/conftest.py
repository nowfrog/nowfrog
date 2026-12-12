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

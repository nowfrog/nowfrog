from pathlib import Path

from nfphotos.models import FACE_MODELS, ensure_models


def test_ensure_models_downloads_only_missing(tmp_path: Path):
    first = next(iter(FACE_MODELS))
    (tmp_path / first).write_bytes(b"already here")
    fetched = []

    def fake_fetch(url: str, dst: Path) -> None:
        fetched.append(url)
        dst.write_bytes(b"onnx")

    paths = ensure_models(tmp_path, fetch=fake_fetch)

    assert len(fetched) == len(FACE_MODELS) - 1
    assert all(p.exists() for p in paths.values())
    assert (tmp_path / first).read_bytes() == b"already here"

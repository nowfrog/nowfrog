"""Atlas: boundaries helpers, offline assignment, incremental runs and the export (synthetic shapes only)."""
import json
from datetime import datetime
from pathlib import Path

import pytest

shapely = pytest.importorskip("shapely")

from fixtures import make_jpeg  # noqa: E402

from nfphotos import atlas as A  # noqa: E402
from nfphotos.boundaries import (Boundaries, _write_gz, flag_box, open_licence, utm_to_lonlat)  # noqa: E402
from nfphotos.config import make_config  # noqa: E402
from nfphotos.store import Store  # noqa: E402


def box(w, s, e, n):
    return {"type": "Polygon", "coordinates": [[[w, s], [e, s], [e, n], [w, n], [w, s]]]}


def fake_boundaries(root: Path, with_bbb: bool = True) -> Boundaries:
    """Two countries side by side on land: AAA (0..2 x 0..2) with 4 units in 2 regions, BBB (2..4 x 0..2) with
    one unit; CCC (10..11) exists only in the world layer (no units yet: offline)."""
    b = Boundaries(root, offline=True, log=lambda *_: None)
    world = {"v": 1, "build": "w1", "countries": [
        {"id": "AAA", "iso2": "", "name": "Aland", "g": box(0, 0, 2, 2)},
        {"id": "BBB", "iso2": "", "name": "Beeland", "g": box(2, 0, 4, 2)},
        {"id": "CCC", "iso2": "", "name": "Ceeland", "g": box(10, 0, 11, 1)}]}
    _write_gz(b.world_path(), world)
    b._record("world", "w1")
    aaa = {"v": 1, "id": "AAA", "name": "Aland", "build": "a1", "unitLevel": "ADM2", "unitLabel": "towns",
           "regionLabel": "regions", "sources": [{"name": "test", "licence": "CC0", "url": ""}],
           "regions": [{"id": "AAA.R.W", "name": "West", "g": box(0, 0, 1, 2)},
                       {"id": "AAA.R.E", "name": "East", "g": box(1, 0, 2, 2)}],
           "units": [{"id": "AAA.U.1", "name": "One", "r": "AAA.R.W", "g": box(0, 0, 1, 1)},
                     {"id": "AAA.U.2", "name": "Two", "r": "AAA.R.W", "g": box(0, 1, 1, 2)},
                     {"id": "AAA.U.3", "name": "Three", "r": "AAA.R.E", "g": box(1, 0, 2, 1)},
                     {"id": "AAA.U.4", "name": "Four", "r": "AAA.R.E", "g": box(1, 1, 2, 2)}]}
    _write_gz(b.country_path("AAA"), aaa)
    b._record("AAA", "a1")
    if with_bbb:
        bbb = {"v": 1, "id": "BBB", "name": "Beeland", "build": "b1", "unitLevel": "ADM1", "unitLabel": "regions",
               "regionLabel": "regions", "sources": [], "regions": [{"id": "BBB.R.0", "name": "Bee", "g": box(2, 0, 4, 2)}],
               "units": [{"id": "BBB.U.0", "name": "Bee", "r": "BBB.R.0", "g": box(2, 0, 4, 2)}]}
        _write_gz(b.country_path("BBB"), bbb)
        b._record("BBB", "b1")
    return b


@pytest.fixture
def bounds(tmp_path):
    return fake_boundaries(tmp_path / "atlas")


@pytest.fixture
def store():
    with Store(":memory:") as s:
        yield s


def add(store, pid, lat, lon, taken="2024-05-01T10:00:00"):
    store.add_photo({"id": pid, "src_hash": pid * 2, "rel_path": f"2024/{pid}.jpg", "taken": taken, "kind": "photo",
                     "w": 10, "h": 10})
    store.db.execute("INSERT OR REPLACE INTO places(id, lat, lon, place) VALUES(?,?,?,?)", (pid, lat, lon, None))
    store.db.commit()


# --- helpers ---

def test_utm_known_points():
    lon, lat = utm_to_lonlat(500000.0, 4982950.4, 32)  # 45 N on the central meridian 9 E
    assert abs(float(lon) - 9.0) < 1e-9 and abs(float(lat) - 45.0) < 1e-5
    lon, lat = utm_to_lonlat(291952.0, 4640625.0, 33)  # Colosseum, zone 33 (~12.4922 E, 41.8902 N)
    assert abs(float(lon) - 12.4922) < 2e-3 and abs(float(lat) - 41.8902) < 2e-3


@pytest.mark.parametrize("text,ok", [
    ("Creative Commons Attribution 4.0 International (CC BY 4.0)", True), ("Public Domain", True),
    ("CC0 1.0 Universal (CC0 1.0) Public Domain Dedication", True), ("Open Data Commons Open Database License 1.0", True),
    ("Creative Commons Attribution-ShareAlike 2.0", True), ("Open Government Licence v3.0", True),
    ("Data license Germany - Attribution - Version 2.0", True),
    ("Creative Commons Attribution-NonCommercial 4.0", False), ("Other - see source", False), ("", False), (None, False)])
def test_open_licence(text, ok):
    assert open_licence(text) is ok


def test_polyline_matches_google_example_and_round_trips():
    pts = [(-120.2, 38.5), (-120.95, 40.7), (-126.453, 43.252)]
    assert A.encode_ring(pts, q=5) == "_p~iF~ps|U_ulLnnqC_mqNvxq`@"
    ring = [(12.4922, 41.8902), (12.5, 41.9), (12.49, 41.91), (12.4922, 41.8902)]  # closed: last point dropped
    back = A.decode_ring(A.encode_ring(ring))
    assert len(back) == 3 and all(abs(a - b) < 1e-4 for p, q in zip(back, ring) for a, b in zip(p, q))


def test_flag_box_crosses_the_antimeridian_only_when_narrower():
    from shapely.geometry import MultiPolygon, Polygon

    sq = lambda w, e: Polygon([(w, 50), (e, 50), (e, 60), (w, 60)])  # noqa: E731
    assert flag_box(sq(5, 10)) == [5, 50, 10, 60]
    europe_like = MultiPolygon([sq(-10, 0), sq(20, 30)])
    assert flag_box(europe_like) == [-10, 50, 30, 60]  # crossing would be wider
    usa_like = MultiPolygon([sq(-170, -60), sq(172, 179.9)])  # the Aleutians past 180
    assert flag_box(usa_like) == [172, 50, 300, 60]
    fiji_like = MultiPolygon([sq(177, 179.9), sq(-179.9, -178)])
    assert flag_box(fiji_like) == [177, 50, 182, 60]


# --- assignment ---

def test_locate_inside_near_coast_at_sea_and_without_units(bounds):
    g = A.Gazetteer(bounds)
    assert g.locate(0.5, 0.5) == A.Hit("AAA", "AAA.R.W", None, "AAA.U.1")
    assert g.locate(1.5, 1.5).unit == "AAA.U.4"
    assert g.locate(1.0, 3.0).unit == "BBB.U.0"
    assert g.locate(-0.01, 1.5).unit == "AAA.U.3"  # on the beach, just outside the generalised shape
    assert g.locate(-1.0, 1.5) is None  # out at sea
    assert g.locate(0.5, 10.5) == A.Hit("CCC")  # units not available (offline): the country still counts


def test_update_is_incremental(bounds, store):
    add(store, "p1", 0.5, 0.5)
    add(store, "p2", 1.5, 1.5)
    assert A.update_atlas(store, A.Gazetteer(bounds)) == 2
    assert A.update_atlas(store, A.Gazetteer(bounds)) == 0  # nothing new
    add(store, "p3", 0.5, 3.0)  # a new photo: only it is assigned
    assert A.update_atlas(store, A.Gazetteer(bounds)) == 1
    store.db.execute("UPDATE places SET lat=1.5, lon=0.5 WHERE id='p1'")  # its place was edited in the app
    store.db.commit()
    assert A.update_atlas(store, A.Gazetteer(bounds)) == 1
    assert store.db.execute("SELECT unit FROM atlas WHERE id='p1'").fetchone()[0] == "AAA.U.2"
    bounds._record("AAA", "a2")  # AAA's boundaries were rebuilt with other shapes: its photos again, not BBB's
    assert A.update_atlas(store, A.Gazetteer(bounds)) == 2
    store.db.execute("DELETE FROM places WHERE id='p2'")  # position removed
    store.db.commit()
    A.update_atlas(store, A.Gazetteer(bounds))
    assert store.db.execute("SELECT COUNT(*) FROM atlas WHERE id='p2'").fetchone()[0] == 0


def test_country_without_units_is_assigned_again_once_built(tmp_path, store):
    b = fake_boundaries(tmp_path / "atlas", with_bbb=False)
    add(store, "p1", 1.0, 3.0)
    A.update_atlas(store, A.Gazetteer(b))
    assert tuple(store.db.execute("SELECT country, unit FROM atlas").fetchone()) == ("BBB", None)
    full = fake_boundaries(tmp_path / "atlas", with_bbb=True)
    assert A.update_atlas(store, A.Gazetteer(full)) == 1
    assert store.db.execute("SELECT unit FROM atlas").fetchone()[0] == "BBB.U.0"


# --- export ---

def test_build_atlas_lists_visited_units_with_photos_and_days(bounds, store):
    add(store, "old", 0.5, 0.5, "2019-08-14T18:32:05")
    add(store, "new", 0.6, 0.6, "2024-05-01T10:00:00")
    add(store, "same_day", 0.7, 0.7, "2024-05-01T11:00:00")
    add(store, "nodate", 0.8, 0.8, None)
    add(store, "bee", 1.0, 3.0, "2020-01-01T00:00:00")
    add(store, "sea", -5.0, -5.0)
    g = A.Gazetteer(bounds)
    A.update_atlas(store, g)
    a = A.build_atlas(store, g, "2026-12-25T00:00:00+00:00")
    assert [c["id"] for c in a["countries"]] == ["AAA", "BBB"]
    aaa = a["countries"][0]
    assert (aaa["totalUnits"], aaa["totalRegions"], aaa["unitLabel"], aaa["flagBox"]) == (4, 2, "towns", [0, 0, 2, 2])
    one = next(u for u in a["units"] if u["id"] == "AAA.U.1")
    assert one["name"] == "One" and one["r"] == "AAA.R.W" and one["c"] == "AAA"
    assert one["photos"] == ["same_day", "new", "old", "nodate"]  # newest first, undated last
    assert one["days"] == ["2019-08-14", "2024-05-01"]
    assert [r["id"] for r in a["regions"]] == ["AAA.R.W", "BBB.R.0"]
    assert A.summary(a) == {"countries": 2, "regions": 2, "units": 2, "comuni": 0}
    s = A.build_shapes(a, g)
    assert {e["id"] for e in s["world"]} == {"AAA", "BBB", "CCC"}
    assert {e["id"] for e in s["regions"]} == {"AAA.R.W", "AAA.R.E", "BBB.R.0"}
    assert {e["id"] for e in s["units"]} == {"AAA.U.1", "BBB.U.0"}  # only the visited ones
    pts = A.decode_ring(next(e for e in s["units"] if e["id"] == "AAA.U.1")["r"][0])
    assert sorted(pts) == [(0, 0), (0, 1), (1, 0), (1, 1)]


def test_export_writes_files_and_skips_what_was_uploaded(bounds, store, tmp_path):
    add(store, "p1", 0.5, 0.5)
    g = A.Gazetteer(bounds)
    A.update_atlas(store, g)
    export = tmp_path / "export"
    _, files = A.export_atlas(export, store, g, "2026-12-25T00:00:00+00:00")
    assert sorted(f.name for f in files) == ["AAA.json", "BBB.json", "atlas.json", "shapes.json"]  # no iso2: no flag
    (export / "uploaded.txt").write_text("\n".join(A.ledger_line(f) for f in files) + "\n", encoding="utf-8")
    _, again = A.export_atlas(export, store, g, "2026-12-26T00:00:00+00:00")  # only `generated` differs
    assert again == []
    add(store, "p2", 1.5, 1.5)
    A.update_atlas(store, g)
    _, changed = A.export_atlas(export, store, g, "2026-12-26T00:00:00+00:00")
    assert sorted(f.name for f in changed) == ["atlas.json", "shapes.json"]
    data = json.loads((export / "atlas" / "atlas.json").read_text(encoding="utf-8"))
    assert {u["id"] for u in data["units"]} == {"AAA.U.1", "AAA.U.4"}


def test_upload_keys_and_order_for_atlas_files(tmp_path):
    from nfphotos.upload import _key, _rank

    cfg = make_config(tmp_path / "root", state_dir=tmp_path / "state")
    ex = cfg.export_dir
    files = [ex / "manifest.json", ex / "atlas" / "atlas.json", ex / "atlas" / "flags" / "it.png",
             ex / "atlas" / "shapes.json", ex / "packs" / "p0001.bin", ex / "embeddings.f16"]
    order = [f.name for f in sorted(files, key=_rank)]
    assert order == ["p0001.bin", "embeddings.f16", "it.png", "shapes.json", "atlas.json", "manifest.json"]
    assert _key(cfg, ex / "atlas" / "flags" / "it.png") == "nowfrog-backup/photos/v1/atlas/flags/it.png"
    assert _key(cfg, ex / "atlas" / "atlas.json") == "nowfrog-backup/photos/v1/atlas/atlas.json"
    assert _key(cfg, ex / "manifest.json") == "nowfrog-backup/photos/v1/manifest.json"


def test_new_photo_is_on_the_map_in_the_same_process_run(tmp_path):
    """Andrea's question: a new photo with GPS is assigned in the run that publishes it, with no manual step."""
    from test_index_ml import FakeModels

    from nfphotos.cli import run_process

    cfg = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state", atlas_dir=tmp_path / "atlas")
    cfg.root.mkdir(parents=True)
    b = fake_boundaries(cfg.atlas_dir)
    make_jpeg(cfg.root / "a.jpg", datetime(2024, 5, 1, 10, 0, 0), gps=(0.5, 0.5))
    summary, _ = run_process(cfg, [], dry_run=False, models=FakeModels(), upload=False, atlas=b)
    assert summary.placed == 1 and summary.atlas == {"countries": 1, "regions": 1, "units": 1, "comuni": 0}
    data = json.loads((cfg.export_dir / "atlas" / "atlas.json").read_text(encoding="utf-8"))
    assert [u["id"] for u in data["units"]] == ["AAA.U.1"]
    make_jpeg(cfg.root / "b.jpg", datetime(2024, 6, 1, 10, 0, 0), gps=(1.0, 3.0))
    summary, _ = run_process(cfg, [], dry_run=False, models=FakeModels(), upload=False, atlas=b)
    assert summary.placed == 1  # only the new one
    assert summary.atlas["countries"] == 2


def test_atlas_command_backfills_an_existing_index(tmp_path):
    from nfphotos.cli import run_atlas_only

    cfg = make_config(tmp_path / "root", state_dir=tmp_path / "state", atlas_dir=tmp_path / "atlas")
    b = fake_boundaries(cfg.atlas_dir)
    with Store(cfg.db_path) as s:
        add(s, "p1", 0.5, 0.5)
        add(s, "p2", 1.5, 0.5)
    calls = []
    runner = lambda cmd, **kw: calls.append(cmd) or type("R", (), {"returncode": 0, "stderr": b""})()  # noqa: E731
    assert run_atlas_only(cfg, upload=True, runner=runner, boundaries=b) == 0
    keys = [c[c.index("put") + 1] for c in calls]
    assert keys == ["nowfrog-backup/photos/v1/atlas/countries/AAA.json", "nowfrog-backup/photos/v1/atlas/countries/BBB.json",
                    "nowfrog-backup/photos/v1/atlas/shapes.json", "nowfrog-backup/photos/v1/atlas/atlas.json"]
    calls.clear()
    assert run_atlas_only(cfg, upload=True, runner=runner, boundaries=b) == 0
    assert calls == []  # nothing changed: nothing uploaded again


def test_offshore_point_of_a_country_with_units_is_not_a_visit(bounds, store):
    add(store, "boat", -0.015, 0.5)  # on the water but within COAST of a unit: that unit
    add(store, "far", 0.5, -0.019)  # made unit-less below: near the country, outside all its units
    g = A.Gazetteer(bounds)
    A.update_atlas(store, g)
    store.db.execute("UPDATE atlas SET unit=NULL, region=NULL WHERE id='far'")  # as if no unit was near enough
    store.db.commit()
    a = A.build_atlas(store, g, "x")
    assert [u["id"] for u in a["units"]] == ["AAA.U.1"]
    assert a["units"][0]["photos"] == ["boat"]


def test_builds_are_recorded_for_packs_built_before_builds_json(tmp_path):
    b = fake_boundaries(tmp_path / "atlas")
    (b.built / "builds.json").unlink()
    b.world()
    b.country("AAA")
    assert b.builds() == {"world": "w1", "AAA": "a1"}


def test_run_skips_the_export_when_nothing_changed(tmp_path, monkeypatch):
    cfg = make_config(tmp_path / "root", state_dir=tmp_path / "state", atlas_dir=tmp_path / "atlas")
    b = fake_boundaries(cfg.atlas_dir)
    with Store(cfg.db_path) as s:
        add(s, "p1", 0.5, 0.5)
        n, a, files = A.run_atlas(cfg, s, b)
        assert n == 1 and len(files) == 4
        calls = []
        real = A.export_atlas
        monkeypatch.setattr(A, "export_atlas", lambda *x, **k: calls.append(1) or real(*x, **k))
        n, a2, files = A.run_atlas(cfg, s, b)
        assert (n, calls, a2["units"]) == (0, [], a["units"])  # not exported again, same content
        assert len(files) == 4  # never uploaded yet: still to send
        s.db.execute("UPDATE photos SET taken='2020-01-01T00:00:00' WHERE id='p1'")  # date edited in the app
        s.db.commit()
        n, a3, _ = A.run_atlas(cfg, s, b)
        assert calls == [1] and a3["units"][0]["days"] == ["2020-01-01"]


def test_preview_texture_paints_visited_units_green_and_flags(bounds, store, tmp_path):
    from PIL import Image

    from nfphotos import atlaspreview as P

    add(store, "p1", 0.5, 0.5)
    g = A.Gazetteer(bounds)
    A.update_atlas(store, g)
    atlas = A.build_atlas(store, g, "x")
    atlas["countries"][0]["iso2"] = "aa"
    shapes = A.build_shapes(atlas, g)
    flags = tmp_path / "flags"
    flags.mkdir()
    Image.new("RGB", (4, 3), (255, 0, 0)).save(flags / "aa.png")
    w, h = 3600, 1800  # 10 px per degree
    green = P.texture(atlas, shapes, None, "green", w=w, h=h)
    px = green.getpixel((int(180.5 * 10), int(89.5 * 10)))  # inside AAA.U.1 (lon 0.5, lat 0.5)
    assert px[1] > px[0] and px[1] > px[2]  # green
    grey = green.getpixel((int(181.5 * 10), int(88.5 * 10)))  # AAA.U.4: not visited
    assert abs(grey[0] - grey[1]) < 40
    red = P.texture(atlas, shapes, flags, "flags", w=w, h=h).getpixel((int(180.5 * 10), int(89.5 * 10)))
    assert red[0] > 200 and red[1] < 60


def test_a_file_changed_back_to_an_old_content_is_uploaded_again(bounds, store, tmp_path):
    add(store, "p1", 0.5, 0.5)
    g = A.Gazetteer(bounds)
    A.update_atlas(store, g)
    export = tmp_path / "export"
    ledger = export / "uploaded.txt"

    def upload(files):
        with ledger.open("a", encoding="utf-8") as fh:
            fh.writelines(A.ledger_line(f) + "\n" for f in files)

    _, files = A.export_atlas(export, store, g, "t")
    upload(files)  # content A uploaded
    add(store, "p2", 1.5, 1.5)
    A.update_atlas(store, g)
    _, files = A.export_atlas(export, store, g, "t")
    upload(files)  # content B uploaded
    store.db.execute("DELETE FROM places WHERE id='p2'")
    store.db.commit()
    A.update_atlas(store, g)
    _, files = A.export_atlas(export, store, g, "t")  # back to A: R2 still has B
    assert sorted(f.name for f in files) == ["atlas.json", "shapes.json"]


class _FakeGet:
    def __init__(self, metas: dict, files: dict | None = None):
        self.metas, self.files, self.calls = metas, files or {}, []

    def __call__(self, url):
        from nfphotos.boundaries import BoundaryError

        self.calls.append(url)
        if url in self.metas:
            return json.dumps(self.metas[url]).encode()
        if url in self.files:
            return self.files[url]
        raise BoundaryError(f"404 {url}")


def _api(iso, adm):
    from nfphotos.boundaries import GB_API

    return GB_API.format(iso=iso, adm=adm)


def test_geoboundaries_level_must_be_the_one_asked_for(tmp_path):
    from nfphotos.boundaries import deepest_open, gb_meta

    lying = {"boundaryType": "../../evil", "boundaryLicense": "CC0"}
    get = _FakeGet({_api("AAA", "ADM5"): lying, _api("AAA", "ADM2"): {"boundaryType": "ADM2", "boundaryLicense": "CC0"}})
    assert gb_meta("AAA", "ADM5", get) is None
    assert deepest_open("AAA", get)["boundaryType"] == "ADM2"
    n = len(get.calls)
    assert gb_meta("../x", "ADM1", get) is None and len(get.calls) == n  # never asked


@pytest.mark.parametrize("url,ok", [
    ("https://www.geoboundaries.org/data/x.geojson", True), ("https://github.com/wmgeolab/x.geojson", True),
    ("https://raw.githubusercontent.com/x/y.geojson", True), ("https://media.githubusercontent.com/media/x.geojson", True),
    ("http://www.geoboundaries.org/x.geojson", False), ("https://evil.example/x.geojson", False),
    ("https://www.geoboundaries.org.evil.example/x", False), ("https://user@github.com/x", False),
    ("file:///C:/Windows/win.ini", False), (None, False), ("https://github.com:8443/x", False)])
def test_download_url_allowlist(url, ok):
    from nfphotos.boundaries import allowed_url

    assert allowed_url(url) is ok


def test_build_refuses_a_download_from_another_host(tmp_path):
    from nfphotos.boundaries import BoundaryError

    meta = {"boundaryType": "ADM1", "boundaryLicense": "CC0", "simplifiedGeometryGeoJSON": "https://evil.example/a.geojson"}
    get = _FakeGet({_api("BBB", "ADM1"): meta})
    b = fake_boundaries(tmp_path / "atlas", with_bbb=False)
    b.offline, b.get = False, get
    with pytest.raises(BoundaryError, match="refused"):
        b.build_country("BBB")
    assert "https://evil.example/a.geojson" not in get.calls
    assert not any((b.raw / "geoboundaries").glob("*")) if (b.raw / "geoboundaries").exists() else True


def test_build_from_geoboundaries_with_allowed_urls(tmp_path):
    fc = {"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": {"shapeName": "Bee", "shapeISO": "BB-1"}, "geometry": box(2, 0, 4, 2)}]}
    url = "https://www.geoboundaries.org/data/BBB-ADM1_simplified.geojson"
    meta = {"boundaryType": "ADM1", "boundaryLicense": "Public Domain", "simplifiedGeometryGeoJSON": url,
            "boundaryISO": "BBB", "boundarySource": "test", "boundaryYearRepresented": "2020"}
    get = _FakeGet({_api("BBB", "ADM1"): meta}, {url: json.dumps(fc).encode()})
    b = fake_boundaries(tmp_path / "atlas", with_bbb=False)
    b.offline, b.get = False, get
    data = b.country("BBB")
    assert [u["id"] for u in data["units"]] == ["BBB.U.BB-1"] and data["units"][0]["r"] == "BBB.R.BB-1"
    assert (b.raw / "geoboundaries" / "BBB-ADM1.geojson").exists()
    assert b.builds()["BBB"] == data["build"]


class _FakeHTTPS:
    """urllib handler answering https requests from a table: (status, headers, body) per URL."""
    handler_order = 100  # before the real HTTPSHandler

    def __init__(self, table):
        self.table, self.seen = table, []

    def add_parent(self, parent):
        self.parent = parent

    def close(self):
        pass

    def __lt__(self, other):
        return self.handler_order < getattr(other, "handler_order", 500)

    def https_open(self, req):
        import email.message
        import io as _io
        import urllib.response

        url = req.full_url
        self.seen.append(url)
        status, headers, body = self.table[url]
        msg = email.message.Message()
        for k, v in headers.items():
            msg[k] = v
        resp = urllib.response.addinfourl(_io.BytesIO(body), msg, url, code=status)
        resp.msg = "OK" if status == 200 else "Found"
        return resp


def test_a_redirect_to_a_host_that_is_not_allowed_is_refused_without_retry():
    from nfphotos.boundaries import RefusedURL, _get, _opener

    start = "https://www.geoboundaries.org/data/a.geojson"
    fake = _FakeHTTPS({start: (302, {"Location": "https://evil.example/a.geojson"}, b"")})
    with pytest.raises(RefusedURL, match="redirect"):
        _get(start, opener=_opener(fake))
    assert fake.seen == [start]  # one try, never the evil host


def test_an_allowed_redirect_is_followed():
    from nfphotos.boundaries import _get, _opener

    start = "https://www.geoboundaries.org/data/a.geojson"
    media = "https://media.githubusercontent.com/media/a.geojson"
    fake = _FakeHTTPS({start: (302, {"Location": media}, b""), media: (200, {}, b"{}")})
    assert _get(start, opener=_opener(fake)) == b"{}"
    assert fake.seen == [start, media]


def test_a_url_that_is_not_allowed_is_never_fetched():
    from nfphotos.boundaries import RefusedURL, _get, _opener

    fake = _FakeHTTPS({})
    for url in ("http://www.istat.it/x.zip", "https://evil.example/x"):
        with pytest.raises(RefusedURL):
            _get(url, opener=_opener(fake))
    assert fake.seen == []


def test_country_packs_carry_every_unit_for_marking_by_hand(bounds, store, tmp_path):
    add(store, "p1", 0.5, 0.5)
    g = A.Gazetteer(bounds)
    A.update_atlas(store, g)
    export = tmp_path / "export"
    A.export_atlas(export, store, g, "t")
    d = export / "atlas"
    pack = json.loads((d / "countries" / "AAA.json").read_text(encoding="utf-8"))
    assert pack["country"]["id"] == "AAA" and pack["country"]["totalUnits"] == 4
    assert sorted(u["id"] for u in pack["units"]) == ["AAA.U.1", "AAA.U.2", "AAA.U.3", "AAA.U.4"]
    assert all(u["c"] == "AAA" and "photos" not in u for u in pack["units"])
    assert len(pack["shapes"]["units"]) == 4 and len(pack["shapes"]["regions"]) == 2
    assert (d / "countries" / "BBB.json").exists()  # built, no photos there: markable by hand
    shapes = json.loads((d / "shapes.json").read_text(encoding="utf-8"))
    assert {e["id"]: e["n"] for e in shapes["world"]} == {"AAA": "Aland", "BBB": "Beeland", "CCC": "Ceeland"}
    # unchanged boundaries: the pack is not rewritten
    before = (d / "countries" / "AAA.json").stat().st_mtime_ns
    add(store, "p2", 1.5, 1.5)
    A.update_atlas(store, g)
    A.export_atlas(export, store, g, "t")
    assert (d / "countries" / "AAA.json").stat().st_mtime_ns == before


def test_upload_key_of_a_country_pack(tmp_path):
    from nfphotos.upload import _key, _rank

    cfg = make_config(tmp_path / "root", state_dir=tmp_path / "state")
    ex = cfg.export_dir
    f = ex / "atlas" / "countries" / "ITA.json"
    assert _key(cfg, f).endswith("/photos/v1/atlas/countries/ITA.json")
    order = sorted([ex / "atlas" / "atlas.json", ex / "atlas" / "shapes.json", f, ex / "atlas" / "flags" / "it.png"],
                   key=_rank)
    assert [x.name for x in order] == ["it.png", "ITA.json", "shapes.json", "atlas.json"]


def test_atlas_countries_setting_is_iso3_only(tmp_path):
    cfg = make_config(tmp_path / "root", state_dir=tmp_path / "s", atlas_countries=["jpn", "ITA", "../x", 3, "ITA"])
    assert cfg.atlas_countries == ("JPN", "ITA")


def test_preview_scratch_frame_mid_reveal(bounds, store, tmp_path):
    from nfphotos import atlaspreview as P

    add(store, "p1", 0.5, 0.5)
    g = A.Gazetteer(bounds)
    A.update_atlas(store, g)
    export = tmp_path / "export"
    A.export_atlas(export, store, g, "t")
    img = P.scratch_frame(export / "atlas", size=300, country="AAA", progress=0.5)
    assert img.size == (300, 300)
    # the comune next to the visited one is the one being scratched
    path = P.zigzag(0, 0, 100, 100, 14, seed=3)
    assert len(path) > 20 and min(p[0] for p in path) < 0 < 100 < max(p[0] for p in path)

"""Atlas: which country, region and smallest administrative unit each photo was taken in, and the files the app's
Atlas section reads. Everything runs offline on the PC from the boundaries in boundaries.py: no position ever
goes to a geocoder or any other service.

A photo counts as a visit when it has a position (EXIF GPS / QuickTime location, or a place set in the app).
Every `process` run assigns the photos that need it (new, moved by an edit, or boundaries rebuilt), so new photos
are on the map in the same run that publishes their thumbnails; `python -m nfphotos atlas` does the same on its own
(the one-off backfill of an existing index is just its first run).

Point in polygon with shapely STRtree. A point a little outside every unit (beach, harbour, a boat by the coast;
the shapes are generalised) takes the nearest unit within COAST degrees; farther out at sea it is not a visit.

Export (state_dir/export/atlas/, mirrored to R2 photos/v1/atlas/):
  atlas.json   {"version": 1, "generated", "countries": [...], "regions": [...], "provinces": [...], "units": [...]}
               country {"id", "iso2", "name", "unitLabel", "regionLabel", "totalUnits", "totalRegions",
                        "flagBox": [w, s, e, n] (e > 180 when it crosses the antimeridian), "sources": [...]}
               region / province {"id", "name", "c" (country), "r" (region, provinces only)}
               unit {"id", "name", "c", "r", "p"? (province), "photos": [ids, newest first], "days": ["YYYY-MM-DD"]}
               Only visited units, regions and provinces are listed; countries are the visited ones.
  shapes.json  {"version": 1, "q": 4, "world": [shape], "regions": [shape], "units": [shape]}
               shape {"id", "b": [w, s, e, n], "r": [ring]}: rings are Google encoded polylines (lat, lon order,
               1e-4 degrees), not closed, filled even-odd (holes are rings too). world = every country
               (tolerance WORLD_TOL), regions = every region of a visited country, units = the visited units.
  flags/<iso2>.png  the flag of each visited country (the app's "Flags" style), 640x480.
"""
from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from pathlib import Path

from . import ui
from .boundaries import Boundaries, BoundaryError, flag_box

COAST = 0.02        # degrees (~2 km): nearest unit for a point just outside the shapes
WORLD_TOL = 0.02    # simplification of the world layer (degrees)
REGION_TOL = 0.004
UNIT_TOL = 0.0008
Q = 4               # polyline precision: 1e-4 degrees (~11 m)
ATLAS_DIR = "atlas"
LEDGER_PREFIX = "atlas:"
FORMAT_VERSION = 2  # 2: country packs, world names  # bump when atlas.json / shapes.json change shape: the next run exports again


@dataclass(frozen=True)
class Hit:
    country: str
    region: str | None = None
    province: str | None = None
    unit: str | None = None


class _Pack:
    def __init__(self, data: dict):
        from shapely import STRtree
        from shapely.geometry import shape

        self.data = data
        self.build = data["build"]
        self.units = data["units"]
        self.geoms = [shape(u["g"]) for u in self.units]
        self.tree = STRtree(self.geoms)


class Gazetteer:
    """Point -> Hit, from the world layer and each country's units (loaded, and built if missing, on first use)."""

    def __init__(self, boundaries: Boundaries):
        from shapely import STRtree
        from shapely.geometry import shape

        self.b = boundaries
        world = boundaries.world()
        self.world_build = world["build"]
        self.countries = world["countries"]
        self.geoms = [shape(c["g"]) for c in self.countries]
        self.tree = STRtree(self.geoms)
        self._packs: dict[str, _Pack | None] = {}

    def pack(self, iso3: str) -> _Pack | None:
        if iso3 not in self._packs:
            try:
                data = self.b.country(iso3)
            except (BoundaryError, OSError, ValueError) as e:
                ui.note(f"Atlas: no units for {iso3} yet ({e})")
                data = None
            self._packs[iso3] = _Pack(data) if data else None
        return self._packs[iso3]

    def build_of(self, hit: Hit | None) -> str:
        if hit is None:
            return self.world_build
        p = self._packs.get(hit.country)
        return p.build if p else "none"

    def locate(self, lat: float, lon: float) -> Hit | None:
        from shapely import Point

        pt = Point(lon, lat)
        near = self.tree.query(pt, predicate="dwithin", distance=COAST)
        cands = sorted((int(i) for i in near), key=lambda i: self.geoms[i].distance(pt))
        isos = list(dict.fromkeys(self.countries[i]["id"] for i in cands))
        for iso in isos:  # inside a unit
            p = self.pack(iso)
            if p is None:
                continue
            hits = p.tree.query(pt, predicate="intersects")
            if len(hits):
                return self._hit(iso, p.units[int(min(hits))])
        best = None
        for iso in isos:  # just outside: nearest unit
            p = self.pack(iso)
            if p is None:
                continue
            idx, dist = p.tree.query_nearest(pt, max_distance=COAST, return_distance=True)
            if len(idx) and (best is None or dist[0] < best[0]):
                best = (float(dist[0]), iso, p.units[int(idx[0])])
        if best:
            return self._hit(best[1], best[2])
        return Hit(isos[0]) if isos else None

    @staticmethod
    def _hit(iso: str, u: dict) -> Hit:
        return Hit(iso, u.get("r"), u.get("p"), u["id"])


def update_atlas(store, gaz: Gazetteer) -> int:
    """Assign every photo that needs it. Returns how many were assigned (visited or not)."""
    store.prune_atlas()
    builds = dict(gaz.b.builds())
    todo = store.atlas_todo(builds)
    if not todo:
        return 0
    rows = []
    for r in ui.track(todo, lambda r: "", "places"):
        hit = gaz.locate(r["lat"], r["lon"])
        rows.append((r["id"], r["lat"], r["lon"], gaz.build_of(hit), *(
            (hit.country, hit.region, hit.province, hit.unit) if hit else (None, None, None, None))))
        if len(rows) >= 500:
            store.save_atlas(rows)
            rows = []
    if rows:
        store.save_atlas(rows)
    return len(todo)


# --- export --------------------------------------------------------------------------------------------------

def build_atlas(store, gaz: Gazetteer, generated: str) -> dict:
    from shapely.geometry import shape

    rows = sorted(store.atlas_rows(), key=lambda r: (r["taken"] or "", r["id"]), reverse=True)
    units: dict[str, dict] = {}
    for r in rows:
        if r["unit"] is None and gaz.pack(r["country"]) is not None:
            continue  # near the country but outside all its units (offshore): not a visit
        key = r["unit"] or r["country"]  # a country whose units could not be fetched counts as one unit
        u = units.get(key)
        if u is None:
            u = units[key] = {"id": key, "c": r["country"], "r": r["region"], "p": r["province"],
                              "photos": [], "days": set()}
        u["photos"].append(r["id"])
        if r["taken"] and len(r["taken"]) >= 10:
            u["days"].add(r["taken"][:10])
    countries, regions, provinces, out_units = [], {}, {}, []
    for iso in sorted({u["c"] for u in units.values()}):
        p = gaz.pack(iso)
        c = country_entry(gaz, iso)
        if p:
            names = {x["id"]: x["name"] for x in p.data.get("regions", [])}
            pnames = {x["id"]: (x["name"], x.get("r")) for x in p.data.get("provinces", [])}
            unames = {x["id"]: x["name"] for x in p.units}
        else:
            names, pnames, unames = {}, {}, {}
        countries.append(c)
        for u in units.values():
            if u["c"] != iso:
                continue
            e = {"id": u["id"], "name": unames.get(u["id"], c["name"]), "c": iso}
            if u["r"]:
                e["r"] = u["r"]
                regions.setdefault(u["r"], {"id": u["r"], "name": names.get(u["r"], u["r"]), "c": iso})
            if u["p"]:
                e["p"] = u["p"]
                nm, reg = pnames.get(u["p"], (u["p"], u["r"]))
                provinces.setdefault(u["p"], {"id": u["p"], "name": nm, "c": iso, "r": reg})
            e["photos"] = u["photos"]
            e["days"] = sorted(u["days"])
            out_units.append(e)
    return {"version": 1, "generated": generated, "countries": countries,
            "regions": sorted(regions.values(), key=lambda x: x["id"]),
            "provinces": sorted(provinces.values(), key=lambda x: x["id"]),
            "units": sorted(out_units, key=lambda x: x["id"])}


def country_entry(gaz: Gazetteer, iso: str) -> dict:
    """A country of atlas.json (also the header of its pack): names, labels, totals, flag box, sources."""
    from shapely.geometry import shape

    p = gaz.pack(iso)
    w = next((c for c in gaz.countries if c["id"] == iso), {})
    c = {"id": iso, "iso2": w.get("iso2", ""), "name": (p.data["name"] if p else None) or w.get("name", iso)}
    if p:
        c.update(unitLabel=p.data.get("unitLabel", "units"), regionLabel=p.data.get("regionLabel", "regions"),
                 totalUnits=len(p.units), totalRegions=len(p.data.get("regions", [])), sources=p.data.get("sources", []))
    else:
        c.update(unitLabel="units", regionLabel="regions", totalUnits=1, totalRegions=1, sources=[])
    c["flagBox"] = flag_box(shape(w["g"])) if w.get("g") else [0, 0, 0, 0]
    return c


def build_country_pack(gaz: Gazetteer, iso: str) -> dict | None:
    """Every region and unit of a built country, names and outlines: what the app needs to mark a place by hand
    (the photos' atlas.json and shapes.json carry only the visited ones). Fetched by the app when the country opens."""
    from shapely.geometry import shape

    p = gaz.pack(iso)
    if p is None:
        return None
    regions, region_shapes, unit_shapes = [], [], []
    for r in p.data.get("regions", []):
        regions.append({"id": r["id"], "name": r["name"], "c": iso})
        if (e := shape_entry(r["id"], shape(r["g"]), REGION_TOL)):
            region_shapes.append(e)
    units = []
    for u, g in zip(p.units, p.geoms):
        e = {"id": u["id"], "name": u["name"], "c": iso}
        if u.get("r"):
            e["r"] = u["r"]
        if u.get("p"):
            e["p"] = u["p"]
        units.append(e)
        if (s := shape_entry(u["id"], g, UNIT_TOL)):
            unit_shapes.append(s)
    provinces = [{"id": x["id"], "name": x["name"], "c": iso, **({"r": x["r"]} if x.get("r") else {})}
                 for x in p.data.get("provinces", [])]
    return {"version": 1, "build": p.data.get("build", ""), "country": country_entry(gaz, iso), "regions": regions,
            "provinces": provinces, "units": units,
            "shapes": {"version": 1, "q": Q, "world": [], "regions": region_shapes, "units": unit_shapes}}


def export_country_packs(d: Path, gaz: Gazetteer) -> list[Path]:
    """atlas/countries/<ISO3>.json for every built country (photos' countries and config `atlas_countries`);
    rewritten only when the country's boundaries changed."""
    from .export import _write_atomic

    out_dir = d / "countries"
    out_dir.mkdir(parents=True, exist_ok=True)
    built_file = out_dir / "builds.json"
    try:
        written = json.loads(built_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        written = {}
    files = []
    for iso, build in sorted(gaz.b.builds().items()):
        if iso == "world" or not re.fullmatch(r"[A-Z]{3}", iso):
            continue
        f = out_dir / f"{iso}.json"
        if not (f.exists() and written.get(iso) == build):
            pack = build_country_pack(gaz, iso)
            if pack is None:
                continue
            _write_atomic(f, json.dumps(pack, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
            written[iso] = build
        files.append(f)
    _write_atomic(built_file, json.dumps(written, sort_keys=True).encode("utf-8"))
    return files


def atlas_files(d: Path) -> list[Path]:
    """The Atlas export in upload order: flags, country packs, shapes, atlas.json last."""
    return [*sorted((d / "flags").glob("*.png")), *sorted((d / "countries").glob("[A-Z][A-Z][A-Z].json")),
            d / "shapes.json", d / "atlas.json"]


def encode_ring(coords, q: int = Q) -> str:
    """Google encoded polyline of a ring's (lon, lat) points, in lat, lon order; the closing point is dropped."""
    pts = list(coords)
    if len(pts) > 1 and tuple(pts[0]) == tuple(pts[-1]):
        pts = pts[:-1]
    out, plat, plon, f = [], 0, 0, 10 ** q
    for lon, lat in pts:
        ilat, ilon = round(lat * f), round(lon * f)
        for d in (ilat - plat, ilon - plon):
            v = ~(d << 1) if d < 0 else d << 1
            while v >= 0x20:
                out.append(chr((0x20 | (v & 0x1F)) + 63))
                v >>= 5
            out.append(chr(v + 63))
        plat, plon = ilat, ilon
    return "".join(out)


def decode_ring(s: str, q: int = Q) -> list[tuple[float, float]]:
    """(lon, lat) points of an encoded ring (tests and the preview)."""
    pts, i, lat, lon, f = [], 0, 0, 0, 10 ** q
    while i < len(s):
        vals = []
        for _ in range(2):
            shift = res = 0
            while True:
                b = ord(s[i]) - 63
                i += 1
                res |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20:
                    break
            vals.append(~(res >> 1) if res & 1 else res >> 1)
        lat += vals[0]
        lon += vals[1]
        pts.append((lon / f, lat / f))
    return pts


def shape_entry(sid: str, geom, tol: float) -> dict | None:
    g = geom.simplify(tol, preserve_topology=True)
    if g.is_empty:
        g = geom
    rings = []
    for poly in getattr(g, "geoms", [g]):
        if poly.geom_type != "Polygon":
            continue
        for ring in (poly.exterior, *poly.interiors):
            enc = encode_ring(ring.coords)
            if len(enc) >= 6:  # at least 3 points
                rings.append(enc)
    if not rings:
        return None
    b = g.bounds
    return {"id": sid, "b": [round(b[0], 4), round(b[1], 4), round(b[2], 4), round(b[3], 4)], "r": rings}


def build_shapes(atlas: dict, gaz: Gazetteer) -> dict:
    from shapely.geometry import shape

    world = []
    for c, g in zip(gaz.countries, gaz.geoms):
        if (e := shape_entry(c["id"], g, WORLD_TOL)):
            e["n"] = c.get("name") or c["id"]  # names and flags of every country: marking one by hand
            if c.get("iso2"):
                e["i2"] = c["iso2"]
            world.append(e)
    visited_units = {u["id"] for u in atlas["units"]}
    regions, units = [], []
    for c in atlas["countries"]:
        p = gaz.pack(c["id"])
        if p is None:
            continue
        for r in p.data.get("regions", []):
            if (e := shape_entry(r["id"], shape(r["g"]), REGION_TOL)):
                regions.append(e)
        for u, g in zip(p.units, p.geoms):
            if u["id"] in visited_units and (e := shape_entry(u["id"], g, UNIT_TOL)):
                units.append(e)
    return {"version": 1, "q": Q, "world": world, "regions": regions, "units": units}


def export_atlas(export_dir: Path, store, gaz: Gazetteer, generated: str) -> tuple[dict, list[Path]]:
    """Write atlas/atlas.json, shapes.json and flags. Returns (atlas, files not yet uploaded as they are now)."""
    from .export import _write_atomic

    d = Path(export_dir) / ATLAS_DIR
    (d / "flags").mkdir(parents=True, exist_ok=True)
    atlas = build_atlas(store, gaz, generated)
    shapes = build_shapes(atlas, gaz)
    packs = export_country_packs(d, gaz)
    files = []
    flag_countries = {c.get("iso2", "") for c in atlas["countries"]}
    flag_countries |= {json.loads(f.read_text(encoding="utf-8"))["country"].get("iso2", "") for f in packs}
    for iso2 in sorted(flag_countries - {""}):
        src = gaz.b.flag(iso2)
        if src:
            dst = d / "flags" / src.name
            data = src.read_bytes()
            if not dst.exists() or dst.read_bytes() != data:
                _write_atomic(dst, data)
            files.append(dst)
    sp = d / "shapes.json"
    _write_atomic(sp, json.dumps(shapes, separators=(",", ":")).encode("utf-8"))
    ap = d / "atlas.json"
    # `generated` changes every run: compare the rest, so an unchanged atlas is not uploaded again
    _write_atomic(ap, json.dumps(atlas, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
    files += [*packs, sp, ap]
    return atlas, not_uploaded(export_dir, files)


def ledger_line(f: Path) -> str:
    """`atlas:<name>:<hash>` in uploaded.txt; atlas.json is hashed without its `generated` time."""
    data = Path(f).read_bytes()
    if f.name == "atlas.json":
        a = json.loads(data)
        a.pop("generated", None)
        data = json.dumps(a, sort_keys=True).encode("utf-8")
    return f"{LEDGER_PREFIX}{f.parent.name}/{f.name}:{hashlib.sha256(data).hexdigest()[:16]}"


def uploaded(export_dir: Path) -> dict[str, str]:
    """Last uploaded hash of each Atlas file (`atlas:<path>:<hash>` lines of uploaded.txt, in order: later wins)."""
    f = Path(export_dir) / "uploaded.txt"
    last: dict[str, str] = {}
    if f.exists():
        for line in f.read_text(encoding="utf-8").split():
            if line.startswith(LEDGER_PREFIX):
                path, _, h = line[len(LEDGER_PREFIX):].rpartition(":")
                if path:
                    last[path] = h
    return last


def not_uploaded(export_dir: Path, files: list[Path]) -> list[Path]:
    """Files whose current content is not the one uploaded last (an older upload of the same content does not count)."""
    last = uploaded(export_dir)
    out = []
    for f in files:
        path, _, h = ledger_line(f)[len(LEDGER_PREFIX):].rpartition(":")
        if last.get(path) != h:
            out.append(f)
    return out


def summary(atlas: dict) -> dict:
    """Counts for the run's summary and the report: countries, regions, units, Italian comuni."""
    ita = sum(1 for u in atlas["units"] if u["c"] == "ITA")
    return {"countries": len(atlas["countries"]), "regions": len(atlas["regions"]), "units": len(atlas["units"]),
            "comuni": ita}


def run_atlas(cfg, store, boundaries: Boundaries | None = None, generated: str | None = None):
    """Assign what needs it and export. Returns (assigned, atlas, files to upload); never raises for the run:
    a failure is reported and the photos are published anyway."""
    from datetime import datetime, timezone

    gen = generated or datetime.now(timezone.utc).isoformat(timespec="seconds")
    b = boundaries or Boundaries(cfg.atlas_dir, log=ui.note)
    for iso in getattr(cfg, "atlas_countries", ()) or ():
        try:  # countries to mark by hand without photos there: their units are built and exported too
            b.country(iso)
        except Exception as e:  # noqa: BLE001 - a country that cannot be fetched now is tried next run
            ui.note(f"Atlas: {iso} not available now ({e})")
    gaz = Gazetteer(b)
    n = update_atlas(store, gaz)
    d = Path(cfg.export_dir) / ATLAS_DIR
    sig = signature(store, b)
    sig_file = d / "signature.txt"
    if (d / "atlas.json").exists() and (d / "shapes.json").exists() and sig_file.exists() \
            and sig_file.read_text(encoding="utf-8").strip() == sig:
        # nothing moved, no date or boundary changed: the export is as it was (no country packs to load)
        atlas = json.loads((d / "atlas.json").read_text(encoding="utf-8"))
        files = not_uploaded(cfg.export_dir, atlas_files(d))
        return n, atlas, files
    atlas, files = export_atlas(cfg.export_dir, store, gaz, gen)
    sig_file.write_text(sig + "\n", encoding="utf-8")
    return n, atlas, files


def signature(store, b: Boundaries) -> str:
    """What the export depends on: every assigned photo (unit, date) and the boundaries' builds."""
    h = hashlib.sha256(json.dumps(b.builds(), sort_keys=True).encode())
    h.update(str(FORMAT_VERSION).encode())
    for r in sorted(store.atlas_rows(), key=lambda r: r["id"]):
        h.update(f"{r['id']}|{r['unit']}|{r['country']}|{r['taken']}\n".encode())
    return h.hexdigest()[:24]

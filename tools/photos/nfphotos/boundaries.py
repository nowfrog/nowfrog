"""Administrative boundaries for Atlas: download, build and load (offline once built).

Sources (open licences only; GADM is never used, its licence forbids redistribution):
- Italy: ISTAT "confini delle unità amministrative a fini statistici", generalised, CC BY 4.0
  (regioni, province/città metropolitane, comuni).
- Every other country: geoBoundaries gbOpen, the deepest ADM level whose licence is open (see `open_licence`),
  plus ADM1 for the regions.
- Countries (detection, world layer, fallback for a country without units): Natural Earth admin-0 1:10m, public domain.
- Flags (the app's "Flags" style): lipis/flag-icons (MIT), SVG rendered to PNG here.

Downloads go to `<dir>/raw/` and are processed into `<dir>/built/`:
  world.json.gz          {"v", "build", "source", "countries": [{"id": ISO3, "iso2", "name", "g": GeoJSON geometry}]}
  countries/<ISO3>.json.gz
      {"v", "id", "name", "build", "unitLevel", "unitLabel", "regionLabel", "sources": [{"name","licence","url"}],
       "regions": [{"id","name","g"}], "provinces": [{"id","name","r","g"}] (Italy only),
       "units": [{"id","name","r","p"?,"g"}]}
  flags/<iso2>.png       640x480
Ids: "<ISO3>" for a country, "<ISO3>.R.<code>" for a region, "<ISO3>.P.<code>" for an Italian province and
"<ISO3>.U.<code>" for a unit (ISTAT PRO_COM_T for comuni, geoBoundaries shapeISO or shapeID elsewhere).
A country with no open subdivision is its own single unit ("<ISO3>.U.0").
Only country codes ever leave the PC (the geoBoundaries and flag URLs); never a coordinate or a photo.
The data is never committed: only this script is.
"""
from __future__ import annotations

import gzip
import hashlib
import io
import json
import math
import re
import time
import urllib.request
import zipfile
from pathlib import Path

FORMAT = 1
UA = "nfphotos-atlas/1"
ISTAT_YEAR = 2026
ISTAT_URL = ("https://www.istat.it/storage/cartografia/confini_amministrativi/generalizzati/{y}/"
             "Limiti0101{y}_g.zip")
NE_URL = "https://naciscdn.org/naturalearth/10m/cultural/ne_10m_admin_0_countries.zip"
GB_API = "https://www.geoboundaries.org/api/current/gbOpen/{iso}/{adm}/"
FLAG_URL = "https://raw.githubusercontent.com/lipis/flag-icons/main/flags/4x3/{iso2}.svg"
LEVELS = ("ADM5", "ADM4", "ADM3", "ADM2", "ADM1")
DIGITS = 5  # about 1 m

# Common names of the unit levels, for the counters ("312 / 7,896 comuni"); default "units".
UNIT_LABELS = {("FRA", "ADM5"): "communes", ("ESP", "ADM3"): "municipios", ("PRT", "ADM3"): "freguesias",
               ("USA", "ADM2"): "counties", ("NLD", "ADM2"): "gemeenten", ("DEU", "ADM3"): "Kreise",
               ("BEL", "ADM4"): "communes", ("CZE", "ADM4"): "obce", ("POL", "ADM3"): "gminy",
               ("HUN", "ADM3"): "districts", ("GRC", "ADM3"): "municipalities", ("IRL", "ADM4"): "electoral divisions",
               ("GBR", "ADM3"): "districts", ("CHN", "ADM3"): "counties"}
REGION_LABELS = {"ITA": "regioni", "FRA": "régions", "ESP": "comunidades", "USA": "states", "DEU": "Länder",
                 "NLD": "provinces", "BEL": "regions", "CHN": "provinces", "GBR": "nations", "PRT": "districts",
                 "IRL": "provinces", "POL": "voivodeships", "CZE": "regions", "HUN": "counties", "GRC": "regions"}


class BoundaryError(RuntimeError):
    pass


# --- licences ---------------------------------------------------------------------------------------------

_NOT_OPEN = re.compile(r"non.?commercial|\bNC\b|no.?deriv|\bND\b|all rights reserved|^other|unknown", re.I)
_OPEN = re.compile(r"public domain|\bCC0\b|creative commons attribution|\bCC.?BY\b|open data commons|\bODbL\b|"
                   r"open government licen[cs]e|data licen[cs]e germany|licence ouverte|open licen[cs]e", re.I)


def open_licence(text: str | None) -> bool:
    """True for licences that allow use and redistribution (share-alike included: the data is never published)."""
    t = (text or "").strip()
    return bool(t) and not _NOT_OPEN.search(t) and bool(_OPEN.search(t))


# --- downloads ---------------------------------------------------------------------------------------------

class RefusedURL(BoundaryError):
    """A URL (or a redirect) outside the allowed https hosts: never retried."""


class _GuardedRedirects(urllib.request.HTTPRedirectHandler):
    """Every redirect hop must stay on an allowed https host."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not allowed_url(newurl, DOWNLOAD_HOSTS):
            raise RefusedURL(f"redirect to a URL that is not allowed: {newurl!r}")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _opener(*handlers) -> urllib.request.OpenerDirector:
    return urllib.request.build_opener(*handlers, _GuardedRedirects)


def _get(url: str, tries: int = 3, opener: urllib.request.OpenerDirector | None = None) -> bytes:
    """The body of an https URL on DOWNLOAD_HOSTS; every redirect and the final URL are checked too."""
    if not allowed_url(url, DOWNLOAD_HOSTS):
        raise RefusedURL(f"download refused: {url!r} is not an allowed https URL")
    op = opener or _opener()
    last = None
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with op.open(req, timeout=180) as r:
                if not allowed_url(r.geturl(), DOWNLOAD_HOSTS):
                    raise RefusedURL(f"download refused: ended at {r.geturl()!r}")
                return r.read()
        except RefusedURL:
            raise
        except Exception as e:  # network hiccup: try again
            last = e
            if i + 1 < tries:
                time.sleep(2 * (i + 1))
    raise BoundaryError(f"download failed: {url} ({last})")


def _fetch_zip(data: bytes, dest: Path) -> Path:
    """Unzip into dest (a folder of its own); the zip itself is not kept."""
    dest.mkdir(parents=True, exist_ok=True)
    root = dest.resolve()
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        for m in z.infolist():
            if not (dest / m.filename).resolve().is_relative_to(root):
                raise BoundaryError(f"unsafe path in archive: {m.filename}")
        z.extractall(dest)
    return dest


# Hosts a URL named by the geoBoundaries API may point to; every download (and redirect hop) must be on DOWNLOAD_HOSTS.
ALLOWED_HOSTS = frozenset({"www.geoboundaries.org", "github.com", "raw.githubusercontent.com",
                           "media.githubusercontent.com"})
DOWNLOAD_HOSTS = ALLOWED_HOSTS | {"www.istat.it", "naciscdn.org"}
_ISO3 = re.compile(r"[A-Z]{3}")


def allowed_url(url, hosts: frozenset = ALLOWED_HOSTS) -> bool:
    """https on one of `hosts` (default: where the geoBoundaries API may send us), no credentials, default port."""
    from urllib.parse import urlsplit

    if not isinstance(url, str):
        return False
    try:
        u = urlsplit(url)
    except ValueError:
        return False
    try:
        port = u.port
    except ValueError:
        return False
    return u.scheme == "https" and u.hostname in hosts and not u.username and not u.password and port in (None, 443)


def _check_iso3(iso3: str) -> str:
    if not isinstance(iso3, str) or not _ISO3.fullmatch(iso3):
        raise BoundaryError(f"bad country code: {iso3!r}")
    return iso3


def gb_meta(iso3: str, adm: str, get=_get) -> dict | None:
    """The API's metadata for exactly this country and level (anything else it answers is ignored)."""
    if adm not in LEVELS:
        raise BoundaryError(f"bad level: {adm!r}")
    try:
        meta = json.loads(get(GB_API.format(iso=_check_iso3(iso3), adm=adm)))
    except (BoundaryError, ValueError):
        return None
    return meta if isinstance(meta, dict) and meta.get("boundaryType") == adm else None


def deepest_open(iso3: str, get=_get) -> dict | None:
    """geoBoundaries metadata of the deepest level with an open licence (None: no open level)."""
    for adm in LEVELS:
        m = gb_meta(iso3, adm, get)
        if m and open_licence(m.get("boundaryLicense")):
            return m
    return None


# --- geometry helpers ---------------------------------------------------------------------------------------

def utm_to_lonlat(e, n, zone: int = 32):
    """WGS84 UTM (northern hemisphere) to lon/lat degrees: Krüger series, sub-metre across Italy."""
    import numpy as np

    a, f = 6378137.0, 1 / 298.257223563
    nn = f / (2 - f)
    A = a / (1 + nn) * (1 + nn ** 2 / 4 + nn ** 4 / 64)
    beta = (nn / 2 - 2 * nn ** 2 / 3 + 37 * nn ** 3 / 96, nn ** 2 / 48 + nn ** 3 / 15, 17 * nn ** 3 / 480)
    delta = (2 * nn - 2 * nn ** 2 / 3 - 2 * nn ** 3, 7 * nn ** 2 / 3 - 8 * nn ** 3 / 5, 56 * nn ** 3 / 15)
    k0 = 0.9996
    xi = np.asarray(n, dtype=float) / (k0 * A)
    eta = (np.asarray(e, dtype=float) - 500000.0) / (k0 * A)
    xi2, eta2 = xi.copy(), eta.copy()
    for j, b in enumerate(beta, 1):
        xi2 = xi2 - b * np.sin(2 * j * xi) * np.cosh(2 * j * eta)
        eta2 = eta2 - b * np.cos(2 * j * xi) * np.sinh(2 * j * eta)
    chi = np.arcsin(np.sin(xi2) / np.cosh(eta2))
    phi = chi.copy()
    for j, d in enumerate(delta, 1):
        phi = phi + d * np.sin(2 * j * chi)
    lam = math.radians(zone * 6 - 183) + np.arctan2(np.sinh(eta2), np.cos(xi2))
    return np.degrees(lam), np.degrees(phi)


def _clean(geom):
    import shapely

    g = geom if geom.is_valid else shapely.make_valid(geom)
    g = shapely.set_precision(g, 10 ** -DIGITS)
    if g.geom_type == "GeometryCollection":  # make_valid can leave stray lines: keep the areas
        g = shapely.union_all([p for p in g.geoms if p.geom_type in ("Polygon", "MultiPolygon")])
    return g


def _geojson(geom) -> dict:
    import shapely

    return json.loads(shapely.to_geojson(geom))


def _read_shp(base: Path, encoding: str = "utf-8", utm_zone: int | None = None):
    """[(record dict, shapely geometry)] from a polygon shapefile (reprojected from UTM when utm_zone)."""
    import shapefile
    import shapely
    from shapely.geometry import shape

    out = []
    with shapefile.Reader(str(base), encoding=encoding) as r:
        for sr in r.iterShapeRecords():
            g = shape(sr.shape.__geo_interface__)
            if utm_zone:
                g = shapely.transform(g, lambda xy: _utm_xy(xy, utm_zone))
            out.append((sr.record.as_dict(), _clean(g)))
    return out


def _utm_xy(xy, zone):
    import numpy as np

    lon, lat = utm_to_lonlat(xy[:, 0], xy[:, 1], zone)
    return np.column_stack([lon, lat])


def flag_box(geom) -> list[float]:
    """Bounding box [w, s, e, n] that crosses the antimeridian when that makes it narrower (e may exceed 180)."""
    parts = list(getattr(geom, "geoms", [geom]))
    boxes = [p.bounds for p in parts if not p.is_empty]
    if not boxes:
        return [0.0, 0.0, 0.0, 0.0]
    s, n = min(b[1] for b in boxes), max(b[3] for b in boxes)
    w, e = min(b[0] for b in boxes), max(b[2] for b in boxes)
    shifted = [(b[0] + 360, b[2] + 360) if b[2] < 0 else (b[0], b[2]) for b in boxes]
    ws, es = min(x[0] for x in shifted), max(x[1] for x in shifted)
    if es - ws < e - w - 1e-9:
        w, e = ws, es
    return [round(w, 4), round(s, 4), round(e, 4), round(n, 4)]


# --- building ------------------------------------------------------------------------------------------------

class Boundaries:
    """The boundary folder: builds what is missing (downloads allowed unless offline) and loads it."""

    def __init__(self, root: Path, offline: bool = False, get=_get, log=print):
        self.root = Path(root)
        self.raw = self.root / "raw"
        self.built = self.root / "built"
        self.offline = offline
        self.get = get
        self.log = log
        self._world: dict | None = None

    # world
    def world_path(self) -> Path:
        return self.built / "world.json.gz"

    def world(self) -> dict:
        if self._world is None:
            p = self.world_path()
            if not p.exists():
                if self.offline:
                    raise BoundaryError(f"no world boundaries in {self.built}")
                self.build_world()
            self._world = _read_gz(p)
            if self.builds().get("world") != self._world["build"]:
                self._record("world", self._world["build"])  # built by an older version, before builds.json
        return self._world

    def build_world(self) -> Path:
        src = self.raw / "ne-10m"
        if not (src.is_dir() and any(src.rglob("*.shp"))):
            self.log("Downloading Natural Earth countries")
            _fetch_zip(self.get(NE_URL), src)
        shp = next(src.rglob("ne_10m_admin_0_countries.shp"))
        rows = []
        for rec, g in _read_shp(shp.with_suffix(""), encoding="utf-8"):
            iso2 = next((rec.get(k) for k in ("ISO_A2_EH", "ISO_A2") if rec.get(k) not in (None, "", "-99")), "")
            rows.append({"id": ne_iso3(rec), "iso2": iso2.lower(), "name": rec.get("NAME_EN") or rec.get("NAME"),
                         "g": _geojson(g)})
        data = {"v": FORMAT, "build": _build_id(rows),
                "source": {"name": "Natural Earth admin-0 countries 1:10m", "licence": "Public domain", "url": NE_URL},
                "countries": rows}
        _write_gz(self.world_path(), data)
        self._world = None
        self._record("world", data["build"])
        return self.world_path()

    # countries
    def country_path(self, iso3: str) -> Path:
        _check_iso3(iso3)
        return self.built / "countries" / f"{iso3}.json.gz"

    def country(self, iso3: str) -> dict | None:
        """The country's units, built on first use (None when offline and not built yet)."""
        p = self.country_path(iso3)
        if not p.exists():
            if self.offline:
                return None
            self.build_country(iso3)
        data = _read_gz(p)
        if self.builds().get(iso3) != data["build"]:
            self._record(iso3, data["build"])
        return data

    def build_country(self, iso3: str) -> Path:
        data = self._build_italy() if iso3 == "ITA" else self._build_gb(iso3)
        data["build"] = _build_id(data["units"])
        _write_gz(self.country_path(iso3), data)
        self._record(iso3, data["build"])
        return self.country_path(iso3)

    # builds.json: {"world" | ISO3: build}, read without opening the packs
    def builds(self) -> dict[str, str]:
        p = self.built / "builds.json"
        return json.loads(p.read_text(encoding="utf-8")) if p.exists() else {}

    def _record(self, key: str, build: str) -> None:
        b = self.builds()
        b[key] = build
        p = self.built / "builds.json"
        p.parent.mkdir(parents=True, exist_ok=True)
        tmp = p.with_name(p.name + ".tmp")
        tmp.write_text(json.dumps(b, sort_keys=True, indent=0), encoding="utf-8")
        tmp.replace(p)

    def _build_italy(self) -> dict:
        src = self.raw / f"istat-{ISTAT_YEAR}"
        if not (src.is_dir() and any(src.rglob("Com*.shp"))):
            self.log("Downloading ISTAT comuni")
            _fetch_zip(self.get(ISTAT_URL.format(y=ISTAT_YEAR)), src)

        def find(prefix: str) -> Path:
            return next(src.rglob(f"{prefix}0101{ISTAT_YEAR}_g*.shp")).with_suffix("")

        reg = lambda r: f"ITA.R.{int(r['COD_REG']):02d}"  # noqa: E731
        uts = lambda r: f"ITA.P.{int(r['COD_UTS']):03d}"  # noqa: E731
        regions = [{"id": reg(r), "name": r["DEN_REG"], "g": _geojson(g)} for r, g in _read_shp(find("Reg"), utm_zone=32)]
        provinces = [{"id": uts(r), "name": r["DEN_UTS"], "r": reg(r), "g": _geojson(g)}
                     for r, g in _read_shp(find("ProvCM"), utm_zone=32)]
        units = [{"id": f"ITA.U.{r['PRO_COM_T']}", "name": r["COMUNE"], "r": reg(r), "p": uts(r), "g": _geojson(g)}
                 for r, g in _read_shp(find("Com"), utm_zone=32)]
        return {"v": FORMAT, "id": "ITA", "name": "Italy", "unitLevel": "comune", "unitLabel": "comuni",
                "regionLabel": "regioni",
                "sources": [{"name": f"ISTAT, confini delle unità amministrative al 1/1/{ISTAT_YEAR} (generalizzati)",
                             "licence": "CC BY 4.0", "url": ISTAT_URL.format(y=ISTAT_YEAR)}],
                "regions": regions, "provinces": provinces, "units": units}

    def _gb_level(self, iso3: str, adm: str, meta: dict) -> list[tuple[dict, object]]:
        """Features of one level; the path comes from the requested country and level, never from the API."""
        from shapely.geometry import shape

        if adm not in LEVELS or meta.get("boundaryType") != adm:
            raise BoundaryError(f"geoBoundaries answered {meta.get('boundaryType')!r} for {iso3} {adm}")
        dest = self.raw / "geoboundaries" / f"{_check_iso3(iso3)}-{adm}.geojson"
        if not dest.exists():
            url = meta.get("simplifiedGeometryGeoJSON") or meta.get("gjDownloadURL")
            if not allowed_url(url):
                raise BoundaryError(f"refused download for {iso3} {adm}: {url!r} is not an allowed https URL")
            self.log(f"Downloading geoBoundaries {iso3} {adm}")
            dest.parent.mkdir(parents=True, exist_ok=True)
            tmp = dest.with_name(dest.name + ".tmp")
            tmp.write_bytes(self.get(url))
            tmp.replace(dest)
        fc = json.loads(dest.read_bytes())
        return [(f.get("properties") or {}, _clean(shape(f["geometry"])))
                for f in fc.get("features", []) if f.get("geometry")]

    def _build_gb(self, iso3: str) -> dict:
        from shapely import STRtree
        from shapely.geometry import shape

        world = {c["id"]: c for c in self.world()["countries"]}
        if iso3 not in world:
            raise BoundaryError(f"unknown country {iso3}")
        name = world[iso3]["name"]
        meta = deepest_open(iso3, self.get)
        if meta is None:  # no open subdivision: the country is its own single unit
            g = world[iso3]["g"]
            region = {"id": f"{iso3}.R.0", "name": name, "g": g}
            return {"v": FORMAT, "id": iso3, "name": name, "unitLevel": "ADM0", "unitLabel": "country",
                    "regionLabel": "country", "sources": [], "regions": [region],
                    "units": [{"id": f"{iso3}.U.0", "name": name, "r": region["id"], "g": g}]}
        adm = meta["boundaryType"]  # deepest_open only returns a level it asked for
        units_raw = self._gb_level(iso3, adm, meta)
        sources = [_gb_source(meta)]
        regions_raw = units_raw if adm == "ADM1" else []
        if adm != "ADM1":
            m1 = gb_meta(iso3, "ADM1", self.get)
            if m1 and open_licence(m1.get("boundaryLicense")):
                regions_raw = self._gb_level(iso3, "ADM1", m1)
                if _gb_source(m1) not in sources:
                    sources.append(_gb_source(m1))
        regions = [{"id": f"{iso3}.R.{_gb_code(p, i)}", "name": p.get("shapeName") or f"Region {i + 1}",
                    "g": _geojson(g)} for i, (p, g) in enumerate(regions_raw)]
        if not regions:  # no open ADM1: the country is the only region
            regions = [{"id": f"{iso3}.R.0", "name": name, "g": world[iso3]["g"]}]
            region_geoms = [shape(world[iso3]["g"])]
        else:
            region_geoms = [g for _, g in regions_raw]
        tree = STRtree(region_geoms)
        units, seen = [], set()
        for i, (p, g) in enumerate(units_raw):
            uid = f"{iso3}.U.{_gb_code(p, i)}"
            if uid in seen:
                uid = f"{uid}-{i}"
            seen.add(uid)
            parent = regions[i]["id"] if adm == "ADM1" else regions[_parent(tree, g)]["id"]
            units.append({"id": uid, "name": p.get("shapeName") or f"Unit {i + 1}", "r": parent, "g": _geojson(g)})
        return {"v": FORMAT, "id": iso3, "name": name, "unitLevel": adm,
                "unitLabel": UNIT_LABELS.get((iso3, adm), "regions" if adm == "ADM1" else "units"),
                "regionLabel": REGION_LABELS.get(iso3, "regions"), "sources": sources, "regions": regions,
                "units": units}

    # flags
    def flag(self, iso2: str) -> Path | None:
        """640x480 PNG of the country's flag (None when it cannot be made)."""
        if not iso2 or not re.fullmatch(r"[a-z]{2}", iso2):
            return None
        p = self.built / "flags" / f"{iso2}.png"
        if p.exists():
            return p
        if self.offline:
            return None
        try:
            png = render_svg(self.get(FLAG_URL.format(iso2=iso2)), 640, 480)
        except Exception as e:
            self.log(f"flag not made for {iso2}: {e}")
            return None
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(png)
        return p


def render_svg(svg: bytes, w: int, h: int) -> bytes:
    import resvg_py

    return bytes(resvg_py.svg_to_bytes(svg_string=svg.decode("utf-8"), width=w, height=h))


def ne_iso3(rec: dict) -> str:
    """Natural Earth's ISO3 (France and Norway have -99 in ISO_A3; ADM0_A3 is always set)."""
    for k in ("ISO_A3_EH", "ISO_A3", "ADM0_A3"):
        v = rec.get(k)
        if v and v != "-99":
            return v
    return "UNK"


def _gb_code(props: dict, i: int) -> str:
    code = re.sub(r"[^A-Za-z0-9_-]", "", str(props.get("shapeISO") or props.get("shapeID") or ""))
    return code or str(i)


def _gb_source(meta: dict) -> dict:
    return {"name": f"geoBoundaries {meta.get('boundaryISO')} {meta.get('boundaryType')} "
                    f"({meta.get('boundarySource')}, {meta.get('boundaryYearRepresented')})",
            "licence": meta.get("boundaryLicense"), "url": meta.get("licenseSource") or meta.get("boundarySourceURL")}


def _parent(tree, g) -> int:
    pt = g.representative_point()
    hits = tree.query(pt, predicate="within")
    if len(hits):
        return int(hits[0])
    return int(tree.query_nearest(pt)[0])


def _build_id(rows) -> str:
    """Changes when the ids or the shapes change (so photos are assigned again), not when rebuilt the same."""
    h = hashlib.sha256(str(FORMAT).encode())
    for r in rows:
        h.update(r["id"].encode())
        h.update(json.dumps(r.get("g"), separators=(",", ":")).encode())
    return h.hexdigest()[:12]


def _write_gz(p: Path, data: dict) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    tmp = p.with_name(p.name + ".tmp")
    with gzip.open(tmp, "wt", encoding="utf-8", compresslevel=6) as f:
        json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
    tmp.replace(p)


def _read_gz(p: Path) -> dict:
    with gzip.open(p, "rt", encoding="utf-8") as f:
        return json.load(f)

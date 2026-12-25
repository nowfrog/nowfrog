"""Preview of the Atlas globe on the PC (the app draws the same texture with CoreGraphics: AtlasTextureRenderer).

    python -m nfphotos.atlaspreview <export/atlas folder> <out.png> [--lon 12 --lat 42 --distance 2.3] [--dark]

Green style full size with a small Flags inset. Colours mirror NowfrogCore's AtlasPalette / AtlasShade.
The output may show real places: keep it out of the repo.
"""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

from .atlas import decode_ring

HEX = {  # AtlasPalette (light, dark)
    "oceanDeep": (0x8DB4D6, 0x0E1E3A), "oceanShallow": (0xB9D3E8, 0x1B3358), "land": (0xC9CBCD, 0x3A3D42),
    "border": (0x9B9EA2, 0x5C6067), "lightGreen": (0xA8DCA0, 0x6FBF73), "deepGreen": (0x1E7B34, 0x1F8A3A)}
CAP = 20


def rgb(name: str, dark: bool) -> tuple[float, float, float]:
    h = HEX[name][1 if dark else 0]
    return ((h >> 16) & 255) / 255, ((h >> 8) & 255) / 255, (h & 255) / 255


def mix(a, b, t):
    t = min(1.0, max(0.0, t))
    return tuple(x + (y - x) * t for x, y in zip(a, b))


def level(days: int, photos: int) -> float:
    d = days if days > 0 else (1 if photos else 0)
    if not d:
        return 0.0
    return 0.25 + 0.75 * min(1.0, math.log(min(d, CAP)) / math.log(CAP))


def tint(share: float) -> float:
    return 0.0 if share <= 0 else min(1.0, 0.12 + 0.88 * math.sqrt(min(1.0, share)))


def _px(c):
    return tuple(int(round(v * 255)) for v in c)


def _rings(shape: dict, q: int, w: int, h: int):
    for enc in shape["r"]:
        pts = decode_ring(enc, q)
        if len(pts) < 3:
            continue
        out, off, prev = [], 0.0, pts[0][0]
        for lon, lat in pts:
            if lon - prev > 180:
                off -= 360
            elif lon - prev < -180:
                off += 360
            prev = lon
            out.append(((lon + off + 180) / 360 * w, (90 - lat) / 180 * h))
        xs = [p[0] for p in out]
        yield out
        if min(xs) < 0:
            yield [(x + w, y) for x, y in out]
        if max(xs) > w:
            yield [(x - w, y) for x, y in out]


def _mask(shapes, q, w, h) -> Image.Image:
    """Even-odd mask of shapes: each ring toggles (XOR), like the app's fill rule."""
    m = np.zeros((h, w), dtype=bool)
    for s in shapes:
        for ring in _rings(s, q, w, h):
            one = Image.new("1", (w, h), 0)
            ImageDraw.Draw(one).polygon(ring, fill=1)
            m ^= np.asarray(one, dtype=bool)
    return Image.fromarray((m * 255).astype("uint8"), "L")


def texture(atlas: dict, shapes: dict, flags_dir: Path | None, style: str = "green", dark: bool = False,
            w: int = 4096, h: int = 2048) -> Image.Image:
    q = shapes.get("q", 4)
    countries = {c["id"]: c for c in atlas["countries"]}
    units = {u["id"]: u for u in atlas["units"]}
    share = {}
    for c in atlas["countries"]:
        n = sum(1 for u in atlas["units"] if u["c"] == c["id"])
        share[c["id"]] = n / max(1, c.get("totalUnits", 1))
    img = Image.new("RGB", (w, h), _px(rgb("oceanDeep", dark)))
    land = _mask(shapes["world"], q, w, h)
    glow = land.filter(ImageFilter.GaussianBlur(24 * w / 4096))
    img.paste(Image.new("RGB", (w, h), _px(rgb("oceanShallow", dark))), (0, 0), glow)
    draw = ImageDraw.Draw(img)
    for s in shapes["world"]:
        fill = rgb("land", dark)
        if style == "green" and s["id"] in share:
            fill = mix(rgb("land", dark), rgb("lightGreen", dark), tint(share[s["id"]]) * 0.7)
        m = _mask([s], q, w, h)
        img.paste(Image.new("RGB", (w, h), _px(fill)), (0, 0), m)
    by_country: dict[str, list] = {}
    for s in shapes["units"]:
        u = units.get(s["id"])
        if not u:
            continue
        if style == "green":
            c = mix(rgb("lightGreen", dark), rgb("deepGreen", dark), (level(len(u["days"]), len(u["photos"])) - 0.25) / 0.75)
            img.paste(Image.new("RGB", (w, h), _px(c)), (0, 0), _mask([s], q, w, h))
        else:
            by_country.setdefault(u["c"], []).append(s)
    for cid, ss in by_country.items():
        c = countries[cid]
        flag = flags_dir / f"{c.get('iso2', '')}.png" if flags_dir else None
        if not flag or not flag.exists():
            continue
        west, south, east, north = c["flagBox"]
        x0, y0 = (west + 180) / 360 * w, (90 - north) / 180 * h
        fw, fh = max(1, round((east - west) / 360 * w)), max(1, round((north - south) / 180 * h))
        layer = Image.new("RGB", (w, h))
        fl = Image.open(flag).convert("RGB").resize((fw, fh), Image.LANCZOS)
        layer.paste(fl, (round(x0), round(y0)))
        if x0 + fw > w:
            layer.paste(fl, (round(x0 - w), round(y0)))
        img.paste(layer, (0, 0), _mask(ss, q, w, h))
    for s in shapes["world"]:
        for ring in _rings(s, q, w, h):
            draw.line(ring + [ring[0]], fill=_px(rgb("border", dark)), width=max(1, round(w / 4096)))
    return img


def globe(tex: Image.Image, size: int, lon: float, lat: float, distance: float, dark: bool) -> Image.Image:
    """Perspective view of the textured unit sphere from +Z (fov 34°), with lambert light and an additive rim."""
    t = np.asarray(tex, dtype=np.float32) / 255
    th, tw = t.shape[:2]
    fov = math.radians(34)
    f = 1 / math.tan(fov / 2)
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float32)
    nx, ny = (xs + 0.5) / size * 2 - 1, 1 - (ys + 0.5) / size * 2
    d = np.stack([nx, ny, -np.full_like(nx, f)], -1)
    d /= np.linalg.norm(d, axis=-1, keepdims=True)
    o = np.array([0, 0, distance], np.float32)
    b = (d @ o)
    c = distance ** 2 - 1
    disc = b * b - c
    hit = disc > 0
    tt = -b - np.sqrt(np.maximum(disc, 0))
    p = o + d * tt[..., None]
    la, lo = math.radians(lat), math.radians(lon)
    rx = np.array([[1, 0, 0], [0, math.cos(-la), -math.sin(-la)], [0, math.sin(-la), math.cos(-la)]], np.float32)
    ry = np.array([[math.cos(lo), 0, math.sin(lo)], [0, 1, 0], [-math.sin(lo), 0, math.cos(lo)]], np.float32)
    local = p @ (ry @ rx).T
    plon = np.degrees(np.arctan2(local[..., 0], local[..., 2]))
    plat = np.degrees(np.arcsin(np.clip(local[..., 1], -1, 1)))
    u = ((plon + 180) / 360 * tw).astype(int) % tw
    v = np.clip(((90 - plat) / 180 * th).astype(int), 0, th - 1)
    col = t[v, u]
    sun = np.array([-0.45, 0.5, 0.75], np.float32)
    sun /= np.linalg.norm(sun)
    light = 0.82 + 0.3 * np.clip(p @ sun, 0, 1)
    col = np.clip(col * light[..., None], 0, 1)
    bg = np.array([0.07, 0.08, 0.1] if dark else [0.95, 0.95, 0.97], np.float32)
    out = np.where(hit[..., None], col, bg)
    # rim: distance of the ray from the sphere's silhouette
    closest = np.sqrt(np.maximum(distance ** 2 - b * b, 0))  # distance of the ray from the centre
    rimc = np.array([0.32, 0.52, 0.95] if dark else [0.55, 0.78, 1.0], np.float32)
    inner = np.clip((closest - 0.82) / 0.18, 0, 1) ** 3 * 0.35
    outer = np.clip(1 - (closest - 1) / 0.06, 0, 1) ** 2 * 0.8
    glow = np.where(hit, inner, np.where(closest < 1.06, outer, 0))
    out = np.clip(out + rimc * glow[..., None] * (1 if dark else 0.6), 0, 1)
    return Image.fromarray((out * 255).astype("uint8"), "RGB")


def zigzag(x0, y0, x1, y1, brush, seed=1):
    """AtlasStrokes.zigzag (Core): parallel slanted passes with a hand's wobble."""
    import random

    rnd = random.Random(seed)
    w, h = max(x1 - x0, 1e-9), max(y1 - y0, 1e-9)
    b = max(brush, min(w, h) / 200)
    spacing, margin = b * 0.62, b * 0.4
    slant = spacing * 0.9
    segments = max(2, math.ceil(w / (b * 0.8)))
    out, y, ltr = [], y0 - margin - slant, True
    while y <= y1 + margin:
        phase = rnd.random() * math.pi * 2
        for i in range(segments + 1):
            t = i / segments
            xn = t if ltr else 1 - t
            wob = math.sin(t * math.pi * 3 + phase) * spacing * 0.18 + (rnd.random() - 0.5) * spacing * 0.12
            out.append((x0 - margin + (w + 2 * margin) * xn, y + slant * xn + wob))
        y += spacing
        ltr = not ltr
    return out


def _brushed(w: int, h: int, seed: int = 7) -> np.ndarray:
    """Brushed-metal grain in -0.5..0.5 (averaged along x), as the app's AtlasCoating."""
    rng = np.random.default_rng(seed)
    raw = rng.random((h, w))
    k = 15
    pad = np.concatenate([raw[:, -k:], raw, raw[:, :k]], axis=1)
    c = np.cumsum(pad, axis=1)
    streak = (c[:, 2 * k:] - c[:, :-2 * k]) / (2 * k) - 0.5
    return streak * 1.9 + (rng.random((h, w)) - 0.5) * 0.12


def _coin(d: int) -> Image.Image:
    """The gold coin of the scratch (AtlasScratchFX.coinImage)."""
    yy, xx = np.mgrid[0:d, 0:d].astype(float)
    cx = cy = (d - 1) / 2
    r = np.hypot(xx - cx, yy - cy) / (d / 2)
    hl = np.hypot(xx - d * 0.38, yy - d * 0.34) / (d / 2)
    t = np.clip(hl / 1.25, 0, 1)
    c0, c1, c2 = np.array([255, 237, 168]), np.array([219, 179, 82]), np.array([158, 117, 41])
    col = np.where(t[..., None] < 0.65, c0 + (c1 - c0) * (t / 0.65)[..., None], c1 + (c2 - c1) * ((t - 0.65) / 0.35)[..., None])
    ring = (np.abs(r - 0.74) < 0.025) | ((r > 0.9) & (r < 1) & ((np.degrees(np.arctan2(yy - cy, xx - cx)) % 6) < 2.2))
    col[ring] = col[ring] * 0.72
    alpha = np.clip((1 - r) * d / 2, 0, 1) * 255
    img = Image.fromarray(np.dstack([col, alpha]).astype(np.uint8), "RGBA")
    dr = ImageDraw.Draw(img)
    # embossed leaf, light from the top left
    leaf = [(d * 0.5, d * 0.3), (d * 0.64, d * 0.45), (d * 0.5, d * 0.7), (d * 0.36, d * 0.45)]
    dr.polygon([(x - 1, y - 1) for x, y in leaf], fill=(255, 250, 225, 120))
    dr.polygon(leaf, fill=(128, 92, 26, 190))
    dr.line([(d * 0.5, d * 0.33), (d * 0.5, d * 0.68)], fill=(255, 240, 200, 120), width=max(1, d // 40))
    dr.ellipse([d * 0.22, d * 0.14, d * 0.54, d * 0.3], fill=(255, 255, 255, 80))
    return img


def scratch_frame(atlas_dir: Path, size: int = 1400, dark: bool = False, country: str = "ITA",
                  unit: str | None = None, progress: float = 0.55) -> Image.Image:
    """A frame of Scratch mode mid-reveal on the country map: the unexplored places under the grey metallic coating,
    the visited ones green, a comune half scratched off along the coin's zig-zag, the coin, flakes and dust."""
    from shapely.geometry import Polygon, box as sbox
    from shapely.ops import unary_union
    from shapely.strtree import STRtree

    atlas = json.loads((atlas_dir / "atlas.json").read_text(encoding="utf-8"))
    pack = json.loads((atlas_dir / "countries" / f"{country}.json").read_text(encoding="utf-8"))
    q = pack["shapes"]["q"]

    def geom(e):
        polys = [Polygon(decode_ring(r, q)) for r in e["r"]]
        polys = [p if p.is_valid else p.buffer(0) for p in polys if len(p.exterior.coords) >= 4]
        return unary_union(polys) if polys else None

    units = {e["id"]: g for e in pack["shapes"]["units"] if (g := geom(e)) is not None}
    regions = [g for e in pack["shapes"]["regions"] if (g := geom(e)) is not None]
    names = {u["id"]: u["name"] for u in pack["units"]}
    visited = {u["id"]: u for u in atlas["units"] if u["c"] == country}
    ids = list(units)
    tree = STRtree([units[i] for i in ids])
    if unit is None:  # the unexplored comune with the most visited neighbours (a natural next one to scratch)
        best, score = None, -1.0
        for vid in visited:
            g = units.get(vid)
            if g is None:
                continue
            for j in tree.query(g.buffer(0.01)):
                cand = ids[int(j)]
                if cand in visited:
                    continue
                cg = units[cand]
                n = sum(1 for k in tree.query(cg.buffer(0.005)) if ids[int(k)] in visited)
                sc = n + min(cg.area * 400, 2)
                if sc > score:
                    best, score = cand, sc
        unit = best or ids[0]
    target = units[unit]
    minx, miny, maxx, maxy = target.bounds
    cx, cy = (minx + maxx) / 2, (miny + maxy) / 2
    kx = math.cos(math.radians(cy))
    half = max((maxx - minx) * kx, maxy - miny) * 1.35
    ss = 2
    W = size * ss

    def px(lon, lat):
        return ((lon - cx) * kx / (2 * half) + 0.5) * W, (0.5 - (lat - cy) / (2 * half)) * W

    view = sbox(cx - half / kx, cy - half, cx + half / kx, cy + half)

    def poly_px(g):
        for p in getattr(g, "geoms", [g]):
            if p.geom_type == "Polygon":
                yield [px(x, y) for x, y in p.exterior.coords], [[px(x, y) for x, y in r.coords] for r in p.interiors]

    def mask_of(gs) -> Image.Image:
        m = Image.new("L", (W, W), 0)
        d = ImageDraw.Draw(m)
        for g in gs:
            for ext, holes in poly_px(g):
                d.polygon(ext, fill=255)
                for hole in holes:
                    d.polygon(hole, fill=0)
        return m

    near = [ids[int(j)] for j in tree.query(view)]
    land = mask_of([units[i] for i in near])
    sea = np.array(mix(rgb("oceanShallow", dark), rgb("oceanDeep", dark), 0.3)) * 255
    out = np.ones((W, W, 3)) * sea
    # the coating: grey, brushed grain (overlay), diagonal sheen
    grey = np.array(rgb("land", dark)) * 255
    g = _brushed(W, W)
    coat = np.clip(grey + g[..., None] * (70 if not dark else 50), 0, 255)
    yy, xx = np.mgrid[0:W, 0:W]
    diag = (xx + yy) / (2 * W)
    sheen = np.exp(-((diag - 0.36) / 0.07) ** 2) * 0.22 + np.exp(-((diag - 0.68) / 0.06) ** 2) * 0.11
    coat = coat + (255 - coat) * sheen[..., None] * (0.5 if dark else 1)
    lm = (np.array(land) / 255.0)[..., None]
    out = out * (1 - lm) + coat * lm
    # visited units green by days
    for vid, u in visited.items():
        if vid not in units or vid == unit or not units[vid].intersects(view):
            continue
        lv = level(len(u.get("days", [])), len(u.get("photos", [])))
        col = np.array(mix(rgb("lightGreen", dark), rgb("deepGreen", dark), (lv - 0.25) / 0.75)) * 255
        m = (np.array(mask_of([units[vid]])) / 255.0)[..., None]
        out = out * (1 - m) + col * m
    # the comune half scratched: green under, coating erased along the zig-zag so far
    tm = np.array(mask_of([target])) / 255.0
    tb = [px(minx, maxy), px(maxx, miny)]
    brush = max(tb[1][0] - tb[0][0], tb[1][1] - tb[0][1]) / 7 + 4 * ss
    path = zigzag(tb[0][0], tb[0][1], tb[1][0], tb[1][1], brush, seed=sum(map(ord, unit)))
    lengths = [0.0]
    for a, b in zip(path, path[1:]):
        lengths.append(lengths[-1] + math.hypot(b[0] - a[0], b[1] - a[1]))
    goal = lengths[-1] * progress
    upto = [p for p, L in zip(path, lengths) if L <= goal]
    i = len(upto)
    if i < len(path):
        a, b = path[i - 1], path[i]
        f = (goal - lengths[i - 1]) / max(lengths[i] - lengths[i - 1], 1e-9)
        upto.append((a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f))
    er = Image.new("L", (W, W), 0)
    d = ImageDraw.Draw(er)
    d.line(upto, fill=255, width=int(brush), joint="curve")
    import random

    rnd = random.Random(3)
    for x, y in upto[::2]:
        for _ in range(3):
            ang, rr = rnd.random() * 2 * math.pi, brush * (0.35 + rnd.random() * 0.25)
            dd = brush * (0.1 + rnd.random() * 0.15)
            d.ellipse([x + math.cos(ang) * rr - dd, y + math.sin(ang) * rr - dd,
                       x + math.cos(ang) * rr + dd, y + math.sin(ang) * rr + dd], fill=255)
    for x, y in upto[:1] + upto[-1:]:
        d.ellipse([x - brush / 2, y - brush / 2, x + brush / 2, y + brush / 2], fill=255)
    erased = np.array(er) / 255.0 * tm
    green = np.array(rgb("lightGreen", dark)) * 255
    out = out * (1 - erased[..., None]) + green * erased[..., None]
    # a little depth at the scratch's edge: the coating's rim catches a shadow
    rim = np.array(er.filter(ImageFilter.GaussianBlur(3 * ss))) / 255.0
    edge = np.clip(rim - np.array(er) / 255.0, 0, 1) * tm
    out = out * (1 - edge[..., None] * 0.35)
    covered = erased.sum() / max(tm.sum(), 1)
    img = Image.fromarray(np.clip(out, 0, 255).astype(np.uint8), "RGB")
    dr = ImageDraw.Draw(img, "RGBA")
    # borders: every unit faint, regions stronger, the comune's own edge
    for i2 in near:
        for ext, holes in poly_px(units[i2]):
            dr.line(ext, fill=(255, 255, 255, 110 if not dark else 50), width=ss)
    for rg in regions:
        if rg.intersects(view):
            for ext, _ in poly_px(rg):
                dr.line(ext, fill=tuple(int(c * 255) for c in rgb("border", dark)) + (230,), width=2 * ss)
    for ext, _ in poly_px(target):
        dr.line(ext, fill=(255, 255, 255, 200), width=2 * ss)
    # flakes and dust where the coin is
    hx, hy = upto[-1]
    flake = tuple(int(c * 0.82) for c in grey)
    for _ in range(60):
        ang = rnd.uniform(-0.2, math.pi + 0.2)
        dist = rnd.uniform(brush * 0.4, brush * 1.6)
        fx, fy = hx + math.cos(ang) * dist, hy + math.sin(ang) * dist * 0.8 + rnd.uniform(0, brush * 0.6)
        s2 = rnd.uniform(3, 8) * ss
        rot = rnd.uniform(0, math.pi)
        pts = [(fx + math.cos(rot + k * 1.7) * s2, fy + math.sin(rot + k * 1.7) * s2 * 0.7) for k in range(4)]
        dr.polygon(pts, fill=flake + (240,), outline=(255, 255, 255, 150))
    for _ in range(90):
        ang, dist = rnd.uniform(0, 2 * math.pi), rnd.uniform(brush * 0.3, brush * 2.2)
        rr = rnd.uniform(1, 2.6) * ss
        x, y = hx + math.cos(ang) * dist, hy + math.sin(ang) * dist
        dr.ellipse([x - rr, y - rr, x + rr, y + rr], fill=flake + (130,))
    # the coin, a little above the stroke's head, with its shadow
    cd = int(min(max(brush * 1.25, 70 * ss), 120 * ss))
    coin = _coin(cd).rotate(-12, resample=Image.BICUBIC)
    shadow = Image.new("RGBA", coin.size, (0, 0, 0, 0))
    shadow.putalpha(coin.getchannel("A").point(lambda v: int(v * 0.35)))
    shadow = shadow.filter(ImageFilter.GaussianBlur(6 * ss))
    ox, oy = int(hx + 10 * ss - cd / 2), int(hy - 26 * ss - cd / 2)
    img.paste(shadow, (ox + 3 * ss, oy + 6 * ss), shadow)
    img.paste(coin, (ox, oy), coin)
    img = img.resize((size, size), Image.LANCZOS)
    # the header panel of Scratch mode
    dr = ImageDraw.Draw(img, "RGBA")
    panel = (16, 16, size - 16, 96)
    dr.rounded_rectangle(panel, 22, fill=(255, 255, 255, 170) if not dark else (40, 42, 48, 190))
    txt = (30, 30, 30) if not dark else (235, 235, 235)
    from PIL import ImageFont

    def font(sz):
        for f in ("segoeuisb.ttf", "segoeui.ttf", "DejaVuSans.ttf", "Arial.ttf"):
            try:
                return ImageFont.truetype(f, sz)
            except OSError:
                continue
        return ImageFont.load_default()

    dr.text((36, 26), "Rub an unexplored place with one finger", fill=txt, font=font(26))
    dr.text((36, 60), f"{names.get(unit, unit)}  ·  {round(covered * 100)} % scratched  ·  the rest clears at 60 %",
            fill=tuple(int(c * 0.75) for c in txt), font=font(20))
    return img


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="nfphotos.atlaspreview")
    ap.add_argument("atlas_dir", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--lon", type=float, default=12.0)
    ap.add_argument("--lat", type=float, default=44.0)
    ap.add_argument("--distance", type=float, default=3.7)
    ap.add_argument("--size", type=int, default=1400)
    ap.add_argument("--dark", action="store_true")
    ap.add_argument("--scratch", nargs="?", const="auto", default=None,
                    help="a Scratch-mode frame mid-reveal instead of the globe (optionally the unit id)")
    ap.add_argument("--country", default="ITA")
    ap.add_argument("--progress", type=float, default=0.55)
    a = ap.parse_args(argv)
    if a.scratch:
        img = scratch_frame(a.atlas_dir, a.size, a.dark, a.country, None if a.scratch == "auto" else a.scratch,
                            a.progress)
        a.out.parent.mkdir(parents=True, exist_ok=True)
        img.save(a.out)
        print(a.out)
        return 0
    atlas = json.loads((a.atlas_dir / "atlas.json").read_text(encoding="utf-8"))
    shapes = json.loads((a.atlas_dir / "shapes.json").read_text(encoding="utf-8"))
    ss = 3 * a.size // 2  # supersampled, then reduced: smooth limb and borders
    green = globe(texture(atlas, shapes, None, "green", a.dark), ss, a.lon, a.lat, a.distance, a.dark)
    green = green.resize((a.size, a.size), Image.LANCZOS)
    flags = globe(texture(atlas, shapes, a.atlas_dir / "flags", "flags", a.dark), ss, a.lon, a.lat, a.distance, a.dark)
    inset = flags.resize((a.size // 3, a.size // 3), Image.LANCZOS)
    border = Image.new("RGB", (inset.width + 8, inset.height + 8), (255, 255, 255) if not a.dark else (60, 60, 64))
    border.paste(inset, (4, 4))
    green.paste(border, (a.size - border.width - 24, a.size - border.height - 24))
    ImageDraw.Draw(green).text((a.size - border.width - 20, a.size - border.height - 44), "Flags style",
                               fill=(40, 40, 40) if not a.dark else (230, 230, 230))
    a.out.parent.mkdir(parents=True, exist_ok=True)
    green.save(a.out)
    print(a.out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

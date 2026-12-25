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


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="nfphotos.atlaspreview")
    ap.add_argument("atlas_dir", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--lon", type=float, default=12.0)
    ap.add_argument("--lat", type=float, default=44.0)
    ap.add_argument("--distance", type=float, default=3.7)
    ap.add_argument("--size", type=int, default=1400)
    ap.add_argument("--dark", action="store_true")
    a = ap.parse_args(argv)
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

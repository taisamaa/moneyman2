#!/usr/bin/env python3
"""Draws the MoneyMan ring logo and writes every icon the project needs, from one set of numbers, so no asset is ever drawn by hand.

    python3 branding/make_icons.py        (needs Pillow)

Writes: the Android launcher icons (adaptive foreground, background and monochrome layers, plus the older square and round icons), the
web favicon and app icons, and the SVG logos in branding/. The same geometry is in frontend/lib/widgets/moneyman_logo.dart, which draws the
mark inside the app, and frontend/test/branding_test.dart checks the two agree.

The mark: four slices of a ring (the MoneyMap donut), clockwise from twelve o'clock, with a small gap between them.
"""
import math
import os

from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(ROOT, "..", "frontend", "android", "app", "src", "main", "res")
WEB = os.path.join(ROOT, "..", "frontend", "web")

# geometry, in a 64 x 64 box (the same numbers as MoneyManMark in the app)
CX = CY = 32.0
R = 22.0        # centre of the ring's stroke
STROKE = 11.0
GAP = 3.2       # between slices, measured along the middle of the ring
FRACTIONS = (0.40, 0.27, 0.20, 0.13)
MARK_DIAMETER = 2 * (R + STROKE / 2)   # 55 units

PALETTES = {
    # colours on a light page, on a dark page, on the navy tile, and a single colour for themed icons
    "light": ("#1f4690", "#3b82f6", "#10b981", "#f59e0b"),
    "web": ("#2f579b", "#3b82f6", "#10b981", "#f59e0b"),
    "dark": ("#5b8fe0", "#93c5fd", "#34d399", "#fbbf24"),
    "tile": ("#f1f3f6", "#a9c1ea", "#6ee7b7", "#fcd34d"),
    "mono": ("#ffffff",) * 4,
}
TILE_TOP, TILE_BOTTOM = (39, 70, 127), (18, 36, 74)
SS = 8  # supersampling, for clean edges


def _slice_polygon(a0, a1, cx, cy, r_in, r_out, steps=64):
    pts = []
    for i in range(steps + 1):
        a = math.radians(a0 + (a1 - a0) * i / steps)
        pts.append((cx + r_out * math.cos(a), cy + r_out * math.sin(a)))
    for i in range(steps, -1, -1):
        a = math.radians(a0 + (a1 - a0) * i / steps)
        pts.append((cx + r_in * math.cos(a), cy + r_in * math.sin(a)))
    return pts


def draw_mark(size, palette, diameter_fraction=1.0):
    """The ring on a transparent square of `size` pixels. `diameter_fraction` is how much of the square the ring's outer diameter fills."""
    big = size * SS
    im = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    scale = big * diameter_fraction / MARK_DIAMETER
    cx = cy = big / 2
    r_in, r_out = (R - STROKE / 2) * scale, (R + STROKE / 2) * scale
    gap_deg = math.degrees(GAP / R)
    angle = -90.0
    for fraction, colour in zip(FRACTIONS, PALETTES[palette] if isinstance(palette, str) else palette):
        span = 360.0 * fraction
        d.polygon(_slice_polygon(angle + gap_deg / 2, angle + span - gap_deg / 2, cx, cy, r_in, r_out), fill=colour)
        angle += span
    return im.resize((size, size), Image.LANCZOS)


def tile(size, shape="square", corner=0.2237):
    """The navy gradient tile (full bleed, or with rounded corners, or a circle)."""
    big = size * SS
    grad = Image.new("RGBA", (big, big))
    px = grad.load()
    for y in range(big):
        for x in range(big):
            t = min(1.0, max(0.0, (x * 0.35 + y * 0.65) / big))
            px[x, y] = tuple(int(TILE_TOP[i] + (TILE_BOTTOM[i] - TILE_TOP[i]) * t) for i in range(3)) + (255,)
    if shape != "full":
        mask = Image.new("L", (big, big), 0)
        md = ImageDraw.Draw(mask)
        if shape == "round":
            md.ellipse((0, 0, big - 1, big - 1), fill=255)
        else:
            md.rounded_rectangle((0, 0, big - 1, big - 1), radius=int(big * corner), fill=255)
        grad.putalpha(mask)
    return grad.resize((size, size), Image.LANCZOS)


def icon(size, shape, fraction):
    base = tile(size, shape)
    base.alpha_composite(draw_mark(size, "tile", fraction))
    return base


def save(img, *parts):
    path = os.path.join(*parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path)
    return path


def android():
    adaptive = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
    legacy = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
    for d, px in adaptive.items():
        folder = os.path.join(RES, f"mipmap-{d}")
        # the visible window of an adaptive icon is the middle 72 of 108; the safe zone for a mark is 66 of 108
        save(draw_mark(px, "tile", 0.58), folder, "ic_launcher_foreground.png")
        save(tile(px, "full"), folder, "ic_launcher_background.png")
        save(draw_mark(px, "mono", 0.58), folder, "ic_launcher_monochrome.png")
    for d, px in legacy.items():
        folder = os.path.join(RES, f"mipmap-{d}")
        save(icon(px, "square", 0.68), folder, "ic_launcher.png")
        save(icon(px, "round", 0.62), folder, "ic_launcher_round.png")
    xml = ('<?xml version="1.0" encoding="utf-8"?>\n<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
           '    <background android:drawable="@mipmap/ic_launcher_background" />\n'
           '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
           '    <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />\n</adaptive-icon>\n')
    for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
        with open(os.path.join(RES, "mipmap-anydpi-v26", name), "w") as f:
            f.write(xml)


def splash():
    """The logo the launch screen shows (and the in-app splash matches): the app tile at 96 dp, for every density."""
    for d, px in {"mdpi": 96, "hdpi": 144, "xhdpi": 192, "xxhdpi": 288, "xxxhdpi": 384}.items():
        save(icon(px, "square", 0.68), os.path.join(RES, f"drawable-{d}"), "splash_logo.png")


def web():
    save(draw_mark(32, "web", 0.94), WEB, "favicon.png")
    save(icon(192, "square", 0.68), WEB, "icons", "Icon-192.png")
    save(icon(512, "square", 0.68), WEB, "icons", "Icon-512.png")
    save(icon(192, "full", 0.6), WEB, "icons", "Icon-maskable-192.png")
    save(icon(512, "full", 0.6), WEB, "icons", "Icon-maskable-512.png")
    save(icon(180, "full", 0.66), WEB, "icons", "apple-touch-icon.png")


def _arc(colour, start, length, circumference):
    return (f'<circle cx="32" cy="32" r="{R:g}" fill="none" stroke="{colour}" stroke-width="{STROKE:g}" '
            f'stroke-dasharray="{length:.2f} {circumference:.2f}" stroke-dashoffset="{-start:.2f}" transform="rotate(-90 32 32)"/>')


def svg_mark(palette, view="0 0 64 64", extra=""):
    c = 2 * math.pi * R
    parts, offset = [], 0.0
    for fraction, colour in zip(FRACTIONS, PALETTES[palette]):
        parts.append(_arc(colour, offset, fraction * c - GAP, c))
        offset += fraction * c
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{view}" width="256" height="256">{extra}{"".join(parts)}</svg>\n'


def svgs():
    for name, palette in (("moneyman-mark.svg", "web"), ("moneyman-mark-dark.svg", "dark")):
        with open(os.path.join(ROOT, name), "w") as f:
            f.write(svg_mark(palette))
    tile_svg = ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="256" height="256"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">'
                '<stop offset="0" stop-color="#27467f"/><stop offset="1" stop-color="#12244a"/></linearGradient></defs>'
                '<rect width="64" height="64" rx="14.3" fill="url(#g)"/><g transform="translate(32 32) scale(.68) translate(-32 -32)">')
    inner = svg_mark("tile").split(">", 1)[1].rsplit("</svg>", 1)[0]
    with open(os.path.join(ROOT, "moneyman-icon.svg"), "w") as f:
        f.write(tile_svg + inner + "</g></svg>\n")
    # the favicon the browser tab uses, as a vector: crisp at any size
    with open(os.path.join(WEB, "favicon.svg"), "w") as f:
        f.write(svg_mark("web"))


if __name__ == "__main__":
    android()
    splash()
    web()
    svgs()
    print("icons written")

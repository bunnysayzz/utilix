#!/usr/bin/env python3
"""Generate the Utilix DMG background (deterministic, no hand edits).

Canvas: 3200x2200px (1600x1100pt @144 DPI, stamped so Finder maps px -> pt).
Stamped DPI 144 is load-bearing: wrong DPI shrinks the art into the corner
(points != pixels).

Why oversized: Finder opens a DMG volume in a NEW window (never a tab ,
verified under every tabbing mode), but the frame varies: our 920x440
design rect when no other windows exist, Finder's ~920x436 default +
cascade otherwise, and potentially huge in a fullscreen tab. The picture
is anchored top-left and cropped to the frame, so oversize + tiling dots
make EVERY frame look intentional; all guidance elements live in the
top-left 920x440 safe zone and never crop.

Design (DESIGN.md: black chrome + ember):
- near-black vertical chrome gradient, faint warm center glow
- subtle dot grid (white ~5%) with radial fade under the two icon pads
- thin ember arrow app -> Applications + dashed ember drop-ring
- title + one micro-label (centered on the full canvas; both stay inside
  the left safe zone if cropped). Icon pads left empty (icons are real
  files, never baked in).

Icon geometry (pt -> px = x2):
- app center pt (170,200) -> px (340,400)
- Applications center pt (490,200) -> px (980,400)
- icon size 128pt -> 256px; keep ~300px clear zones

Usage: python3 scripts/make_dmg_background.py [--output path] [--no-dpi-stamp]
Outputs Sources/Resources/dmg-background.png by default.
"""
import argparse
import math
import os
import subprocess
import sys

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    print("error: Pillow required: python3 -m pip install Pillow", file=sys.stderr)
    sys.exit(1)

W, H = 3200, 2200
APP_CX, APP_CY = 340, 400
APPS_CX, APPS_CY = 980, 400
CLEAR_R = 190  # fade dots fully inside this radius of icon centers

TOP = (20, 21, 22)
BOTTOM = (7, 8, 10)
EMBER_A = (255, 99, 99)   # #FF6363
EMBER_B = (226, 61, 61)   # #E23D3D

SF_FONT = "/Library/Fonts/SF-Pro.ttf"


def font(size):
    try:
        return ImageFont.truetype(SF_FONT, size)
    except OSError:
        return ImageFont.load_default()


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--output", default="Sources/Resources/dmg-background.png")
    ap.add_argument("--no-dpi-stamp", action="store_true")
    args = ap.parse_args()

    img = Image.new("RGB", (W, H))
    px = img.load()
    for y in range(H):
        t = y / (H - 1)
        # slight ease so the top stays lifted
        c = lerp(TOP, BOTTOM, t ** 1.15)
        for x in range(W):
            px[x, y] = c

    ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(ov)

    # faint warm glow behind the drop row (smooth radial: tiny gradient
    # scaled up with bilinear filtering, outline rings band visibly)
    gw, gh = 220, 104
    glow = Image.new("L", (gw, gh), 0)
    gpx = glow.load()
    for y in range(gh):
        for x in range(gw):
            dx = (x - gw / 2) / (gw / 2)
            dy = (y - gh / 2) / (gh / 2)
            dd = math.sqrt(dx * dx + dy * dy)
            if dd < 1.0:
                gpx[x, y] = int(22 * (1 - dd) ** 2)
    glow = glow.resize((1100, 520), Image.BILINEAR)
    tint = Image.new("RGBA", (1100, 520), (255, 140, 60, 255))
    tint.putalpha(glow)
    # Behind the CONTENT group, not the canvas middle (the canvas extends
    # far beyond any real frame).
    ov.paste(tint, (APP_CX - 550, APP_CY - 260), tint)

    # dashed ember drop-ring behind Applications (300x300, centered)
    ring = 300
    rx0, ry0 = APPS_CX - ring // 2, APPS_CY - ring // 2
    rx1, ry1 = APPS_CX + ring // 2, APPS_CY + ring // 2
    d.rounded_rectangle([rx0, ry0, rx1, ry1], radius=36, fill=(255, 140, 0, 10))
    dash, gap, w = 18, 12, 5
    col = (255, 140, 0, 115)  # ~45%
    # top/bottom dashed
    x = rx0 + 36
    while x < rx1 - 36:
        x1 = min(x + dash, rx1 - 36)
        d.line([x, ry0, x1, ry0], fill=col, width=w)
        d.line([x, ry1, x1, ry1], fill=col, width=w)
        x += dash + gap
    # left/right dashed
    y = ry0 + 36
    while y < ry1 - 36:
        y1 = min(y + dash, ry1 - 36)
        d.line([rx0, y, rx0, y1], fill=col, width=w)
        d.line([rx1, y, rx1, y1], fill=col, width=w)
        y += dash + gap

    # dot grid across the FULL canvas: 2px dots, 48px pitch, ~5% white,
    # faded under icon pads so the pattern never fights the icons
    pitch, r = 48, 2
    for gy in range(pitch // 2, H, pitch):
        for gx in range(pitch // 2, W, pitch):
            da = min(math.hypot(gx - APP_CX, gy - APP_CY),
                     math.hypot(gx - APPS_CX, gy - APPS_CY))
            if da < CLEAR_R:
                continue
            fade = min(1.0, (da - CLEAR_R) / 160.0)
            a = int(14 * fade)  # max ~5.5%
            if a <= 0:
                continue
            d.ellipse([gx - r, gy - r, gx + r, gy + r], fill=(255, 255, 255, a))

    # ember arrow app -> Applications (clears the 128pt/256px app icon)
    ay, x0, x1 = 400, 540, 800
    steps = x1 - x0
    for i in range(steps):
        t = i / steps
        c = lerp(EMBER_A, EMBER_B, t)
        a = int(64 + 153 * t)  # 25% -> 85%
        d.line([x0 + i, ay - 4, x0 + i, ay + 4], fill=c + (a,))
    # rounded cap
    d.ellipse([x0 - 5, ay - 5, x0 + 5, ay + 5], fill=EMBER_A + (64,))
    # arrowhead
    head_len, head_half = 34, 22
    d.polygon([(x1 - 4, ay - head_half), (x1 - 4, ay + head_half),
               (x1 + head_len, ay)], fill=EMBER_B + (217,))

    # title + single instruction, centered over the CONTENT group (not the
    # canvas): the right third is breathing room, and group-centering keeps
    # both lines inside a 660 crop while staying connected to the icons
    GROUP_CX = (APP_CX + APPS_CX) // 2
    f_title = font(88)
    f_sub = font(46)
    tb = d.textbbox((0, 0), "Utilix", font=f_title)
    d.text((GROUP_CX - (tb[2] - tb[0]) / 2, 72), "Utilix", font=f_title,
           fill=(255, 255, 255, 235))
    sub = "Drag Utilix to Applications"
    sb = d.textbbox((0, 0), sub, font=f_sub)
    d.text((GROUP_CX - (sb[2] - sb[0]) / 2, 700), sub, font=f_sub,
           fill=(255, 255, 255, 115))

    img = Image.alpha_composite(img.convert("RGBA"), ov).convert("RGB")
    out = args.output
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    img.save(out, "PNG", dpi=(144, 144))

    if not args.no_dpi_stamp:
        # belt: Pillow writes pHYs; sips normalizes the DPI Finder reads
        subprocess.run(["sips", "-s", "dpiWidth", "144", "-s", "dpiHeight", "144",
                        out], check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print(f"wrote {out} ({W}x{H}, 144 DPI)")

    # verify
    r = subprocess.run(["sips", "-g", "dpiWidth", "-g", "dpiHeight",
                        "-g", "pixelWidth", "-g", "pixelHeight", out],
                       capture_output=True, text=True)
    print(r.stdout.strip())


if __name__ == "__main__":
    main()

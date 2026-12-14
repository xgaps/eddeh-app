#!/usr/bin/env python3
"""Draws the Eddeh app icon and writes Resources/AppIcon.icns,
Resources/AppIcon.svg and docs/design/app-icon.png.

Four flat rounded squares on a light tile: three black, the top-right one
sky blue (#33a6ff), like a pad of keys with one lit. Apple's 1024 pt grid:
824 pt body, 185 pt corners. Needs Pillow: pip3 install pillow.
Run from the repo root: python3 scripts/make-icon.py
"""
from PIL import Image, ImageDraw, ImageFilter

TILE = "#f4f2ee"
KEY = "#161616"
LIT = "#33a6ff"

BODY = (100, 100, 924, 924)
RADIUS = 185
KEY_SIZE, KEY_RADIUS = 240, 52
KEYS = [(242, 242), (542, 242), (242, 542), (542, 542)]  # top-left, top-right, bottom-left, bottom-right
LIT_INDEX = 1


def draw(size):
    s = 4 * size / 1024  # draw 4x, then scale down for smooth edges
    n = int(1024 * s)
    img = Image.new("RGBA", (n, n), (0, 0, 0, 0))

    # Icon shadow, as on Apple's template.
    sh = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    x0, y0, x1, y1 = BODY
    ImageDraw.Draw(sh).rounded_rectangle((x0 * s, (y0 + 12) * s, x1 * s, (y1 + 12) * s), RADIUS * s, fill=(0, 0, 0, 70))
    img = Image.alpha_composite(img, sh.filter(ImageFilter.GaussianBlur(14 * s)))

    d = ImageDraw.Draw(img)
    d.rounded_rectangle(tuple(v * s for v in BODY), RADIUS * s, fill=TILE)
    for i, (x, y) in enumerate(KEYS):
        d.rounded_rectangle((x * s, y * s, (x + KEY_SIZE) * s, (y + KEY_SIZE) * s),
                            KEY_RADIUS * s, fill=LIT if i == LIT_INDEX else KEY)
    return img.resize((size, size), Image.LANCZOS)


def svg():
    keys = "\n".join(
        f'  <rect x="{x}" y="{y}" width="{KEY_SIZE}" height="{KEY_SIZE}" rx="{KEY_RADIUS}" fill="{LIT if i == LIT_INDEX else KEY}"/>'
        for i, (x, y) in enumerate(KEYS))
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
  <defs><filter id="shadow" x="-10%" y="-10%" width="120%" height="130%"><feDropShadow dx="0" dy="12" stdDeviation="14" flood-opacity="0.27"/></filter></defs>
  <rect x="100" y="100" width="824" height="824" rx="{RADIUS}" fill="{TILE}" filter="url(#shadow)"/>
{keys}
</svg>
'''


if __name__ == "__main__":
    icon = draw(1024)
    icon.save("Resources/AppIcon.icns", sizes=[(n, n) for n in (16, 32, 64, 128, 256, 512, 1024)])
    icon.save("docs/design/app-icon.png")
    open("Resources/AppIcon.svg", "w").write(svg())
    print("Wrote Resources/AppIcon.icns, Resources/AppIcon.svg, docs/design/app-icon.png")

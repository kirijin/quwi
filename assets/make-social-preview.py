#!/usr/bin/env python3
"""Render assets/social-preview.png (1280x640) for GitHub social preview.

Draws the quwi gauge (green/amber/red arc, needle, $) plus
title text with Pillow. Upload the PNG manually via repo
Settings -> General -> Social preview (GitHub has no API for it).
"""

import math
import os

from PIL import Image, ImageDraw, ImageFont

W, H = 1280, 640
BG = (35, 35, 46)
GREEN = (61, 163, 93)
AMBER = (217, 154, 38)
RED = (214, 69, 65)
WHITE = (255, 255, 255)
MUTED = (184, 184, 200)
FAINT = (138, 138, 160)

FONT_CANDIDATES = [
    "/usr/share/fonts/google-noto/NotoSans-Bold.ttf",
    "/usr/share/fonts/dejavu/DejaVuSans-Bold.ttf",
    "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
]


def font(size):
    for path in FONT_CANDIDATES:
        if os.path.isfile(path):
            return ImageFont.truetype(path, size)
    raise SystemExit("no bold sans font found (looked for NotoSans/DejaVuSans Bold)")


def fit_font(draw, text, start_size, max_width):
    size = start_size
    while size > 10 and draw.textlength(text, font=font(size)) > max_width:
        size -= 2
    return font(size)


def main():
    img = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(img)

    # Gauge, left side. PIL angles: 0 at 3 o'clock, clockwise.
    cx, cy, r = 330, 330, 190
    box = [cx - r, cy - r, cx + r, cy + r]
    for start, color in ((180, GREEN), (240, AMBER), (300, RED)):
        d.arc(box, start=start, end=start + 60, fill=color, width=42)
    ex = cx + 120 * math.cos(math.radians(-35))
    ey = cy + 120 * math.sin(math.radians(-35))
    d.line([cx, cy, ex, ey], fill=WHITE, width=14)
    d.ellipse([cx - 20, cy - 20, cx + 20, cy + 20], fill=WHITE)
    d.text((cx, cy + 150), "$", font=fit_font(d, "$", 96, 120), fill=WHITE, anchor="mm")

    # Title block, right side.
    x = 620
    width = W - x - 48
    d.text((x, 215), "quwi", font=fit_font(d, "quwi", 150, width), fill=WHITE, anchor="lm")
    d.text((x, 325), "Quota Widget",
           font=fit_font(d, "Quota Widget", 54, width), fill=MUTED, anchor="lm")
    d.text((x, 410), "KDE Plasma · Quickshell · Waybar",
           font=fit_font(d, "KDE Plasma · Quickshell · Waybar", 38, width), fill=FAINT, anchor="lm")
    d.text((x, 462), "GNOME Shell · Noctalia · Omarchy",
           font=fit_font(d, "GNOME Shell · Noctalia · Omarchy", 38, width), fill=FAINT, anchor="lm")

    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "social-preview.png")
    img.save(out, optimize=True)
    print("wrote", out, img.size)


if __name__ == "__main__":
    main()

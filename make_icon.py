#!/usr/bin/env python3
"""BrewStore icon (v1.3.1 build 32): iOS 17 App Store treatment.

Full-bleed diagonal gradient, lighter orange (#FF6A00) top-left ->
deep red-orange (#FF3B30) bottom-right, one flat pure-white symbol
centered (steam + mug + saucer, negative-space "B" cut into the mug
so the gradient shows through). No inset outline ring, no drop
shadow, no rounded-corner mask or transparency in the source art --
iOS applies its own corner mask.

Rendered at 4x and downscaled for antialiasing. Writes Icon.png
(1024, the ipedle `icon =` source) and every AppIcon size in
Assets.xcassets/AppIcon.appiconset/ from the same master.
"""
import math
import os

from PIL import Image, ImageChops, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.abspath(__file__))
SS = 4                # supersample factor
S = 1024 * SS         # working size
U = SS                # one unit = 1px at 1024
WHITE = (255, 255, 255, 255)
TOP_LEFT = (255, 106, 0)     # #FF6A00
BOTTOM_RIGHT = (255, 59, 48)  # #FF3B30


def diagonal_gradient(size):
    """Lighter top-left -> deeper bottom-right, computed small and
    upscaled (the ramp is linear, so this is exact after bilinear)."""
    n = 512
    small = Image.new("RGB", (n, n))
    px = small.load()
    for y in range(n):
        for x in range(n):
            t = (x + y) / (2 * (n - 1))
            px[x, y] = tuple(
                int(round(TOP_LEFT[i] + (BOTTOM_RIGHT[i] - TOP_LEFT[i]) * t))
                for i in range(3)
            )
    return small.resize((size, size), Image.BILINEAR)


def erase(symbol, draw_fn):
    """Cut a shape out of the white symbol (negative space)."""
    mask = Image.new("L", symbol.size, 0)
    draw_fn(ImageDraw.Draw(mask))
    symbol.putalpha(ImageChops.subtract(symbol.getchannel("A"), mask))


def render():
    img = diagonal_gradient(S).convert("RGBA")
    sym = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(sym)
    cx = S // 2
    body_cx = cx - 35 * U  # mug sits left of centre to leave room for the handle

    # Steam: two bold S-curls with round caps.
    for x0 in (cx - 105 * U, cx + 45 * U):
        pts = []
        for i in range(81):
            t = i / 80.0
            x = x0 + int(40 * U * math.sin(t * math.pi * 2.2))
            y = int((375 - t * 185) * U)
            pts.append((x, y))
        d.line(pts, fill=WHITE, width=38 * U, joint="curve")
        for p in (pts[0], pts[-1]):
            r = 19 * U
            d.ellipse([p[0] - r, p[1] - r, p[0] + r, p[1] + r], fill=WHITE)

    # Handle: rounded block with its opening cut back into the mug
    # body, so once the body is drawn over it the handle reads as a
    # connected C, not a detached ring.
    d.rounded_rectangle(
        [body_cx + 140 * U, 470 * U, body_cx + 365 * U, 705 * U],
        radius=115 * U, fill=WHITE)
    erase(sym, lambda md: md.rounded_rectangle(
        [body_cx + 150 * U, 525 * U, body_cx + 315 * U, 650 * U],
        radius=62 * U, fill=255))
    d = ImageDraw.Draw(sym)

    # Mug body (trapezoid), drawn over the handle's left edge.
    d.polygon(
        [(body_cx - 215 * U, 425 * U), (body_cx + 215 * U, 425 * U),
         (body_cx + 170 * U, 745 * U), (body_cx - 170 * U, 745 * U)],
        fill=WHITE)

    # Saucer.
    d.rounded_rectangle(
        [cx - 275 * U, 778 * U, cx + 275 * U, 828 * U],
        radius=25 * U, fill=WHITE)

    # Negative-space "B": cut out of the mug so the gradient shows
    # through. Kept because it stays crisp at 60px and 40px renders.
    font = ImageFont.truetype(
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 285 * U)
    erase(sym, lambda md: md.text(
        (body_cx, 590 * U), "B", font=font, fill=255, anchor="mm"))

    img.alpha_composite(sym)
    return img.convert("RGB").resize((1024, 1024), Image.LANCZOS)


def main():
    master = render()
    master.save(os.path.join(ROOT, "Icon.png"))
    print("wrote Icon.png", master.size)

    iconset = os.path.join(ROOT, "Assets.xcassets", "AppIcon.appiconset")
    sizes = {
        "AppIcon-1024.png": 1024,
        "AppIcon-20@2x.png": 40,
        "AppIcon-20@3x.png": 60,
        "AppIcon-29@2x.png": 58,
        "AppIcon-29@3x.png": 87,
        "AppIcon-40@2x.png": 80,
        "AppIcon-40@3x.png": 120,
        "AppIcon-60@2x.png": 120,
        "AppIcon-60@3x.png": 180,
        "AppIcon-76@1x.png": 76,
        "AppIcon-76@2x.png": 152,
        "AppIcon-83.5@2x.png": 167,
    }
    for name, size in sizes.items():
        master.resize((size, size), Image.LANCZOS).save(
            os.path.join(iconset, name))
        print("wrote", name, size)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""BrewStore icon: 1024x1024 rounded square, orange-red gradient (#FF3B30 -> #FF6A00),
white brew cup with steam + a bold B. Generated with PIL, like ipasign/make_icon.py."""
from PIL import Image, ImageDraw, ImageFont
import math

S = 1024
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)

# Vertical orange-red gradient rounded square.
top = (255, 59, 48)      # #FF3B30
bot = (255, 106, 0)      # #FF6A00
grad = Image.new("RGB", (S, S))
gd = ImageDraw.Draw(grad)
for y in range(S):
    t = y / (S - 1)
    col = tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3))
    gd.line([(0, y), (S, y)], fill=col)
mask = Image.new("L", (S, S), 0)
md = ImageDraw.Draw(mask)
md.rounded_rectangle([0, 0, S - 1, S - 1], radius=230, fill=255)
img.paste(grad, (0, 0), mask)
d = ImageDraw.Draw(img)

# Subtle darker rim.
d.rounded_rectangle([6, 6, S - 7, S - 7], radius=224, outline=(255, 255, 255, 60), width=8)

# White brew cup: body (trapezoid), handle, saucer, steam curls.
cx = S // 2
# Cup body.
d.polygon([(cx - 230, 380), (cx + 230, 380), (cx + 180, 720), (cx - 180, 720)],
          fill=(255, 255, 255, 255))
# Handle (right side): thick arc.
d.arc([cx + 180, 430, cx + 360, 650], start=270, end=90, fill=(255, 255, 255, 255), width=46)
# Saucer.
d.rounded_rectangle([cx - 290, 750, cx + 290, 800], radius=25, fill=(255, 255, 255, 255))
# Steam: two S-curls above the cup.
for x0 in (cx - 110, cx + 40):
    pts = []
    for i in range(61):
        t = i / 60.0
        x = x0 + int(42 * math.sin(t * math.pi * 2.2))
        y = int(340 - t * 190)
        pts.append((x, y))
    d.line(pts, fill=(255, 255, 255, 255), width=34, joint="curve")

# Bold "B" in the cup body.
try:
    font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 300)
except Exception:
    font = ImageFont.load_default()
d.text((cx, 560), "B", font=font, fill=(255, 106, 0, 255), anchor="mm")

img.convert("RGB").save("/home/hatch/workspace/brewstore/Icon.png")
print("wrote Icon.png", img.size)

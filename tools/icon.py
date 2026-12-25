"""Draws the app icon from the bellhop's own pixels. Usage: icon.py <poses.txt> <out.png>"""
import sys
from PIL import Image, ImageDraw, ImageFilter

PALETTE = dict(H="#8E2F2A", h="#D9AE4F", R="#4A2E20", S="#F6CBA4", P="#EE9F88", E="#1B2A31",
               M="#A8432F", U="#8E2F2A", u="#6E211E", B="#E8C36A", W="#FFFFFF")
art, on = [], False
for line in open(sys.argv[1]):
    line = line.rstrip("\n")
    if line.startswith("#"):
        on = line == "#Idle-0"
    elif on and len(line) == 24:
        art.append(line)

S = 1024
inset, side, radius = 100, 824, 186
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([inset, inset, inset + side, inset + side], radius, fill=255)
top, bottom = (201, 219, 226), (150, 178, 190)
face = Image.new("RGBA", (S, S))
draw = ImageDraw.Draw(face)
for y in range(S):
    t = min(max((y - inset) / side, 0), 1)
    draw.line([0, y, S, y], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
# Head and shoulders only: at 16 points the whole figure would be mush.
cell = 50
rows = art[4:21]
left = S // 2 - round((3 + 8) * cell)
for y, row in enumerate(rows):
    for x, ch in enumerate(row):
        if ch in PALETTE:
            X, Y = left + x * cell, 236 + y * cell
            draw.rectangle([X, Y, X + cell - 1, Y + cell - 1], fill=PALETTE[ch])
icon = Image.new("RGBA", (S, S))
shadow = Image.new("RGBA", (S, S))
shadow.paste((20, 38, 46, 90), (0, 12), mask)
icon.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(14)))
icon.paste(face, (0, 0), mask)
icon.save(sys.argv[2])

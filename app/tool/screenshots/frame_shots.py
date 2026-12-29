#!/usr/bin/env python3
"""Puts raw captures into device frames for the README and website.

    python3 tool/screenshots/frame_shots.py <captures-dir> <out-dir>

Captures come from tool/screenshots/capture.py (phone scenes at 3x, the
library and settings at 2x).
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

SRC = Path(sys.argv[1])
OUT = Path(sys.argv[2])
OUT.mkdir(parents=True, exist_ok=True)


def rounded(im, r):
    mask = Image.new("L", im.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, im.width - 1, im.height - 1], r, fill=255)
    out = Image.new("RGBA", im.size, (0, 0, 0, 0))
    out.paste(im, (0, 0), mask)
    return out


def shadowed(im, blur=28, offset=18, alpha=150, pad=60):
    w, h = im.width + pad * 2, im.height + pad * 2
    canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    sh = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    a = im.split()[3].point(lambda v: alpha if v > 0 else 0)
    sh.paste((0, 0, 0, 255), (pad, pad + offset), a)
    sh = sh.filter(ImageFilter.GaussianBlur(blur))
    canvas.alpha_composite(sh)
    canvas.alpha_composite(im, (pad, pad))
    return canvas


def phone(name, width=520):
    shot = Image.open(SRC / f"{name}.png").convert("RGB")
    sw = width - 28
    shot = shot.resize((sw, round(shot.height * sw / shot.width)), Image.LANCZOS)
    bez = 14
    body = Image.new("RGBA", (shot.width + bez * 2, shot.height + bez * 2), (0, 0, 0, 0))
    d = ImageDraw.Draw(body)
    d.rounded_rectangle([0, 0, body.width - 1, body.height - 1], 62, fill=(22, 23, 28, 255), outline=(70, 72, 84, 255), width=3)
    body.alpha_composite(rounded(shot.convert("RGBA"), 50), (bez, bez))
    return body


def landscape(name, width=1100):
    shot = Image.open(SRC / f"{name}.png").convert("RGB")
    sh = round(shot.height * (width - 28) / shot.width)
    shot = shot.resize((width - 28, sh), Image.LANCZOS)
    bez = 14
    body = Image.new("RGBA", (shot.width + bez * 2, shot.height + bez * 2), (0, 0, 0, 0))
    ImageDraw.Draw(body).rounded_rectangle([0, 0, body.width - 1, body.height - 1], 56, fill=(22, 23, 28, 255),
                                           outline=(70, 72, 84, 255), width=3)
    body.alpha_composite(rounded(shot.convert("RGBA"), 44), (bez, bez))
    return body


def window(name, width=1400, title="RomRunner"):
    shot = Image.open(SRC / f"{name}.png").convert("RGB")
    shot = shot.resize((width, round(shot.height * width / shot.width)), Image.LANCZOS)
    bar = 44
    win = Image.new("RGBA", (width, shot.height + bar), (0, 0, 0, 0))
    d = ImageDraw.Draw(win)
    d.rounded_rectangle([0, 0, width - 1, win.height - 1], 18, fill=(44, 45, 52, 255))
    for i, c in enumerate([(255, 95, 87), (254, 188, 46), (40, 200, 64)]):
        d.ellipse([18 + i * 24, 15, 32 + i * 24, 29], fill=c)
    try:
        from PIL import ImageFont
        f = ImageFont.truetype("/usr/share/fonts/opentype/inter/Inter-SemiBold.otf", 17)
        tw = d.textlength(title, font=f)
        d.text(((width - tw) / 2, 12), title, fill=(200, 200, 210), font=f)
    except OSError:
        pass
    body = Image.new("RGBA", shot.size, (0, 0, 0, 0))
    body.paste(shot, (0, 0))
    mask = Image.new("L", shot.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, -30, shot.width - 1, shot.height - 1], 18, fill=255)
    win.paste(body, (0, bar), mask)
    return win


def save(im, name, scale=1.0):
    if scale != 1.0:
        im = im.resize((round(im.width * scale), round(im.height * scale)), Image.LANCZOS)
    path = OUT / f"{name}.png"
    im.save(path, optimize=True)
    print("wrote", path, im.size)


phones = {n: phone(n) for n in ["play", "pause", "editor", "help", "aisetup", "ai", "freegames"]}
for n, im in phones.items():
    save(shadowed(im), f"phone-{n}", 0.6)
save(shadowed(landscape("land")), "landscape", 0.7)
lib = window("library")
save(shadowed(lib, pad=50), "desktop-library", 0.6)
save(shadowed(window("settings", width=900, title="Settings")), "desktop-settings", 0.6)

# Hero: the desktop library with a phone in front of it.
desk = window("library", width=1500)
p = phones["play"].resize((round(phones["play"].width * 0.95), round(phones["play"].height * 0.95)), Image.LANCZOS)
W = desk.width + 220
H = max(desk.height + 80, p.height + 40)
hero = Image.new("RGBA", (W, H), (0, 0, 0, 0))
hero.alpha_composite(shadowed(desk, pad=40), (-40, 0))
hero.alpha_composite(shadowed(p, pad=40), (W - p.width - 60, H - p.height - 60))
save(hero, "hero", 0.55)

# A row of three phones for the gallery strip.
row = [phones[n] for n in ["play", "pause", "help"]]
gap = 40
strip = Image.new("RGBA", (sum(r.width for r in row) + gap * 4, row[0].height + 120), (0, 0, 0, 0))
x = gap
for r in row:
    strip.alpha_composite(shadowed(r, pad=40), (x - 40, 20))
    x += r.width + gap
save(strip, "phones-row", 0.5)

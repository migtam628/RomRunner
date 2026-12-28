#!/usr/bin/env python3
"""Draws the stand-in game pictures used for README / website screenshots.

All art here is original (drawn by this script), so the screenshots show
RomRunner's interface without any commercial game in them.

    python3 tool/screenshots/make_frames.py <out-dir>
"""
import math
import random
import sys
from pathlib import Path

from PIL import Image, ImageDraw

OUT = Path(sys.argv[1] if len(sys.argv) > 1 else "build/shots/frames")
OUT.mkdir(parents=True, exist_ok=True)


def px_text(d, x, y, text, fill, scale=1):
    """Tiny 3x5 pixel font (digits, capitals and a few signs)."""
    font = {
        "0": "111101101101111", "1": "010110010010111", "2": "111001111100111",
        "3": "111001111001111", "4": "101101111001001", "5": "111100111001111",
        "6": "111100111101111", "7": "111001001010010", "8": "111101111101111",
        "9": "111101111001111", "A": "010101111101101", "B": "110101110101110",
        "C": "011100100100011", "D": "110101101101110", "E": "111100110100111",
        "F": "111100110100100", "G": "011100101101011", "H": "101101111101101",
        "I": "111010010010111", "K": "101101110101101", "L": "100100100100111",
        "M": "101111111101101", "N": "110101101101101", "O": "010101101101010",
        "P": "110101110100100", "R": "110101110101101", "S": "011100010001110",
        "T": "111010010010010", "U": "101101101101111", "V": "101101101101010",
        "W": "101101111111101", "X": "101101010101101", "Y": "101101010010010",
        "Z": "111001010100111", ":": "000010000010000", "x": "000101010101000",
        " ": "000000000000000", "-": "000000111000000", ".": "000000000000010",
        "!": "010010010000010", "?": "111001010000010", "'": "010010000000000",
        ",": "000000000010100",
    }
    cx = x
    for ch in text:
        bits = font.get(ch, font[" "])
        for i, b in enumerate(bits):
            if b == "1":
                r, c = divmod(i, 3)
                d.rectangle([cx + c * scale, y + r * scale, cx + c * scale + scale - 1, y + r * scale + scale - 1], fill=fill)
        cx += 4 * scale


def sprite(d, x, y, rows, pal, scale=1):
    for r, row in enumerate(rows):
        for c, ch in enumerate(row):
            if ch != ".":
                d.rectangle([x + c * scale, y + r * scale, x + c * scale + scale - 1, y + r * scale + scale - 1], fill=pal[ch])


HERO = [
    "....rrrr....",
    "...rrrrrr...",
    "...sskks....",
    "..sssssss...",
    "...sssss....",
    "..bbrrbb....",
    ".bbbrrbbb...",
    ".ssbbbbss...",
    "...bbbbb....",
    "...bb.bb....",
    "..kkk.kkk...",
]
HERO_PAL = {"r": (40, 190, 180), "s": (255, 205, 160), "k": (40, 30, 40), "b": (245, 150, 50)}

BLOB = [
    "...gggg...",
    ".gggggggg.",
    "gggwkggwkg",
    "gggwkggwkg",
    "gggggggggg",
    ".gggggggg.",
    "..g....g..",
]
BLOB_PAL = {"g": (120, 200, 90), "w": (255, 255, 255), "k": (20, 30, 20)}


def platformer():
    """240x160, a GBA-sized side-scroller."""
    W, H = 240, 160
    im = Image.new("RGB", (W, H))
    d = ImageDraw.Draw(im)
    for y in range(H):  # sky
        t = y / H
        d.line([(0, y), (W, y)], fill=(int(90 + 80 * t), int(160 + 60 * t), int(255 - 30 * t)))
    d.ellipse([180, 14, 206, 40], fill=(255, 236, 150))
    for cx, cy in [(30, 28), (120, 18), (210, 52)]:  # clouds
        for dx, r in [(0, 9), (10, 12), (22, 9)]:
            d.ellipse([cx + dx - r, cy - r, cx + dx + r, cy + r], fill=(250, 252, 255))
    for i, (col, base, amp) in enumerate([((120, 170, 230), 100, 22), ((80, 170, 120), 112, 14)]):
        pts = [(x, base - amp * (0.5 + 0.5 * math.sin(x / (24 + 10 * i) + i))) for x in range(0, W + 1, 4)]
        d.polygon(pts + [(W, H), (0, H)], fill=col)
    gy = 128
    for x in range(0, W, 16):  # ground
        d.rectangle([x, gy, x + 15, gy + 3], fill=(90, 200, 90))
        d.rectangle([x, gy + 4, x + 15, H], fill=(170, 100, 60))
        d.rectangle([x, gy + 4, x + 15, gy + 4], fill=(120, 70, 40))
        d.rectangle([x + 3, gy + 10, x + 6, gy + 12], fill=(140, 82, 48))
        d.rectangle([x + 10, gy + 20, x + 13, gy + 22], fill=(140, 82, 48))
    for bx in range(128, 192, 16):  # floating stone ledge
        d.rectangle([bx, 84, bx + 15, 93], fill=(150, 140, 170), outline=(80, 70, 100))
        d.line([(bx + 2, 86), (bx + 9, 86)], fill=(200, 190, 220))
    for cx, cy in [(70, 108), (86, 104), (102, 108), (140, 66), (156, 62), (172, 66)]:  # gems
        d.polygon([(cx + 4, cy), (cx + 8, cy + 4), (cx + 4, cy + 10), (cx, cy + 4)], fill=(120, 220, 255), outline=(30, 90, 160))
        d.line([(cx + 3, cy + 2), (cx + 2, cy + 4)], fill=(230, 250, 255))
    d.rectangle([214, 110, 217, 127], fill=(120, 80, 45))  # signpost
    d.rectangle([204, 98, 232, 112], fill=(190, 140, 80), outline=(110, 70, 35))
    d.polygon([(232, 98), (238, 105), (232, 112)], fill=(190, 140, 80), outline=(110, 70, 35))
    d.line([(208, 103), (226, 103)], fill=(110, 70, 35))
    d.line([(208, 107), (222, 107)], fill=(110, 70, 35))
    sprite(d, 40, gy - 22, HERO, HERO_PAL, 2)
    sprite(d, 112, gy - 14, BLOB, BLOB_PAL, 2)
    d.rectangle([0, 0, W, 13], fill=(0, 0, 0))
    px_text(d, 4, 4, "SCORE 004250", (255, 255, 255))
    px_text(d, 96, 4, "x 17", (120, 220, 255))
    d.polygon([(90, 3), (93, 6), (90, 10), (87, 6)], fill=(120, 220, 255))
    px_text(d, 150, 4, "STAGE 2", (255, 255, 255))
    px_text(d, 206, 4, "TIME 281", (255, 255, 255))
    return im


def rpg():
    """256x224, an SNES-sized top-down adventure with a dialog box."""
    W, H = 256, 224
    im = Image.new("RGB", (W, H), (70, 160, 80))
    d = ImageDraw.Draw(im)
    rnd = random.Random(7)
    for ty in range(0, H, 16):
        for tx in range(0, W, 16):
            d.rectangle([tx, ty, tx + 15, ty + 15], fill=(74 + rnd.randint(-6, 6), 162 + rnd.randint(-8, 8), 82))
            for _ in range(3):
                gx, gy = tx + rnd.randint(1, 13), ty + rnd.randint(1, 13)
                d.line([(gx, gy), (gx + 1, gy - 2)], fill=(50, 120, 60))
    d.rectangle([0, 96, W, 143], fill=(60, 120, 210))  # river
    for x in range(0, W, 12):
        d.line([(x, 110 + (x // 12) % 3 * 8), (x + 6, 110 + (x // 12) % 3 * 8)], fill=(150, 200, 255))
    d.rectangle([150, 92, 196, 147], fill=(150, 100, 60))  # broken bridge
    for y in range(92, 148, 6):
        d.line([(150, y), (196, y)], fill=(100, 65, 35))
    d.rectangle([160, 112, 186, 126], fill=(60, 120, 210))
    d.rectangle([0, 150, 48, 166], fill=(200, 180, 130))
    d.rectangle([32, 150, 64, H], fill=(200, 180, 130))  # path
    for tx, ty in [(10, 20), (40, 10), (200, 20), (226, 40), (214, 160), (90, 170), (120, 20)]:
        d.rectangle([tx + 6, ty + 16, tx + 11, ty + 24], fill=(110, 70, 40))
        d.ellipse([tx, ty, tx + 18, ty + 20], fill=(40, 120, 60), outline=(20, 70, 35))
        d.ellipse([tx + 4, ty + 3, tx + 10, ty + 9], fill=(70, 160, 80))
    d.rectangle([84, 40, 132, 80], fill=(220, 200, 170), outline=(90, 60, 40))  # hut
    d.polygon([(78, 42), (108, 18), (138, 42)], fill=(190, 70, 60), outline=(100, 30, 30))
    d.rectangle([102, 60, 114, 80], fill=(110, 70, 40))
    sprite(d, 140, 58, HERO, HERO_PAL, 2)
    elder = [r.replace("r", "w").replace("b", "p") for r in HERO]
    sprite(d, 112, 84, elder, {"w": (230, 230, 230), "s": (240, 200, 160), "k": (40, 30, 40), "p": (140, 80, 170)}, 2)
    d.rectangle([8, 160, W - 9, H - 8], fill=(20, 30, 90), outline=(255, 255, 255), width=2)
    px_text(d, 18, 170, "ELDER:", (255, 220, 120), 2)
    px_text(d, 18, 186, "THE OLD BRIDGE IS OUT.", (255, 255, 255), 2)
    px_text(d, 18, 200, "SEEK THE EAST CAVE...", (255, 255, 255), 2)
    return im


def puzzle():
    """160x144, a four-shade handheld match-three puzzle."""
    shades = [(224, 248, 208), (136, 192, 112), (52, 104, 86), (8, 24, 32)]
    W, H = 160, 144
    im = Image.new("RGB", (W, H), shades[1])
    d = ImageDraw.Draw(im)
    d.rectangle([6, 6, 101, 137], fill=shades[0], outline=shades[3], width=2)
    rnd = random.Random(5)
    shapes = ["circle", "diamond", "square", "ring"]
    for r in range(8):
        for c in range(7):
            x, y = 10 + c * 13, 11 + r * 16
            k = rnd.randint(0, 3)
            if shapes[k] == "circle":
                d.ellipse([x + 1, y + 1, x + 10, y + 10], fill=shades[2], outline=shades[3])
                d.point((x + 3, y + 3), fill=shades[0])
            elif shapes[k] == "diamond":
                d.polygon([(x + 5, y), (x + 11, y + 5), (x + 5, y + 11), (x, y + 5)], fill=shades[1], outline=shades[3])
            elif shapes[k] == "square":
                d.rectangle([x + 1, y + 1, x + 10, y + 10], fill=shades[3])
                d.rectangle([x + 3, y + 3, x + 4, y + 4], fill=shades[1])
            else:
                d.ellipse([x + 1, y + 1, x + 10, y + 10], outline=shades[3], width=2)
    d.rectangle([34, 57, 63, 74], outline=shades[3], width=2)  # cursor
    d.rectangle([108, 8, 154, 40], fill=shades[0], outline=shades[3])
    px_text(d, 112, 12, "SCORE", shades[3])
    px_text(d, 112, 24, "18420", shades[3])
    d.rectangle([108, 48, 154, 72], fill=shades[0], outline=shades[3])
    px_text(d, 112, 52, "MOVES", shades[3])
    px_text(d, 112, 62, "12", shades[3])
    d.rectangle([108, 80, 154, 136], fill=shades[0], outline=shades[3])
    px_text(d, 112, 84, "GOAL", shades[3])
    for i in range(3):
        d.ellipse([114 + i * 12, 100, 123 + i * 12, 109], fill=shades[2], outline=shades[3])
    px_text(d, 112, 120, "x 24", shades[3])
    return im


def racer():
    """320x240, a 3D-era style track (for the N64 stick shot)."""
    W, H = 320, 240
    im = Image.new("RGB", (W, H))
    d = ImageDraw.Draw(im)
    hz = 100
    for y in range(hz):
        t = y / hz
        d.line([(0, y), (W, y)], fill=(int(255 - 120 * t), int(150 + 40 * t), int(110 + 130 * t)))
    d.ellipse([140, 60, 180, 100], fill=(255, 230, 170))
    d.polygon([(0, hz), (60, 70), (120, hz)], fill=(110, 80, 140))
    d.polygon([(90, hz), (170, 55), (250, hz)], fill=(90, 60, 120))
    d.polygon([(220, hz), (280, 75), (330, hz)], fill=(110, 80, 140))
    for y in range(hz, H):
        t = (y - hz) / (H - hz)
        half = 10 + t * 190
        cx = W / 2 + math.sin(t * 2.2) * 30 * (1 - t)
        stripe = int((1 / (t + 0.05)) * 3) % 2
        d.line([(0, y), (W, y)], fill=(60, 150, 70) if stripe else (70, 170, 80))
        d.line([(cx - half - 8 * t, y), (cx + half + 8 * t, y)], fill=(230, 60, 60) if stripe else (240, 240, 240))
        d.line([(cx - half, y), (cx + half, y)], fill=(90, 90, 100) if stripe else (100, 100, 110))
        if stripe:
            d.line([(cx - 2 * t, y), (cx + 2 * t, y)], fill=(250, 250, 250))
    # Kart (original, blocky).
    kx, ky = 132, 168
    d.rectangle([kx, ky + 22, kx + 56, ky + 40], fill=(40, 120, 230), outline=(10, 40, 90))
    d.rectangle([kx + 14, ky + 8, kx + 42, ky + 26], fill=(250, 210, 60), outline=(120, 90, 10))
    d.ellipse([kx + 18, ky - 6, kx + 38, ky + 12], fill=(232, 72, 85), outline=(110, 20, 30))
    for wx in (kx - 6, kx + 50):
        d.rectangle([wx, ky + 28, wx + 12, ky + 46], fill=(25, 25, 30))
    d.rectangle([0, 0, W, 18], fill=(0, 0, 0))
    px_text(d, 6, 5, "LAP 2/3", (255, 255, 255), 2)
    px_text(d, 120, 5, "1:12.48", (255, 220, 90), 2)
    px_text(d, 250, 5, "POS 2", (120, 220, 255), 2)
    return im


for name, fn in [("platformer", platformer), ("rpg", rpg), ("puzzle", puzzle), ("racer", racer)]:
    fn().save(OUT / f"{name}.png")
    print("wrote", OUT / f"{name}.png")

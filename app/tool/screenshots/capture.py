#!/usr/bin/env python3
"""Captures the README / website screenshots from the harness web build.

    cd app
    flutter build web -t tool/screenshots/shots.dart -o build/shots
    python3 tool/screenshots/make_frames.py build/shots/frames
    (cd build/shots && python3 -m http.server 8765 &)
    python3 tool/screenshots/capture.py build/captures
    python3 tool/screenshots/frame_shots.py build/captures ../docs/assets/img

The library shot imports a dozen empty placeholder files named after the
made-up games, so no real game appears anywhere.
"""
import asyncio
import sys
import tempfile
from pathlib import Path

from playwright.async_api import async_playwright

BASE = "http://localhost:8765/"
OUT = Path(sys.argv[1] if len(sys.argv) > 1 else "build/captures")
OUT.mkdir(parents=True, exist_ok=True)
PHONE = {"width": 412, "height": 892}
LAND = {"width": 892, "height": 412}
SCENES = [
    ("play", PHONE), ("pause", PHONE), ("editor", PHONE), ("help", PHONE),
    ("aisetup", PHONE), ("ai", {"width": 480, "height": 980}), ("land", LAND),
]
GAMES = ["Crystal Trail.gba", "Gem Drop.gb", "Riverlight Saga.sfc", "Turbo Valley.z64", "Star Courier.nes",
         "Neon Drift.md", "Moonlit Manor.gbc", "Pocket Pilots.nds", "Hollow Keep.pce", "Skyline Sprint.gba",
         "Tidal Tactics.sfc", "Pixel Pals.gb"]


async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        for name, vp in SCENES:
            pg = await b.new_page(viewport=vp, device_scale_factor=3)
            await pg.goto(f"{BASE}?scene={name}")
            await pg.wait_for_timeout(5000)
            await pg.screenshot(path=OUT / f"{name}.png")
            await pg.close()
            print(name)

        # Library (desktop window): import placeholder files through the real picker.
        roms = Path(tempfile.mkdtemp())
        for g in GAMES:
            (roms / g).write_bytes(bytes(4096))
        pg = await b.new_page(viewport={"width": 1280, "height": 800}, device_scale_factor=2)
        await pg.goto(f"{BASE}?scene=library")
        await pg.wait_for_timeout(5000)
        async with pg.expect_file_chooser() as fc:
            await pg.mouse.click(1200, 28)  # Add ROMs
        await (await fc.value).set_files([str(roms / g) for g in GAMES])
        await pg.wait_for_timeout(4000)
        await pg.screenshot(path=OUT / "library.png")
        await pg.close()
        print("library")

        pg = await b.new_page(viewport={"width": 900, "height": 1000}, device_scale_factor=2)
        await pg.goto(f"{BASE}?scene=library")
        await pg.wait_for_timeout(5000)
        await pg.mouse.click(695, 28)  # Settings
        await pg.wait_for_timeout(2000)
        await pg.screenshot(path=OUT / "settings.png")
        print("settings")

        # Free games, phone-sized, from the empty library's button.
        pg = await b.new_page(viewport=PHONE, device_scale_factor=3)
        await pg.goto(f"{BASE}?scene=library")
        await pg.wait_for_timeout(5000)
        await pg.mouse.click(206, 583)  # Free games
        await pg.wait_for_timeout(9000)
        await pg.screenshot(path=OUT / "freegames.png")
        print("freegames")
        await b.close()


asyncio.run(main())

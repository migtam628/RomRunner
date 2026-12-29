#!/usr/bin/env python3
"""Writes index.json for a folder of your own games, for RomRunner's My servers.

Run it in (or point it at) the folder your web server shares, then add that
folder's address in RomRunner (Library -> Free games -> My servers). Games
then show with their titles and systems, and subfolders at any depth are
included.

    python3 make_index.py /srv/roms            # writes /srv/roms/index.json
    python3 make_index.py /srv/roms --watch    # rewrites it whenever files change

Systems come from the folder a file is in ("GBA/", "PS1/", "Mega Drive/"...)
or from its extension, the same rules as RomRunner's library. Multi-file
discs (.cue/.bin, .gdi) can't be downloaded as one file: convert them to
.chd (chdman createcd) or .pbp first. Standard library only; Python 3.8+.
"""
import json
import os
import re
import sys
import time
import urllib.parse
from pathlib import Path

# system id: (extensions, folder-name hints), from app/lib/models/console.dart.
SYSTEMS = {
    "nes": (["nes", "unf", "unif", "fds"], ["nes", "famicom", "fds", "nintendoentertainmentsystem"]),
    "gb": (["gb", "gbc", "dmg", "cgb", "sgb"], ["gb", "gbc", "gameboy", "gameboycolor", "gameboycolour"]),
    "gba": (["gba", "agb"], ["gba", "gameboyadvance"]),
    "nds": (["nds", "dsi"], ["nds", "ds", "nintendods"]),
    "snes": (["sfc", "smc", "swc", "fig"], ["snes", "sfc", "supernintendo", "superfamicom", "supernes"]),
    "vb": (["vb", "vboy"], ["vb", "virtualboy"]),
    "genesis": (["md", "gen", "smd", "sms", "gg", "sg"], ["genesis", "megadrive", "md", "segagenesis", "segamegadrive", "mastersystem", "sms", "segamastersystem", "gamegear", "gg", "segagamegear", "sega"]),
    "segacd": ([], ["segacd", "megacd", "scd"]),
    "s32x": (["32x"], ["32x", "sega32x"]),
    "pce": (["pce"], ["pce", "pcengine", "turbografx", "turbografx16", "tg16"]),
    "ngp": (["ngp", "ngc"], ["ngp", "ngpc", "neogeopocket", "neogeopocketcolor"]),
    "ws": (["ws", "wsc"], ["ws", "wsc", "wonderswan", "wonderswancolor"]),
    "a2600": (["a26"], ["atari2600", "2600", "vcs"]),
    "a7800": (["a78"], ["atari7800", "7800"]),
    "lynx": (["lnx"], ["lynx", "atarilynx"]),
    "arcade": ([], ["arcade", "fbneo", "fba", "mame", "neogeo", "cps1", "cps2", "cps3"]),
    "ps1": (["cue", "chd", "pbp", "m3u", "ccd"], ["ps1", "psx", "playstation", "ps", "sonyplaystation", "playstation1"]),
    "n64": (["z64", "n64", "v64"], ["n64", "nintendo64"]),
    "ps2": (["zso"], ["ps2", "playstation2", "sonyplaystation2"]),
    "psp": (["cso"], ["psp", "playstationportable"]),
    "gcwii": (["gcm", "gcz", "rvz", "wbfs", "wia", "tgc"], ["gc", "gamecube", "ngc", "wii", "nintendogamecube", "nintendowii"]),
    "wiiu": (["wua", "wud", "wux", "rpx", "wuhb"], ["wiiu", "nintendowiiu"]),
    "n3ds": (["3ds", "cci", "cxi", "3dsx", "z3dsx", "zcci", "zcxi"], ["3ds", "n3ds", "nintendo3ds"]),
    "nswitch": (["nsp", "xci", "nro"], ["switch", "nsw", "nintendoswitch"]),
    "xbox": (["xiso"], ["xbox", "microsoftxbox", "originalxbox"]),
    "xbox360": (["xex", "zar"], ["xbox360", "x360", "360", "microsoftxbox360"]),
    "ps3": (["ps3"], ["ps3", "playstation3", "sonyplaystation3"]),
    "vita": (["psvita"], ["psvita", "vita", "playstationvita"])
}
SKIP_EXT = {"cue", "ccd", "gdi", "m3u", "bin", "img", "sub", "sbi", "txt", "nfo", "json", "jpg", "png", "sav", "srm", "state", "html"}
AMBIGUOUS = {"bin", "zip", "7z", "img", "iso", "ciso"}


def system_for_folder(parts):
    for part in reversed(parts):
        n = re.sub(r"[^a-z0-9]", "", part.lower())
        for sid, (_, hints) in SYSTEMS.items():
            if n in hints:
                return sid
    return None


def system_for(path, root):
    rel = path.relative_to(root)
    ext = path.suffix[1:].lower()
    folder = system_for_folder(rel.parts[:-1])
    if folder and (ext in SYSTEMS[folder][0] or ext in AMBIGUOUS):
        return folder
    if ext in AMBIGUOUS:
        return folder  # a .zip or .iso needs its folder to say what it is
    for sid, (exts, _) in SYSTEMS.items():
        if ext in exts:
            return sid
    return None


def title_of(name):
    t = name.rsplit(".", 1)[0].replace("_", " ")
    return re.sub(r"\s+", " ", t).strip()


def build(root):
    root = Path(root).resolve()
    games, skipped = [], []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
        for f in sorted(filenames):
            p = Path(dirpath) / f
            ext = p.suffix[1:].lower()
            if f.startswith(".") or ext in SKIP_EXT and ext not in ("bin", "img"):
                continue
            sid = system_for(p, root)
            if not sid or (ext in ("bin", "img") and sid not in ("genesis", "a2600")):
                if ext not in SKIP_EXT:
                    skipped.append(str(p.relative_to(root)))
                continue
            rel = p.relative_to(root).as_posix()
            games.append({
                "title": title_of(f),
                "system": sid,
                "file": f,
                "url": urllib.parse.quote(rel),
                "size": p.stat().st_size,
            })
    games.sort(key=lambda g: (g["system"], g["title"].lower()))
    out = root / "index.json"
    tmp = out.with_suffix(".json.tmp")
    tmp.write_text(json.dumps({"name": root.name, "generated": time.strftime("%Y-%m-%d %H:%M"), "games": games}, indent=1, ensure_ascii=False))
    tmp.replace(out)
    by = {}
    for g in games:
        by[g["system"]] = by.get(g["system"], 0) + 1
    print(f"{out}: {len(games)} games {by}")
    if skipped:
        print(f"skipped {len(skipped)} files whose system isn't clear (put them in a system folder):")
        for s in skipped[:20]:
            print("  ", s)
    return out


def snapshot(root):
    return sorted((str(p), p.stat().st_mtime) for p in Path(root).rglob("*") if p.is_file() and p.name != "index.json")


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    root = args[0] if args else "."
    build(root)
    if "--watch" in sys.argv:
        last = snapshot(root)
        while True:
            time.sleep(30)
            now = snapshot(root)
            if now != last:
                build(root)
                last = now

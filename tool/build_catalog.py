#!/usr/bin/env python3
"""Builds app/assets/catalog/homebrew.json, the Free Games catalog.

The games come from Homebrew Hub (https://hh.gbdev.io), the gbdev
community's open archive of homebrew. Only entries that are games, have a
playable file for a system RomRunner runs, and state an explicit license
(GPL, MIT, CC, zlib, public domain, ...) are included, so every title is
one its authors allow to be shared. Files are downloaded by the app
straight from Homebrew Hub.

    python3 tool/build_catalog.py            # writes the catalog
    python3 tool/build_catalog.py --check    # also checks every file URL resolves
"""
import json
import sys
import time
import urllib.request
from pathlib import Path

API = "https://hh3.gbdev.io/api/search?page={}"
STATIC = "https://hh3.gbdev.io/static/{base}/entries/{slug}/{file}"
SYSTEMS = {"GB": "gb", "GBC": "gb", "GBA": "gba", "NES": "nes"}
ROM_EXT = (".gb", ".gbc", ".gba", ".nes")
# Left out although licensed: their games are based on someone else's
# characters or game design, so the code license doesn't settle it.
EXCLUDE = {"jeremyelkayam_trogba", "gbatris"}

# Open-source games that aren't on Homebrew Hub, from their authors' own
# releases (license checked by hand).
CURATED = [
    {
        "id": "ucity", "title": "\u00b5City", "system": "gb", "developer": "Antonio Ni\u00f1o D\u00edaz", "year": "2018",
        "license": "GPL-3.0-or-later", "assetLicense": "CC-BY-SA-4.0",
        "description": "A city-building game for the Game Boy Color: zone land, build roads and power, and keep your citizens happy through disasters.",
        "tags": ["simulation", "strategy"], "file": "ucity.gbc",
        "url": "https://github.com/AntonioND/ucity/releases/download/v1.3/ucity.gbc", "screenshot": None,
        "page": "https://github.com/AntonioND/ucity", "source": "https://github.com/AntonioND/ucity",
    },
]
OUT = Path(__file__).resolve().parent.parent / "app/assets/catalog/homebrew.json"


def get(url):
    for attempt in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "RomRunner catalog"}), timeout=60) as r:
                return json.load(r)
        except Exception:  # noqa: BLE001 - retry any network hiccup
            if attempt == 3:
                raise
            time.sleep(2 + attempt * 2)


def developer(d):
    if isinstance(d, list):
        names = [x.get("name", "") for x in d if isinstance(x, dict) and "publisher" not in (x.get("role") or "")]
        return ", ".join(n for n in names if n) or (d[0].get("name", "") if d and isinstance(d[0], dict) else "")
    if isinstance(d, dict):
        return d.get("name", "")
    return str(d or "")


def main():
    first = get(API.format(1))
    pages = first["page_total"]
    games = []
    for page in range(1, pages + 1):
        data = first if page == 1 else get(API.format(page))
        for e in data["entries"]:
            system = SYSTEMS.get(e.get("platform"))
            lic = e.get("gameLicense")
            if not system or e.get("typetag") != "game" or not lic or e["slug"] in EXCLUDE:
                continue
            files = [f for f in e.get("files", []) if f.get("playable") and f["filename"].lower().endswith(ROM_EXT)]
            if not files:
                continue
            rom = next((f for f in files if f.get("default")), files[0])
            base = e["basepath"]
            shots = e.get("screenshots") or []
            games.append({
                "id": e["slug"],
                "title": e["title"].strip(),
                "system": system,
                "developer": developer(e.get("developer")),
                "year": (rom.get("date") or e.get("date") or "")[:4],
                "license": lic,
                "assetLicense": e.get("assetLicense"),
                "description": (e.get("description") or "").strip()[:400],
                "tags": [t for t in e.get("tags", []) if t != "open-source"][:5],
                "file": rom["filename"],
                "url": STATIC.format(base=base, slug=e["slug"], file=rom["filename"]),
                "screenshot": STATIC.format(base=base, slug=e["slug"], file=shots[0]) if shots else None,
                "page": f"https://hh.gbdev.io/game/{e['slug']}",
                "source": e.get("repository"),
            })
        print(f"page {page}/{pages}: {len(games)} games", file=sys.stderr)
        time.sleep(0.2)
    seen = set()
    unique = []
    for g in games + CURATED:
        key = (g["title"].lower(), g["system"])
        if key not in seen and g["url"] not in seen:
            seen.update([key, g["url"]])
            unique.append(g)
    games = sorted(unique, key=lambda g: g["title"].lower())
    if "--check" in sys.argv:
        bad = []
        for g in games:
            try:
                req = urllib.request.Request(g["url"], method="HEAD", headers={"User-Agent": "RomRunner catalog"})
                with urllib.request.urlopen(req, timeout=30) as r:
                    if r.status != 200:
                        bad.append(g["id"])
            except Exception:  # noqa: BLE001
                bad.append(g["id"])
        if bad:
            print("unreachable:", ", ".join(bad), file=sys.stderr)
            games = [g for g in games if g["id"] not in bad]
    OUT.parent.mkdir(parents=True, exist_ok=True)
    catalog = {
        "source": "Homebrew Hub (hh.gbdev.io)",
        "generated": time.strftime("%Y-%m-%d"),
        "games": games,
    }
    OUT.write_text(json.dumps(catalog, indent=1, ensure_ascii=False) + "\n")
    print(f"wrote {OUT} with {len(games)} games", file=sys.stderr)


if __name__ == "__main__":
    main()

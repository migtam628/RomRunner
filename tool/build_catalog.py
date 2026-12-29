#!/usr/bin/env python3
"""Builds app/assets/catalog/homebrew.json, the Free Games catalog.

Every game in it is one its authors allow anyone to share: it states an
open license (GPL, MIT, zlib, BSD, Creative Commons, public domain ...).
Files are downloaded by the app straight from where the authors publish
them. Sources:

  * Homebrew Hub (https://hh.gbdev.io), the gbdev community archive:
    games with a license in their entry, or whose source repository on
    GitHub carries an open license.
  * GitHub: repositories tagged as homebrew for a system (topics like
    nes-homebrew, gba-homebrew, sgdk) with an open license and a ROM in
    their latest release.
  * A few hand-picked games (CURATED).

Fan games and remakes built on someone else's characters or games are
left out by name (IP_WORDS) and by id (EXCLUDE), whatever their code
license says.

    GITHUB_TOKEN=... python3 tool/build_catalog.py           # writes the catalog
    GITHUB_TOKEN=... python3 tool/build_catalog.py --check   # also HEAD-checks every file
"""
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "app/assets/catalog/homebrew.json"
TOKEN = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")

# Licenses that allow redistribution (SPDX ids as GitHub and Homebrew Hub report them).
OPEN = {
    "MIT", "MIT-0", "ISC", "0BSD", "BSD-2-Clause", "BSD-3-Clause", "Zlib", "Apache-2.0", "MPL-2.0", "BSL-1.0",
    "Unlicense", "WTFPL", "CC0-1.0", "CC-BY-4.0", "CC-BY-SA-4.0", "CC-BY-3.0", "CC-BY-SA-3.0", "CC-BY-NC-4.0",
    "CC-BY-NC-SA-4.0", "FSFAP", "GPL-2.0", "GPL-2.0-only", "GPL-2.0-or-later", "GPL-3.0", "GPL-3.0-only",
    "GPL-3.0-or-later", "LGPL-2.1", "LGPL-3.0", "AGPL-3.0", "EUPL-1.2", "Artistic-2.0",
}

# File extension → RomRunner system (only systems it plays itself).
EXT = {
    "nes": "nes", "gb": "gb", "gbc": "gb", "gba": "gba", "nds": "nds", "sfc": "snes", "smc": "snes",
    "md": "genesis", "gen": "genesis", "sms": "genesis", "gg": "genesis", "32x": "s32x", "pce": "pce",
    "a26": "a2600", "a78": "a7800", "lnx": "lynx", "ws": "ws", "wsc": "ws", "ngp": "ngp", "ngc": "ngp",
    "vb": "vb",
}
# Extensions that only mean a ROM for one topic's system.
AMBIGUOUS = {"bin": {"genesis", "a2600"}}

# Titles or descriptions naming these are fan works on someone else's IP.
IP_WORDS = re.compile(
    r"\b(mario|luigi|zelda|link's|pok[eé]mon|pikachu|sonic|tails|knuckles|tetris|pac-?man|metroid|samus|kirby|"
    r"mega ?man|rockman|donkey kong|castlevania|final fantasy|dragon quest|street fighter|mortal kombat|"
    r"star wars|star trek|marvel|batman|spider-?man|disney|mickey|minecraft|among us|undertale|flappy bird|"
    r"doom|wolfenstein|bomberman|frogger|space invaders|galaga|arkanoid|breakout clone|2048|trogdor|"
    r"homestar|simpsons|teenage mutant|tmnt|contra|ninja gaiden|bubble bobble|lemmings|sokoban|asteroids|myst|"
    r"blockdude|block dude|syobon|pong|\w*tris|tetromino\w*)\b|mario|2048",
    re.I,
)

# Repos under homebrew topics are often tools, tests or libraries; those
# aren't games. Names or descriptions with these words are skipped unless
# the repo is clearly a game.
NOT_GAME = re.compile(
    r"\b(test|tests|bench|benchmark|driver|emulator|interpreter|chip-?8|manager|shell|player|office|sync|ci|"
    r"example|examples|demo|demos|library|lib|sdk|engine|template|tool|tools|utility|utilities|passthrough|"
    r"firmware|menu|launcher|radar|forge|decompress|editor|tracker|loader|bootloader|flasher|photo|password|"
    r"backup|dumper|music|sound|audio|font|toolkit|framework|starter|boilerplate|tutorial|flag)\b",
    re.I,
)
GAME_HINT = re.compile(r"\b(game|games|platformer|puzzle|shooter|shmup|rpg|arcade|adventure|racing|roguelike|"
                       r"action|jam|homebrew game|strategy|sim|simulation|runner|card)\b", re.I)
EXCLUDE = {"jeremyelkayam_trogba", "gbatris"}

# GitHub topics per system. A repo only counts with a ROM in its latest release.
TOPICS = {
    "gb": ["gameboy-homebrew", "game-boy-homebrew", "gb-homebrew", "gbdk", "gb-studio", "gbstudio", "gameboy-game"],
    "gba": ["gba-homebrew", "gameboy-advance-homebrew", "gba-game", "butano"],
    "nes": ["nes-homebrew", "nesdev", "famicom-homebrew", "nes-game"],
    "snes": ["snes-homebrew", "snesdev", "snes-game"],
    "genesis": ["megadrive-homebrew", "sega-genesis-homebrew", "genesis-homebrew", "sgdk", "megadrive-game",
                "mastersystem-homebrew", "sms-homebrew", "gamegear-homebrew"],
    "pce": ["pcengine-homebrew", "pc-engine-homebrew", "turbografx-16"],
    "a2600": ["atari2600-homebrew", "atari-2600-homebrew", "atari2600-game", "batari-basic"],
    "nds": ["nds-homebrew", "nintendo-ds-homebrew"],
    "lynx": ["atari-lynx"],
}

CURATED = [
    {
        "id": "ucity", "title": "\u00b5City", "system": "gb", "developer": "Antonio Ni\u00f1o D\u00edaz", "year": "2018",
        "license": "GPL-3.0-or-later", "assetLicense": "CC-BY-SA-4.0",
        "description": "A city-building game for the Game Boy Color: zone land, build roads and power, and keep your citizens happy through disasters.",
        "tags": ["simulation", "strategy"], "file": "ucity.gbc",
        "url": "https://github.com/AntonioND/ucity/releases/download/v1.3/ucity.gbc", "screenshot": None,
        "page": "https://github.com/AntonioND/ucity", "source": "https://github.com/AntonioND/ucity",
        "from": "GitHub",
    },
]


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def fetch(url, accept="application/json", github=False):
    headers = {"User-Agent": "RomRunner catalog", "Accept": accept}
    if github and TOKEN:
        headers["Authorization"] = f"Bearer {TOKEN}"
    for attempt in range(5):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=60) as r:
                body = r.read()
                return json.loads(body) if accept.endswith("json") else body.decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            if e.code in (403, 429) and github:  # rate limit: wait for the reset
                reset = int(e.headers.get("x-ratelimit-reset", time.time() + 30))
                wait = max(5, min(120, reset - time.time() + 2))
                log(f"rate limited, waiting {wait:.0f}s")
                time.sleep(wait)
                continue
            if attempt == 4:
                raise
        except Exception:  # noqa: BLE001 - retry network hiccups
            if attempt == 4:
                raise
        time.sleep(2 + attempt * 2)
    return None


def gh(path):
    return fetch(f"https://api.github.com/{path}", accept="application/vnd.github+json", github=True)


def is_fan_work(*texts):
    return any(t and IP_WORDS.search(t) for t in texts)


def clean_title(name):
    t = re.sub(r"[-_]+", " ", name).strip()
    # Drop a trailing system or port tag: "Roborun nes", "Znax embedded".
    t = re.sub(r"\s+(gb|gbc|gba|nes|snes|md|ds|nds|sms|embedded|port|rom)$", "", t, flags=re.I).strip()
    return t[:1].upper() + t[1:] if t else name


def looks_like_game(name, description, topics):
    text = f"{name} {description or ''}"
    if NOT_GAME.search(re.sub(r"[-_]", " ", name)) or re.search(r"\b(studio|proposal)\b|engine", name, re.I):
        return False  # the name itself says tool / test / engine
    if NOT_GAME.search(text) and not re.search(r"\bgame\b", description or "", re.I):
        return False
    return bool(GAME_HINT.search(text) or GAME_HINT.search(" ".join(topics or [])))


# ---------------------------------------------------------------- GitHub

_repo_cache = {}


def repo_info(full):
    if full not in _repo_cache:
        _repo_cache[full] = gh(f"repos/{full}") or {}
    return _repo_cache[full]


def github_repo_from_url(url):
    m = re.match(r"https?://github\.com/([\w.-]+)/([\w.-]+?)(?:\.git)?/?(?:$|[#?/])", url or "")
    return f"{m.group(1)}/{m.group(2)}" if m else None


def readme_image(full, branch):
    """First image in the README, as an absolute URL, or None."""
    text = fetch(f"https://api.github.com/repos/{full}/readme", accept="application/vnd.github.raw", github=True)
    if not isinstance(text, str):
        return None
    for m in re.finditer(r"!\[[^\]]*\]\(\s*<?([^)\s>]+)|<img[^>]+src=[\"']([^\"']+)", text):
        src = (m.group(1) or m.group(2)).strip()
        if re.search(r"(shields\.io|badge|travis-ci|github\.com/.+/workflows|codecov|actions/workflows)", src, re.I):
            continue
        if not re.search(r"\.(png|gif|jpe?g|webp)(\?|$)", src, re.I):
            continue
        if src.startswith("//"):
            return "https:" + src
        if src.startswith("http"):
            return src.replace("github.com/" + full + "/blob/", "raw.githubusercontent.com/" + full + "/")
        return f"https://raw.githubusercontent.com/{full}/{branch}/{src.lstrip('./')}"
    return None


def release_rom(full, systems):
    """(asset, system, release) for the ROM in the latest release."""
    rel = gh(f"repos/{full}/releases/latest")
    if not rel:
        return None
    best = None
    for a in rel.get("assets", []):
        name = a["name"]
        ext = name.rsplit(".", 1)[-1].lower() if "." in name else ""
        system = EXT.get(ext)
        if system is None and ext in AMBIGUOUS:
            hits = AMBIGUOUS[ext] & set(systems)
            system = next(iter(hits), None) if len(hits) == 1 else None
        if system and (not systems or system in systems):
            # Prefer a colour / main build over debug or "_dmg" variants.
            score = 0 if re.search(r"debug|test|dmg|_nocgb", name, re.I) else 1
            if best is None or score > best[0]:
                best = (score, a, system)
    return (best[1], best[2], rel) if best else None


def github_entry(full, systems, from_label="GitHub", extra=None):
    info = repo_info(full)
    if not info or info.get("fork") or info.get("private"):
        return None
    lic = (info.get("license") or {}).get("spdx_id")
    if lic not in OPEN:
        return None
    if is_fan_work(info.get("name"), info.get("description")):
        return None
    if not looks_like_game(info.get("name", ""), info.get("description"), info.get("topics")):
        return None
    found = release_rom(full, systems)
    if not found:
        return None
    asset, system, rel = found
    title = (extra or {}).get("title") or clean_title(info["name"])
    if is_fan_work(title):
        return None
    entry = {
        "id": "gh-" + full.replace("/", "-").lower(),
        "title": title,
        "system": system,
        "developer": info["owner"]["login"],
        "year": (rel.get("published_at") or "")[:4],
        "license": lic,
        "assetLicense": None,
        "description": (info.get("description") or "").strip()[:400],
        "tags": [t for t in info.get("topics", []) if "homebrew" not in t and t not in ("gbdk", "sgdk", "nesdev")][:5],
        "file": asset["name"],
        "url": asset["browser_download_url"],
        "size": asset.get("size"),
        "screenshot": readme_image(full, info.get("default_branch", "main")),
        "page": info["html_url"],
        "source": info["html_url"],
        "stars": info.get("stargazers_count", 0),
        "from": from_label,
    }
    if extra:
        entry.update({k: v for k, v in extra.items() if v})
    return entry


def source_github():
    if not TOKEN:
        log("GitHub: no GITHUB_TOKEN, skipped")
        return []
    games, seen = [], set()
    for system, topics in TOPICS.items():
        for topic in topics:
            q = urllib.parse.quote(f"topic:{topic} fork:false")
            res = gh(f"search/repositories?q={q}&sort=stars&order=desc&per_page=100") or {}
            items = res.get("items", [])
            log(f"GitHub topic {topic}: {len(items)} repos")
            for item in items:
                full = item["full_name"]
                if full in seen:
                    continue
                seen.add(full)
                if (item.get("license") or {}).get("spdx_id") not in OPEN:
                    continue
                _repo_cache[full] = item
                try:
                    e = github_entry(full, {system})
                except Exception as ex:  # noqa: BLE001
                    log(f"  {full}: {ex}")
                    continue
                if e:
                    games.append(e)
                    log(f"  + {e['title']} ({e['system']}, {e['license']})")
            time.sleep(2)  # search API: 30 requests a minute
    return games


# --------------------------------------------------------- Homebrew Hub

HH_API = "https://hh3.gbdev.io/api/search?page={}"
HH_STATIC = "https://hh3.gbdev.io/static/{base}/entries/{slug}/{file}"
HH_SYSTEMS = {"GB": "gb", "GBC": "gb", "GBA": "gba", "NES": "nes"}


def hh_developer(d):
    if isinstance(d, list):
        names = [x.get("name", "") for x in d if isinstance(x, dict) and "publisher" not in (x.get("role") or "")]
        return ", ".join(n for n in names if n) or (d[0].get("name", "") if d and isinstance(d[0], dict) else "")
    if isinstance(d, dict):
        return d.get("name", "")
    return str(d or "")


def source_homebrew_hub():
    first = fetch(HH_API.format(1))
    pages = first["page_total"]
    games = []
    for page in range(1, pages + 1):
        data = first if page == 1 else fetch(HH_API.format(page))
        for e in data["entries"]:
            system = HH_SYSTEMS.get(e.get("platform"))
            if not system or e.get("typetag") != "game" or e["slug"] in EXCLUDE:
                continue
            if is_fan_work(e.get("title"), e.get("description")):
                continue
            lic = e.get("gameLicense")
            repo = github_repo_from_url(e.get("repository"))
            if lic not in OPEN and repo and TOKEN:
                # No license in the entry, but its source repo may have one.
                lic = (repo_info(repo).get("license") or {}).get("spdx_id")
            if lic not in OPEN:
                continue
            exts = tuple("." + x for x, s in EXT.items() if s == system)
            files = [f for f in e.get("files", []) if f.get("playable") and f["filename"].lower().endswith(exts)]
            if not files:
                continue
            rom = next((f for f in files if f.get("default")), files[0])
            base = e["basepath"]
            shots = e.get("screenshots") or []
            games.append({
                "id": e["slug"],
                "title": e["title"].strip(),
                "system": system,
                "developer": hh_developer(e.get("developer")),
                "year": (rom.get("date") or e.get("date") or "")[:4],
                "license": lic,
                "assetLicense": e.get("assetLicense"),
                "description": (e.get("description") or "").strip()[:400],
                "tags": [t for t in e.get("tags", []) if t != "open-source"][:5],
                "file": rom["filename"],
                "url": HH_STATIC.format(base=base, slug=e["slug"], file=rom["filename"]),
                "screenshot": HH_STATIC.format(base=base, slug=e["slug"], file=shots[0]) if shots else None,
                "page": f"https://hh.gbdev.io/game/{e['slug']}",
                "source": e.get("repository"),
                "from": "Homebrew Hub",
            })
        if page % 20 == 0 or page == pages:
            log(f"Homebrew Hub page {page}/{pages}: {len(games)} games")
        time.sleep(0.2)
    return games


# ------------------------------------------------------------------ main

def reachable(url):
    try:
        req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "RomRunner catalog"})
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status == 200
    except Exception:  # noqa: BLE001
        return False


def main():
    games = []
    for name, src in [("Homebrew Hub", source_homebrew_hub), ("GitHub", source_github)]:
        try:
            got = src()
            log(f"{name}: {len(got)} games")
            games += got
        except Exception as ex:  # noqa: BLE001 - one source down shouldn't empty the catalog
            log(f"{name} failed: {ex}")
    games += CURATED

    # One entry per game: the same file, or the same title on the same system.
    seen, unique = set(), []
    for g in games:
        key = (re.sub(r"\W+", "", g["title"].lower()), g["system"])
        if key in seen or g["url"] in seen:
            continue
        seen.update([key, g["url"]])
        unique.append(g)
    games = sorted(unique, key=lambda g: g["title"].lower())

    if "--check" in sys.argv:
        bad = [g["id"] for g in games if not reachable(g["url"])]
        if bad:
            log("unreachable, dropped:", ", ".join(bad))
        games = [g for g in games if g["id"] not in bad]

    old = []
    if OUT.exists():
        try:
            old = json.loads(OUT.read_text())["games"]
        except Exception:  # noqa: BLE001
            pass
    if len(games) < len(old) // 2:
        log(f"Only {len(games)} games (was {len(old)}): a source is probably down; keeping the old catalog.")
        sys.exit(1)

    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps({
        "sources": ["Homebrew Hub (hh.gbdev.io)", "GitHub (open-source homebrew)"],
        "generated": time.strftime("%Y-%m-%d"),
        "games": games,
    }, indent=1, ensure_ascii=False) + "\n")
    by = {}
    for g in games:
        by[g["system"]] = by.get(g["system"], 0) + 1
    log(f"wrote {OUT}: {len(games)} games {by}")


if __name__ == "__main__":
    main()

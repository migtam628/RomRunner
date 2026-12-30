#!/usr/bin/env python3
"""Writes server/systems.json from the app's system list, so RomRunner Server
sorts games exactly like the app does.

    python3 tool/gen_server_systems.py
"""
import json
import re
from pathlib import Path

root = Path(__file__).resolve().parent.parent
console = (root / "app/lib/models/console.dart").read_text()
covers = (root / "app/lib/services/cover_names.dart").read_text()


def strings(s):
    return re.findall(r"'([^']*)'", s or "")


thumbs = {}
for m in re.finditer(r"Console\.(\w+) => (.*?)(?=\n    Console\.|\n  \};)", covers, re.S):
    thumbs[m.group(1)] = list(dict.fromkeys(strings(m.group(2))))

systems = []
for m in re.finditer(r"\n  (\w+)\(\n(.*?)\n  \)[,;]", console, re.S):
    sid, body = m.group(1), m.group(2)

    def field(name):
        f = re.search(rf"\b{name}:\s*(\[[^\]]*\]|'[^']*'|\w+|Color\(0x\w+\))", body)
        return f.group(1) if f else None

    color = re.search(r"Color\(0xFF(\w{6})\)", body)
    systems.append({
        "id": sid,
        "name": strings(field("name"))[0],
        "fullName": strings(field("fullName"))[0],
        "color": "#" + (color.group(1) if color else "888888"),
        "ext": strings(field("extensions")),
        "also": strings(field("also")),
        "hints": strings(field("hints")),
        "builtIn": bool(strings(field("core"))),
        "thumbs": [t for t in thumbs.get(sid, []) if " - " in t],
    })

out = root / "server/systems.json"
out.write_text(json.dumps(systems, indent=1) + "\n")
print(f"wrote {out}: {len(systems)} systems")

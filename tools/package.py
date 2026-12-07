#!/usr/bin/env python3
"""Build the mod zip that BeamNG loads.

Usage (from anywhere):
    python3 tools/package.py            # writes dist/pog_<version>.zip
    python3 tools/package.py --check    # only validate the layout

BeamNG expects its known top-level folders (lua, scripts, ui, ...) at the root
of the zip, never a wrapper folder, so this script zips the *contents* of mod/.
Install by copying the zip into the "mods" folder of your BeamNG user folder.
"""

from __future__ import annotations

import argparse
import sys
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
MOD_DIR = REPO / "mod"
DIST_DIR = REPO / "dist"

# Top-level folders BeamNG recognises in a mod zip (documentation.beamng.com,
# "Correctly packing mods"). Anything else at the root is a packing mistake.
ALLOWED_TOP_LEVEL = {
    "vehicles", "levels", "art", "assets", "lua", "scripts", "ui",
    "gameplay", "settings", "trackEditor", "vehicleGroups",
}
IGNORED_NAMES = {".DS_Store", "Thumbs.db"}


def collect_files() -> list[Path]:
    files = []
    for path in sorted(MOD_DIR.rglob("*")):
        if path.is_file() and path.name not in IGNORED_NAMES:
            files.append(path)
    return files


def validate(files: list[Path]) -> list[str]:
    problems = []
    if not files:
        problems.append("mod/ is empty")
    for path in files:
        rel = path.relative_to(MOD_DIR)
        top = rel.parts[0]
        if len(rel.parts) == 1:
            problems.append(f"loose file at zip root: {rel}")
        elif top not in ALLOWED_TOP_LEVEL:
            problems.append(f"unknown top-level folder '{top}' ({rel})")
    if not (MOD_DIR / "scripts" / "pog" / "modScript.lua").is_file():
        problems.append("missing scripts/pog/modScript.lua (nothing would load)")
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="validate only, do not write a zip")
    args = parser.parse_args()

    files = collect_files()
    problems = validate(files)
    if problems:
        for problem in problems:
            print(f"error: {problem}", file=sys.stderr)
        return 1
    if args.check:
        print(f"ok: {len(files)} files")
        return 0

    version = (REPO / "VERSION").read_text(encoding="utf-8").strip()
    DIST_DIR.mkdir(exist_ok=True)
    out = DIST_DIR / f"pog_{version}.zip"
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for path in files:
            # Forward slashes and no wrapper folder, as BeamNG expects.
            zf.write(path, path.relative_to(MOD_DIR).as_posix())
    print(f"wrote {out.relative_to(REPO)} ({len(files)} files)")
    return 0


if __name__ == "__main__":
    sys.exit(main())

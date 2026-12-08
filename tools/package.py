#!/usr/bin/env python3
"""Build the mod zip that BeamNG loads.

Usage (from anywhere):
    python3 tools/package.py            # writes dist/pog_<version>.zip (the mod)
    python3 tools/package.py --dev      # writes dist/pog_dev_<version>.zip (developer spikes, optional)
    python3 tools/package.py --check    # only validate the layout of both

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
# Developer tools (Milestone 0 spikes, perf run). Mounted next to the mod only when needed.
DEV_DIR = REPO / "devmod"
DIST_DIR = REPO / "dist"

# Top-level folders BeamNG recognises in a mod zip (documentation.beamng.com,
# "Correctly packing mods"). Anything else at the root is a packing mistake.
ALLOWED_TOP_LEVEL = {
    "vehicles", "levels", "art", "assets", "lua", "scripts", "ui",
    "gameplay", "settings", "trackEditor", "vehicleGroups",
}
IGNORED_NAMES = {".DS_Store", "Thumbs.db"}


def collect_files(root: Path) -> list[Path]:
    files = []
    for path in sorted(root.rglob("*")):
        if path.is_file() and path.name not in IGNORED_NAMES:
            files.append(path)
    return files


def validate(root: Path, files: list[Path], mod_script: str) -> list[str]:
    problems = []
    if not files:
        problems.append(f"{root.name}/ is empty")
    for path in files:
        rel = path.relative_to(root)
        top = rel.parts[0]
        if len(rel.parts) == 1:
            problems.append(f"loose file at zip root: {rel}")
        elif top not in ALLOWED_TOP_LEVEL:
            problems.append(f"unknown top-level folder '{top}' ({rel})")
    if not (root / mod_script).is_file():
        problems.append(f"missing {root.name}/{mod_script} (nothing would load)")
    return problems


def shared_paths(mod_files: list[Path], dev_files: list[Path]) -> list[str]:
    """Both zips mount into one file system in game, so no path may exist in both."""
    in_mod = {path.relative_to(MOD_DIR).as_posix() for path in mod_files}
    return sorted(in_mod & {path.relative_to(DEV_DIR).as_posix() for path in dev_files})


def write_zip(root: Path, files: list[Path], name: str) -> None:
    DIST_DIR.mkdir(exist_ok=True)
    out = DIST_DIR / name
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for path in files:
            # Forward slashes and no wrapper folder, as BeamNG expects.
            zf.write(path, path.relative_to(root).as_posix())
    print(f"wrote {out.relative_to(REPO)} ({len(files)} files)")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="validate only, do not write a zip")
    parser.add_argument("--dev", action="store_true", help="build the developer tools zip instead of the mod")
    args = parser.parse_args()

    mod_files = collect_files(MOD_DIR)
    dev_files = collect_files(DEV_DIR)
    problems = validate(MOD_DIR, mod_files, "scripts/pog/modScript.lua")
    problems += validate(DEV_DIR, dev_files, "scripts/pog_dev/modScript.lua")
    problems += [f"file in both mod/ and devmod/: {rel}" for rel in shared_paths(mod_files, dev_files)]
    if problems:
        for problem in problems:
            print(f"error: {problem}", file=sys.stderr)
        return 1
    if args.check:
        print(f"ok: {len(mod_files)} mod files, {len(dev_files)} developer files")
        return 0

    version = (REPO / "VERSION").read_text(encoding="utf-8").strip()
    if args.dev:
        write_zip(DEV_DIR, dev_files, f"pog_dev_{version}.zip")
    else:
        write_zip(MOD_DIR, mod_files, f"pog_{version}.zip")
    return 0


if __name__ == "__main__":
    sys.exit(main())

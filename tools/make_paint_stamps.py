#!/usr/bin/env python3
"""Generate the bullet-hole stamp textures for painted-in car holes (RGBA / grey PNG, 128x128).

Usage: python3 tools/make_paint_stamps.py devmod/art/pog_dev/paint     (needs numpy + Pillow)

A stamp is baked into a car's own paint texture by the game's livery engine (DecalProjection),
where one texel is about 2 mm, so only the big shapes matter: a dark punched hole, a bright
bare-metal lip around it and an irregular patch of chipped paint. One stamp square stands for
STAMP_MM millimetres on the car; the hole is HOLE_MM across (a 9 mm round).

Files written:
  punch_<n>.png        colour + alpha, the whole mark (n = 1..3, different chip shapes)
  punch_metal.png      metallic map for punch_1 (lip and chips are metal, the hole is not)
  punch_rough.png      roughness map for punch_1 (lip smooth, hole matt)
  lip_1.png, core.png  the same mark split in two (bare metal + chips, then the dark hole)
  marker.png           a ring with a notch at the top, to read size and rotation in a screenshot
"""
import os
import sys

import numpy as np
from PIL import Image

N = 128
STAMP_MM = 40.0
HOLE_MM = 9.0
LIP_MM = 14.5            # outer diameter of the bare-metal lip
CHIP_MEAN_MM = 21.0      # mean diameter of the chipped-paint patch
CHIP_VAR_MM = 7.0        # how far the chip edge wanders in and out

HOLE_RGB = 0.025
LIP_RGB = 0.80
PRIMER_RGB = 0.52

yy, xx = np.mgrid[0:N, 0:N].astype(np.float32)
c = (N - 1) / 2
dx, dy = xx - c, yy - c
R = np.sqrt(dx * dx + dy * dy) / (N / 2)        # 0 centre .. 1 edge of the square
ANG = np.arctan2(dy, dx)
PX = 1.0 / (N / 2)                              # one pixel in R units


def frac(mm):
    """Radius in R units of a feature that is `mm` millimetres across."""
    return (mm / 2.0) / (STAMP_MM / 2.0)


def edge(radius, at):
    """1 inside `at`, 0 outside, one pixel of anti-aliasing."""
    return np.clip((at - radius) / PX + 0.5, 0, 1)


def angular(seed, terms, amp):
    rng = np.random.default_rng(seed)
    out = np.zeros_like(ANG)
    for i in range(1, terms):
        out += rng.normal(0, amp / i ** 0.6) * np.cos(i * ANG + rng.uniform(0, 2 * np.pi))
    return out


def speckle(seed, cell):
    rng = np.random.default_rng(seed)
    g = rng.random((N // cell + 1, N // cell + 1)).astype(np.float32)
    img = Image.fromarray((g * 255).astype(np.uint8)).resize((N, N), Image.BILINEAR)
    return np.asarray(img, np.float32) / 255


def masks(seed):
    hole = edge(R, frac(HOLE_MM))
    lip = edge(R, frac(LIP_MM)) * (1 - hole)
    chip_r = frac(CHIP_MEAN_MM) + angular(seed, 14, frac(CHIP_VAR_MM) * 0.5)
    chip_r = np.clip(chip_r, frac(LIP_MM) + PX, 0.92)
    chip = edge(R, chip_r) * (1 - hole) * (1 - lip)
    return hole, lip, chip


def save_rgba(out, name, rgb, alpha):
    img = np.dstack([np.clip(rgb, 0, 1)] * 3 + [np.clip(alpha, 0, 1)])
    Image.fromarray((img * 255).astype(np.uint8), "RGBA").save(os.path.join(out, name), optimize=True)


def save_grey(out, name, grey):
    Image.fromarray((np.clip(grey, 0, 1) * 255).astype(np.uint8), "L").convert("RGB").save(
        os.path.join(out, name), optimize=True)


def lip_shade(seed):
    """Bare metal: bright, with a darker rolled-in inner edge and a highlight on one side."""
    inner = np.clip((R - frac(HOLE_MM)) / (frac(LIP_MM) - frac(HOLE_MM)), 0, 1)
    shade = LIP_RGB * (0.55 + 0.45 * np.sqrt(inner))
    shade += 0.12 * np.cos(ANG - 2.2)
    shade += 0.08 * (speckle(seed + 7, 4) - 0.5)
    return shade


def chip_shade(seed):
    """Chipped paint: primer grey with flecks of bare metal."""
    flecks = speckle(seed + 3, 6)
    return PRIMER_RGB + (LIP_RGB - PRIMER_RGB) * np.clip((flecks - 0.55) * 4, 0, 1)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "devmod/art/pog_dev/paint"
    os.makedirs(out, exist_ok=True)
    for n, seed in enumerate((11, 23, 37), start=1):
        hole, lip, chip = masks(seed)
        rgb = hole * HOLE_RGB + lip * lip_shade(seed) + chip * chip_shade(seed)
        alpha = np.clip(hole + lip + chip, 0, 1)
        save_rgba(out, f"punch_{n}.png", rgb, alpha)
        if n == 1:
            save_grey(out, "punch_metal.png", lip * 1.0 + chip * 0.7)
            save_grey(out, "punch_rough.png", hole * 1.0 + lip * 0.32 + chip * 0.55 + (1 - alpha) * 0.5)
            save_rgba(out, "lip_1.png", lip_shade(seed) * (lip + hole) + chip * chip_shade(seed),
                      np.clip(hole + lip + chip, 0, 1))
            save_rgba(out, "core.png", np.full_like(R, HOLE_RGB), hole)
    ring = edge(R, 0.9) * (1 - edge(R, 0.72))
    notch = ((np.abs(dx) < N * 0.06) & (dy < 0) & (R < 0.9)).astype(np.float32)   # image top
    dot = edge(R, 0.08)
    save_rgba(out, "marker.png", np.full_like(R, 0.95), np.clip(ring + notch + dot, 0, 1))
    print(f"wrote stamps to {out}")


if __name__ == "__main__":
    main()

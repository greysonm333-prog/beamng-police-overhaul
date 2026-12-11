#!/usr/bin/env python3
"""Generate the POG item meshes (Collada) and their materials.

Usage (from anywhere):
    python3 tools/make_pog_meshes.py

Writes mod/vehicles/common/pog/pog_items.dae and mod/vehicles/common/pog/main.materials.json.
The meshes are simple low-poly shapes built from boxes and cylinders, authored in jbeam vehicle
space (metres, +Z up, +Y towards the rear of the car, -Y forward). Each mesh is one named node,
which is the name a jbeam flexbody row uses.

Gap camera (pog_parts_mount places them): the knuckle on top of the suction mount is the origin.
    pog_gapcam_mount  three suction cups (a pair and one 0.3 m ahead on the roof), arms and the knuckle
    pog_gapcam_pole   a 1 m pole along +Y (scaled to the chosen length by the flexbody scale)
    pog_gapcam_head   the 360 camera: upright body with a lens on the front and back

Plate images (pog_lib/plate_design uses them): mod/vehicles/common/licenseplates/pog/pog_star_<colour>.png and\npog_texas_<colour>.png (white, grey, yellow).
"""

from __future__ import annotations

import json
import math
import random
import struct
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from pog_mesh_lib import (  # noqa: E402  (tools/ is not a package)
    Mesh, add, box, cross, dome, lathe, norm, rounded_box, sphere, sub, tube,
)

REPO = Path(__file__).resolve().parent.parent
OUT_DIR = REPO / "mod" / "vehicles" / "common" / "pog"
DAE = OUT_DIR / "pog_items.dae"
MATERIALS = OUT_DIR / "main.materials.json"
PLATE_DIR = REPO / "mod" / "vehicles" / "common" / "licenseplates" / "pog"
# Lone Star plate images; sizes and colours must match pog_lib/plate_design (STAR_SIZE, TEXAS_SIZE, IMAGE_COLOURS).
STAR_W, STAR_H = 150, 228
STAR_CENTRE = (0.36, 0.53)  # fraction of the image; left of centre so the field edge cuts the star
STAR_RADIUS = 0.5  # of the image height
STAR_TILT_DEG = -10
TEXAS_PX = 64
PLATE_COLOURS = {"white": "#f2f2f2", "grey": "#3a3a3d", "yellow": "#f2c230"}
TEXAS_OUTLINE = [  # x right, y down, 0..1
    (0.33, 0.00), (0.55, 0.00), (0.55, 0.30), (0.62, 0.33), (0.75, 0.36), (0.88, 0.36), (0.96, 0.40),
    (0.96, 0.62), (1.00, 0.70), (0.93, 0.76), (0.82, 0.84), (0.72, 0.92), (0.66, 1.00), (0.58, 0.96),
    (0.54, 0.86), (0.46, 0.76), (0.40, 0.66), (0.32, 0.60), (0.24, 0.63), (0.16, 0.52), (0.08, 0.42),
    (0.00, 0.33), (0.33, 0.33),
]

SEGMENTS = 14  # cylinder sides

# name -> (base colour RGBA, roughness, metallic)
MATERIAL_DEFS = {
    "pog_black_plastic": ((0.035, 0.035, 0.037, 1.0), 0.5, 0.0),
    "pog_carbon": ((0.04, 0.04, 0.045, 1.0), 0.5, 0.0),
    "pog_rubber": ((0.02, 0.02, 0.02, 1.0), 0.75, 0.0),
    "pog_lens": ((0.02, 0.03, 0.05, 1.0), 0.05, 0.6),
    "pog_metal": ((0.55, 0.55, 0.57, 1.0), 0.3, 1.0),
    "pog_screen": ((0.02, 0.06, 0.16, 1.0), 0.08, 0.1),
    "pog_button": ((0.07, 0.07, 0.075, 1.0), 0.6, 0.0),
}

# Surface detail (2026-12-10, Greyson asked for vanilla-like quality): generated tileable textures and the extra
# material keys, all key names as used by vanilla 0.40.6 vehicle materials (Barstow main.materials.json).
# tile = metres of surface per texture repeat (box-projected UVs); the pole uses cylindrical UVs instead.
SURFACES = {
    "pog_carbon": {"tile": 0.04, "baseColorMap": "pog_carbon_b.color.png", "normalMap": "pog_carbon_n.normal.png",
                   "clearCoatFactor": 1, "clearCoatRoughnessFactor": 0.04},
    "pog_rubber": {"tile": 0.03, "normalMap": "pog_grain_n.normal.png"},
    "pog_black_plastic": {"tile": 0.04, "normalMap": "pog_grain_n.normal.png"},
    "pog_button": {"tile": 0.03, "normalMap": "pog_grain_n.normal.png"},
    "pog_metal": {"tile": 0.03, "normalMap": "pog_brushed_n.normal.png"},
    "pog_lens": {"tile": 0.05, "clearCoatFactor": 1, "clearCoatRoughnessFactor": 0.02},
}
TEXTURE_PX = 256
POLE_U_REPEAT = 2  # carbon texture repeats around the pole (2.5 cm diameter: 2.5 mm tows)
POLE_DEFAULT_LENGTH = 1.6  # m; the pole mesh is 1 m, scaled to length in game, so V is set for the default
                           # length (the weave stretches by length/1.6: 0.4-1.6x over the slider range)

def cylinder(mesh: Mesh, material: str, a, b, radius, caps=True, cap_material=None, segments=SEGMENTS):
    """Smooth round bar (kept for callers of the old helper; cap_material is ignored)."""
    tube(mesh, material, a, b, radius, segments, caps)


def suction_cup(mesh: Mesh, base, lever_dir=(1.0, 0.0, 0.0)):
    """Rubber suction cup with its plastic hub and lock lever, standing on `base` (cup face down)."""
    lathe(mesh, "pog_rubber", base, (0.0, 0.0, 1.0),
          [(0.0, 0.0), (0.055, 0.0), (0.0565, 0.003), (0.05, 0.009), (0.036, 0.016), (0.026, 0.02), (0.0, 0.02)], 32)
    hub = add(base, (0.0, 0.0, 0.018))
    lathe(mesh, "pog_black_plastic", hub, (0.0, 0.0, 1.0),
          [(0.0, 0.0), (0.028, 0.0), (0.028, 0.012), (0.024, 0.016), (0.0, 0.016)], 28)
    lever = add(hub, (lever_dir[0] * 0.012, lever_dir[1] * 0.012, 0.02))
    rounded_box(mesh, "pog_black_plastic", lever, (0.05, 0.022, 0.008), 0.004, 2)


def gapcam_meshes() -> list[Mesh]:
    mount = Mesh("pog_gapcam_mount")
    cup_z, cup_y = -0.102, -0.03
    for x in (-0.11, 0.11):
        suction_cup(mount, (x, cup_y, cup_z), (1.0 if x < 0 else -1.0, 0.0, 0.0))
        top = (x, cup_y, cup_z + 0.036)
        sphere(mount, "pog_metal", top, 0.009, 14, 7)
        tube(mount, "pog_metal", top, (x * 0.18, -0.004, -0.03), 0.0065, 14)
        sphere(mount, "pog_metal", (x * 0.18, -0.004, -0.03), 0.008, 14, 7)
    # Front cup on the roof, 0.3 m ahead of the pair (pog_parts_mount GAPCAM.frontCup), with its arm.
    front = (0.0, cup_y - 0.3, cup_z)
    suction_cup(mount, front, (0.0, -1.0, 0.0))
    front_top = (0.0, front[1], cup_z + 0.036)
    sphere(mount, "pog_metal", front_top, 0.009, 14, 7)
    tube(mount, "pog_carbon", front_top, (0.0, -0.024, -0.026), 0.0075, 18)
    rounded_box(mount, "pog_black_plastic", (0.0, 0.0, -0.02), (0.05, 0.04, 0.03), 0.007, 3)
    lathe(mount, "pog_black_plastic", (0.0, -0.012, 0.0), (0.0, 1.0, 0.0),  # pole clamp collar
          [(0.0, 0.0), (0.019, 0.0), (0.02, 0.003), (0.02, 0.027), (0.019, 0.03), (0.0, 0.03)], 24)
    rounded_box(mount, "pog_metal", (0.024, 0.003, 0.0), (0.012, 0.012, 0.02), 0.003, 2)  # clamp screw

    pole = Mesh("pog_gapcam_pole")
    # open tube: seen down its own axis from the gap cam view it covers nothing (blind spot, gapcam_view.lua)
    tube(pole, "pog_carbon", (0.0, 0.0, 0.0), (0.0, 1.0, 0.0), 0.0125, 24, caps=False)

    head = Mesh("pog_gapcam_head")
    # ball end over the pole's open tip (the pole tube has no caps); hidden with the head in the gap cam view
    sphere(head, "pog_black_plastic", (0.0, 0.0, 0.0), 0.0145, 20, 10)
    base_h, body_h, body_w, body_d = 0.012, 0.115, 0.046, 0.03
    lathe(head, "pog_metal", (0.0, 0.0, -0.012), (0.0, 0.0, 1.0),  # 1/4 inch mount stud
          [(0.0, 0.0), (0.01, 0.0), (0.01, base_h + 0.012), (0.0, base_h + 0.012)], 20)
    rounded_box(head, "pog_black_plastic", (0.0, 0.0, base_h + body_h / 2), (body_w, body_d, body_h), 0.011, 4)
    lens_z = base_h + body_h - 0.026
    for side in (-1, 1):
        face = (0.0, side * body_d / 2, lens_z)
        axis = (0.0, side, 0.0)
        lathe(head, "pog_black_plastic", face, axis,
              [(0.0, 0.0), (0.0205, 0.0), (0.0205, 0.003), (0.0185, 0.0045), (0.0, 0.0045)], 32)
        dome(head, "pog_lens", add(face, (0.0, side * 0.0035, 0.0)), axis, 0.0172, 0.0105, 32, 6)
    box(head, "pog_screen", (0.0, body_d / 2 + 0.0004, base_h + 0.048), (0.032, 0.0012, 0.03))
    lathe(head, "pog_button", (0.0, body_d / 2, base_h + 0.02), (0.0, 1.0, 0.0),
          [(0.0, 0.0), (0.0055, 0.0), (0.0055, 0.0015), (0.0045, 0.0022), (0.0, 0.0022)], 18)
    return [mount, pole, head]


def fmt(values) -> str:
    return " ".join(f"{v:.5f}".rstrip("0").rstrip(".") if v != 0 else "0" for v in values)


def tri_uvs(mesh_name: str, material: str, pts, face) -> list:
    """Texture coordinates of one triangle. The pole (1 m along +Y, scaled to length in game) wraps the carbon
    around its axis with the fibres along it; everything else is box-projected along the face's main axis."""
    tile = SURFACES.get(material, {}).get("tile", 0.05)
    if mesh_name == "pog_gapcam_pole":
        us = [(math.atan2(p[2], p[0]) / (2 * math.pi) + 0.5) * POLE_U_REPEAT for p in pts]
        if max(us) - min(us) > POLE_U_REPEAT / 2:  # across the seam: unwrap
            us = [u + POLE_U_REPEAT if u < POLE_U_REPEAT / 2 else u for u in us]
        v_tile = 2 * math.pi * 0.0125 / POLE_U_REPEAT  # one repeat as long as it is wide at the default length
        return [(u, p[1] * POLE_DEFAULT_LENGTH / v_tile) for u, p in zip(us, pts)]
    axis = max(range(3), key=lambda i: abs(face[i]))
    a, b = [(1, 2), (0, 2), (0, 1)][axis]
    return [(p[a] / tile, p[b] / tile) for p in pts]


def collada(meshes: list[Mesh]) -> str:
    out = [
        '<?xml version="1.0" encoding="utf-8"?>',
        '<COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">',
        "  <asset><contributor><authoring_tool>POG make_pog_meshes.py</authoring_tool></contributor>"
        '<unit name="meter" meter="1"/><up_axis>Z_UP</up_axis></asset>',
        "  <library_effects>",
    ]
    for name, (rgba, _, _) in MATERIAL_DEFS.items():
        out.append(
            f'    <effect id="{name}-effect"><profile_COMMON><technique sid="common"><lambert><diffuse>'
            f'<color sid="diffuse">{fmt(rgba)}</color></diffuse></lambert></technique></profile_COMMON></effect>'
        )
    out.append("  </library_effects>")
    out.append("  <library_materials>")
    for name in MATERIAL_DEFS:
        out.append(f'    <material id="{name}-material" name="{name}"><instance_effect url="#{name}-effect"/></material>')
    out.append("  </library_materials>")
    out.append("  <library_geometries>")
    for mesh in meshes:
        positions, normals, uvs, prims = [], [], [], []
        for material, tris in sorted(mesh.parts.items()):
            indices = []
            for t in tris:
                a, b, c = t[0], t[1], t[2]
                face = norm(cross(sub(b, a), sub(c, a)))
                uvs += tri_uvs(mesh.name, material, (a, b, c), face)
                for k, p in enumerate((a, b, c)):
                    positions.append(p)
                    normals.append(norm(t[3][k]) if len(t) > 3 else face)
                    i = len(positions) - 1
                    indices += [i, i, i]
            prims.append((material, len(tris), indices))
        gid = mesh.name + "-mesh"
        out.append(f'    <geometry id="{gid}" name="{mesh.name}"><mesh>')
        out.append(
            f'      <source id="{gid}-positions"><float_array id="{gid}-positions-array" count="{len(positions) * 3}">'
            f"{fmt([c for p in positions for c in p])}</float_array><technique_common>"
            f'<accessor source="#{gid}-positions-array" count="{len(positions)}" stride="3">'
            '<param name="X" type="float"/><param name="Y" type="float"/><param name="Z" type="float"/>'
            "</accessor></technique_common></source>"
        )
        out.append(
            f'      <source id="{gid}-normals"><float_array id="{gid}-normals-array" count="{len(normals) * 3}">'
            f"{fmt([c for p in normals for c in p])}</float_array><technique_common>"
            f'<accessor source="#{gid}-normals-array" count="{len(normals)}" stride="3">'
            '<param name="X" type="float"/><param name="Y" type="float"/><param name="Z" type="float"/>'
            "</accessor></technique_common></source>"
        )
        out.append(
            f'      <source id="{gid}-uvs"><float_array id="{gid}-uvs-array" count="{len(uvs) * 2}">'
            f"{fmt([c for p in uvs for c in p])}</float_array><technique_common>"
            f'<accessor source="#{gid}-uvs-array" count="{len(uvs)}" stride="2">'
            '<param name="S" type="float"/><param name="T" type="float"/>'
            "</accessor></technique_common></source>"
        )
        out.append(f'      <vertices id="{gid}-vertices"><input semantic="POSITION" source="#{gid}-positions"/></vertices>')
        for material, count, indices in prims:
            out.append(
                f'      <triangles material="{material}-material" count="{count}">'
                f'<input semantic="VERTEX" source="#{gid}-vertices" offset="0"/>'
                f'<input semantic="NORMAL" source="#{gid}-normals" offset="1"/>'
                f'<input semantic="TEXCOORD" source="#{gid}-uvs" offset="2" set="0"/>'
                f"<p>{' '.join(str(i) for i in indices)}</p></triangles>"
            )
        out.append("    </mesh></geometry>")
    out.append("  </library_geometries>")
    out.append('  <library_visual_scenes><visual_scene id="Scene" name="Scene">')
    for mesh in meshes:
        binds = "".join(
            f'<instance_material symbol="{m}-material" target="#{m}-material"/>' for m in sorted(mesh.parts)
        )
        out.append(
            f'    <node id="{mesh.name}" name="{mesh.name}" type="NODE"><matrix sid="transform">'
            "1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1</matrix>"
            f'<instance_geometry url="#{mesh.name}-mesh" name="{mesh.name}"><bind_material><technique_common>'
            f"{binds}</technique_common></bind_material></instance_geometry></node>"
        )
    out.append("  </visual_scene></library_visual_scenes>")
    out.append('  <scene><instance_visual_scene url="#Scene"/></scene>')
    out.append("</COLLADA>")
    return "\n".join(out) + "\n"


def png_rgba(path: Path, width: int, height: int, pixels: list) -> None:
    """Write an 8-bit RGBA PNG from rows of (r, g, b, a) tuples."""
    raw = b"".join(b"\x00" + b"".join(bytes(px) for px in row) for row in pixels)

    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    path.write_bytes(data)


def inside(poly, x, y) -> bool:
    hit = False
    j = len(poly) - 1
    for i in range(len(poly)):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            hit = not hit
        j = i
    return hit


def raster(poly, w: int, h: int, rgb, ss: int = 4) -> list:
    """Anti-aliased RGBA rows of one polygon (pixel coordinates) in colour rgb."""
    xs = [p[0] for p in poly]
    ys = [p[1] for p in poly]
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            if x + 1 < x0 or x > x1 or y + 1 < y0 or y > y1:
                row.append((*rgb, 0))
                continue
            n = sum(inside(poly, x + (i + 0.5) / ss, y + (j + 0.5) / ss) for i in range(ss) for j in range(ss))
            row.append((*rgb, round(255 * n / (ss * ss))))
        rows.append(row)
    return rows


def star_polygon(w: int, h: int) -> list:
    """Big five-point star leaning back, centred left of the image so the field edge cuts it (as on the plate)."""
    cx, cy, r_out = w * STAR_CENTRE[0], h * STAR_CENTRE[1], h * STAR_RADIUS
    r_in = r_out * 0.382  # regular star
    poly = []
    for k in range(10):
        ang = math.radians(-90 + STAR_TILT_DEG + k * 36)
        r = r_out if k % 2 == 0 else r_in
        poly.append((cx + r * math.cos(ang), cy + r * math.sin(ang)))
    return poly


def texas_polygon(w: int, h: int) -> list:
    """Rough outline of Texas (panhandle, Red River, Gulf coast, Rio Grande), fitted into w x h with a margin."""
    pts = TEXAS_OUTLINE
    m = 0.06
    return [(w * (m + (1 - 2 * m) * x), h * (m + (1 - 2 * m) * y)) for x, y in pts]


def hex_rgb(colour: str) -> tuple:
    c = colour.lstrip("#")
    return tuple(int(c[i:i + 2], 16) for i in (0, 2, 4))


def plate_textures() -> list[Path]:
    """Accent images for the Lone Star street plates (pog_lib/plate_design.IMAGE_COLOURS): star and state outline."""
    PLATE_DIR.mkdir(parents=True, exist_ok=True)
    out = []
    for name, colour in PLATE_COLOURS.items():
        rgb = hex_rgb(colour)
        star = PLATE_DIR / f"pog_star_{name}.png"
        png_rgba(star, STAR_W, STAR_H, raster(star_polygon(STAR_W, STAR_H), STAR_W, STAR_H, rgb))
        texas = PLATE_DIR / f"pog_texas_{name}.png"
        png_rgba(texas, TEXAS_PX, TEXAS_PX, raster(texas_polygon(TEXAS_PX, TEXAS_PX), TEXAS_PX, TEXAS_PX, rgb))
        out += [star, texas]
    old = PLATE_DIR / "pog_star.png"
    if old.exists():
        old.unlink()
    return out


def _noise_grid(n: int, cells_x: int, cells_y: int, seed: int) -> list:
    """Tileable value noise, n x n, smooth (cosine) between random lattice values."""
    rng = random.Random(seed)
    lattice = [[rng.random() for _ in range(cells_x)] for _ in range(cells_y)]
    out = []
    for py in range(n):
        gy = py * cells_y / n
        y0 = int(gy) % cells_y
        y1, sy = (y0 + 1) % cells_y, (1 - math.cos(math.pi * (gy - int(gy)))) / 2
        row = []
        for px in range(n):
            gx = px * cells_x / n
            x0 = int(gx) % cells_x
            x1, sx = (x0 + 1) % cells_x, (1 - math.cos(math.pi * (gx - int(gx)))) / 2
            a = lattice[y0][x0] + (lattice[y0][x1] - lattice[y0][x0]) * sx
            b = lattice[y1][x0] + (lattice[y1][x1] - lattice[y1][x0]) * sx
            row.append(a + (b - a) * sy)
        out.append(row)
    return out


def _sum_grids(grids_weights: list) -> list:
    n = len(grids_weights[0][0])
    return [[sum(g[y][x] * w for g, w in grids_weights) for x in range(n)] for y in range(n)]


def _normal_map(height: list, strength: float) -> list:
    """RGBA rows of a tangent-space normal map (flat = 128,128,255) from a tileable height grid."""
    n = len(height)
    rows = []
    for y in range(n):
        row = []
        for x in range(n):
            dx = (height[y][(x + 1) % n] - height[y][(x - 1) % n]) * strength
            dy = (height[(y + 1) % n][x] - height[(y - 1) % n][x]) * strength
            nx, ny, nz = norm((-dx, -dy, 1.0))
            row.append((round(127.5 + nx * 127.5), round(127.5 + ny * 127.5), round(127.5 + nz * 127.5), 255))
        rows.append(row)
    return rows


def surface_textures() -> list[Path]:
    """Carbon fibre twill, fine plastic/rubber grain and brushed metal. Tileable, generated, no third-party data."""
    n = TEXTURE_PX
    out = []
    # carbon: 2x2 twill, 16 tows per repeat. Warp tows (fibres along V) and weft tows (along U) alternate in the
    # diagonal twill steps; each tow is a rounded ridge across its width with fine fibre streaks along it.
    cells = 16
    cell = n // cells
    fibre = _noise_grid(n, 128, 128, 12)
    blotch = _noise_grid(n, 4, 4, 13)
    height, colour = [], []
    for y in range(n):
        hrow, crow = [], []
        for x in range(n):
            i, j = x // cell, y // cell
            warp = (i - j) % 4 < 2
            across = ((x if warp else y) % cell + 0.5) / cell  # position across the tow, 0..1
            ridge = math.sin(math.pi * across)
            h = 0.75 * ridge + 0.25 * fibre[y][x]
            shade = (0.62 if warp else 0.38) * (0.55 + 0.45 * ridge) + 0.12 * fibre[y][x] + 0.08 * blotch[y][x]
            v = 6 + 26 * shade
            hrow.append(h)
            crow.append((round(v), round(v), round(v * 1.05), 255))
        height.append(hrow)
        colour.append(crow)
    for name, rows in (("pog_carbon_b.color.png", colour), ("pog_carbon_n.normal.png", _normal_map(height, 0.9))):
        png_rgba(OUT_DIR / name, n, n, rows)
        out.append(OUT_DIR / name)
    grain = _sum_grids([(_noise_grid(n, 64, 64, 21), 0.7), (_noise_grid(n, 128, 128, 22), 0.3)])
    png_rgba(OUT_DIR / "pog_grain_n.normal.png", n, n, _normal_map(grain, 0.22))
    out.append(OUT_DIR / "pog_grain_n.normal.png")
    brushed = _sum_grids([(_noise_grid(n, 256, 2, 31), 0.8), (_noise_grid(n, 64, 1, 32), 0.2)])
    png_rgba(OUT_DIR / "pog_brushed_n.normal.png", n, n, _normal_map(brushed, 0.35))
    out.append(OUT_DIR / "pog_brushed_n.normal.png")
    return out


def stage(name: str, rgba, rough, metal) -> dict:
    out = {"baseColorFactor": list(rgba), "roughnessFactor": rough, "metallicFactor": metal}
    for key, value in SURFACES.get(name, {}).items():
        if key == "tile":
            continue
        out[key] = "/vehicles/common/pog/" + value if key.endswith("Map") else value
    if "baseColorMap" in out:
        out["baseColorFactor"] = [1, 1, 1, 1]  # the map carries the colour
    return out


def materials() -> dict:
    out = {}
    for name, (rgba, rough, metal) in MATERIAL_DEFS.items():
        out[name] = {
            "name": name,
            "mapTo": name,
            "class": "Material",
            "version": 1.5,
            "materialTag0": "beamng",
            "materialTag1": "vehicle",
            "Stages": [
                stage(name, rgba, rough, metal),
                {},
                {},
                {},
            ],
        }
    return out


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    meshes = gapcam_meshes()
    DAE.write_text(collada(meshes), encoding="utf-8")
    MATERIALS.write_text(json.dumps(materials(), indent=2) + "\n", encoding="utf-8")
    plate_textures()
    surface_textures()
    tris = sum(len(t) for m in meshes for t in m.parts.values())
    print(f"wrote {DAE.relative_to(REPO)} ({len(meshes)} meshes, {tris} triangles) and {MATERIALS.relative_to(REPO)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

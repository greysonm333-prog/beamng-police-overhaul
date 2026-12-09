#!/usr/bin/env python3
"""Generate the POG item meshes (Collada) and their materials.

Usage (from anywhere):
    python3 tools/make_pog_meshes.py

Writes mod/vehicles/common/pog/pog_items.dae and mod/vehicles/common/pog/main.materials.json.
The meshes are simple low-poly shapes built from boxes and cylinders, authored in jbeam vehicle
space (metres, +Z up, +Y towards the rear of the car, -Y forward). Each mesh is one named node,
which is the name a jbeam flexbody row uses.

Gap camera (pog_parts_mount places them): the knuckle on top of the suction mount is the origin.
    pog_gapcam_mount  two suction cups, arms and the knuckle
    pog_gapcam_pole   a 1 m pole along +Y (scaled to the chosen length by the flexbody scale)
    pog_gapcam_head   the 360 camera: upright body with a lens on the front and back

Dash cams: the adhesive pad on top is the origin, lens facing -Y (the rear cam is turned 180
degrees by its flexbody rotation).
    pog_dashcam_front   a small dash cam body hanging under its pad
    pog_dashcam_rear    a smaller rear cam

Small items (origin = their node): radar detector and laser jammer hang below / sit at the node,
scanner and Dragy box sit on the dash above it.
    pog_detector   detector body with a colour screen facing the driver (+Y), suction mount on top
    pog_jammer     two laser jammer heads 0.6 m apart facing forward (-Y) on a thin bar
    pog_scanner    scanner body with a screen and an antenna
    pog_dragybox   small Dragy-style GPS box with a status light

Window tint (pog_parts_tint puts these on each window's outer glass while the car loads):
    pog_tint_light / pog_tint_dark / pog_tint_limo  tinted glass like vanilla's "<car>_glass.skin_glass.tint"
    (PreMulAlpha, metallic 1, roughness 0.07) with flat textures pog_tint_b.color.png and
    pog_tint_<level>_o.data.png (opacity; vanilla clear glass averages 0.49, its tint 0.64-0.73).

Drag pack (cosmetic): origin = the mount spot on top of the rear bumper.
    pog_dragpack_frame  tube frame from the bumper out to the bag (0.35 m back, 0.18 m up)
    pog_dragpack_bag    the chute bag with its release strap hanging down; origin = bag node

Beadlock ring (tools/beadlock_wheels.lua puts it on the vanilla Alder Dragger rear wheels): wheel frame,
axle along +X with +X the outer face, as in vanilla generic_wheels.dae. The ring's back face is the origin
plane (x = 0), so its flexbody pos is the wheel's pos plus the rim lip.
    pog_beadlock_ring  machined ring over the tyre bead (r 0.168-0.224 m, 9 mm thick) with 24 hex bolts

Plate images (pog_lib/plate_design uses them): mod/vehicles/common/licenseplates/pog/pog_star_<colour>.png and\npog_texas_<colour>.png (white, grey, yellow).
"""

from __future__ import annotations

import json
import math
import struct
import zlib
from pathlib import Path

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
    "pog_black_plastic": ((0.025, 0.025, 0.025, 1.0), 0.55, 0.0),
    "pog_carbon": ((0.04, 0.04, 0.045, 1.0), 0.35, 0.3),
    "pog_rubber": ((0.015, 0.015, 0.015, 1.0), 0.9, 0.0),
    "pog_lens": ((0.02, 0.03, 0.05, 1.0), 0.05, 0.6),
    "pog_metal": ((0.55, 0.55, 0.57, 1.0), 0.3, 1.0),
    "pog_fabric": ((0.03, 0.03, 0.035, 1.0), 0.95, 0.0),
    "pog_screen": ((0.02, 0.06, 0.16, 1.0), 0.08, 0.1),
    "pog_led_red": ((0.8, 0.05, 0.03, 1.0), 0.3, 0.0),
    "pog_billet": ((0.78, 0.78, 0.8, 1.0), 0.16, 1.0),
    "pog_bolt": ((0.32, 0.32, 0.34, 1.0), 0.35, 1.0),
}

# Beadlock ring, metres. The Dragger's rim lip reaches r 0.2076 and the drag tyre's bead sits at r 0.2025,
# so the ring covers the bead and stops short of the bulging sidewall (measured from the game meshes).
BEADLOCK_INNER_R = 0.168
BEADLOCK_OUTER_R = 0.224
BEADLOCK_THICK = 0.009
BEADLOCK_SEGMENTS = 48
BEADLOCK_BOLTS = 24
BEADLOCK_BOLT_R = 0.198  # bolt circle radius
BEADLOCK_BOLT_SIZE = 0.0055  # hex head radius
BEADLOCK_BOLT_HEIGHT = 0.005


class Mesh:
    """Triangles grouped by material, with flat normals."""

    def __init__(self, name: str):
        self.name = name
        self.parts: dict[str, list[tuple]] = {}

    def tri(self, material: str, a, b, c):
        self.parts.setdefault(material, []).append((a, b, c))

    def quad(self, material: str, a, b, c, d):
        self.tri(material, a, b, c)
        self.tri(material, a, c, d)


def add(a, b):
    return (a[0] + b[0], a[1] + b[1], a[2] + b[2])


def scale(v, s):
    return (v[0] * s, v[1] * s, v[2] * s)


def sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def norm(v):
    length = math.sqrt(v[0] ** 2 + v[1] ** 2 + v[2] ** 2)
    return (0.0, 0.0, 1.0) if length < 1e-12 else (v[0] / length, v[1] / length, v[2] / length)


def box(mesh: Mesh, material: str, center, size):
    cx, cy, cz = center
    hx, hy, hz = size[0] / 2, size[1] / 2, size[2] / 2
    p = [(cx + sx * hx, cy + sy * hy, cz + sz * hz) for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)]
    # index = (sx>0)*4 + (sy>0)*2 + (sz>0); faces wound counter-clockwise seen from outside
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    for f in faces:
        mesh.quad(material, p[f[0]], p[f[1]], p[f[2]], p[f[3]])


def cylinder(mesh: Mesh, material: str, a, b, radius, caps=True, cap_material=None, segments=SEGMENTS):
    axis = norm(sub(b, a))
    helper = (0.0, 0.0, 1.0) if abs(axis[2]) < 0.9 else (1.0, 0.0, 0.0)
    u = norm(cross(axis, helper))
    v = cross(axis, u)
    ring_a, ring_b = [], []
    for i in range(segments):
        ang = 2 * math.pi * i / segments
        off = add(scale(u, math.cos(ang) * radius), scale(v, math.sin(ang) * radius))
        ring_a.append(add(a, off))
        ring_b.append(add(b, off))
    for i in range(segments):
        j = (i + 1) % segments
        mesh.quad(material, ring_a[i], ring_a[j], ring_b[j], ring_b[i])
    if caps:
        cm = cap_material or material
        for i in range(segments):
            j = (i + 1) % segments
            mesh.tri(cm, a, ring_a[j], ring_a[i])
            mesh.tri(cm, b, ring_b[i], ring_b[j])


def gapcam_meshes() -> list[Mesh]:
    mount = Mesh("pog_gapcam_mount")
    cup_z, cup_y = -0.09, -0.03
    for x in (-0.11, 0.11):
        cylinder(mount, "pog_rubber", (x, cup_y, cup_z - 0.012), (x, cup_y, cup_z + 0.006), 0.055)
        cylinder(mount, "pog_black_plastic", (x, cup_y, cup_z + 0.006), (x, cup_y, cup_z + 0.03), 0.03)
        cylinder(mount, "pog_metal", (x, cup_y, cup_z + 0.03), (0.0, 0.0, -0.01), 0.009)
    box(mount, "pog_black_plastic", (0.0, 0.0, 0.0), (0.045, 0.045, 0.04))

    pole = Mesh("pog_gapcam_pole")
    cylinder(pole, "pog_carbon", (0.0, 0.0, 0.0), (0.0, 1.0, 0.0), 0.0125)

    head = Mesh("pog_gapcam_head")
    box(head, "pog_black_plastic", (0.0, 0.0, 0.05), (0.046, 0.03, 0.115))
    for y in (-0.015, 0.015):
        tip = (0.0, y + (0.012 if y > 0 else -0.012), 0.085)
        cylinder(head, "pog_lens", (0.0, y, 0.085), tip, 0.017)
    cylinder(head, "pog_metal", (0.0, 0.0, -0.012), (0.0, 0.0, 0.0), 0.01)
    return [mount, pole, head]


def dashcam_mesh(name: str, width: float, height: float, depth: float, lens_r: float) -> Mesh:
    mesh = Mesh(name)
    box(mesh, "pog_black_plastic", (0.0, 0.0, -0.004), (0.035, 0.03, 0.008))  # pad
    box(mesh, "pog_black_plastic", (0.0, 0.0, -0.014), (0.012, 0.012, 0.012))  # neck
    cz = -0.02 - height / 2
    box(mesh, "pog_black_plastic", (0.0, 0.0, cz), (width, depth, height))
    cylinder(mesh, "pog_lens", (0.0, -depth / 2, cz), (0.0, -depth / 2 - 0.01, cz), lens_r)
    return mesh


def dashcam_meshes() -> list[Mesh]:
    return [
        dashcam_mesh("pog_dashcam_front", 0.075, 0.045, 0.03, 0.013),
        dashcam_mesh("pog_dashcam_rear", 0.05, 0.03, 0.025, 0.009),
    ]


def dragpack_meshes() -> list[Mesh]:
    frame = Mesh("pog_dragpack_frame")
    bag_at = (0.0, 0.35, 0.18)
    r = 0.011
    for a in ((-0.15, 0.0, 0.0), (0.15, 0.0, 0.0), (0.0, 0.0, -0.12)):
        cylinder(frame, "pog_metal", a, bag_at, r)
    cylinder(frame, "pog_metal", (-0.15, 0.0, 0.0), (0.15, 0.0, 0.0), r)
    for x in (-0.15, 0.15):
        box(frame, "pog_black_plastic", (x, 0.0, 0.0), (0.05, 0.03, 0.04))  # bumper clamps
    box(frame, "pog_black_plastic", (0.0, 0.0, -0.12), (0.05, 0.03, 0.04))

    bag = Mesh("pog_dragpack_bag")
    box(bag, "pog_fabric", (0.0, 0.07, 0.1), (0.28, 0.14, 0.22))
    box(bag, "pog_fabric", (0.0, 0.07, 0.215), (0.24, 0.12, 0.03))  # rounded-looking top
    for x in (-0.06, 0.06):  # release strap loop hanging under the bag
        box(bag, "pog_fabric", (x, 0.15, -0.16), (0.03, 0.008, 0.32))
    box(bag, "pog_fabric", (0.0, 0.15, -0.32), (0.15, 0.008, 0.03))
    return [frame, bag]


def small_item_meshes() -> list[Mesh]:
    detector = Mesh("pog_detector")
    box(detector, "pog_black_plastic", (0.0, 0.0, -0.006), (0.04, 0.02, 0.012))  # suction mount
    box(detector, "pog_black_plastic", (0.0, 0.0, -0.03), (0.115, 0.075, 0.035))
    box(detector, "pog_screen", (0.0, 0.038, -0.03), (0.085, 0.002, 0.022))

    jammer = Mesh("pog_jammer")
    cylinder(jammer, "pog_metal", (-0.3, 0.02, 0.0), (0.3, 0.02, 0.0), 0.006)
    for x in (-0.3, 0.3):
        box(jammer, "pog_black_plastic", (x, 0.0, 0.0), (0.06, 0.03, 0.04))
        for dx in (-0.014, 0.014):
            cylinder(jammer, "pog_lens", (x + dx, -0.015, 0.0), (x + dx, -0.019, 0.0), 0.009)

    scanner = Mesh("pog_scanner")
    box(scanner, "pog_black_plastic", (0.0, 0.0, 0.03), (0.07, 0.04, 0.06))
    box(scanner, "pog_screen", (0.0, 0.021, 0.04), (0.05, 0.002, 0.02))
    cylinder(scanner, "pog_rubber", (0.025, 0.0, 0.06), (0.025, 0.0, 0.17), 0.005)

    dragy = Mesh("pog_dragybox")
    box(dragy, "pog_black_plastic", (0.0, 0.0, 0.012), (0.06, 0.06, 0.024))
    box(dragy, "pog_led_red", (0.0, 0.031, 0.016), (0.008, 0.002, 0.004))
    return [detector, jammer, scanner, dragy]


def ring_x(mesh: Mesh, material: str, x0: float, x1: float, r_in: float, r_out: float, segments: int):
    """Flat ring around the X axis from x0 (back) to x1 (front): front/back faces and both rims."""

    def pt(x, r, i):
        ang = 2 * math.pi * i / segments
        return (x, r * math.cos(ang), r * math.sin(ang))

    for i in range(segments):
        j = (i + 1) % segments
        mesh.quad(material, pt(x1, r_in, i), pt(x1, r_out, i), pt(x1, r_out, j), pt(x1, r_in, j))  # front (+X)
        mesh.quad(material, pt(x0, r_in, i), pt(x0, r_in, j), pt(x0, r_out, j), pt(x0, r_out, i))  # back (-X)
        mesh.quad(material, pt(x0, r_out, i), pt(x0, r_out, j), pt(x1, r_out, j), pt(x1, r_out, i))  # outer rim
        mesh.quad(material, pt(x0, r_in, i), pt(x1, r_in, i), pt(x1, r_in, j), pt(x0, r_in, j))  # inner rim


def beadlock_meshes() -> list[Mesh]:
    ring = Mesh("pog_beadlock_ring")
    ring_x(ring, "pog_billet", 0.0, BEADLOCK_THICK, BEADLOCK_INNER_R, BEADLOCK_OUTER_R, BEADLOCK_SEGMENTS)
    for i in range(BEADLOCK_BOLTS):
        ang = 2 * math.pi * (i + 0.5) / BEADLOCK_BOLTS
        y, z = BEADLOCK_BOLT_R * math.cos(ang), BEADLOCK_BOLT_R * math.sin(ang)
        cylinder(ring, "pog_bolt", (BEADLOCK_THICK, y, z), (BEADLOCK_THICK + BEADLOCK_BOLT_HEIGHT, y, z),
                 BEADLOCK_BOLT_SIZE, segments=6)
    return [ring]


def fmt(values) -> str:
    return " ".join(f"{v:.5f}".rstrip("0").rstrip(".") if v != 0 else "0" for v in values)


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
        positions, normals, prims = [], [], []
        for material, tris in sorted(mesh.parts.items()):
            indices = []
            for a, b, c in tris:
                n = norm(cross(sub(b, a), sub(c, a)))
                for p in (a, b, c):
                    positions.append(p)
                    normals.append(n)
                    i = len(positions) - 1
                    indices += [i, i]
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
        out.append(f'      <vertices id="{gid}-vertices"><input semantic="POSITION" source="#{gid}-positions"/></vertices>')
        for material, count, indices in prims:
            out.append(
                f'      <triangles material="{material}-material" count="{count}">'
                f'<input semantic="VERTEX" source="#{gid}-vertices" offset="0"/>'
                f'<input semantic="NORMAL" source="#{gid}-normals" offset="1"/>'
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


# Window tint: level -> opacity (0..1). VLT in the item labels: light 35%, dark 20%, limo 5%.
TINT_LEVELS = {"light": 0.62, "dark": 0.8, "limo": 0.93}
TINT_BASE_RGB = (6, 7, 8)          # near-black, slightly cool
TINT_TEXTURE_PX = 8                 # flat colour; tiny is enough


def png(path: Path, width: int, height: int, channels: int, pixel: tuple) -> None:
    """Write a flat-colour PNG (8-bit grey or RGB) without third-party libraries."""
    colour_type = {1: 0, 3: 2}[channels]
    row = b"\x00" + bytes(pixel) * width
    raw = row * height
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, colour_type, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    path.write_bytes(data)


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


def tint_textures() -> list[Path]:
    out = [OUT_DIR / "pog_tint_b.color.png"]
    png(out[0], TINT_TEXTURE_PX, TINT_TEXTURE_PX, 3, TINT_BASE_RGB)
    for level, opacity in TINT_LEVELS.items():
        p = OUT_DIR / f"pog_tint_{level}_o.data.png"
        png(p, TINT_TEXTURE_PX, TINT_TEXTURE_PX, 1, (round(opacity * 255),))
        out.append(p)
    return out


def tint_materials() -> dict:
    out = {}
    for level in TINT_LEVELS:
        name = f"pog_tint_{level}"
        out[name] = {
            "name": name,
            "mapTo": name,
            "class": "Material",
            "version": 1.5,
            "Stages": [
                {
                    "baseColorMap": "/vehicles/common/pog/pog_tint_b.color.png",
                    "opacityMap": f"/vehicles/common/pog/pog_tint_{level}_o.data.png",
                    "metallicFactor": 1,
                    "roughnessFactor": 0.07,
                    "pixelSpecular": True,
                },
                {},
                {},
                {},
            ],
            "alphaRef": 0,
            "castShadows": False,
            "dynamicCubemap": True,
            "materialTag0": "beamng",
            "materialTag1": "vehicle",
            "translucent": True,
            "translucentBlendOp": "PreMulAlpha",
            "translucentRecvShadows": True,
        }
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
                {"baseColorFactor": list(rgba), "roughnessFactor": rough, "metallicFactor": metal},
                {},
                {},
                {},
            ],
        }
    out.update(tint_materials())
    return out


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    meshes = gapcam_meshes() + dashcam_meshes() + dragpack_meshes() + small_item_meshes() + beadlock_meshes()
    DAE.write_text(collada(meshes), encoding="utf-8")
    MATERIALS.write_text(json.dumps(materials(), indent=2) + "\n", encoding="utf-8")
    tint_textures()
    plate_textures()
    tris = sum(len(t) for m in meshes for t in m.parts.values())
    print(f"wrote {DAE.relative_to(REPO)} ({len(meshes)} meshes, {tris} triangles) and {MATERIALS.relative_to(REPO)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

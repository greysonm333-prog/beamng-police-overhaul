"""Mesh building blocks for tools/make_pog_meshes.py: triangles with smooth or flat normals, and the shapes the
POG items are made of (rounded boxes, lathed profiles, spheres, tubes). Pure Python, no third-party libraries.

Coordinates are jbeam vehicle space: metres, +Z up, +Y towards the rear of the car, -Y forward.
"""

from __future__ import annotations

import math

SMOOTH_ANGLE_DEG = 38  # lathe profile corners sharper than this keep a hard edge


def add(a, b):
    return (a[0] + b[0], a[1] + b[1], a[2] + b[2])


def scale(v, s):
    return (v[0] * s, v[1] * s, v[2] * s)


def sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def dot(a, b):
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def norm(v):
    length = math.sqrt(dot(v, v))
    return (0.0, 0.0, 1.0) if length < 1e-12 else (v[0] / length, v[1] / length, v[2] / length)


class Mesh:
    """Triangles grouped by material. A triangle is (a, b, c) with a flat normal, or (a, b, c, (na, nb, nc))."""

    def __init__(self, name: str):
        self.name = name
        self.parts: dict[str, list[tuple]] = {}

    def tri(self, material: str, a, b, c, normals=None):
        if normals is None:
            self.parts.setdefault(material, []).append((a, b, c))
            return
        face = cross(sub(b, a), sub(c, a))
        if dot(face, add(add(normals[0], normals[1]), normals[2])) < 0:  # wound against its normals: flip
            a, b, c = a, c, b
            normals = (normals[0], normals[2], normals[1])
        self.parts.setdefault(material, []).append((a, b, c, normals))

    def quad(self, material: str, a, b, c, d, normals=None):
        if normals is None:
            self.tri(material, a, b, c)
            self.tri(material, a, c, d)
        else:
            self.tri(material, a, b, c, (normals[0], normals[1], normals[2]))
            self.tri(material, a, c, d, (normals[0], normals[2], normals[3]))

    def triangles(self) -> int:
        return sum(len(t) for t in self.parts.values())


def frame(axis):
    """Two unit vectors perpendicular to axis (and to each other)."""
    axis = norm(axis)
    helper = (0.0, 0.0, 1.0) if abs(axis[2]) < 0.9 else (1.0, 0.0, 0.0)
    u = norm(cross(axis, helper))
    return u, cross(axis, u)


def box(mesh: Mesh, material: str, center, size):
    """Sharp-edged box (flat shading)."""
    cx, cy, cz = center
    hx, hy, hz = size[0] / 2, size[1] / 2, size[2] / 2
    p = [(cx + sx * hx, cy + sy * hy, cz + sz * hz) for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)]
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    for f in faces:
        mesh.quad(material, p[f[0]], p[f[1]], p[f[2]], p[f[3]])


def rounded_box(mesh: Mesh, material: str, center, size, radius: float, segments: int = 3, rot=None):
    """Box with every edge and corner rounded by `radius`, smooth shaded. rot: optional 3x3 rows (local->world)."""
    h = [s / 2 for s in size]
    r = min(radius, *h)
    core = [x - r for x in h]

    def axis_coords(i):
        # rounding zone sampled on an arc, then the flat middle
        zone = [-core[i] - r * math.cos(0.5 * math.pi * k / segments) for k in range(segments + 1)]
        return zone + [-z for z in reversed(zone)]

    coords = [axis_coords(i) for i in range(3)]

    def place(q):
        inner = tuple(max(-core[i], min(core[i], q[i])) for i in range(3))
        n = norm(sub(q, inner))
        p = add(inner, scale(n, r))
        if rot:
            p = tuple(dot(rot[k], p) for k in range(3))
            n = tuple(dot(rot[k], n) for k in range(3))
        return add(center, p), n

    for axis in range(3):
        a, b = (axis + 1) % 3, (axis + 2) % 3
        for sign in (-1, 1):
            grid = []
            for va in coords[a]:
                row = []
                for vb in coords[b]:
                    q = [0.0, 0.0, 0.0]
                    q[axis], q[a], q[b] = sign * h[axis], va, vb
                    row.append(place(q))
                grid.append(row)
            for i in range(len(grid) - 1):
                for j in range(len(grid[0]) - 1):
                    quad = (grid[i][j], grid[i + 1][j], grid[i + 1][j + 1], grid[i][j + 1])
                    pts = [v[0] for v in quad]
                    area = cross(sub(pts[2], pts[0]), sub(pts[3], pts[1]))
                    if dot(area, area) < 1e-18:
                        continue
                    mesh.quad(material, *(v[0] for v in quad), normals=tuple(v[1] for v in quad))


def lathe(mesh: Mesh, material: str, origin, axis, profile, segments: int = 24, smooth: bool = True,
          phase: float = 0.0):
    """Revolve a profile of (radius, height along axis) points around `axis` through `origin`.

    Points with radius 0 close the shape (caps). Profile corners sharper than SMOOTH_ANGLE_DEG stay hard edges;
    smooth=False gives flat facets (hex bolts, prisms)."""
    axis = norm(axis)
    u, v = frame(axis)
    seg2d = []
    for k in range(len(profile) - 1):
        (r0, h0), (r1, h1) = profile[k], profile[k + 1]
        dr, dh = r1 - r0, h1 - h0
        length = math.hypot(dr, dh) or 1.0
        seg2d.append((dh / length, -dr / length))  # outward (radial, axial) normal of the segment
    cos_limit = math.cos(math.radians(SMOOTH_ANGLE_DEG))

    def vertex_normal(k, end):
        # normal of profile point at segment k (end 0 = its start, 1 = its end), shared with the neighbour if smooth
        own = seg2d[k]
        nb = k + 1 if end else k - 1
        if 0 <= nb < len(seg2d):
            other = seg2d[nb]
            if own[0] * other[0] + own[1] * other[1] > cos_limit:
                n = (own[0] + other[0], own[1] + other[1])
                length = math.hypot(*n) or 1.0
                return (n[0] / length, n[1] / length)
        return own

    def point(r, hgt, ang):
        radial = add(scale(u, math.cos(ang)), scale(v, math.sin(ang)))
        return add(add(origin, scale(axis, hgt)), scale(radial, r)), radial

    for k in range(len(profile) - 1):
        (r0, h0), (r1, h1) = profile[k], profile[k + 1]
        if r0 == 0 and r1 == 0:
            continue
        n0, n1 = vertex_normal(k, 0), vertex_normal(k, 1)
        for i in range(segments):
            a0 = phase + 2 * math.pi * i / segments
            a1 = phase + 2 * math.pi * (i + 1) / segments
            p00, d00 = point(r0, h0, a0)
            p01, d01 = point(r0, h0, a1)
            p10, d10 = point(r1, h1, a0)
            p11, d11 = point(r1, h1, a1)
            if smooth:
                nn = [add(scale(d00, n0[0]), scale(axis, n0[1])), add(scale(d01, n0[0]), scale(axis, n0[1])),
                      add(scale(d11, n1[0]), scale(axis, n1[1])), add(scale(d10, n1[0]), scale(axis, n1[1]))]
            else:
                mid = add(scale(d00, 0.5), scale(d01, 0.5))
                f = norm(add(scale(mid, seg2d[k][0]), scale(axis, seg2d[k][1])))
                nn = [f, f, f, f]
            if r0 == 0:
                mesh.tri(material, p00, p11, p10, (nn[0], nn[2], nn[3]))
            elif r1 == 0:
                mesh.tri(material, p00, p01, p10, (nn[0], nn[1], nn[3]))
            else:
                mesh.quad(material, p00, p01, p11, p10, normals=tuple(nn))


def tube(mesh: Mesh, material: str, a, b, radius: float, segments: int = 16, caps: bool = True):
    """Smooth round bar from a to b with flat end caps."""
    length = math.sqrt(dot(sub(b, a), sub(b, a)))
    prof = [(radius, 0.0), (radius, length)]
    if caps:
        prof = [(0.0, 0.0)] + prof + [(0.0, length)]
    lathe(mesh, material, a, sub(b, a), prof, segments)


def sphere(mesh: Mesh, material: str, center, radius: float, segments: int = 16, rings: int = 8):
    prof = [(radius * math.sin(math.pi * k / rings), -radius * math.cos(math.pi * k / rings)) for k in range(rings + 1)]
    prof[0] = (0.0, -radius)
    prof[-1] = (0.0, radius)
    lathe(mesh, material, center, (0.0, 0.0, 1.0), prof, segments)


def dome(mesh: Mesh, material: str, base, axis, radius: float, height: float, segments: int = 20, rings: int = 5):
    """Lens dome: a cap of height `height` over a circle of `radius`, bulging along axis."""
    prof = []
    for k in range(rings + 1):
        t = k / rings
        prof.append((radius * math.cos(0.5 * math.pi * t), height * math.sin(0.5 * math.pi * t)))
    prof[-1] = (0.0, height)
    lathe(mesh, material, base, axis, prof, segments)


def hex_bolt(mesh: Mesh, material: str, base, axis, size: float, height: float, washer: float = 0.0,
             washer_material: str | None = None):
    """Hex head (flat facets) on an optional round washer, standing on `base` along axis."""
    axis = norm(axis)
    h0 = 0.0
    if washer > 0:
        wt = height * 0.3
        lathe(mesh, washer_material or material, base, axis,
              [(0.0, 0.0), (washer, 0.0), (washer, wt), (0.0, wt)], 16)
        h0 = wt
    lathe(mesh, material, add(base, scale(axis, h0)), axis,
          [(0.0, 0.0), (size, 0.0), (size, height), (size * 0.8, height * 1.15), (0.0, height * 1.15)], 6,
          smooth=False, phase=math.pi / 6)

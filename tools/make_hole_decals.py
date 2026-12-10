# Generates the wall/road bullet-hole decal texture (RGBA PNG, 256x256) procedurally.
# Usage: python3 tools/make_hole_decals.py mod/art/pog/decals   (needs numpy + Pillow)
import sys, os
import numpy as np
from PIL import Image, ImageFilter

N = 256
out = sys.argv[1]
os.makedirs(out, exist_ok=True)
yy, xx = np.mgrid[0:N, 0:N].astype(np.float32)
cx = cy = (N - 1) / 2
dx, dy = xx - cx, yy - cy
r = np.sqrt(dx * dx + dy * dy) / (N / 2)       # 0 centre .. 1 edge
ang = np.arctan2(dy, dx)

def noise(seed, octaves=4, base=6):
    rng = np.random.default_rng(seed)
    acc = np.zeros((N, N), np.float32)
    amp = 1.0
    for o in range(octaves):
        size = base * 2 ** o
        g = rng.random((size + 1, size + 1)).astype(np.float32)
        img = Image.fromarray((g * 255).astype(np.uint8)).resize((N, N), Image.BICUBIC)
        acc += amp * (np.asarray(img, np.float32) / 255 - 0.5)
        amp *= 0.5
    return acc

def angular(seed, k=24, amp=0.08):
    rng = np.random.default_rng(seed)
    a = np.zeros_like(ang)
    for i in range(1, k):
        a += rng.normal(0, amp / i ** 0.7) * np.cos(i * ang + rng.uniform(0, 6.28))
    return a

def save(name, rgb, alpha):
    # Radial edge mask: nothing may reach the square's corners or edges (decal is projected as a square).
    a = np.clip(alpha, 0, 1) * (1 - smooth(0.78, 0.97, r))
    img = np.dstack([np.clip(rgb, 0, 1), a])
    Image.fromarray((img * 255).astype(np.uint8), "RGBA").save(os.path.join(out, name), optimize=True)

def smooth(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)

# Car holes (metal, plastic, glass) were removed 2026-12-10: cars get no drawn holes.

# Concrete / asphalt: chipped crater, dust halo, dark centre.
n = noise(8); jag = angular(9, 30, 0.14)
rr = r + jag * 0.6 + n * 0.08
hole = 1 - smooth(0.08, 0.13, rr)
crater = (1 - smooth(0.12, 0.42, rr)) * (1 - hole)
dust = (1 - smooth(0.3, 0.95, r + n * 0.2)) * 0.35
rgb = np.zeros((N, N, 3), np.float32)
rgb += hole[..., None] * 0.04
rgb += crater[..., None] * (0.62 + n[..., None] * 0.4)
rgb += (dust * (1 - crater - hole).clip(0))[..., None] * 0.75
alpha = np.maximum.reduce([hole, crater * 0.9, dust])
save("hole_concrete.png", rgb, alpha)
print("ok")

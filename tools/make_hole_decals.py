# Generates bullet-hole decal textures (RGBA PNG, 256x256) procedurally.
# Usage: python3 tools/make_hole_decals.py mod/art/pog/decals   (needs numpy + Pillow)
import math, random, sys, os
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

# Metal: dark hole, torn bright bare-steel lip, chipped paint ring, faint scorch.
n = noise(1); jag = angular(2, 30, 0.10)
rr = r + jag * 0.5 + n * 0.05
hole = 1 - smooth(0.15, 0.19, rr)
lip = (1 - smooth(0.19, 0.30, rr)) * (1 - hole)
chips = (1 - smooth(0.28, 0.46 + n * 0.25, rr)) * (1 - hole) * (1 - lip)
scorch = (1 - smooth(0.2, 0.75, r + n * 0.1)) * 0.35
rgb = np.zeros((N, N, 3), np.float32)
steel = 0.62 + n[..., None] * 0.3
rgb += hole[..., None] * 0.02
rgb += lip[..., None] * steel * np.array([1.0, 1.0, 1.02])
rgb += chips[..., None] * np.array([0.45, 0.45, 0.47]) * (0.8 + n[..., None])
rgb += (1 - hole - lip - chips)[..., None].clip(0) * 0.08
alpha = np.maximum.reduce([hole, lip * 0.95, chips * 0.85, scorch * (1 - smooth(0.6, 1.0, r))])
save("hole_metal.png", rgb, alpha)

# Plastic: hole with whitened stress ring and a few short radial cracks.
n = noise(3); jag = angular(4, 20, 0.07)
rr = r + jag * 0.4 + n * 0.04
hole = 1 - smooth(0.15, 0.19, rr)
stress = (1 - smooth(0.19, 0.42, rr)) * (1 - hole)
cracks = np.zeros_like(r)
rng = random.Random(5)
for i in range(7):
    a0 = rng.uniform(-math.pi, math.pi); ln = rng.uniform(0.35, 0.7)
    d = np.abs(np.sin(ang - a0)) * r * (N / 2)
    m = (np.cos(ang - a0) > 0) & (r < ln) & (r > 0.17)
    cracks = np.maximum(cracks, np.where(m, np.clip(1.5 - d, 0, 1) * (1 - r / ln), 0))
rgb = np.zeros((N, N, 3), np.float32) + 0.85
rgb = rgb * (1 - hole[..., None]) + hole[..., None] * 0.03
alpha = np.maximum.reduce([hole, stress * 0.55, cracks * 0.8])
save("hole_plastic.png", rgb, alpha)

# Laminated glass: small hole, crushed white cone, radial and concentric cracks.
n = noise(6, 3, 8)
rng = random.Random(7)
crk = np.zeros_like(r)
for i in range(26):
    a0 = rng.uniform(-math.pi, math.pi); ln = rng.uniform(0.55, 0.98)
    wob = a0 + 0.06 * np.sin(r * rng.uniform(8, 20))
    d = np.abs(np.sin(ang - wob)) * r * (N / 2)
    m = (np.cos(ang - wob) > 0) & (r < ln)
    w = 1.2 * (1 - r / ln) + 0.5
    crk = np.maximum(crk, np.where(m, np.clip(w - d, 0, 1), 0) * (1 - smooth(ln - 0.1, ln, r)))
for i in range(5):
    rad = rng.uniform(0.12, 0.6)
    ring = np.clip(1.2 - np.abs(r - rad - n * 0.04) * (N / 2), 0, 1)
    gate = (np.sin(ang * rng.randint(5, 11) + rng.uniform(0, 6)) > 0.1)
    crk = np.maximum(crk, ring * gate * 0.8)
cone = (1 - smooth(0.04, 0.13, r + n * 0.03))
hole = 1 - smooth(0.02, 0.035, r)
rgb = np.zeros((N, N, 3), np.float32) + 0.92
rgb = rgb * (1 - hole[..., None]) + hole[..., None] * 0.05
alpha = np.maximum.reduce([hole, cone * 0.9, crk * 0.75])
save("hole_glass.png", rgb, alpha)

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

#!/usr/bin/env python3
"""Synthesize the mod's gunshot sounds (no recordings: nothing to license, fully reproducible).

BeamNG ships no gunshot sounds and the sites with CC0 recordings are not reachable from the build machine,
so every shot is modelled from what a real one is made of:

  * muzzle blast: an N-wave pressure spike (sub-millisecond) followed by a broadband noise burst whose decay
    and low end grow with the cartridge's powder charge;
  * body: a short downward pitch sweep (the gas column), strongest for rifles, the shotgun and the .50;
  * supersonic crack for rifle rounds: a sharp click just ahead of the blast;
  * pistol slide / action: a very quiet metallic tick after the blast;
  * environment, two versions per weapon:
      ext  heard outside: ground slap-back echoes, then a long outdoor tail that loses its highs;
      int  fired from inside a car: dense cabin reflections (2-15 ms, ~70 ms decay), the outdoor tail muffled
           through the glass, gentle saturation; not louder than ext (Greyson: realistic, not overly loud).

Output: mod/art/sound/pog/gun_<weapon>_<ext|int>.ogg, 44.1 kHz mono Vorbis, each followed by PAD_S of silence,
and mod/lua/common/pog_lib/gun_sound_data.lua with the audible length of every file. The game plays them on a
looping 3D source (the one description vanilla verifiably uses with sound files) and stops each voice after its
audible length; the silent pad means a late stop (a frame hitch) is never heard as a restart.
Run: python3 tools/make_gun_sounds.py
"""
import os
import subprocess
import sys
import tempfile
import wave

import numpy as np

SR = 44100
ROOT = os.path.join(os.path.dirname(__file__), "..")
OUT_DIR = os.path.join(ROOT, "mod", "art", "sound", "pog")
DATA_LUA = os.path.join(ROOT, "mod", "lua", "common", "pog_lib", "gun_sound_data.lua")
PAD_S = 0.4  # silence after each shot (s): margin for stopping the looping voice late

# per weapon: blast decay (s), low-pass of the blast (Hz), body sweep (Hz start, end, level), crack level,
# action tick level, tail length (s), overall gain
WEAPONS = {
    "pistol":   dict(decay=0.010, lp=5200, body=(220, 90, 0.35), crack=0.0, tick=0.06, tail=1.1, gain=0.85),
    "pistol40": dict(decay=0.012, lp=4800, body=(200, 85, 0.40), crack=0.0, tick=0.06, tail=1.2, gain=0.9),
    "rifle":    dict(decay=0.016, lp=7000, body=(170, 70, 0.45), crack=0.55, tick=0.03, tail=1.6, gain=1.0),
    "shotgun":  dict(decay=0.028, lp=3600, body=(140, 55, 0.70), crack=0.0, tick=0.08, tail=1.9, gain=1.0),
    "marksman": dict(decay=0.022, lp=6200, body=(150, 60, 0.60), crack=0.65, tick=0.04, tail=2.0, gain=1.0),
    "heavy":    dict(decay=0.034, lp=4200, body=(110, 40, 0.90), crack=0.75, tick=0.02, tail=2.6, gain=1.0),
}


def one_pole_lp(x, hz):
    a = np.exp(-2 * np.pi * hz / SR)
    y = np.empty_like(x)
    acc = 0.0
    for i, v in enumerate(x):
        acc = (1 - a) * v + a * acc
        y[i] = acc
    return y


def one_pole_hp(x, hz):
    return x - one_pole_lp(x, hz)


def env_exp(n, tau):
    t = np.arange(n) / SR
    return np.exp(-t / tau)


def n_wave(ms, rng):
    n = max(8, int(SR * ms / 1000))
    t = np.linspace(-1, 1, n)
    w = -t * (1 + 0.05 * rng.standard_normal(n))  # positive then negative lobe
    return w


def sweep(f0, f1, dur, rng):
    n = int(SR * dur)
    t = np.arange(n) / SR
    f = f1 + (f0 - f1) * np.exp(-t / (dur / 3))
    phase = 2 * np.pi * np.cumsum(f) / SR + rng.uniform(0, 2 * np.pi)
    return np.sin(phase) * env_exp(n, dur / 4)


def tail_ir(length, hf_damp_hz, rng, density_ms=0.0):
    """Diffuse decaying noise whose high end fades faster (air absorption / foliage)."""
    n = int(SR * length)
    noise = rng.standard_normal(n)
    e = env_exp(n, length / 6.5)
    # crossfade from bright to dark over the tail
    bright = one_pole_lp(noise, hf_damp_hz)
    dark = one_pole_lp(noise, hf_damp_hz / 5)
    mix = np.linspace(0, 1, n) ** 0.4
    ir = (bright * (1 - mix) + dark * mix) * e
    if density_ms > 0:
        ir[: int(SR * density_ms / 1000)] *= np.linspace(0, 1, int(SR * density_ms / 1000))
    return ir


def conv(x, ir):
    n = len(x) + len(ir) - 1
    size = 1 << (n - 1).bit_length()
    y = np.fft.irfft(np.fft.rfft(x, size) * np.fft.rfft(ir, size), size)[:n]
    return y


def dry_shot(p, rng):
    n = int(SR * 0.35)
    x = np.zeros(n)
    start = int(SR * 0.004)
    if p["crack"] > 0:
        c = n_wave(0.35, rng) * p["crack"]
        x[: len(c)] += c
        start = int(SR * 0.006)
    nw = n_wave(0.8, rng)
    x[start:start + len(nw)] += nw
    burst = rng.standard_normal(n - start) * env_exp(n - start, p["decay"])
    burst = one_pole_lp(burst, p["lp"]) * 1.6
    x[start:] += burst
    f0, f1, lvl = p["body"]
    b = sweep(f0, f1, 0.12, rng) * lvl
    x[start:start + len(b)] += b
    if p["tick"] > 0:
        at = start + int(SR * 0.045)
        tick = one_pole_hp(rng.standard_normal(int(SR * 0.004)), 2500) * env_exp(int(SR * 0.004), 0.0008)
        x[at:at + len(tick)] += tick * p["tick"]
    return x


def exterior(dry, p, rng):
    out = np.zeros(len(dry) + int(SR * p["tail"]) + SR // 2)
    out[: len(dry)] += dry
    # ground and building slap-back
    for delay_ms, g, lp in ((9, 0.45, 4000), (38, 0.22, 2600), (95, 0.16, 1800), (170, 0.10, 1400)):
        d = int(SR * delay_ms / 1000)
        refl = one_pole_lp(dry, lp) * g
        out[d:d + len(refl)] += refl
    tail = conv(dry, tail_ir(p["tail"], 2200, rng, density_ms=25)) * 0.05
    out[: len(tail)] += tail[: len(out)]
    return out


def interior(dry, p, rng):
    out = np.zeros(len(dry) + int(SR * p["tail"]) + SR // 2)
    # the cabin: dense, short, boomy
    cabin = np.zeros(int(SR * 0.12))
    for _ in range(60):
        d = int(rng.uniform(0.002, 0.015) * SR)
        cabin[d] += rng.uniform(-1, 1) * 0.5
    cabin += rng.standard_normal(len(cabin)) * env_exp(len(cabin), 0.025) * 0.15
    cabin = one_pole_lp(cabin, 2500)
    wet = conv(dry, cabin)
    body = one_pole_lp(dry, 1800) * 1.2
    out[: len(body)] += body
    out[: len(wet)] += wet[: len(out)] * 0.9
    # the world outside, through the glass
    tail = conv(one_pole_lp(dry, 900), tail_ir(p["tail"], 1500, rng, density_ms=30)) * 0.035
    out[: len(tail)] += tail[: len(out)]
    return np.tanh(out * 1.8) / 1.8  # soft saturation: the cabin overloads a little, not a loud spike


def finish(x, gain):
    x = x - np.mean(x)
    # fade out the last 50 ms and trim silence
    thresh = 10 ** (-60 / 20) * np.max(np.abs(x))
    idx = np.nonzero(np.abs(x) > thresh)[0]
    end = min(len(x), idx[-1] + int(0.05 * SR)) if len(idx) else len(x)
    x = x[:end]
    f = int(0.05 * SR)
    x[-f:] *= np.linspace(1, 0, f)
    return x / np.max(np.abs(x)) * 0.89 * gain  # -1 dBFS for the loudest


def write_ogg(path, x):
    pcm = (np.clip(x, -1, 1) * 32767).astype("<i2")
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        tmp_name = tmp.name
    with wave.open(tmp_name, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm.tobytes())
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", tmp_name, "-c:a", "libvorbis",
                    "-q:a", "5", path], check=True)
    os.unlink(tmp_name)


def write_data(lengths):
    lines = [
        "-- GENERATED by tools/make_gun_sounds.py: do not edit by hand, rerun the script.",
        "-- Audible length (s) of each gunshot file in /art/sound/pog/; every file is followed by PAD_S of silence.",
        "local M = {}",
        "",
        "M.DIR = \"/art/sound/pog/\"",
        "M.PAD_S = %.2f" % PAD_S,
        "M.LENGTH = {",
    ]
    for name in sorted(lengths):
        ext, int_ = lengths[name]
        lines.append("  %s = { ext = %.3f, int = %.3f }," % (name, ext, int_))
    lines += ["}", "", "return M", ""]
    with open(DATA_LUA, "w") as f:
        f.write("\n".join(lines))


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    lengths = {}
    for i, (name, p) in enumerate(sorted(WEAPONS.items())):
        rng = np.random.default_rng(1000 + i)
        dry = dry_shot(p, rng)
        for kind, fn in (("ext", exterior), ("int", interior)):
            x = finish(fn(dry, p, np.random.default_rng(2000 + i)), p["gain"] * (0.8 if kind == "int" else 1.0))
            length = len(x) / SR
            lengths.setdefault(name, [0, 0])[0 if kind == "ext" else 1] = length
            path = os.path.join(OUT_DIR, "gun_%s_%s.ogg" % (name, kind))
            write_ogg(path, np.concatenate([x, np.zeros(int(PAD_S * SR))]))
            print("wrote", os.path.relpath(path), "%.2f s + %.1f s pad" % (length, PAD_S))
    write_data(lengths)
    return 0


if __name__ == "__main__":
    sys.exit(main())

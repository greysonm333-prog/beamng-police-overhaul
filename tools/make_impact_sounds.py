#!/usr/bin/env python3
"""Synthesize the mod's bullet impact sounds (no recordings: every sample is computed here).

Vanilla BeamNG has no bullet sounds. Until now a round hitting a car played the game's generic "part
impact" crash clunk and a ricochet played the same clunk pitched up. These are purpose-built, layered the way
game audio builds impacts (transient + body + tail):

  metal_ext  a round punching sheet steel, heard from outside: sharp tick, a short inharmonic "tonk" of the
             panel, a low thud, a little grit;
  metal_int  the same hit heard inside the car that is hit: a heavy thump, the panel ringing longer and
             duller, close cabin reflections, a small rattle;
  ricochet   a ping and the falling whine of a tumbling round ("pyeeew");
  plastic    a dull knock (bumpers, trim);
  tire       a thud and a short hiss;
  world      a round stopped by concrete or asphalt: crack, thud and a sprinkle of grit;
  snap       the supersonic crack of a round passing close by, with its ground echo.

Output: mod/art/sound/pog/hit_<name>_<n>.ogg (44.1 kHz mono Vorbis, PAD_S of silence after each sound) and
mod/lua/common/pog_lib/impact_sound_data.lua (audible length of every file). Deterministic (fixed seeds).

Run: python3 tools/make_impact_sounds.py
"""
import os
import subprocess
import tempfile
import wave

import numpy as np

SR = 44100
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
OUT_DIR = os.path.join(ROOT, "mod", "art", "sound", "pog")
DATA_LUA = os.path.join(ROOT, "mod", "lua", "common", "pog_lib", "impact_sound_data.lua")
PAD_S = 0.05          # silence after each sound (s)
PEAK = 0.89           # -1 dBFS
TRIM_DB = -55         # files end where the 5 ms envelope falls this far below the peak
FADE_S = 0.012        # fade-out at the end of each file
VARIANTS = {"metal_ext": 4, "metal_int": 3, "ricochet": 4, "ricochet_heavy": 4, "plastic": 2, "tire": 2, "world": 3,
            "snap": 3}
# Seed group per sound. Fixed numbers (not the position in the sorted list), so adding a sound never changes
# the files of the others: 1-7 are the 2026-12-09 set in its old order.
SEED = {"metal_ext": 1, "metal_int": 2, "plastic": 3, "ricochet": 4, "snap": 5, "tire": 6, "world": 7,
        "ricochet_heavy": 8}


def t_axis(seconds):
    return np.arange(int(SR * seconds)) / SR


def band(x, lo=None, hi=None, order=4):
    """Zero-phase band limit in the frequency domain (Butterworth-shaped magnitude)."""
    spec = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / SR)
    gain = np.ones_like(f)
    if lo:
        gain *= 1 / np.sqrt(1 + (lo / np.maximum(f, 1e-6)) ** (2 * order))
    if hi:
        gain *= 1 / np.sqrt(1 + (f / hi) ** (2 * order))
    return np.fft.irfft(spec * gain, len(x))


def burst(rng, seconds, tau, lo=None, hi=None, attack=0.0003):
    """Filtered noise with a fast attack and an exponential decay (tau, s)."""
    t = t_axis(seconds)
    x = band(rng.standard_normal(len(t)), lo, hi)
    env = np.minimum(1, t / attack) * np.exp(-t / tau)
    return x / (np.max(np.abs(x)) + 1e-12) * env


def modes(rng, seconds, f0, ratios, taus, amps, jitter=0.03):
    """A struck object: decaying partials at f0 x ratios (slightly detuned), random phases."""
    t = t_axis(seconds)
    out = np.zeros(len(t))
    for ratio, tau, amp in zip(ratios, taus, amps):
        f = f0 * ratio * (1 + rng.uniform(-jitter, jitter))
        out += amp * np.sin(2 * np.pi * f * t + rng.uniform(0, 2 * np.pi)) * np.exp(-t / (tau * rng.uniform(0.8, 1.2)))
    return out * np.minimum(1, t / 0.0004)


def tone(seconds, f_start, f_end, tau_f, tau_a, attack=0.001):
    """A sine sliding from f_start to f_end (time constant tau_f) with an exponential decay tau_a."""
    t = t_axis(seconds)
    f = f_end + (f_start - f_end) * np.exp(-t / tau_f)
    phase = 2 * np.pi * np.cumsum(f) / SR
    return np.sin(phase) * np.minimum(1, t / attack) * np.exp(-t / tau_a), f


def mix(*layers):
    n = max(len(layer) + int(SR * delay) for _, layer, delay in layers)
    out = np.zeros(n)
    for gain, layer, delay in layers:
        start = int(SR * delay)
        end = min(n, start + len(layer))
        out[start:end] += gain * layer[:end - start]
    return out


def saturate(x, drive):
    x = x / (np.max(np.abs(x)) + 1e-12)
    return np.tanh(drive * x) / np.tanh(drive)


def finish(x):
    """Remove DC, trim the silent tail, fade out, normalize."""
    x = x - np.mean(x)
    win = max(1, int(SR * 0.005))
    env = np.convolve(np.abs(x), np.ones(win) / win, mode="same")
    above = np.nonzero(env > np.max(env) * 10 ** (TRIM_DB / 20))[0]
    x = x[:min(len(x), above[-1] + win)] if len(above) else x
    fade = min(len(x), int(SR * FADE_S))
    x[-fade:] *= np.linspace(1, 0, fade)
    return x / np.max(np.abs(x)) * PEAK


def metal_ext(rng):
    f0 = rng.uniform(380, 620)
    tick = burst(rng, 0.03, 0.0015, lo=1500)
    tonk = modes(rng, 0.45, f0, (1, 1.59, 2.14, 2.83, 3.9, 5.4), (0.045, 0.035, 0.028, 0.020, 0.014, 0.009),
                 (1, 0.7, 0.5, 0.4, 0.3, 0.2))
    thud, _ = tone(0.15, rng.uniform(170, 220), rng.uniform(120, 150), 0.02, 0.025)
    grit = burst(rng, 0.06, 0.008, lo=2000, hi=7000)
    x = mix((1.0, tick, 0), (0.55, tonk, 0.0004), (0.8, thud, 0), (0.45, grit, 0.0008))
    return band(saturate(x, 2.0), hi=9000)


def metal_int(rng):
    f0 = rng.uniform(220, 320)
    snap = burst(rng, 0.04, 0.003, hi=4000)
    thump, _ = tone(0.3, rng.uniform(110, 140), rng.uniform(62, 80), 0.03, 0.055)
    ring = modes(rng, 0.8, f0, (1, 1.47, 2.09, 2.56, 3.4), (0.12, 0.09, 0.07, 0.05, 0.035), (1, 0.8, 0.6, 0.45, 0.3))
    dry = mix((0.9, snap, 0), (1.2, thump, 0), (0.5, ring, 0.0005))
    # the cabin: a few very early reflections off glass and roof
    x = mix((1.0, dry, 0), (0.4, dry, 0.003), (0.3, dry, 0.0055), (0.2, dry, 0.008))
    # trim rattling for a moment after the hit
    for _ in range(int(rng.integers(2, 5))):
        x = mix((1.0, x, 0), (rng.uniform(0.05, 0.11), burst(rng, 0.01, 0.0012, lo=900, hi=4500),
                              rng.uniform(0.02, 0.09)))
    return band(saturate(x, 2.5), hi=5000)


def ricochet(rng):
    ping = modes(rng, 0.12, rng.uniform(2200, 3500), (1, 1.33, 1.8), (0.03, 0.02, 0.012), (1, 0.7, 0.5))
    tick = burst(rng, 0.02, 0.001, lo=2500)
    length = rng.uniform(0.45, 0.7)
    whine, f = tone(length, rng.uniform(4200, 5600), rng.uniform(1600, 2300), rng.uniform(0.10, 0.18),
                    rng.uniform(0.16, 0.26), attack=0.004)
    t = t_axis(length)
    # the tumbling round flutters, slower as it loses speed
    flutter_rate = rng.uniform(38, 60) * (0.55 + 0.45 * np.exp(-t / 0.25))
    flutter = 1 + 0.45 * np.sin(2 * np.pi * np.cumsum(flutter_rate) / SR + rng.uniform(0, 6.28))
    second = np.sin(2 * np.pi * np.cumsum(2 * f) / SR) * np.exp(-t / 0.12) * 0.25
    air = burst(rng, length, 0.12, lo=3000, hi=9000, attack=0.004) * 0.18
    body = (whine + second) * flutter + air
    x = mix((0.9, tick, 0), (0.6, ping, 0), (0.75, body, 0.004))
    return band(saturate(x, 1.4), lo=700, hi=11000)


def plastic(rng):
    knock = burst(rng, 0.05, 0.006, hi=900)
    body = modes(rng, 0.2, rng.uniform(260, 380), (1, 1.7, 2.6), (0.03, 0.02, 0.012), (1, 0.6, 0.35))
    tick = burst(rng, 0.01, 0.001, lo=1500, hi=5000)
    return band(saturate(mix((1.0, knock, 0), (0.6, body, 0), (0.35, tick, 0)), 1.8), hi=6000)


def tire(rng):
    thud, _ = tone(0.2, rng.uniform(130, 160), rng.uniform(85, 105), 0.02, 0.03)
    slap = burst(rng, 0.05, 0.01, lo=300, hi=1500)
    hiss = burst(rng, 0.5, 0.12, lo=3000, attack=0.01)
    return band(saturate(mix((1.0, thud, 0), (0.7, slap, 0), (0.25, hiss, 0.01)), 1.6), hi=10000)


def world(rng):
    crack = burst(rng, 0.04, 0.005, lo=1200, hi=8000)
    thud = burst(rng, 0.12, 0.025, hi=300)
    x = mix((1.0, crack, 0), (0.7, thud, 0))
    # grit and chips landing
    for i in range(int(rng.integers(4, 8))):
        x = mix((1.0, x, 0), (rng.uniform(0.08, 0.2) * (1 - i * 0.08), burst(rng, 0.008, 0.001, lo=3000, hi=9000),
                              rng.uniform(0.015, 0.14)))
    return band(saturate(x, 1.8), hi=10000)


def snap(rng):
    crack = burst(rng, 0.01, 0.0007, lo=2000, attack=0.00008)
    echo_delay = rng.uniform(0.002, 0.004)       # the same crack off the ground
    zipp = burst(rng, 0.2, 0.025, lo=3000, hi=9000, attack=0.002)
    x = mix((1.0, crack, 0), (0.4, band(crack, hi=6000), echo_delay), (0.15, zipp, 0.001))
    return band(saturate(x, 2.2), lo=500)


def ricochet_heavy(rng):
    """Rifle rounds, slugs and heavier (Greyson 2026-12-10: heavy guns must not ping like an SMG): a hard crack,
    a lower clang and a longer, deeper howl that drops further, with more body under it."""
    crack = burst(rng, 0.035, 0.0022, lo=900, hi=8000)
    clang = modes(rng, 0.22, rng.uniform(900, 1400), (1, 1.41, 1.93, 2.7), (0.06, 0.045, 0.03, 0.018),
                  (1, 0.75, 0.5, 0.3))
    thud, _ = tone(0.12, rng.uniform(150, 190), rng.uniform(70, 95), 0.02, 0.03)
    length = rng.uniform(0.8, 1.1)
    howl, f = tone(length, rng.uniform(2300, 3000), rng.uniform(650, 950), rng.uniform(0.20, 0.32),
                   rng.uniform(0.28, 0.4), attack=0.006)
    t = t_axis(length)
    flutter_rate = rng.uniform(22, 34) * (0.5 + 0.5 * np.exp(-t / 0.4))
    flutter = 1 + 0.55 * np.sin(2 * np.pi * np.cumsum(flutter_rate) / SR + rng.uniform(0, 6.28))
    sub = np.sin(2 * np.pi * np.cumsum(0.5 * f) / SR) * np.exp(-t / 0.3) * 0.35
    air = burst(rng, length, 0.2, lo=1500, hi=6000, attack=0.006) * 0.22
    body = (howl + sub) * flutter + air
    x = mix((1.0, crack, 0), (0.6, clang, 0.0005), (0.7, thud, 0), (0.8, body, 0.006))
    return band(saturate(x, 1.8), lo=300, hi=9000)


MAKERS = {"metal_ext": metal_ext, "metal_int": metal_int, "ricochet": ricochet, "ricochet_heavy": ricochet_heavy,
          "plastic": plastic, "tire": tire, "world": world, "snap": snap}


def write_ogg(path, x):
    pcm = (np.clip(np.concatenate([x, np.zeros(int(PAD_S * SR))]), -1, 1) * 32767).astype("<i2")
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


def write_data(table):
    lines = [
        "-- GENERATED by tools/make_impact_sounds.py: do not edit by hand, rerun the script.",
        "-- Synthesized bullet impact sounds (no recordings; see docs/weapons/SOUNDS.md).",
        "-- LENGTH[name][n] = audible length (s) of hit_<name>_<n>.ogg in DIR; each file is followed by PAD_S",
        "-- of silence.",
        "local M = {}",
        "",
        "M.DIR = \"/art/sound/pog/\"",
        "M.PAD_S = %.2f" % PAD_S,
        "M.LENGTH = {",
    ]
    for name in sorted(table):
        lines.append("  %s = { %s }," % (name, ", ".join("%.3f" % v for v in table[name])))
    lines += ["}", "", "return M", ""]
    with open(DATA_LUA, "w") as f:
        f.write("\n".join(lines))


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    table = {}
    for name in sorted(VARIANTS):
        table[name] = []
        for n in range(1, VARIANTS[name] + 1):
            rng = np.random.default_rng(1000 * SEED[name] + n)
            x = finish(MAKERS[name](rng))
            write_ogg(os.path.join(OUT_DIR, "hit_%s_%d.ogg" % (name, n)), x)
            table[name].append(len(x) / SR)
            print("hit_%s_%d.ogg  %.3f s" % (name, n, len(x) / SR))
    write_data(table)


if __name__ == "__main__":
    main()

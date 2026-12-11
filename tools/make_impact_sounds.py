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
VARIANTS = {"ricochet": 4, "ricochet_heavy": 4, "world": 3, "snap": 3,
            "panel_ext": 4, "panel_int": 4, "block_ext": 3, "block_int": 2, "radiator_ext": 2, "radiator_int": 2,
            "tank_ext": 3, "tank_int": 2, "rim_ext": 3, "rim_int": 2, "tire_ext": 3, "tire_int": 2,
            "plastic_ext": 3, "plastic_int": 2, "cabin_int": 4, "glassrain_ext": 3, "glassrain_int": 3,
            "drip_ext": 2, "brass_small": 4, "brass_large": 3, "shell": 3, "ring": 1}
# Seed group per sound. Fixed numbers (not the position in the sorted list), so adding a sound never changes
# the files of the others: 1-7 are the 2026-12-09 set in its old order.
SEED = {"plastic": 3, "ricochet": 4, "snap": 5, "world": 7, "ricochet_heavy": 8,
        "panel_ext": 11, "panel_int": 12, "block_ext": 13, "block_int": 14, "radiator_ext": 15, "radiator_int": 16,
        "tank_ext": 17, "tank_int": 18, "rim_ext": 19, "rim_int": 20, "tire_ext": 21, "tire_int": 22,
        "plastic_ext": 23, "plastic_int": 24, "cabin_int": 25, "glassrain_ext": 26, "glassrain_int": 27,
        "drip_ext": 28, "brass_small": 29, "brass_large": 30, "shell": 31, "ring": 32}


def t_axis(seconds):
    return np.arange(int(SR * seconds)) / SR


def band(x, lo=None, hi=None, order=4):
    """Zero-phase band limit in the frequency domain (Butterworth-shaped magnitude). The signal is zero-padded
    to twice its length first: without it the filter wraps around and a hit's attack leaks into the end of
    the file (a faint click at the very end; found 2026-12-11)."""
    n = len(x)
    spec = np.fft.rfft(x, 2 * n)
    f = np.fft.rfftfreq(2 * n, 1 / SR)
    gain = np.ones_like(f)
    if lo:
        gain *= 1 / np.sqrt(1 + (lo / np.maximum(f, 1e-6)) ** (2 * order))
    if hi:
        gain *= 1 / np.sqrt(1 + (f / hi) ** (2 * order))
    return np.fft.irfft(spec * gain, 2 * n)[:n]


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
    return end_fade(out * np.minimum(1, t / 0.0004))


def end_fade(x, share=0.15):
    """Fade the last share of a layer to zero, so a layer cut off at the end of its buffer does not click."""
    n = max(1, int(len(x) * share))
    x = x.copy()
    x[-n:] *= np.cos(np.linspace(0, np.pi / 2, n)) ** 2
    return x


def tone(seconds, f_start, f_end, tau_f, tau_a, attack=0.001):
    """A sine sliding from f_start to f_end (time constant tau_f) with an exponential decay tau_a."""
    t = t_axis(seconds)
    f = f_end + (f_start - f_end) * np.exp(-t / tau_f)
    phase = 2 * np.pi * np.cumsum(f) / SR
    return end_fade(np.sin(phase) * np.minimum(1, t / attack) * np.exp(-t / tau_a)), f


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


# --- Car parts (2026-12-11, Greyson: "what gunshots sound like hitting your car, and different parts of your car") --
# Each part is modelled on what it physically is: a struck object rings at its own modes (thin sheet steel: many
# dense modes that die in tens of ms because of the sound deadening; a cast block: few, very damped; an alloy rim:
# few, long, bright), on top of the penetration crack (a round punches through in microseconds, so the crack is
# broadband). The "_int" version of a part is the same hit heard from inside that car (cabin()).


VARI = [1]  # variant number of the sound being made (main sets it)


def modal_cloud(rng, seconds, f_lo, f_hi, count, tau_1k, slope=0.6, tilt=0.3, tau_max=None):
    """Many decaying modes spread log-uniformly over f_lo..f_hi (a plate or shell): decay time tau_1k at 1 kHz,
    shorter for higher modes (tau ~ f^-slope), amplitude falling as f^-tilt, random sign and phase."""
    t = t_axis(seconds)
    out = np.zeros(len(t))
    for f in np.exp(rng.uniform(np.log(f_lo), np.log(f_hi), count)):
        tau = tau_1k * (f / 1000.0) ** (-slope) * rng.uniform(0.7, 1.3)
        if tau_max:
            tau = min(tau, tau_max)
        amp = (f / 1000.0) ** (-tilt) * rng.uniform(0.3, 1.0) * (1 if rng.random() < 0.5 else -1)
        out += amp * np.sin(2 * np.pi * f * t + rng.uniform(0, 2 * np.pi)) * np.exp(-t / tau)
    return end_fade(out * np.minimum(1, t / 0.0003))


def crack(rng, tau=0.00025, lo=600):
    """The penetration: a near-instant broadband click (a spike and a very short noise tail)."""
    x = burst(rng, 0.02, tau, lo=lo, attack=0.00002)
    x[0:2] += np.array([1.0, -0.6])
    return x


def rattle(rng, x, count, lo=900, hi=4500, level=(0.04, 0.1), span=(0.02, 0.12)):
    """Loose trim and parts buzzing for a moment after a hit: a few small, delayed clicks."""
    for _ in range(count):
        x = mix((1.0, x, 0), (rng.uniform(*level), burst(rng, 0.012, 0.0012, lo=lo, hi=hi), rng.uniform(*span)))
    return x


def cabin(rng, x, low_hz=75, thump=1.0, cutoff=3800):
    """The same hit heard from inside the car that is hit: the shell drives the cabin like a drum (a low
    thump), the highs are blocked by trim and glass, close reflections off glass and roof (2-9 ms)."""
    boom, _ = tone(0.35, low_hz * 1.6, low_hz, 0.025, 0.06)
    dry = mix((1.0, band(x, hi=cutoff), 0), (0.9 * thump, boom, 0))
    wet = mix((1.0, dry, 0), (0.45, dry, 0.0022), (0.33, dry, 0.0041), (0.24, dry, 0.0063), (0.16, dry, 0.0088))
    return rattle(rng, wet, int(rng.integers(2, 5)))


def panel(rng):
    """Sheet steel (door, fender, quarter, hood, roof): a hard crack, a short metallic "thwack" of dense plate
    modes, the panel's low bong and, for a door, the hollow box ringing behind it. Variants alternate the
    character: 1 door, 2 hood/roof (bigger, lower, longer), 3 fender (tight, bright), 4 door."""
    kind = ("door", "hood", "fender", "door")[(VARI[0] - 1) % 4]
    big = {"door": 1.0, "hood": 1.45, "fender": 0.75}[kind]
    ring = modal_cloud(rng, 0.9, 260 / big, 7000, 46, 0.06 * big, slope=0.55, tilt=0.25, tau_max=0.1 * big)
    bong = modes(rng, 0.9, rng.uniform(75, 120) / big, (1, 1.52, 2.31, 3.1), (0.07 * big, 0.055 * big, 0.04, 0.03),
                 (1, 0.7, 0.45, 0.3))
    layers = [(1.0, crack(rng), 0), (0.55, burst(rng, 0.03, 0.0016, lo=1800, hi=9000), 0.0002),
              (0.8, ring, 0.0003), (0.5, bong, 0.0005)]
    if kind == "door":
        cav, _ = tone(0.25, rng.uniform(260, 300), rng.uniform(210, 240), 0.03, 0.045)
        layers.append((0.35, cav, 0.001))
    x = mix(*layers)
    return band(saturate(x, 2.2), lo=45, hi=12000)


def panel_int(rng):
    return band(saturate(cabin(rng, panel(rng), low_hz=rng.uniform(62, 78), thump=1.1), 2.4), lo=30, hi=6000)


def block(rng):
    """Cast iron or aluminium engine block (also the oil pan under it): a hard crack and a dead, heavy clunk:
    few, strongly damped modes, no ring."""
    clunk = modal_cloud(rng, 0.25, 500, 4200, 14, 0.016, slope=0.3, tilt=0.2, tau_max=0.025)
    low, _ = tone(0.15, rng.uniform(190, 240), rng.uniform(120, 150), 0.012, 0.018)
    chips = burst(rng, 0.05, 0.004, lo=2500, hi=9000)
    x = mix((1.0, crack(rng, tau=0.0004, lo=400), 0), (0.9, clunk, 0.0002), (0.7, low, 0), (0.3, chips, 0.001))
    return band(saturate(x, 2.0), lo=60, hi=10000)


def block_int(rng):
    # through the firewall and dash: mostly the low clunk
    return band(saturate(cabin(rng, band(block(rng), hi=2200), low_hz=85, thump=0.7), 2.0), lo=35, hi=4000)


def radiator(rng):
    """Radiator or oil cooler (thin aluminium tubes and fins): a soft, crunchy punch, then the hiss and spatter
    of hot coolant spraying out under pressure for a couple of seconds."""
    punch = burst(rng, 0.05, 0.007, lo=250, hi=3500)
    fins = np.zeros(int(SR * 0.03))
    for _ in range(40):
        i = int(rng.uniform(0, 0.022) * SR)
        fins[i] += rng.uniform(-1, 1)
    fins = band(fins, lo=2500, hi=10000)
    length = rng.uniform(2.0, 2.6)
    t = t_axis(length)
    # spray: a coloured hiss (most of it 2.5-6 kHz, like steam), sputtering as steam and liquid alternate
    spray = band(rng.standard_normal(len(t)), lo=2500, hi=6000, order=2)
    spray = spray / np.max(np.abs(spray))
    sputter = band(rng.standard_normal(len(t)), lo=3, hi=16)
    sputter = 0.7 + 0.3 * sputter / (np.max(np.abs(sputter)) + 1e-12)
    env = np.minimum(1, t / 0.05) * np.exp(-t / rng.uniform(0.7, 1.0))
    hiss = end_fade(spray * sputter * env)
    x = mix((1.0, crack(rng, tau=0.0002), 0), (0.8, punch, 0), (0.45, fins, 0.0005), (0.16, hiss, 0.012))
    return band(saturate(x, 1.7), lo=120, hi=11000)


def radiator_int(rng):
    return band(saturate(cabin(rng, band(radiator(rng), hi=3000), low_hz=90, thump=0.5), 1.8), lo=40, hi=4500)


def tank(rng):
    """Fuel tank: a puncture tick and a hollow drum "bonk" (the tank's air volume and walls; duller when
    full), a little slosh."""
    body = modes(rng, 0.7, rng.uniform(115, 170), (1, 1.43, 2.05, 2.74), (0.13, 0.09, 0.06, 0.04),
                 (1, 0.65, 0.4, 0.25))
    shell = modal_cloud(rng, 0.4, 350, 2200, 18, 0.045, slope=0.5, tilt=0.4)
    length = 0.5
    t = t_axis(length)
    slosh = band(rng.standard_normal(len(t)), lo=120, hi=700) * (0.5 + 0.5 * np.sin(2 * np.pi * 4.2 * t)) \
        * np.minimum(1, t / 0.06) * np.exp(-t / 0.18)
    slosh = slosh / np.max(np.abs(slosh))
    x = mix((0.8, crack(rng, tau=0.0003), 0), (1.0, body, 0.0004), (0.45, shell, 0.0002), (0.12, slosh, 0.03))
    return band(saturate(x, 2.0), lo=50, hi=9000)


def tank_int(rng):
    return band(saturate(cabin(rng, band(tank(rng), hi=1600), low_hz=70, thump=0.8), 2.0), lo=30, hi=3500)


def rim(rng):
    """Alloy wheel rim: a crack and a bright, ringing "ping" (a stiff ring of metal: few modes). The mounted
    tyre damps the rim, so it rings far shorter than a loose wheel would."""
    f0 = rng.uniform(1150, 1500)
    ping = modes(rng, 1.0, f0, (1, 2.32, 3.9, 5.6, 7.4), (0.16, 0.11, 0.07, 0.045, 0.03), (1, 0.75, 0.5, 0.32, 0.2),
                 jitter=0.02)
    shimmer = modal_cloud(rng, 0.5, 2500, 9000, 12, 0.05, slope=0.4, tilt=0.2)
    x = mix((1.0, crack(rng, tau=0.0002, lo=1000), 0), (0.85, ping, 0.0002), (0.3, shimmer, 0.0002))
    return band(saturate(x, 1.7), lo=250, hi=13000)


def rim_int(rng):
    return band(saturate(cabin(rng, band(rim(rng), hi=3500), low_hz=95, thump=0.5), 1.8), lo=40, hi=5000)


def tire(rng):
    """Tyre: a dull rubber "thup" (no ring at all) and the rush of air out of the hole."""
    thud, _ = tone(0.2, rng.uniform(140, 175), rng.uniform(80, 100), 0.015, 0.028)
    slap = burst(rng, 0.05, 0.006, lo=250, hi=1400)
    hiss = end_fade(burst(rng, 0.9, 0.22, lo=2500, hi=8000, attack=0.008))
    x = mix((0.5, crack(rng, tau=0.00015, lo=1500), 0), (1.0, thud, 0), (0.7, slap, 0), (0.14, hiss, 0.008))
    return band(saturate(x, 1.6), lo=45, hi=11000)


def tire_int(rng):
    return band(saturate(cabin(rng, band(tire(rng), hi=2500), low_hz=80, thump=0.6), 1.7), lo=30, hi=4500)


def plastic(rng):
    """Plastic bumper cover or trim: a duller "pock" (heavily damped, low modes), a small crack and the
    cover rattling on its clips."""
    pock = modal_cloud(rng, 0.25, 160, 1400, 12, 0.03, slope=0.5, tilt=0.6, tau_max=0.04)
    snapx = burst(rng, 0.02, 0.0025, lo=1200, hi=6000)
    x = mix((0.6, crack(rng, tau=0.00015, lo=1200), 0), (1.0, pock, 0.0002), (0.45, snapx, 0.0003))
    x = rattle(rng, x, int(rng.integers(3, 6)), lo=600, hi=3500, level=(0.06, 0.14), span=(0.025, 0.16))
    return band(saturate(x, 1.8), lo=80, hi=9000)


def plastic_int(rng):
    return band(saturate(cabin(rng, band(plastic(rng), hi=2500), low_hz=85, thump=0.5), 1.8), lo=35, hi=4500)


def cabin_hit(rng):
    """A round that gets into the cabin and ends in the seat foam or the dash, heard by the driver: a muffled
    thump and a puff of fabric (seat), or a sharp dash-plastic crack with a rattle (dash). Variants 1-2 seat,
    3-4 dash."""
    if VARI[0] <= 2:
        thump = burst(rng, 0.12, 0.022, hi=520)
        puff = burst(rng, 0.08, 0.012, lo=300, hi=2200)
        x = mix((1.0, thump, 0), (0.45, puff, 0.001), (0.25, crack(rng, tau=0.0001, lo=2000), 0))
    else:
        dash = modal_cloud(rng, 0.2, 300, 2600, 14, 0.02, slope=0.4, tilt=0.5, tau_max=0.03)
        x = mix((0.9, crack(rng, tau=0.0002, lo=900), 0), (1.0, dash, 0.0002),
                (0.5, burst(rng, 0.03, 0.003, lo=1500, hi=6000), 0.0002))
        x = rattle(rng, x, int(rng.integers(3, 6)), level=(0.08, 0.16))
    wet = mix((1.0, x, 0), (0.4, x, 0.0021), (0.28, x, 0.0047), (0.18, x, 0.0079))
    return band(saturate(wet, 2.0), lo=35, hi=7000)


def glassrain(rng, inside=False):
    """Tempered glass after a side window shatters: a cascade of small cubes falling onto the door, sill and
    seat for about a second (each a tiny, very short high ring), densest at first."""
    length = rng.uniform(0.9, 1.3)
    n = int(SR * length)
    out = np.zeros(n)
    tt = 0.0
    while True:
        tt += rng.exponential(0.006 * np.exp(tt / 0.32))
        if tt >= length - 0.03:
            break
        k = modes(rng, 0.03, rng.uniform(3500, 9500), (1, 1.37, 2.1), (0.006, 0.004, 0.003), (1, 0.6, 0.4),
                  jitter=0.05)
        g = rng.uniform(0.2, 1.0) * np.exp(-tt / 0.45)
        i = int(tt * SR)
        out[i:i + len(k)] += g * k[:n - i]
    crunch = burst(rng, length, 0.25, lo=3000, hi=11000, attack=0.002) * 0.25
    x = out / (np.max(np.abs(out)) + 1e-12) + crunch
    if inside:
        x = mix((1.0, band(x, hi=8000), 0), (0.35, band(x, hi=8000), 0.0031), (0.2, band(x, hi=6000), 0.0062))
    return band(x, lo=1800, hi=12000)


def glassrain_int(rng):
    return glassrain(rng, inside=True)


def drip(rng):
    """Fuel running out of a holed tank: irregular drips onto the road and a thin trickle, for a few seconds."""
    length = rng.uniform(2.6, 3.2)
    n = int(SR * length)
    out = np.zeros(n)
    tt = rng.uniform(0.02, 0.08)
    while tt < length - 0.05:
        dur = 0.03
        t = t_axis(dur)
        f = rng.uniform(550, 800) * (1 + 1.4 * (1 - np.exp(-t / 0.006)))  # a drop's bubble: pitch rising
        plip = np.sin(2 * np.pi * np.cumsum(f) / SR) * np.minimum(1, t / 0.0006) * np.exp(-t / 0.008)
        i = int(tt * SR)
        out[i:i + len(plip)] += rng.uniform(0.5, 1.0) * plip[:n - i]
        tt += rng.uniform(0.07, 0.22)
    t = t_axis(length)
    trickle = band(rng.standard_normal(n), lo=900, hi=4500) * (0.5 + 0.5 * band(rng.standard_normal(n), hi=12) / 0.05)
    trickle = trickle / (np.max(np.abs(trickle)) + 1e-12) * 0.25
    x = (out / (np.max(np.abs(out)) + 1e-12) + trickle) * np.minimum(1, t / 0.15) * np.exp(-t / 2.5)
    return band(x, lo=300, hi=8000)


def casing(rng, f0_range, hits=(3, 5), ring=0.06, hull=False):
    """A spent case landing in the car: a first hard strike on the dash or console, then bounces at shrinking
    gaps and levels, then a short roll. Brass rings (thin tube: a few inharmonic modes); a shotgun hull is a
    plastic thud with a small brass-head tick."""
    total = 0.7
    n = int(SR * total)
    out = np.zeros(n)
    f0 = rng.uniform(*f0_range)
    tt, gap, amp = 0.0, rng.uniform(0.08, 0.12), 1.0
    for _ in range(int(rng.integers(hits[0], hits[1] + 1))):
        if hull:
            k = mix((1.0, modal_cloud(rng, 0.06, 350, 1100, 5, 0.012, tilt=0.3, tau_max=0.015), 0),
                    (0.35, modes(rng, 0.05, f0, (1, 1.6), (0.012, 0.008), (1, 0.5)), 0))
        else:
            k = modes(rng, 0.3, f0, (1, 1.59, 2.75, 3.9), (ring, ring * 0.7, ring * 0.45, ring * 0.3),
                      (1, 0.6, 0.45, 0.25), jitter=0.015)
            k = mix((1.0, k, 0), (0.4, burst(rng, 0.004, 0.0004, lo=3000), 0))
        i = int(tt * SR)
        if i >= n:
            break
        out[i:i + len(k)] += amp * k[:n - i]
        tt += gap
        gap *= rng.uniform(0.5, 0.68)
        amp *= rng.uniform(0.35, 0.55)
    return band(out, lo=300 if hull else 1200, hi=14000)


def brass_small(rng):
    return casing(rng, (5200, 6800), ring=0.05)


def brass_large(rng):
    return casing(rng, (3000, 4200), ring=0.08)


def shell(rng):
    return casing(rng, (2600, 3400), hits=(2, 3), hull=True)


def ring(rng):
    """Ringing ears after shots fired in a closed car (played once and faded by the game side): a steady
    ~4 kHz tone with a faint second tone and a narrow band of hiss, slowly fading."""
    length = 6.0
    t = t_axis(length)
    f1 = 3950 * (1 + 0.0025 * np.sin(2 * np.pi * 0.35 * t))
    tone1 = np.sin(2 * np.pi * np.cumsum(f1) / SR)
    tone2 = 0.25 * np.sin(2 * np.pi * np.cumsum(f1 * 1.545) / SR)
    hiss = band(rng.standard_normal(len(t)), lo=3300, hi=4800)
    hiss = hiss / np.max(np.abs(hiss)) * 0.12
    env = np.minimum(1, t / 0.05) * np.exp(-t / 1.7)
    return (tone1 + tone2 + hiss) * env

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


MAKERS = {"ricochet": ricochet, "ricochet_heavy": ricochet_heavy, "world": world, "snap": snap,
          "panel_ext": panel, "panel_int": panel_int, "block_ext": block, "block_int": block_int,
          "radiator_ext": radiator, "radiator_int": radiator_int, "tank_ext": tank, "tank_int": tank_int,
          "rim_ext": rim, "rim_int": rim_int, "tire_ext": tire, "tire_int": tire_int, "plastic_ext": plastic,
          "plastic_int": plastic_int, "cabin_int": cabin_hit, "glassrain_ext": glassrain,
          "glassrain_int": glassrain_int, "drip_ext": drip, "brass_small": brass_small, "brass_large": brass_large,
          "shell": shell, "ring": ring}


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
    keep = {"hit_%s_%d.ogg" % (name, n) for name in VARIANTS for n in range(1, VARIANTS[name] + 1)}
    for old in os.listdir(OUT_DIR):
        if old.startswith("hit_") and old.endswith(".ogg") and old not in keep:
            os.unlink(os.path.join(OUT_DIR, old))  # a sound that was renamed or dropped
    table = {}
    for name in sorted(VARIANTS):
        table[name] = []
        for n in range(1, VARIANTS[name] + 1):
            rng = np.random.default_rng(1000 * SEED[name] + n)
            VARI[0] = n
            x = finish(MAKERS[name](rng))
            write_ogg(os.path.join(OUT_DIR, "hit_%s_%d.ogg" % (name, n)), x)
            table[name].append(len(x) / SR)
            print("hit_%s_%d.ogg  %.3f s" % (name, n, len(x) / SR))
    write_data(table)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Build the mod's gunshot sounds from real recordings (Free Firearm Sound Library, CC0 1.0).

Source: "The Free Firearm Sound Library" by Still North Media (Kickstarter 2014), released CC0 1.0 (public
domain). Mirror used: https://github.com/buddingmonkey/FreeFirearmsSFXLibrary, folder "Prepared SFX", two
tracks of each gun: "near distance, front of shooter" and "mid distance, front of shooter" (96 kHz / 24-bit
stereo, 2-4 single shots per track). Credit is not required by CC0 but is kept in docs/weapons/SOUNDS.md.

Version 2 (2026-12-09, Greyson's run: "audio still is terrible"). The near track alone is a ~40 ms click that
falls 50 dB within 60 ms: no body and no tail, so in game a shot was a thin tick. Game gunshots are layered;
each variant is now built from:

  crack  the near-mic shot (the transient);
  body   the matching mid-mic shot, aligned on its onset (low-mid weight and its own echoes);
  thump  a short synthesized low "boom" (a decaying sine sweeping down, CLASS thumpHz), the chest punch a
         close mic misses;
  tail   an outdoor tail: early slapbacks off buildings (70-290 ms) and a diffuse decay (CLASS rt60), darker
         as it fades (air absorbs highs);
then shaped for loudness (soft saturation so the body is heard, not just the peak) and trimmed where the
envelope falls TRIM_DB below the peak.

  ext  heard from outside (or by anyone near the car): the layered shot as above;
  int  fired from inside the car the camera is in, window DOWN: the dry layers through a "cabin" (dense 2-9 ms
       reflections, highs rolled off, more low end, harder saturation) with the outdoor tail muffled, as through
       the open window. As loud as ext (run 8: "gun noises in cabin are too quiet"); the game cross-fades the two
       as the head leans out of the window.
  cab  fired inside the car with the window UP (2026-12-11, Greyson: "how it feels to shoot while in your car
       ... realism"): the blast is trapped. Glass and roof throw it straight back within 1-6 ms, the cabin
       pressure jumps (a sub-bass punch felt in the chest), almost nothing of the outdoor tail gets in (only a
       dull rumble through the glass), and it is squashed harder, so it reads as a flat, ear-splitting slap.

Output: mod/art/sound/pog/gun_<sound>_<ext|int>_<n>.ogg (44.1 kHz mono Vorbis, PAD_S of silence after each
shot) and mod/lua/common/pog_lib/gun_sound_data.lua (variant count and audible length of every file).

Run: python3 -I tools/import_gun_sounds.py /path/to/FreeFirearmsSFXLibrary [ext,int,cab]
(the optional list rebuilds only those versions; the others keep their files and lengths)
(check out only the files listed in SOUNDS: the whole library is ~3.4 GB)
"""
import os
import subprocess
import sys
import tempfile
import wave

import numpy as np

SR = 44100
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
OUT_DIR = os.path.join(ROOT, "mod", "art", "sound", "pog")
DATA_LUA = os.path.join(ROOT, "mod", "lua", "common", "pog_lib", "gun_sound_data.lua")
PAD_S = 0.1           # silence after each shot (s)
VARIANTS = 3          # shots kept per sound
MAX_TAIL_S = 2.6      # longest kept shot (s)
TRIM_DB = -52         # source cut where the 20 ms envelope falls this far below the shot's peak ...
NOISE_X = 2.5         # ... or under this many times the track's noise floor, whichever is higher
MIN_GAP_S = 1.2       # separate shots in a track are at least this far apart (echoes and bolt clicks are not)
MIN_SHOT_DB = -6      # a shot peaks within this many dB of the loudest shot in the track
FADE_S = 0.25         # fade-out at the end of each file
PEAK = 0.89           # -1 dBFS for gain 1.0
INT_GAIN = 1.0        # inside version relative to outside (run 8: cabin shots too quiet)

OUT_TRIM_DB = -58     # finished files end where the envelope falls this far below the peak
LOUDNESS_K = 2.8      # soft saturation drive for ext (higher = denser, louder body); int uses INT_DRIVE
INT_DRIVE = 3.6
CAB_DRIVE = 4.6       # window-up cabin: squashed hardest
CAB_PRESSURE = 0.55   # level of the sub-bass pressure punch (CAB_PRESSURE_HZ, one cycle) in the closed cabin
CAB_PRESSURE_HZ = 38
CAB_GATE_S = 0.06     # window-up cabin: the recording's own outdoor echoes are cut from this time on ...
CAB_GATE_TAU = 0.04   # ... with this decay (s)

# sound id: (near track, mid track in "Prepared SFX", gain, pitch factor, class, what it stands in for)
SOUNDS = {
    "pistol9":  ("Walther PPQ/X_39P.wav", "Walther PPQ/X_31P.wav", 0.80, 1.00, "pistol",
                 "9 mm striker pistols (duty pistol, Glock 19)"),
    "pistol45": ("1911/A_42P.wav", "1911/A_34P.wav", 0.84, 1.00, "pistol", "big-bore pistols (.40 duty pistol)"),
    "revolver": ("Smith & Wesson 642/V_27P.wav", "Smith & Wesson 642/V_22P.wav", 0.80, 1.00, "pistol",
                 ".38 snub revolver"),
    "smg":      ("Carl Gustav M45/G_31P.wav", "Carl Gustav M45/G_20P.wav", 0.82, 1.03, "pistol",
                 "9 mm submachine guns"),
    "ar15":     ("AR-15/D_32P.wav", "AR-15/D_24P.wav", 0.95, 1.00, "rifle", "5.56 rifles (patrol rifle, AR-15)"),
    "ak47":     ("AK-47/C_28P.wav", "AK-47/C_31P.wav", 1.00, 1.00, "rifle", "7.62x39 (AK-47, AK pistol)"),
    "shotgun":  ("Nova/O_21P.wav", "Nova/O_17P.wav", 1.00, 1.00, "shotgun", "12 ga pump (buckshot, slug)"),
    "sawedoff": ("CD/H_21P.wav", "CD/H_16P.wav", 1.00, 1.04, "shotgun", "12 ga, short barrel"),
    "marksman": ("Tikka/W_29P.wav", "Tikka/W_24P.wav", 1.00, 1.00, "rifle", ".308 / .30-06 bolt and marksman rifles"),
    "heavy":    ("Mosin Nagant/M_21P.wav", "Mosin Nagant/M_26P.wav", 1.00, 0.82, "heavy",
                 ".50 BMG test gun (Mosin pitched down)"),
}

# per class: mid-mic body level, thump (start/end Hz, decay s, level), outdoor tail (rt60 s, level, longest file s)
CLASS = {
    "pistol":  {"body": 0.55, "thumpHz": (140, 60), "thumpTau": 0.035, "thump": 0.16, "rt60": 1.0, "tail": 0.20,
                "maxS": 1.4},
    "rifle":   {"body": 0.60, "thumpHz": (120, 50), "thumpTau": 0.045, "thump": 0.22, "rt60": 1.4, "tail": 0.22,
                "maxS": 2.0},
    "shotgun": {"body": 0.65, "thumpHz": (100, 45), "thumpTau": 0.060, "thump": 0.28, "rt60": 1.3, "tail": 0.22,
                "maxS": 2.0},
    "heavy":   {"body": 0.70, "thumpHz": (80, 32), "thumpTau": 0.090, "thump": 0.38, "rt60": 2.0, "tail": 0.26,
                "maxS": 2.6},
}
SLAPBACKS = ((0.070, 0.28), (0.160, 0.17), (0.290, 0.10), (0.450, 0.05))  # (delay s, gain) off buildings


def load(path):
    """Mono float32 at SR (both channels averaged)."""
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(SR), "-f", "f32le", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.float32).astype(np.float64)


def envelope(x, ms):
    win = max(1, int(SR * ms / 1000))
    return np.convolve(np.abs(x), np.ones(win) / win, mode="same")


def noise_floor(x):
    """20 ms envelope level of the quietest stretch of the track (recording hiss)."""
    return float(np.percentile(envelope(x, 20), 5))


def onsets(x):
    """Sample index of each separate shot: the envelope jumps past 25 % of the track peak after quiet, at
    least MIN_GAP_S after the previous shot and within MIN_SHOT_DB of the loudest one."""
    env = envelope(x, 5)
    peak = env.max()
    step = int(SR * 0.005)
    found, armed, last_quiet = [], True, 0
    for i in range(0, len(env), step):
        v = env[i]
        if v < 0.04 * peak:
            last_quiet = i
        if armed and v > 0.25 * peak and i - last_quiet < SR * 0.05 and (not found or i - found[-1] > MIN_GAP_S * SR):
            # walk back to the first sample above 10 % of this shot's peak
            seg = np.abs(x[max(0, i - step * 4):i + step])
            first = np.nonzero(seg > 0.1 * seg.max())[0][0]
            found.append(max(0, i - step * 4 + first - int(SR * 0.002)))
            armed = False
        if not armed and v < 0.08 * peak:
            armed = True
    top = np.abs(x).max()
    return [s for s in found if np.abs(x[s:s + int(0.03 * SR)]).max() >= top * 10 ** (MIN_SHOT_DB / 20)]


def cut(x, start, stop, floor):
    """One shot from start up to stop (or MAX_TAIL_S), trimmed at TRIM_DB / the noise floor, faded out."""
    stop = min(stop, start + int(MAX_TAIL_S * SR), len(x))
    shot = x[start:stop].copy()
    env = envelope(shot, 20)
    above = np.nonzero(env > max(env.max() * 10 ** (TRIM_DB / 20), floor * NOISE_X))[0]
    end = min(len(shot), above[-1] + int(0.05 * SR)) if len(above) else len(shot)
    shot = shot[:end]
    fade = min(int(FADE_S * SR), len(shot) // 2)
    shot[-fade:] *= np.linspace(1, 0, fade) ** 2
    return shot


def ffmpeg_filter(x, chain, rate=None):
    """Run a float signal through an ffmpeg audio filter chain (rate: input sample rate to declare)."""
    raw = subprocess.run(["ffmpeg", "-v", "error", "-f", "f64le", "-ar", str(rate or SR), "-ac", "1", "-i", "-",
                          "-af", chain, "-ar", str(SR), "-f", "f64le", "-"],
                         input=x.astype("<f8").tobytes(), capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype="<f8").copy()


def repitch(x, factor):
    """Pitch and speed by factor (tape-style), back at SR."""
    if abs(factor - 1) < 1e-3:
        return x
    return ffmpeg_filter(x, "anull", rate=int(SR * factor))


def onset_align(x):
    """Start a shot at its first sample above 10 % of its peak (minus 1 ms)."""
    i = int(np.nonzero(np.abs(x) > 0.1 * np.max(np.abs(x)))[0][0])
    return x[max(0, i - int(0.001 * SR)):]


def thump(cls, n):
    """Synthesized low boom: a sine sweeping from thumpHz[0] to thumpHz[1], decaying with thumpTau."""
    c = CLASS[cls]
    t = np.arange(n) / SR
    f0, f1 = c["thumpHz"]
    freq = f1 + (f0 - f1) * np.exp(-t / 0.03)
    phase = 2 * np.pi * np.cumsum(freq) / SR
    env = (1 - np.exp(-t / 0.002)) * np.exp(-t / c["thumpTau"])
    return np.sin(phase) * env


def outdoor_ir(cls, seed):
    """Outdoor tail impulse response: discrete slapbacks plus a diffuse exponential decay (rt60), no direct part."""
    rng = np.random.default_rng(seed)
    rt60 = CLASS[cls]["rt60"]
    n = int(rt60 * SR)
    t = np.arange(n) / SR
    ir = np.zeros(n)
    for d, g in SLAPBACKS:
        i = int(d * SR)
        if i < n:
            ir[i] += g
    diffuse = rng.standard_normal(n) * np.exp(-6.91 * t / rt60) * np.clip((t - 0.025) / 0.05, 0, 1)
    ir += diffuse * 0.035
    return ir


def darken(x):
    """Air absorption on a tail: highs fade faster than lows (two bands cross-faded over the first 0.6 s)."""
    dark = ffmpeg_filter(x, "lowpass=f=2200,lowpass=f=2200")
    t = np.arange(len(x)) / SR
    m = np.exp(-t / 0.25)
    return x * m + dark * (1 - m)


def layered(near, mid, cls, seed):
    """Dry layers (crack + body + thump) and the outdoor tail, each normalised to the crack's peak."""
    c = CLASS[cls]
    near = onset_align(near)
    mid = onset_align(mid)
    n = int(c["maxS"] * SR)
    dry = np.zeros(n)
    crack = ffmpeg_filter(near, "highpass=f=35:p=2")[:n]
    crack = crack / np.max(np.abs(crack))
    dry[:len(crack)] += crack
    body = ffmpeg_filter(mid, "highpass=f=40,lowpass=f=6000")[:n]
    body = body / np.max(np.abs(body)) * c["body"]
    dry[:len(body)] += body
    dry += thump(cls, n) * c["thump"]
    tail = np.convolve(dry[:int(0.25 * SR)], outdoor_ir(cls, seed))[:n]
    tail = darken(tail)
    tail = tail / (np.max(np.abs(tail)) + 1e-12) * c["tail"]
    out = np.zeros(n)
    out[:len(tail)] = tail
    return dry, out


def finish(x, drive, max_s):
    """Loudness shaping and trim: soft saturation (the body comes up against the peak), end where the
    envelope falls OUT_TRIM_DB below the peak, short fade."""
    x = x - np.mean(x)
    x = x / np.max(np.abs(x))
    x = np.tanh(drive * x) / np.tanh(drive)
    env = envelope(x, 20)
    above = np.nonzero(env > env.max() * 10 ** (OUT_TRIM_DB / 20))[0]
    end = min(len(x), int(max_s * SR), (above[-1] + int(0.05 * SR)) if len(above) else len(x))
    x = x[:end].copy()
    fade = min(int(FADE_S * SR), len(x) // 2)
    x[-fade:] *= np.linspace(1, 0, fade) ** 2
    return x


def exterior(near, mid, cls, seed):
    dry, tail = layered(near, mid, cls, seed)
    return finish(dry + tail, LOUDNESS_K, CLASS[cls]["maxS"])


def interior(near, mid, cls, seed):
    rng = np.random.default_rng(7)
    dry, tail = layered(near, mid, cls, seed)
    # cabin: dense early reflections 2-9 ms, then a short diffuse decay (~90 ms to -60 dB)
    n = int(0.12 * SR)
    ir = np.zeros(n)
    ir[0] = 1.0
    for ms, g in ((2.1, 0.55), (3.4, 0.45), (4.6, 0.38), (5.9, 0.30), (7.3, 0.24), (8.8, 0.18)):
        ir[int(ms / 1000 * SR)] += g
    t = np.arange(n) / SR
    ir += rng.standard_normal(n) * 0.06 * np.exp(-t / 0.013) * (t > 0.009)
    wet = np.convolve(dry, ir)[:len(dry)]
    wet = ffmpeg_filter(wet, "highpass=f=30,lowpass=f=5200,bass=g=6:f=120:w=0.8")
    wet = wet / np.max(np.abs(wet))
    # the outdoor tail through the open window / glass: duller and quieter
    muffled = ffmpeg_filter(tail, "lowpass=f=1500") * 0.7
    return finish(wet + muffled, INT_DRIVE, CLASS[cls]["maxS"])


def closed_cabin(near, mid, cls, seed):
    """Window up: the shot trapped in the cabin (see the module doc, "cab")."""
    rng = np.random.default_rng(11)
    dry, tail = layered(near, mid, cls, seed)
    # the mid-mic body carries the range's own echoes; sealed in, those never reach the ear: gate them
    td = np.arange(len(dry)) / SR
    dry = dry * np.where(td < CAB_GATE_S, 1.0, np.exp(-(td - CAB_GATE_S) / CAB_GATE_TAU))
    n = int(0.16 * SR)
    ir = np.zeros(n)
    ir[0] = 1.0
    # glass, roof and dash a hand or two away: strong, very early reflections, then a dense, fast decay
    for ms, g in ((1.2, 0.72), (1.9, 0.66), (2.7, 0.6), (3.5, 0.52), (4.4, 0.46), (5.3, 0.4), (6.4, 0.33),
                  (7.6, 0.27), (9.1, 0.2)):
        ir[int(ms / 1000 * SR)] += g
    t = np.arange(n) / SR
    ir += rng.standard_normal(n) * 0.11 * np.exp(-t / 0.02) * (t > 0.006)
    wet = np.convolve(dry, ir)[:len(dry)]
    wet = ffmpeg_filter(wet, "highpass=f=25,lowpass=f=6500,bass=g=9:f=90:w=0.9")
    wet = wet / np.max(np.abs(wet))
    # the pressure jump: one cycle of sub-bass, starting with the blast
    m = int(SR / CAB_PRESSURE_HZ)
    wet[:m] += CAB_PRESSURE * np.sin(np.linspace(0, 2 * np.pi, m)) * np.hanning(m)
    # the outdoor tail through closed glass: only a dull rumble
    rumble = ffmpeg_filter(tail, "lowpass=f=700") * 0.25
    return finish(wet + rumble, CAB_DRIVE, CLASS[cls]["maxS"])


def level(x, gain):
    x = x - np.mean(x)
    return x / np.max(np.abs(x)) * PEAK * gain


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
        "-- GENERATED by tools/import_gun_sounds.py: do not edit by hand, rerun the script.",
        "-- Real gunshot recordings (Free Firearm Sound Library, CC0 1.0; see docs/weapons/SOUNDS.md).",
        "-- LENGTH[sound][ext|int|cab][n] = audible length (s) of gun_<sound>_<ext|int|cab>_<n>.ogg in DIR",
        "-- (ext outside, int inside with the window down, cab inside with the window up); each file is followed",
        "-- by PAD_S of silence.",
        "local M = {}",
        "",
        "M.DIR = \"/art/sound/pog/\"",
        "M.PAD_S = %.2f" % PAD_S,
        "M.LENGTH = {",
    ]
    for name in sorted(table):
        ext = ", ".join("%.3f" % v for v in table[name]["ext"])
        int_ = ", ".join("%.3f" % v for v in table[name]["int"])
        cab = ", ".join("%.3f" % v for v in table[name]["cab"])
        lines.append("  %s = { ext = { %s }, int = { %s }, cab = { %s } }," % (name, ext, int_, cab))
    lines += ["}", "", "return M", ""]
    with open(DATA_LUA, "w") as f:
        f.write("\n".join(lines))


def shots_of(path):
    """The separate single shots of a track, each cut and trimmed (see cut)."""
    x = load(path)
    starts = onsets(x)
    if not starts:
        raise SystemExit("no shots found in " + path)
    bounds = starts[1:] + [len(x)]
    floor = noise_floor(x)
    return [cut(x, s, e - int(0.03 * SR), floor) for s, e in zip(starts, bounds)]


def old_lengths():
    """LENGTH of the current data file (sound -> kind -> list), for versions that are not rebuilt."""
    table = {}
    if not os.path.exists(DATA_LUA):
        return table
    for line in open(DATA_LUA):
        line = line.strip()
        if "= {" not in line or not line.endswith("},") or line.startswith("M."):
            continue
        name = line.split("=", 1)[0].strip()
        table[name] = {}
        for kind in KINDS:
            mark = kind + " = { "
            if mark in line:
                part = line.split(mark, 1)[1].split("}", 1)[0]
                table[name][kind] = [float(v) for v in part.split(",") if v.strip()]
    return table


KINDS = ("ext", "int", "cab")


def main(argv):
    if len(argv) not in (2, 3):
        print(__doc__)
        return 2
    src = os.path.join(argv[1], "Prepared SFX")
    kinds = tuple(argv[2].split(",")) if len(argv) == 3 else KINDS
    os.makedirs(OUT_DIR, exist_ok=True)
    for old in os.listdir(OUT_DIR):
        if old.startswith("gun_") and old.endswith(".ogg") and old.split("_")[2] in kinds:
            os.unlink(os.path.join(OUT_DIR, old))
    table = old_lengths()
    makers = {"ext": (exterior, 1.0), "int": (interior, INT_GAIN), "cab": (closed_cabin, INT_GAIN)}
    for name, (track, mid_track, gain, pitch, cls, _) in sorted(SOUNDS.items()):
        nears = shots_of(os.path.join(src, track))[:VARIANTS]
        mids = shots_of(os.path.join(src, mid_track))
        table.setdefault(name, {})
        for kind in kinds:
            table[name][kind] = []
        for n, shot in enumerate(nears, 1):
            near = repitch(shot, pitch)
            mid = repitch(mids[(n - 1) % len(mids)], pitch)
            for kind in kinds:
                fn, g = makers[kind]
                y = level(fn(near, mid, cls, n), gain * g)
                path = os.path.join(OUT_DIR, "gun_%s_%s_%d.ogg" % (name, kind, n))
                write_ogg(path, y)
                table[name][kind].append(len(y) / SR)
                print("wrote %s  %.2f s" % (os.path.relpath(path, ROOT), len(y) / SR))
    write_data(table)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

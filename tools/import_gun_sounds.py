#!/usr/bin/env python3
"""Build the mod's gunshot sounds from real recordings (Free Firearm Sound Library, CC0 1.0).

Source: "The Free Firearm Sound Library" by Still North Media (Kickstarter 2014), released CC0 1.0 (public
domain). Mirror used: https://github.com/buddingmonkey/FreeFirearmsSFXLibrary, folder "Prepared SFX", the
"near distance, front of shooter" track of each gun (96 kHz / 24-bit stereo, 2-4 single shots per track).
Credit is not required by CC0 but is kept in docs/weapons/SOUNDS.md.

For every sound below the script finds the separate shots in the track and keeps up to VARIANTS of them, so
repeated shots do not sound identical. Each variant is written twice:

  ext  heard from outside (or by anyone near the car): the recording as made, low rumble removed, trimmed
       where the tail falls 60 dB below the shot, faded out;
  int  fired from inside the car the camera is in: the same shot through a "cabin": highs rolled off, low end
       up, dense short reflections (2-9 ms) that die in ~90 ms, the outdoor tail muffled, gentle saturation.
       Kept no louder than ext (Greyson: realistic, not overly loud).

Output: mod/art/sound/pog/gun_<sound>_<ext|int>_<n>.ogg (44.1 kHz mono Vorbis, PAD_S of silence after each
shot) and mod/lua/common/pog_lib/gun_sound_data.lua (variant count and audible length of every file).

Run: python3 -I tools/import_gun_sounds.py /path/to/FreeFirearmsSFXLibrary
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
TRIM_DB = -52         # tail cut where the 20 ms envelope falls this far below the shot's peak ...
NOISE_X = 2.5         # ... or under this many times the track's noise floor, whichever is higher
MIN_GAP_S = 1.2       # separate shots in a track are at least this far apart (echoes and bolt clicks are not)
MIN_SHOT_DB = -6      # a shot peaks within this many dB of the loudest shot in the track
FADE_S = 0.25         # fade-out at the end of each file
PEAK = 0.89           # -1 dBFS for gain 1.0
INT_GAIN = 0.85       # inside version relative to outside

# sound id: (track in "Prepared SFX", gain, pitch factor, what it stands in for)
SOUNDS = {
    "pistol9":  ("Walther PPQ/X_39P.wav", 0.80, 1.00, "9 mm striker pistols (duty pistol, Glock 19)"),
    "pistol45": ("1911/A_42P.wav", 0.84, 1.00, "big-bore pistols (.40 duty pistol)"),
    "revolver": ("Smith & Wesson 642/V_27P.wav", 0.80, 1.00, ".38 snub revolver"),
    "smg":      ("Carl Gustav M45/G_31P.wav", 0.82, 1.03, "9 mm submachine guns"),
    "ar15":     ("AR-15/D_32P.wav", 0.95, 1.00, "5.56 rifles (patrol rifle, AR-15)"),
    "ak47":     ("AK-47/C_28P.wav", 1.00, 1.00, "7.62x39 (AK-47, AK pistol)"),
    "shotgun":  ("Nova/O_21P.wav", 1.00, 1.00, "12 ga pump (buckshot, slug)"),
    "sawedoff": ("CD/H_21P.wav", 1.00, 1.04, "12 ga, short barrel"),
    "marksman": ("Tikka/W_29P.wav", 1.00, 1.00, ".308 / .30-06 bolt and marksman rifles"),
    "heavy":    ("Mosin Nagant/M_21P.wav", 1.00, 0.82, ".50 BMG test gun (Mosin pitched down)"),
}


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


def exterior(shot):
    return ffmpeg_filter(shot, "highpass=f=35:p=2")


def interior(shot):
    rng = np.random.default_rng(7)
    # cabin: dense early reflections 2-9 ms, then a short diffuse decay (~90 ms to -60 dB)
    n = int(0.12 * SR)
    ir = np.zeros(n)
    ir[0] = 1.0
    for ms, g in ((2.1, 0.55), (3.4, 0.45), (4.6, 0.38), (5.9, 0.30), (7.3, 0.24), (8.8, 0.18)):
        ir[int(ms / 1000 * SR)] += g
    t = np.arange(n) / SR
    ir += rng.standard_normal(n) * 0.06 * np.exp(-t / 0.013) * (t > 0.009)
    wet = np.convolve(shot, ir)[:len(shot)]
    wet = ffmpeg_filter(wet, "highpass=f=30,lowpass=f=5200,bass=g=5:f=140:w=0.8")
    # the outdoor tail is heard through the glass / open window: duller after the first 60 ms
    split = int(0.06 * SR)
    if len(wet) > split:
        tail = ffmpeg_filter(wet, "lowpass=f=1800")
        mix = np.ones(len(wet))
        ramp = min(int(0.08 * SR), len(wet) - split)
        mix[split:split + ramp] = np.linspace(1, 0.35, ramp)
        mix[split + ramp:] = 0.35
        wet = wet * mix + tail * (1 - mix) * 0.8
    wet = wet / np.max(np.abs(wet))
    return np.tanh(1.6 * wet) / np.tanh(1.6)  # gentle saturation (overpressure in a small space)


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
        "-- LENGTH[sound][ext|int][n] = audible length (s) of gun_<sound>_<ext|int>_<n>.ogg in DIR; each file",
        "-- is followed by PAD_S of silence.",
        "local M = {}",
        "",
        "M.DIR = \"/art/sound/pog/\"",
        "M.PAD_S = %.2f" % PAD_S,
        "M.LENGTH = {",
    ]
    for name in sorted(table):
        ext = ", ".join("%.3f" % v for v in table[name]["ext"])
        int_ = ", ".join("%.3f" % v for v in table[name]["int"])
        lines.append("  %s = { ext = { %s }, int = { %s } }," % (name, ext, int_))
    lines += ["}", "", "return M", ""]
    with open(DATA_LUA, "w") as f:
        f.write("\n".join(lines))


def main(argv):
    if len(argv) != 2:
        print(__doc__)
        return 2
    src = os.path.join(argv[1], "Prepared SFX")
    os.makedirs(OUT_DIR, exist_ok=True)
    for old in os.listdir(OUT_DIR):
        if old.startswith("gun_") and old.endswith(".ogg"):
            os.unlink(os.path.join(OUT_DIR, old))
    table = {}
    for name, (track, gain, pitch, _) in sorted(SOUNDS.items()):
        x = load(os.path.join(src, track))
        starts = onsets(x)
        if not starts:
            raise SystemExit("no shots found in " + track)
        bounds = starts[1:] + [len(x)]
        floor = noise_floor(x)
        shots = [cut(x, s, e - int(0.03 * SR), floor) for s, e in zip(starts, bounds)][:VARIANTS]
        table[name] = {"ext": [], "int": []}
        for n, shot in enumerate(shots, 1):
            shot = repitch(shot, pitch)
            for kind, fn, g in (("ext", exterior, gain), ("int", interior, gain * INT_GAIN)):
                y = level(fn(shot), g)
                path = os.path.join(OUT_DIR, "gun_%s_%s_%d.ogg" % (name, kind, n))
                write_ogg(path, y)
                table[name][kind].append(len(y) / SR)
                print("wrote %s  %.2f s" % (os.path.relpath(path, ROOT), len(y) / SR))
    write_data(table)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

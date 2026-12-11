#!/usr/bin/env python3
"""Cut the guns' handling sounds (magazine out/in, slide or bolt, pump, cylinder, dry fire) from real recordings.

Source: "The Free Firearm Sound Library" by Still North Media, released CC0 1.0 (public domain), the same
library as the gunshots (tools/import_gun_sounds.py). Its "Master Tracks" folder holds, besides the shots, close
recordings of every gun being handled; "Master Sheet.xlsx" names each track (e.g. 1911 A_4 = "insert loaded
mag"). Until 2026-12-11 the mod used the game's turn-signal clicks as placeholders.

Each set below is keyed by the gun sound id (ballistics_data WEAPONS[id].sound) and names, per event, the track
and which separate event in it to take (a track often holds a few takes). An event is cut from just before its
onset to where it falls silent, high-passed (handling noise), peak-normalised to EVENT_GAIN and faded out.

Output: mod/art/sound/pog/mech_<set>_<event>.ogg (44.1 kHz mono Vorbis) and
mod/lua/common/pog_lib/gun_mech_data.lua (audible length of every file).

Run: python3 -I tools/import_gun_mech.py /path/to/FreeFirearmsSFXLibrary
(check out only the "Master Tracks" files named in MECH)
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
DATA_LUA = os.path.join(ROOT, "mod", "lua", "common", "pog_lib", "gun_mech_data.lua")
PRE_S = 0.006         # kept before an event's onset (s)
POST_S = 0.09         # kept after it falls silent (the ring of the metal)
JOIN_S = 0.3          # parts of one action closer than this are one event (pull + release of a full cycle)
ACTIVE_X = 4.0        # an event is louder than this many times the track's noise floor ...
ACTIVE_PEAK = 0.03    # ... and than this share of the track's peak
MAX_S = 1.6           # longest kept event
FADE_S = 0.03
PEAK = 0.89           # -1 dBFS before EVENT_GAIN
PAD_S = 0.05
EVENT_GAIN = {"dry": 0.8, "load": 0.8, "open": 0.9, "close": 0.9}  # others 1.0

CG = "Carl Gustav M45_Swedish K"
SW = "Smith & Wesson 642"
# set -> event -> (track in "Master Tracks" without .wav, which event in it, 1-based)
MECH = {
    "pistol9": {"out": ("Walther PPQ/X_5", 1), "insert": ("Walther PPQ/X_4", 1), "rack": ("Walther PPQ/X_17", 1),
                "dry": ("Walther PPQ/X_19", 1)},
    "pistol45": {"out": ("1911/A_5", 1), "insert": ("1911/A_4", 1), "rack": ("1911/A_17", 1), "dry": ("1911/A_19", 1)},
    "revolver": {"open": (SW + "/V_14", 1), "load": (SW + "/V_18", 1), "close": (SW + "/V_15", 1),
                 "dry": (SW + "/V_5", 1)},
    "smg": {"out": (CG + "/G_9", 1), "insert": (CG + "/G_8", 1), "rack": (CG + "/G_10", 1), "dry": (CG + "/G_3", 1)},
    "ak47": {"out": ("AK-47/C_11", 1), "insert": ("AK-47/C_10", 1), "rack": ("AK-47/C_13", 1), "dry": ("AK-47/C_7", 1)},
    "ar15": {"out": ("AR-15/D_3", 1), "insert": ("AR-15/D_4", 1), "rack": ("AR-15/D_11", 1), "dry": ("AR-15/D_16", 1)},
    "shotgun": {"load": ("Nova/O_3", 1), "pump": ("Nova/O_6", 1), "dry": ("Nova/O_8", 1)},
    "sawedoff": {"open": ("Charles Daly/H_4", 1), "load": ("Charles Daly/H_7", 1), "close": ("Charles Daly/H_5", 1),
                 "dry": ("Charles Daly/H_8", 1)},
    "marksman": {"out": ("Tikka/W_5", 1), "insert": ("Tikka/W_4", 1), "rack": ("Tikka/W_12", 1),
                 "dry": ("Tikka/W_13", 1)},
    "heavy": {"load": ("Mosin Nagant/M_1", 1), "rack": ("Mosin Nagant/M_14", 1), "dry": ("Mosin Nagant/M_10", 1)},
}


def load(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(SR), "-af", "highpass=f=60",
                          "-f", "f32le", "-"], capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.float32).astype(np.float64)


def events(x):
    """(start, end) sample ranges of the separate events of a track."""
    win = int(SR * 0.01)
    env = np.convolve(np.abs(x), np.ones(win) / win, mode="same")
    floor = np.percentile(env, 10)
    idx = np.nonzero(env > max(floor * ACTIVE_X, env.max() * ACTIVE_PEAK))[0]
    if not len(idx):
        return []
    runs, start, prev = [], idx[0], idx[0]
    for i in idx[1:]:
        if i - prev > JOIN_S * SR:
            runs.append((start, prev))
            start = i
        prev = i
    runs.append((start, prev))
    return runs


def cut(x, run):
    a = max(0, run[0] - int(PRE_S * SR))
    b = min(len(x), run[1] + int(POST_S * SR), a + int(MAX_S * SR))
    y = x[a:b].copy()
    y -= np.mean(y)
    fade = min(int(FADE_S * SR), len(y) // 2)
    y[-fade:] *= np.linspace(1, 0, fade) ** 2
    y[:16] *= np.linspace(0, 1, 16)
    return y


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
        "-- GENERATED by tools/import_gun_mech.py: do not edit by hand, rerun the script.",
        "-- Real handling recordings (Free Firearm Sound Library, CC0 1.0; see docs/weapons/SOUNDS.md).",
        "-- LENGTH[set][event] = audible length (s) of mech_<set>_<event>.ogg in DIR; each file is followed by",
        "-- PAD_S of silence.",
        "local M = {}",
        "",
        "M.DIR = \"/art/sound/pog/\"",
        "M.PAD_S = %.2f" % PAD_S,
        "M.LENGTH = {",
    ]
    for name in sorted(table):
        parts = ", ".join("%s = %.3f" % (ev, table[name][ev]) for ev in sorted(table[name]))
        lines.append("  %s = { %s }," % (name, parts))
    lines += ["}", "", "return M", ""]
    with open(DATA_LUA, "w") as f:
        f.write("\n".join(lines))


def main(argv):
    if len(argv) != 2:
        print(__doc__)
        return 2
    src = os.path.join(argv[1], "Master Tracks")
    for old in os.listdir(OUT_DIR):
        if old.startswith("mech_") and old.endswith(".ogg"):
            os.unlink(os.path.join(OUT_DIR, old))
    table = {}
    for name, evs in sorted(MECH.items()):
        table[name] = {}
        for ev, (track, which) in sorted(evs.items()):
            x = load(os.path.join(src, track + ".wav"))
            runs = events(x)
            if len(runs) < which:
                raise SystemExit("%s: only %d events" % (track, len(runs)))
            y = cut(x, runs[which - 1])
            y = y / np.max(np.abs(y)) * PEAK * EVENT_GAIN.get(ev, 1.0)
            path = os.path.join(OUT_DIR, "mech_%s_%s.ogg" % (name, ev))
            write_ogg(path, y)
            table[name][ev] = len(y) / SR
            print("wrote %s  %.2f s" % (os.path.relpath(path, ROOT), len(y) / SR))
    write_data(table)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

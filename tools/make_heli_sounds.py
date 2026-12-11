#!/usr/bin/env python3
"""Make the police helicopter's sounds: the rotor and the loudspeaker lines.

Vanilla BeamNG 0.40.6 has no helicopter or loudspeaker sound (checked in the install 2026-12-10), so both are
made here and nothing is taken from a recording.

Rotor (synthesized; every sample is computed here):
  a three-blade main rotor at MAIN_RPM gives BLADE_HZ blade passes a second. Each pass is a low thump plus a
  burst of broadband "whop"; under it the tail rotor's buzz, the turbine's whine and steady wash.
    heli_rotor_loop.ogg   a seamless loop (for a looping emitter)
    heli_rotor_chunk.ogg  the same loop plus OVERLAP_S of its own start, faded in and out linearly: started
                          again every CHUNK_PERIOD_S it overlaps itself exactly (for one-shot playback)

Loudspeaker (speech synthesis + effects): the lines of pog_lib/heli_crew.LINES are spoken by the open-source
  Flite synthesizer (CMU, BSD-style licence; voice "rms"), then pushed through a model of a 700 W airborne
  PA horn: band-limited, driven into clipping, horn resonances, and the slap of the ground echo.
    heli_pa_<line>.ogg
  Needs `flite` (apt install flite). The voice is a stand-in a recorded voice can replace file by file.

Also writes mod/lua/common/pog_lib/heli_sound_data.lua (lengths and the chunk period).
Deterministic (fixed seeds). Run: python3 tools/make_heli_sounds.py
"""
import os
import re
import subprocess
import tempfile
import wave
from pathlib import Path

import numpy as np

SR = 44100
ROTOR_DRIVE = 3.0   # loudness stage (loud()): about -11 LUFS for the rotor at the same peak
PA_DRIVE = 2.2
REPO = Path(__file__).resolve().parent.parent
OUT_DIR = REPO / "mod" / "art" / "sound" / "pog" / "heli"
GAME_DIR = "/art/sound/pog/heli/"
DATA_LUA = REPO / "mod" / "lua" / "common" / "pog_lib" / "heli_sound_data.lua"
CREW_LUA = REPO / "mod" / "lua" / "common" / "pog_lib" / "heli_crew.lua"

MAIN_RPM = 390
BLADES = 3
BLADE_HZ = MAIN_RPM / 60 * BLADES          # 19.5 blade passes a second
TAIL_HZ = 2080 / 60 * 2                    # tail rotor blade passes
LOOP_PASSES = 76                           # blade passes in the loop
OVERLAP_PASSES = 4
CHUNK_PERIOD_S = LOOP_PASSES / BLADE_HZ    # 3.897 s
OVERLAP_S = OVERLAP_PASSES / BLADE_HZ      # 0.205 s
VOICE = "rms"
PA_PAD_S = 0.15


def periodic_noise(n, rng, lo, hi, tilt=0.0):
    """Noise that repeats seamlessly over n samples, band-limited lo..hi Hz, with a spectral tilt (dB/octave)."""
    spec = rng.normal(size=n // 2 + 1) + 1j * rng.normal(size=n // 2 + 1)
    freqs = np.fft.rfftfreq(n, 1 / SR)
    gain = np.zeros_like(freqs)
    band = (freqs >= lo) & (freqs <= hi)
    gain[band] = (np.maximum(freqs[band], 1.0) / max(lo, 1.0)) ** (tilt / 6.02)
    # soft band edges
    gain *= np.clip((freqs - lo * 0.8) / max(lo * 0.2, 1e-6), 0, 1) * np.clip((hi * 1.2 - freqs) / (hi * 0.2), 0, 1)
    x = np.fft.irfft(spec * gain, n)
    return x / (np.max(np.abs(x)) + 1e-12)


def loud(x, drive):
    """Raise the average level at the same peak: a smooth limiter (tanh) on a full-scale signal. Greyson found the
    helicopter too quiet in game (2026-12-11); the blade slaps were 16 dB over the average (-17.6 LUFS)."""
    return np.tanh(x * drive) / np.tanh(drive)


def rotor_loop():
    rng = np.random.default_rng(1911)
    n = int(round(CHUNK_PERIOD_S * SR))
    t = np.arange(n) / SR
    phase = (t * BLADE_HZ) % 1.0                      # 0..1 within each blade pass
    # blade slap: a sharp rise and a quick decay once per pass, slightly different for each of the 3 blades
    blade = np.floor(t * BLADE_HZ).astype(int) % BLADES
    level = np.array([1.0, 0.86, 0.93])[blade]
    attack = 1.0 - np.exp(-phase / 0.07)             # ~4 ms rise: a slap, not a click
    env = attack * np.exp(-phase * 7.0) * level / 0.72
    env_soft = (0.25 + 0.75 * attack) * np.exp(-phase * 3.0) * level
    # thump: harmonics of the blade-pass rate. The fundamental (19.5 Hz) is below what speakers play, so the
    # weight sits on 80-200 Hz, where the "whop-whop" is heard
    thump = np.zeros(n)
    for k, a in enumerate([0.12, 0.28, 0.55, 0.8, 1.0, 0.92, 0.78, 0.62, 0.48, 0.36, 0.27, 0.2, 0.14, 0.1], start=1):
        thump += a * np.sin(2 * np.pi * BLADE_HZ * k * t)
    thump /= np.max(np.abs(thump))
    whop = periodic_noise(n, rng, 90, 1400, tilt=-4.5) * env
    slap = periodic_noise(n, rng, 500, 4200, tilt=-3.0) * env ** 2
    wash = periodic_noise(n, rng, 60, 5500, tilt=-5.0) * (0.55 + 0.45 * env_soft)
    tail = np.zeros(n)
    tail_hz = round(TAIL_HZ * CHUNK_PERIOD_S) / CHUNK_PERIOD_S   # whole cycles in the loop
    for k, a in enumerate([1.0, 0.55, 0.3, 0.18], start=1):
        tail += a * np.sin(2 * np.pi * tail_hz * k * t)
    tail *= 0.5 + 0.5 * np.sin(2 * np.pi * (round(3.1 * CHUNK_PERIOD_S) / CHUNK_PERIOD_S) * t)
    whine = np.zeros(n)
    for f, a in ((2870, 1.0), (5740, 0.35), (4210, 0.5)):
        f = round(f * CHUNK_PERIOD_S) / CHUNK_PERIOD_S
        whine += a * np.sin(2 * np.pi * f * t + rng.uniform(0, 6.28))
    whine *= 0.8 + 0.2 * periodic_noise(n, rng, 0.2, 6, 0)
    x = 0.42 * thump * (0.4 + 0.6 * env_soft) + 0.95 * whop + 0.40 * slap + 0.30 * wash + 0.06 * tail \
        + 0.02 * whine
    x = np.tanh(x * 1.5) / np.tanh(1.5)
    return loud(x / np.max(np.abs(x)), ROTOR_DRIVE) * 0.89


def chunk_of(loop):
    ov = int(round(OVERLAP_S * SR))
    x = np.concatenate([loop, loop[:ov]])
    ramp = np.linspace(0.0, 1.0, ov, endpoint=False)
    x[:ov] *= ramp
    x[-ov:] *= 1.0 - ramp
    return x


def crew_lines():
    """The loudspeaker lines from pog_lib/heli_crew.lua (M.LINES): {key: text}."""
    text = CREW_LUA.read_text(encoding="utf-8")
    block = text[text.index("M.LINES = {"):]
    block = block[:block.index("\n}")]
    return dict(re.findall(r'(\w+)\s*=\s*"([^"]+)"', block))


def speak(text):
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        name = tmp.name
    # shouted orders: a little slower and lower, strong sentence stress
    subprocess.run(["flite", "-voice", VOICE, "--setf", "duration_stretch=1.12", "--setf", "int_f0_target_mean=105",
                    "--setf", "int_f0_target_stddev=22", "-t", text, "-o", name], check=True)
    with wave.open(name, "rb") as w:
        rate = w.getframerate()
        x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float64) / 32768
    os.unlink(name)
    # resample to SR (linear is enough for a band-limited PA voice)
    m = int(len(x) * SR / rate)
    return np.interp(np.arange(m) * rate / SR, np.arange(len(x)), x)


def bandpass(x, lo, hi, order_soft=0.25):
    spec = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / SR)
    gain = np.clip((f - lo * (1 - order_soft)) / (lo * order_soft), 0, 1) \
        * np.clip((hi * (1 + order_soft) - f) / (hi * order_soft), 0, 1)
    return np.fft.irfft(spec * gain, len(x))


def resonate(x, peaks):
    """Boost narrow bands (horn resonances): peaks = [(Hz, gain, width Hz)]."""
    spec = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / SR)
    gain = np.ones_like(f)
    for hz, g, width in peaks:
        gain += g * np.exp(-0.5 * ((f - hz) / width) ** 2)
    return np.fft.irfft(spec * gain, len(x))


def megaphone(voice, rng):
    x = voice / (np.max(np.abs(voice)) + 1e-9)
    x = bandpass(x, 420, 3300)
    x = resonate(x, [(950, 1.6, 140), (1750, 1.1, 220), (2700, 0.8, 260)])
    x = np.tanh(x / (np.max(np.abs(x)) + 1e-9) * 5.0)            # the amplifier is driven hard
    x = bandpass(x, 380, 3800)
    tail = int(0.75 * SR)
    out = np.concatenate([x, np.zeros(tail)])
    # the sound comes down from the aircraft: the ground and building slap follows the direct sound
    for delay_s, gain, lo, hi in ((0.115, 0.34, 400, 2400), (0.27, 0.20, 400, 1800), (0.46, 0.10, 350, 1300)):
        d = int(delay_s * SR)
        echo = bandpass(np.concatenate([x, np.zeros(tail)]), lo, hi) * gain
        out[d:] += echo[:len(out) - d]
    out += 0.006 * rng.normal(size=len(out)) * (np.abs(out) > 1e-4)   # amplifier hiss while it is keyed
    fade = int(0.01 * SR)
    out[:fade] *= np.linspace(0, 1, fade)
    out[-fade:] *= np.linspace(1, 0, fade)
    return loud(out / np.max(np.abs(out)), PA_DRIVE) * 0.92


def write_ogg(path, x, pad_s=0.0):
    pcm = (np.clip(np.concatenate([x, np.zeros(int(pad_s * SR))]), -1, 1) * 32767).astype("<i2")
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        tmp_name = tmp.name
    with wave.open(tmp_name, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm.tobytes())
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", tmp_name, "-c:a", "libvorbis",
                    "-q:a", "5", str(path)], check=True)
    os.unlink(tmp_name)


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    loop = rotor_loop()
    write_ogg(OUT_DIR / "heli_rotor_loop.ogg", loop)
    write_ogg(OUT_DIR / "heli_rotor_chunk.ogg", chunk_of(loop))
    rng = np.random.default_rng(700)
    lengths = {}
    for key, text in sorted(crew_lines().items()):
        x = megaphone(speak(text), rng)
        lengths[key] = len(x) / SR
        write_ogg(OUT_DIR / f"heli_pa_{key}.ogg", x, PA_PAD_S)
    lines = [
        "-- pog_lib/heli_sound_data: the police helicopter's sound files. GENERATED by tools/make_heli_sounds.py;",
        "-- do not edit. Rotor: a seamless loop, and a chunk that overlaps itself exactly when it is started",
        "-- again every chunkPeriodS. pa[line] = audible length (s) of heli_pa_<line>.ogg.",
        "return {",
        f'  dir = "{GAME_DIR}",',
        '  rotorLoop = "heli_rotor_loop.ogg", rotorChunk = "heli_rotor_chunk.ogg",',
        f"  chunkPeriodS = {CHUNK_PERIOD_S:.6f}, chunkLengthS = {CHUNK_PERIOD_S + OVERLAP_S:.6f},",
        f"  bladePassHz = {BLADE_HZ:g},",
        "  pa = {",
    ]
    lines += [f"    {key} = {lengths[key]:.2f}," for key in sorted(lengths)]
    lines += ["  },", "}", ""]
    DATA_LUA.write_text("\n".join(lines), encoding="utf-8")
    print(f"wrote {len(lengths) + 2} sounds to {OUT_DIR.relative_to(REPO)} and {DATA_LUA.relative_to(REPO)}")


if __name__ == "__main__":
    main()

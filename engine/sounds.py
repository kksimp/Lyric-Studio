"""Tunable sound effects the app can drop into a song, synthesized locally (no samples, no
licenses to worry about). 48 kHz stereo 16-bit WAV.

  bassdrop  808-style sub drop: a punchy click/kick at the start, then a long sub-bass note
            that glides down. pitch = starting note in Hz, drop = how far it falls (semitones).
  impact    big hit: low boom plus a short noise burst.
  riser     white-noise sweep that builds up and ends exactly at the drop point
            (placed so it *ends* at --at).
"""
import numpy as np

SR = 48000


def _env_exp(n, decay_s):
    t = np.arange(n) / SR
    return np.exp(-t / max(decay_s, 1e-3))


def bassdrop(pitch=55.0, length=2.0, drop=12.0, punch=0.6, drive=0.5):
    n = int(length * SR)
    t = np.arange(n) / SR
    # pitch: fast "kick" sweep from 4x down to the note, then a slow glide down by `drop` semitones
    kick = 3.0 * pitch * np.exp(-t / 0.03)
    glide = pitch * 2 ** (-(drop / 12.0) * np.clip(t / max(length, 1e-3), 0, 1) ** 1.5)
    freq = glide + kick
    phase = 2 * np.pi * np.cumsum(freq) / SR
    body = np.sin(phase) + 0.25 * np.sin(2 * phase)          # 2nd harmonic so it's audible on small speakers
    amp = 0.25 + 0.75 * _env_exp(n, length * 0.55)            # long sustain that decays
    amp *= np.clip(t / 0.004, 0, 1)                           # no click at the very start
    amp *= np.clip((length - t) / 0.15, 0, 1)                 # fade at the end
    click = punch * np.random.default_rng(1).standard_normal(n) * _env_exp(n, 0.006)
    x = body * amp + click
    if drive > 0:
        x = np.tanh(x * (1 + 6 * drive)) / np.tanh(1 + 6 * drive)
    return x


def impact(length=1.5, pitch=45.0, punch=0.7, drive=0.3):
    n = int(length * SR)
    t = np.arange(n) / SR
    boom = np.sin(2 * np.pi * np.cumsum(pitch * (1 + 2 * np.exp(-t / 0.05))) / SR) * _env_exp(n, length * 0.35)
    noise = np.random.default_rng(2).standard_normal(n)
    # crude low-pass on the noise so it's a "thump" not a hiss
    k = 24
    noise = np.convolve(noise, np.ones(k) / k, mode="same") * 3
    x = boom + punch * noise * _env_exp(n, 0.12)
    if drive > 0:
        x = np.tanh(x * (1 + 4 * drive)) / np.tanh(1 + 4 * drive)
    return x


def riser(length=4.0, pitch=400.0, punch=0.5, drive=0.0):
    n = int(length * SR)
    t = np.arange(n) / SR
    noise = np.random.default_rng(3).standard_normal(n)
    # sweep a one-pole high-pass upward: cutoff from ~pitch Hz to ~8 kHz
    fc = pitch * (8000 / pitch) ** (t / length)
    a = np.exp(-2 * np.pi * fc / SR)
    y = np.empty(n)
    prev_x = prev_y = 0.0
    for i in range(n):
        prev_y = a[i] * (prev_y + noise[i] - prev_x)
        prev_x = noise[i]
        y[i] = prev_y
    amp = (t / length) ** 2 * (0.6 + 0.4 * punch)
    return y * amp * np.clip((length - t) / 0.02, 0, 1)


SOUNDS = {"bassdrop": bassdrop, "impact": impact, "riser": riser}
# Sounds that should *end* at the chosen time instead of starting there.
ENDS_AT_POINT = {"riser"}


def render(kind, **params):
    x = SOUNDS[kind](**params)
    peak = np.max(np.abs(x)) or 1.0
    x = 0.89 * x / peak                                      # about -1 dBFS
    return np.stack([x, x], axis=1)


def write_wav(path, stereo):
    import wave
    pcm = (np.clip(stereo, -1, 1) * 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm.tobytes())

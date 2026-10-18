"""Tunable sounds the app can drop into a song, synthesized locally (no samples, so no licenses
to worry about). 48 kHz stereo 16-bit WAV.

Every sound takes the same knobs, each meaning the natural thing for that sound:
  pitch   main tone in Hz (kick/808 note, snare body, hat brightness, riser start)
  length  how long it rings, in seconds
  punch   attack / click amount, 0..1
  drive   grit (soft clipping), 0..1
  drop    bass drop only: how far the note slides down, in semitones

Drums: kick, snare, clap, hihat, openhat, crash, 808
FX:    bassdrop, impact, riser (a riser *ends* at the chosen spot)

`pattern()` repeats a sound on the song's beat grid (one-hit or a rhythm for N bars).
`beat_phase()` finds where the beats fall in a take, so hits snap onto the groove.
"""
import numpy as np

SR = 48000


# --- helpers ----------------------------------------------------------------------------------

def _t(n):
    return np.arange(n) / SR


def _env(n, decay_s):
    return np.exp(-_t(n) / max(decay_s, 1e-3))


def _noise(n, seed):
    return np.random.default_rng(seed).standard_normal(n)


def _band(x, lo=None, hi=None):
    """Smooth band-pass via FFT (no scipy needed)."""
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / SR)
    g = np.ones_like(f)
    if lo:
        g *= 1 / (1 + (lo / np.maximum(f, 1)) ** 4)
    if hi:
        g *= 1 / (1 + (f / hi) ** 4)
    return np.fft.irfft(X * g, n=len(x))


def _drive(x, d, k=6):
    return np.tanh(x * (1 + k * d)) / np.tanh(1 + k * d) if d > 0 else x


def _fade(x, out_s=0.01):
    n = len(x)
    x[:16] *= np.linspace(0, 1, 16)
    k = min(n, int(out_s * SR))
    if k:
        x[-k:] *= np.linspace(1, 0, k)
    return x


# --- drums ------------------------------------------------------------------------------------

def kick(pitch=50.0, length=0.45, punch=0.7, drive=0.3, **_):
    n = int(length * SR)
    t = _t(n)
    f = pitch + pitch * 2.5 * np.exp(-t / 0.035)
    body = np.sin(2 * np.pi * np.cumsum(f) / SR) * _env(n, length * 0.4)
    click = punch * _band(_noise(n, 11), 2000, 9000) * _env(n, 0.004) * 0.8
    return _fade(_drive(body + click, drive))


def snare(pitch=190.0, length=0.22, punch=0.6, drive=0.2, **_):
    n = int(length * SR)
    tone = np.sin(2 * np.pi * pitch * _t(n)) * _env(n, 0.06) * 0.7
    rattle = _band(_noise(n, 12), 1500, 9000) * _env(n, length * 0.35)
    snap = punch * _band(_noise(n, 13), 3000, 12000) * _env(n, 0.006)
    return _fade(_drive(tone + rattle + snap, drive))


def clap(pitch=1200.0, length=0.3, punch=0.6, drive=0.1, **_):
    n = int(length * SR)
    src = _band(_noise(n, 14), pitch * 0.6, pitch * 3)
    env = np.zeros(n)
    for k, off in enumerate((0.0, 0.011, 0.022)):          # three quick hands, then the tail
        i = int(off * SR)
        env[i:] += (0.8 + 0.2 * punch) * _env(n - i, 0.006) * (1 - 0.15 * k)
    tail_start = int(0.03 * SR)
    env[tail_start:] += 0.5 * _env(n - tail_start, length * 0.3)
    return _fade(_drive(src * env, drive))


def _metal(n, pitch):
    """Six detuned square-ish partials: the classic 808 cymbal recipe."""
    t = _t(n)
    ratios = np.array([2.0, 3.0, 4.16, 5.43, 6.79, 8.21])
    base = pitch / 40.0  # pitch knob ~ brightness
    return sum(np.sign(np.sin(2 * np.pi * base * r * 40 * t)) for r in ratios) / len(ratios)


def hihat(pitch=8000.0, length=0.06, punch=0.5, drive=0.0, **_):
    n = int(max(length, 0.02) * SR)
    x = 0.6 * _metal(n, pitch / 20) + _noise(n, 15)
    x = _band(x, pitch * 0.85, 16000) * _env(n, length * 0.35)
    x += punch * 0.5 * _band(_noise(n, 16), 6000, 16000) * _env(n, 0.002)
    return _fade(_drive(x, drive), 0.004)


def openhat(pitch=7500.0, length=0.4, punch=0.4, drive=0.0, **_):
    return hihat(pitch=pitch, length=length, punch=punch, drive=drive)


def crash(pitch=5000.0, length=2.2, punch=0.5, drive=0.0, **_):
    n = int(length * SR)
    x = 0.5 * _metal(n, pitch / 12) + _noise(n, 17)
    x = _band(x, pitch * 0.6, 15000) * (0.2 + 0.8 * _env(n, length * 0.4))
    x *= np.linspace(1, 0, n) ** 1.5
    x += punch * _band(_noise(n, 18), 2000, 14000) * _env(n, 0.01)
    return _fade(_drive(x, drive), 0.05)


def eight08(pitch=50.0, length=0.9, punch=0.5, drive=0.4, drop=2.0, **_):
    """Tuned 808 note (a short bass drop with only a small slide)."""
    return bassdrop(pitch=pitch, length=length, drop=drop, punch=punch, drive=drive)


# --- FX ---------------------------------------------------------------------------------------

def bassdrop(pitch=55.0, length=2.0, drop=12.0, punch=0.6, drive=0.5, **_):
    n = int(length * SR)
    t = _t(n)
    kick_sweep = 3.0 * pitch * np.exp(-t / 0.03)
    glide = pitch * 2 ** (-(drop / 12.0) * np.clip(t / max(length, 1e-3), 0, 1) ** 1.5)
    phase = 2 * np.pi * np.cumsum(glide + kick_sweep) / SR
    body = np.sin(phase) + 0.25 * np.sin(2 * phase)      # 2nd harmonic: audible on small speakers
    amp = (0.25 + 0.75 * _env(n, length * 0.55)) * np.clip(t / 0.004, 0, 1) * np.clip((length - t) / 0.15, 0, 1)
    click = punch * _noise(n, 1) * _env(n, 0.006)
    return _drive(body * amp + click, drive)


def impact(pitch=45.0, length=1.5, punch=0.7, drive=0.3, **_):
    n = int(length * SR)
    t = _t(n)
    boom = np.sin(2 * np.pi * np.cumsum(pitch * (1 + 2 * np.exp(-t / 0.05))) / SR) * _env(n, length * 0.35)
    thump = _band(_noise(n, 2), None, 900) * 3 * _env(n, 0.12)
    return _fade(_drive(boom + punch * thump, drive, 4))


def riser(pitch=400.0, length=4.0, punch=0.5, drive=0.0, **_):
    n = int(length * SR)
    t = _t(n)
    # sweep the noise brightness upward by crossfading a stack of fixed bands (fast, no loops)
    noise = _noise(n, 3)
    edges = np.geomspace(pitch, 9000, 7)
    bands = [_band(noise, lo, hi) for lo, hi in zip(edges[:-1], edges[1:])]
    pos = (t / length) * (len(bands) - 1)
    y = np.zeros(n)
    for i, b in enumerate(bands):
        y += b * np.clip(1 - np.abs(pos - i), 0, 1)
    amp = (t / length) ** 2 * (0.6 + 0.4 * punch)
    return _drive(y * amp * np.clip((length - t) / 0.02, 0, 1), drive)


SOUNDS = {"kick": kick, "snare": snare, "clap": clap, "hihat": hihat, "openhat": openhat,
          "crash": crash, "808": eight08, "bassdrop": bassdrop, "impact": impact, "riser": riser}
ENDS_AT_POINT = {"riser"}


def one(kind, **params):
    x = SOUNDS[kind](**params)
    return x / (np.max(np.abs(x)) or 1.0)


# --- patterns ---------------------------------------------------------------------------------

# Hit positions in beats, per one bar of 4/4.
RHYTHMS = {
    "every-beat": [0, 1, 2, 3],
    "8ths": [i / 2 for i in range(8)],
    "16ths": [i / 4 for i in range(16)],
    "triplets": [i / 3 for i in range(12)],
    "half": [0, 2],                        # boom ... boom: big spaced-out hits
    "whole": [0],                          # once per bar
    "backbeat": [1, 3],                    # 2 and 4: claps / snares
    "offbeat": [0.5, 1.5, 2.5, 3.5],       # open hats between the beats
    "trap-rolls": None,                    # 8ths with 16th/32nd rolls into bar ends
}


def _hits(rhythm, bars, rng):
    """Return (beat_position, velocity) for the whole pattern."""
    out = []
    for b in range(bars):
        if rhythm == "trap-rolls":
            beats = [i / 2 for i in range(8)]
            if b % 2 == 1:                 # every second bar: roll the last beat
                beats = [p for p in beats if p < 3] + [3 + i / 8 for i in range(8)]
            elif rng.random() < 0.5:       # sometimes a triplet flick on beat 3
                beats = [p for p in beats if not (2 <= p < 3)] + [2 + i / 6 for i in range(6)]
        else:
            beats = RHYTHMS[rhythm]
        for p in sorted(beats):
            accent = 1.0 if abs(p - round(p)) < 1e-6 else 0.78
            out.append((b * 4 + p, accent))
    return out


def pattern(kind, rhythm="one", bpm=90.0, bars=1, swing=0.0, humanize=0.3, phase_beats=0.0, **params):
    """One hit (rhythm='one') or a rhythm repeated for `bars` bars at `bpm`.
    t=0 of the returned audio is where the pattern starts. `phase_beats` says how far into the
    song's bar that is (0 = on the downbeat, 1 = on beat 2 ...), so hits stay on the song's real
    beats (half notes on 1 and 3) even when the pattern starts mid-bar."""
    hit = one(kind, **params)
    if rhythm == "one":
        return hit
    rng = np.random.default_rng(7)
    beat = 60.0 / bpm
    phase_beats = float(phase_beats) % 4
    total = int((bars * 4 * beat) * SR) + len(hit)
    y = np.zeros(total)
    hits = [(p - phase_beats, v) for p, v in _hits(rhythm, bars + 1, rng)]
    hits = [(p, v) for p, v in hits if -1e-6 <= p < bars * 4 - 1e-6]
    # sparse booms (half/whole) starting between their beats: hit right away too, so the first boom
    # lands where it was asked for (e.g. with the drop), then the pattern locks to the bar
    if rhythm in ("half", "whole") and hits and hits[0][0] > 0.5:
        hits.insert(0, (0.0, 1.0))
    for pos, vel in hits:
        frac = pos - np.floor(pos)
        # swing pushes the off-8th (and off-16th) notes late
        if swing and (abs(frac - 0.5) < 1e-6 or abs(frac - 0.25) < 1e-6 or abs(frac - 0.75) < 1e-6):
            pos += swing * (0.5 if abs(frac - 0.5) < 1e-6 else 0.25)
        jitter = (rng.random() - 0.5) * 0.006 * humanize            # up to ±3 ms
        v = vel * (1 - humanize * 0.25 * rng.random())
        i = max(0, int((pos * beat + jitter) * SR))
        seg = hit[: total - i]
        y[i:i + len(seg)] += v * seg
    return y / (np.max(np.abs(y)) or 1.0)


def render(kind, rhythm="one", **params):
    x = pattern(kind, rhythm, **params) * 0.89                     # about -1 dBFS
    return np.stack([x, x], axis=1)


# --- beat grid --------------------------------------------------------------------------------

def beat_phase(path, bpm):
    """Offset (s) of the beat grid in a take: the phase whose beats line up best with the
    drum hits (onset strength), searched over one beat."""
    import wave
    with wave.open(path) as w:
        sr, n, ch = w.getframerate(), w.getnframes(), w.getnchannels()
        a = np.frombuffer(w.readframes(n), dtype="<i2").astype(np.float32)
    mono = a.reshape(-1, ch).mean(axis=1) / 32768
    hop = 512
    frames = len(mono) // hop
    energy = np.sqrt(np.add.reduceat(mono[: frames * hop] ** 2, np.arange(0, frames * hop, hop)) / hop)
    onset = np.maximum(0, np.diff(np.log1p(100 * energy), prepend=0))
    beat_frames = (60.0 / bpm) * sr / hop
    best, best_score = 0.0, -1.0
    for k in range(64):
        off = k / 64 * beat_frames
        idx = np.round(np.arange(off, frames - 1, beat_frames)).astype(int)
        score = onset[idx].mean()
        if score > best_score:
            best, best_score = off, score
    return best * hop / sr


def bar_phase(path, bpm, phase):
    """Where bars start (the downbeat): of the 4 beats, the one where low-end hits (kick/808/bass,
    under 150 Hz) are strongest across the song. Returns the time of the first downbeat."""
    import wave
    with wave.open(path) as w:
        sr, n, ch = w.getframerate(), w.getnframes(), w.getnchannels()
        a = np.frombuffer(w.readframes(n), dtype="<i2").astype(np.float32)
    mono = a.reshape(-1, ch).mean(axis=1) / 32768
    low = _band_long(mono, sr, 150)
    hop = 512
    frames = len(low) // hop
    e = np.sqrt(np.add.reduceat(low[: frames * hop] ** 2, np.arange(0, frames * hop, hop)) / hop)
    onset = np.maximum(0, np.diff(np.log1p(100 * e), prepend=0))
    beat = 60.0 / bpm
    best, best_score = phase, -1.0
    for k in range(4):
        start = phase + k * beat
        idx = np.round(np.arange(start, len(mono) / sr - 0.1, 4 * beat) * sr / hop).astype(int)
        idx = idx[(idx >= 1) & (idx < frames - 1)]
        if len(idx) == 0:
            continue
        sc = onset[idx].mean() + 0.5 * onset[np.clip(idx + 1, 0, frames - 1)].mean()
        if sc > best_score:
            best, best_score = start, sc
    return best % (4 * beat)


def _band_long(x, sr, hi):
    """Low-pass a long signal in 30 s blocks (FFT per block keeps memory small)."""
    out = np.empty_like(x)
    blk = int(30 * sr)
    pad = int(0.5 * sr)
    for i in range(0, len(x), blk):
        a, b = max(0, i - pad), min(len(x), i + blk + pad)
        X = np.fft.rfft(x[a:b])
        f = np.fft.rfftfreq(b - a, 1 / sr)
        y = np.fft.irfft(X / (1 + (f / hi) ** 8), n=b - a)
        out[i:min(len(x), i + blk)] = y[i - a:i - a + min(blk, len(x) - i)]
    return out


def snap(t, bpm, phase, division=4):
    """Nearest grid point (division per beat: 1 = beats, 2 = 8ths, 4 = 16ths)."""
    step = 60.0 / bpm / division
    return phase + round((t - phase) / step) * step


def write_wav(path, stereo):
    import wave
    pcm = (np.clip(stereo, -1, 1) * 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm.tobytes())


# --- listening ----------------------------------------------------------------------------------

NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]


def bass_note(path, at, window=0.6):
    """The bass note sounding at `at` (s): strongest low partial (30-130 Hz) over the first
    `window` seconds, with harmonic support, snapped to the nearest semitone."""
    import wave
    with wave.open(path) as w:
        sr, ch, sw = w.getframerate(), w.getnchannels(), w.getsampwidth()
        w.setpos(min(w.getnframes() - 1, int(at * sr)))
        raw = w.readframes(int(window * sr))
    a = np.frombuffer(raw, dtype="<i2" if sw == 2 else "<i4").astype(np.float64).reshape(-1, ch).mean(1)
    if len(a) < sr * 0.1:
        return None
    n = 1 << int(np.ceil(np.log2(len(a) * 4)))            # zero-pad for finer frequency bins
    X = np.abs(np.fft.rfft(a * np.hanning(len(a)), n))
    f = np.fft.rfftfreq(n, 1 / sr)
    best, score = None, -1.0
    for hz in np.arange(30, 130, 0.25):
        # fundamental plus a bit of the 2nd/3rd harmonics
        s_ = sum(w_ * np.interp(k * hz, f, X) for k, w_ in ((1, 1.0), (2, 0.5), (3, 0.25)))
        if s_ > score:
            best, score = hz, s_
    if best is None:
        return None
    midi = int(round(69 + 12 * np.log2(best / 440.0)))
    note_hz = 440.0 * 2 ** ((midi - 69) / 12)
    return {"hz": round(float(best), 2), "note": f"{NOTE_NAMES[midi % 12]}{midi // 12 - 1}",
            "note_hz": round(note_hz, 2), "midi": midi}

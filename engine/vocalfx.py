"""Vocal effects applied to the separated vocal stem (so the beat is untouched), mixed back on
top of the song as a "wet" layer:

  reverb  synthetic room/hall: decaying stereo noise impulse, FFT convolution
  echo    tempo-synced repeats (8th or quarter note) with feedback, alternating left/right
  double  two slightly detuned, slightly late copies panned left and right (thicker vocal)
  backup  harmony copies pitched by an interval (3rd, 5th, octave...), quieter and spread wide
  swell   a reverse-reverb rush that builds up *into* the range (the classic swell before a word)
and, replacing the vocal in the range instead of adding to it:
  radio, vocal_gain, autotune (snap to the song's key; hard = robotic, soft = natural),
  stutter (the first 16th repeated, "s-s-s-stop"), pan (place or auto-pan the vocal), tone (bass/treble)

All effects work on a time range with short fades, and return stereo audio at the stem's rate
that is *added* to the mix (the dry vocal stays as it is).
"""
import os, shutil, subprocess, tempfile

import numpy as np

SEMIS = {"third-up": 4, "fifth-up": 7, "octave-up": 12, "octave-down": -12, "third-down": -3}


def _fade(n, sr, f=0.08):
    k = min(n // 2, int(f * sr))
    env = np.ones(n, np.float32)
    if k > 0:
        env[:k] = np.linspace(0, 1, k)
        env[-k:] = np.linspace(1, 0, k)
    return env


def _resample(x, ratio):
    """Pitch-shift by resampling (changes length; caller stretches back)."""
    n = len(x)
    m = max(1, int(round(n / ratio)))
    idx = np.linspace(0, n - 1, m)
    return np.stack([np.interp(idx, np.arange(n), x[:, c]) for c in range(x.shape[1])], axis=1).astype(np.float32)


def _pitch_shift(x, semitones, sr):
    """Shift pitch, keep length: resample, then overlap-add time-stretch back (simple, robust)."""
    ratio = 2 ** (semitones / 12)
    y = _resample(x, ratio)                 # higher pitch -> shorter
    # WSOLA-lite: overlap-add frames to restore the original length
    n_out = len(x)
    win = int(0.04 * sr)
    hop_out = win // 2
    hop_in = hop_out * len(y) / n_out
    w = np.hanning(win).astype(np.float32)[:, None]
    out = np.zeros((n_out + win, x.shape[1]), np.float32)
    norm = np.zeros((n_out + win, 1), np.float32)
    k = 0
    while k * hop_out < n_out:
        a = int(k * hop_in)
        seg = y[a:a + win]
        if len(seg) < win:
            seg = np.vstack([seg, np.zeros((win - len(seg), x.shape[1]), np.float32)])
        o = k * hop_out
        out[o:o + win] += seg * w
        norm[o:o + win] += w
        k += 1
    return (out[:n_out] / np.maximum(norm[:n_out], 1e-3)).astype(np.float32)


def _delay(x, samples):
    if samples <= 0:
        return x
    return np.vstack([np.zeros((samples, x.shape[1]), np.float32), x[:-samples]])


def reverb(x, sr, size=0.5, **_):
    """size 0..1 -> decay 0.4..3.5 s."""
    decay = 0.4 + 3.1 * size
    n_ir = int(decay * sr)
    t = np.arange(n_ir) / sr
    rng = np.random.default_rng(3)
    env = np.exp(-6.9 * t / decay)                        # -60 dB at `decay`
    ir = np.stack([rng.standard_normal(n_ir) * env, rng.standard_normal(n_ir) * env], 1).astype(np.float32)
    ir[: int(0.012 * sr)] = 0                             # pre-delay
    # darker tail: one-pole low-pass on the IR
    a = 0.6
    for c in range(2):
        for i in range(1, n_ir):
            ir[i, c] = (1 - a) * ir[i, c] + a * ir[i - 1, c]
    ir /= np.sqrt((ir ** 2).sum(0, keepdims=True)) + 1e-9
    mono = x.mean(1)
    L = len(mono) + n_ir
    nfft = 1 << (L - 1).bit_length()
    X = np.fft.rfft(mono, nfft)
    wet = np.stack([np.fft.irfft(X * np.fft.rfft(ir[:, c], nfft), nfft)[:L] for c in range(2)], 1)
    return wet.astype(np.float32)


# echo repeat lengths in beats
NOTES = {"32nd": 0.125, "16th": 0.25, "8th-triplet": 1 / 3, "8th": 0.5, "dotted-8th": 0.75, "quarter": 1.0, "half": 2.0}


def echo(x, sr, bpm=90.0, note="8th", feedback=0.45, wash=0.0, delay_ms=None, **_):
    """Repeats every `note` (tempo-synced) or every `delay_ms` milliseconds if given."""
    step = (delay_ms / 1000.0) if delay_ms else 60.0 / bpm * NOTES.get(note, 0.5)
    d = max(1, int(step * sr))
    taps = 6
    L = len(x) + d * taps
    out = np.zeros((L, 2), np.float32)
    mono = x.mean(1)
    for k in range(1, taps + 1):
        g = feedback ** (k - 1)
        ch = (k - 1) % 2                                  # ping-pong
        out[k * d:k * d + len(mono), ch] += g * mono
        out[k * d:k * d + len(mono), 1 - ch] += 0.35 * g * mono
    if wash > 0:
        # "reverb on the echo" (delay into reverb): the repeats bloom into a reverb tail while the
        # dry word stays clean; leave room so the tail fades out instead of being cut
        out = np.vstack([out, np.zeros((int(3.5 * sr), 2), np.float32)])
        rv = reverb(out, sr, size=0.4 + 0.5 * wash)
        rv = rv[: len(out)] if len(rv) >= len(out) else np.vstack([rv, np.zeros((len(out) - len(rv), 2), np.float32)])
        level = np.sqrt(np.mean(out ** 2)) / (np.sqrt(np.mean(rv ** 2)) + 1e-9)
        out = (1 - 0.5 * wash) * out + wash * level * rv
    return out


def double(x, sr, **_):
    l = _delay(_pitch_shift(x, +0.10, sr), int(0.017 * sr))
    r = _delay(_pitch_shift(x, -0.10, sr), int(0.026 * sr))
    return np.stack([l.mean(1), r.mean(1)], 1)


def backup(x, sr, interval="third-up", **_):
    semis = SEMIS.get(interval, 4)
    h = _pitch_shift(x, semis, sr).mean(1)
    h2 = _pitch_shift(x, semis + 0.12, sr).mean(1)        # a second, slightly detuned voice
    h = _delay(h[:, None], int(0.012 * sr))[:, 0]
    h2 = _delay(h2[:, None], int(0.021 * sr))[:, 0]
    return np.stack([0.85 * h + 0.25 * h2, 0.25 * h + 0.85 * h2], 1)


def radio(x, sr, **_):
    """Telephone / radio voice: thin band (400 Hz - 3 kHz) with a little grit."""
    n = len(x)
    X = np.fft.rfft(x, axis=0)
    f = np.fft.rfftfreq(n, 1 / sr)[:, None]
    g = (1 / (1 + (400 / np.maximum(f, 1)) ** 4)) * (1 / (1 + (f / 3000) ** 4))
    y = np.fft.irfft(X * g, n=n, axis=0)
    y = np.tanh(y * 3) / 3 * 1.6
    return y.astype(np.float32)


def vocal_gain(x, sr, gain_db=3.0, **_):
    return (x * 10 ** (gain_db / 20)).astype(np.float32)


# ---------------------------------------------------------------- pitch tracking + auto-tune

NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
FLATS = {"Db": "C#", "Eb": "D#", "Gb": "F#", "Ab": "G#", "Bb": "A#"}
MAJOR, MINOR = [0, 2, 4, 5, 7, 9, 11], [0, 2, 3, 5, 7, 8, 10]


def scale_notes(key):
    """Pitch classes allowed by a key like "D minor" / "F# major" / "Bb"; all 12 if unknown."""
    if not key:
        return list(range(12))
    parts = key.replace("♯", "#").replace("♭", "b").split()
    root = FLATS.get(parts[0][:2], parts[0][:2] if len(parts[0]) > 1 and parts[0][1] in "#b" else parts[0][:1])
    root = FLATS.get(root, root).upper().replace("B#", "C")
    if root not in NOTE_NAMES:
        return list(range(12))
    r = NOTE_NAMES.index(root)
    minor = len(parts) > 1 and parts[1].lower().startswith("min") or parts[0].endswith("m")
    return sorted((r + i) % 12 for i in (MINOR if minor else MAJOR))


def track_f0(x, sr, hop_s=0.01, fmin=70.0, fmax=900.0):
    """YIN pitch per hop (Hz, 0 = unvoiced) on a mono signal. Analysed at 16 kHz."""
    mono = x.mean(1) if x.ndim == 2 else x
    a_sr = 16000
    n_out = int(len(mono) * a_sr / sr)
    m = np.interp(np.linspace(0, len(mono) - 1, n_out), np.arange(len(mono)), mono).astype(np.float32)
    W, hop = 1024, int(hop_s * a_sr)
    tmin, tmax = int(a_sr / fmax), int(a_sr / fmin)
    n = max(0, (len(m) - W) // hop)
    f0 = np.zeros(n + 1, np.float32)
    if n <= 0:
        return f0, hop_s
    idx = np.arange(W)[None, :] + hop * np.arange(n)[:, None]
    frames = m[idx]
    energy = np.sqrt((frames ** 2).mean(1))
    gate = energy > max(1e-4, np.percentile(energy, 60) * 0.15)
    for start in range(0, n, 2048):                       # batches keep memory small
        fr = frames[start:start + 2048]
        F = np.fft.rfft(fr, 2 * W, axis=1)
        ac = np.fft.irfft(F * np.conj(F), axis=1)[:, :W // 2]
        e = np.cumsum(fr ** 2, axis=1)
        e0 = e[:, -1:]
        tau = np.arange(W // 2)
        # difference function d(tau) = r(0) + r_tau(0) - 2 r(tau), with the window's energy
        d = e0 + (e0 - np.concatenate([np.zeros((len(fr), 1)), e[:, :W // 2 - 1]], 1)) - 2 * ac
        d[:, 0] = 0
        cm = d[:, 1:] * tau[1:] / np.maximum(np.cumsum(d[:, 1:], axis=1), 1e-9)
        cm = np.concatenate([np.ones((len(fr), 1)), cm], 1)
        for k in range(len(fr)):
            if not gate[start + k]:
                continue
            row = cm[k, tmin:tmax]
            below = np.where(row < 0.15)[0]
            if not len(below):
                continue
            t = below[0]
            while t + 1 < len(row) and row[t + 1] < row[t]:
                t += 1
            T = t + tmin
            if 1 <= T < W // 2 - 1:                         # parabolic refinement
                a_, b_, c_ = cm[k, T - 1], cm[k, T], cm[k, T + 1]
                den = a_ - 2 * b_ + c_
                T = T + (0.5 * (a_ - c_) / den if abs(den) > 1e-9 else 0)
            f0[start + k] = a_sr / T
    return f0, hop_s


def _pitch_track(mono, sr, period=5.0, robust=False):
    """(f0 Hz per frame, frame period ms) with WORLD's DIO + StoneMask (accurate on vocals), or
    Harvest (robust=True: also hears breathy / fuzzy / gritty voices, ~10x slower)."""
    import warnings
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        import pyworld as pw
    m = mono.astype(np.float64)
    if robust:
        f0, _ = pw.harvest(m, sr, f0_floor=60.0, f0_ceil=900.0, frame_period=period)
        return f0, period
    f0, t = pw.dio(m, sr, f0_floor=60.0, f0_ceil=1000.0, frame_period=period)
    return pw.stonemask(m, f0, t, sr), period


RUBBERBAND = next((p for p in ("/opt/homebrew/bin/rubberband", "/usr/local/bin/rubberband") if os.path.exists(p)), None)


def _rubberband_run(x, sr, mp_lines):
    """Run Rubber Band (R3, formants kept) with a pitch map; returns (output, its delay in samples)."""
    tmp = tempfile.mkdtemp()
    src, dst, mp = (os.path.join(tmp, n) for n in ("in.wav", "out.wav", "map.txt"))
    import wave
    with wave.open(src, "wb") as w:
        w.setnchannels(x.shape[1])
        w.setsampwidth(4)
        w.setframerate(sr)
        w.writeframes(np.clip(x.astype(np.float64) * 2 ** 31, -2 ** 31, 2 ** 31 - 1).astype("<i4").tobytes())
    with open(mp, "w") as f:
        f.write("".join(f"{fr} {st:.4f}\n" for fr, st in mp_lines))
    subprocess.run([RUBBERBAND, "-3", "-F", "--pitchmap", mp, "-q", src, dst], check=True, capture_output=True)
    with wave.open(dst) as w:
        y = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2" if w.getsampwidth() == 2 else "<i4").astype(np.float32)
        y = y.reshape(-1, w.getnchannels()) / (32768.0 if w.getsampwidth() == 2 else 2 ** 31)
    shutil.rmtree(tmp, ignore_errors=True)
    return y


_LATENCY = {}


def _rubberband_latency(sr, ch):
    """Rubber Band's real-time-mode delay (samples): output lags input by it, and pitch-map changes
    land that much late too. Measured once on a click."""
    if (sr, ch) not in _LATENCY:
        x = np.zeros((sr * 2, ch), np.float32)
        x[sr // 2] = 0.9
        y = _rubberband_run(x, sr, [(0, 0.0)])
        _LATENCY[(sr, ch)] = max(0, int(np.argmax(np.abs(y).max(1))) - sr // 2)
    return _LATENCY[(sr, ch)]


def _rubberband_map(x, sr, semis, period):
    """x pitch-shifted by `semis` (one value per `period` ms frame) with Rubber Band's R3 engine,
    formants kept (so it still sounds like the same singer), lined up sample-exact with x."""
    lat = _rubberband_latency(sr, x.shape[1])
    step = max(1, int(round(10 / period)))                      # a map point every ~10 ms
    # map points are scheduled one delay early, so each change lands on the audio it was meant for
    pts = [(max(0, int(i * period / 1000 * sr) - lat), semis[i]) for i in range(0, len(semis), step)]
    y = _rubberband_run(x, sr, [(0, semis[0])] + [p for p in pts if p[0] > 0])
    y = y[lat:]
    if len(y) < len(x):
        y = np.vstack([y, np.zeros((len(x) - len(y), y.shape[1]), np.float32)])
    return y[: len(x)].astype(np.float32)


def autotune(x, sr, key=None, strength=0.8, **_):
    """Snap the vocal's pitch to the key's notes. strength 1 = instant (hard, robotic "T-Pain"), lower
    = slower retune (natural pitch fixing). Only the moments that are actually off pitch are changed;
    everywhere else the original vocal passes through untouched, which keeps it clean."""
    mid = x.mean(1)
    f0, period = _pitch_track(mid, sr)
    allowed = np.array(scale_notes(key))
    voiced = f0 > 0
    midi = 69 + 12 * np.log2(np.maximum(f0, 1e-3) / 440)
    corr = np.zeros(len(f0))
    for i in np.where(voiced)[0]:
        d = (allowed - midi[i] % 12 + 6) % 12 - 6               # distance to each allowed pitch class
        corr[i] = d[np.argmin(np.abs(d))]
    # retune speed: hard snaps within ~5 ms, soft glides over ~150 ms
    # Held, sung notes only (unless hard): a note = voiced for >= 80 ms with pitch moving slower than
    # ~8 semitones/s. Rapped syllables slide all over and the stem also carries ad-libs and doubles;
    # "correcting" those just bends the voice around, which is what sounded distorted.
    hard = float(strength) >= 0.95
    slope = np.abs(np.gradient(np.where(voiced, midi, np.nan))) / (period / 1000)
    steady = voiced & (np.nan_to_num(slope, nan=99.0) < 8.0)
    held = np.zeros_like(steady)
    i = 0
    while i < len(steady):
        if steady[i]:
            j = i
            while j < len(steady) and steady[j]:
                j += 1
            if (j - i) * period >= 80:
                held[i:j] = True
            i = j
        else:
            i += 1
    use = voiced if hard else held
    # humanize (natural tuning only): each held note scoops in over ~60 ms and drifts off over its
    # last ~150 ms on its own, the way a singer does; only the middle of the note is pulled in tune
    weight = np.ones(len(corr))
    if not hard:
        r_in, r_out = max(1, int(60 / period)), max(1, int(150 / period))
        i = 0
        while i < len(held):
            if held[i]:
                j = i
                while j < len(held) and held[j]:
                    j += 1
                L = j - i
                a_n, b_n = min(r_in, L // 3), min(r_out, L // 3)
                if a_n:
                    weight[i:i + a_n] = np.linspace(0, 1, a_n)
                if b_n:
                    weight[j - b_n:j] = np.minimum(weight[j - b_n:j], np.linspace(1, 0.2, b_n))
                i = j
            else:
                i += 1
    tau = 0.005 + (1 - float(strength)) * 0.15
    a = np.exp(-period / 1000 / tau)
    sm = np.zeros_like(corr)
    for i in range(1, len(corr)):
        sm[i] = a * sm[i - 1] + (1 - a) * (corr[i] * weight[i] if use[i] else 0.0)
    need = (np.abs(sm) > 0.04) & (use | (np.abs(sm) > 0.1))       # > 4 cents off on a note: worth fixing
    if not need.any():
        return x.copy()
    if RUBBERBAND:
        shifted = _rubberband_map(x, sr, sm, period)
    else:                                                         # fallback: WORLD resynthesis
        import warnings
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            import pyworld as pw
        m = mid.astype(np.float64)
        t = np.arange(len(f0)) * period / 1000
        sp, ap = pw.cheaptrick(m, f0, t, sr), pw.d4c(m, f0, t, sr)
        y = pw.synthesize(np.where(voiced, f0 * 2 ** (sm / 12), 0.0), sp, ap, sr, frame_period=period)[: len(m)]
        y = np.concatenate([y, np.zeros(max(0, len(m) - len(y)))])
        side = (x[:, 0] - x[:, 1]) / 2 if x.shape[1] == 2 else np.zeros(len(x))
        shifted = np.stack([y + side, y - side], 1).astype(np.float32)
    # mask: shifted audio only where a fix is needed (40 ms fades, kept on through short gaps)
    hop = int(period / 1000 * sr)
    mask = np.repeat(need.astype(np.float32), hop)[: len(x)]
    mask = np.concatenate([mask, np.zeros(max(0, len(x) - len(mask)), np.float32)])
    k = int(0.04 * sr)
    ker = np.ones(k, np.float32) / k
    mask = np.clip(np.convolve(np.convolve(mask, ker, "same") > 0.01, ker, "same"), 0, 1).astype(np.float32)
    return (x * (1 - mask)[:, None] + shifted * mask[:, None]).astype(np.float32)


# ---------------------------------------------------------------- stutter, swell, pan, tone

def stutter(x, sr, bpm=90.0, note="16th", **_):
    """The range's first slice (a 16th by default) repeated across the range, gated: "s-s-s-stop"."""
    step = max(0.03, 60.0 / bpm * NOTES.get(note, 0.25))
    k = int(step * sr)
    if k < 8 or len(x) < k:
        return x
    chunk = x[:k].copy()
    f = min(int(0.004 * sr), k // 4)
    env = np.ones(k, np.float32)
    gate = int(k * 0.8)                                       # 80% on: choppy, not smeared
    env[gate:] = 0
    env[:f] = np.linspace(0, 1, f)
    env[max(0, gate - f):gate] = np.linspace(1, 0, gate - max(0, gate - f))
    chunk *= env[:, None]
    reps = int(np.ceil(len(x) / k))
    return np.tile(chunk, (reps, 1))[: len(x)].astype(np.float32)


def swell(x, sr, size=0.6, **_):
    """Reverse reverb: the range played backwards into a reverb, then reversed, so its tail rushes
    up into the range's start. Returns audio that *ends* where the range starts (see wet_track)."""
    rv = reverb(x[::-1].copy(), sr, size=size)                 # (len + tail)
    return rv[::-1].copy()


def pan(x, sr, position=0.0, auto=False, bpm=90.0, note="half", **_):
    """Place the vocal left (-1) to right (+1), or sweep it side to side (auto, one sweep per `note`)."""
    mono = x.mean(1)
    if auto:
        period = 60.0 / bpm * NOTES.get(note, 2.0) * 2
        t = np.arange(len(mono)) / sr
        p = np.sin(2 * np.pi * t / period) * max(0.3, abs(position) or 0.8)
    else:
        p = np.full(len(mono), float(np.clip(position, -1, 1)))
    ang = (p + 1) * np.pi / 4                                 # constant power
    return (np.stack([mono * np.cos(ang), mono * np.sin(ang)], 1) * np.sqrt(2)).astype(np.float32)


def tone(x, sr, bass=0.0, treble=0.0, **_):
    """Bass and treble shelves (dB): + below ~200 Hz / above ~4 kHz."""
    n = len(x)
    X = np.fft.rfft(x, axis=0)
    f = np.fft.rfftfreq(n, 1 / sr)[:, None]
    lo = 1 / (1 + (f / 200.0) ** 2)                            # 1 at the bottom, 0 up high
    hi = 1 / (1 + (4000.0 / np.maximum(f, 1)) ** 2)            # 0 at the bottom, 1 up high
    g = 10 ** ((bass * lo + treble * hi) / 20)
    return np.fft.irfft(X * g, n=n, axis=0).astype(np.float32)


EFFECTS = {"reverb": reverb, "echo": echo, "double": double, "backup": backup, "radio": radio, "vocal_gain": vocal_gain,
           "autotune": autotune, "stutter": stutter, "swell": swell, "pan": pan, "tone": tone}
# These replace the vocal in the range instead of adding a wet layer on top of it.
REPLACE = {"radio", "vocal_gain", "autotune", "stutter", "pan", "tone"}
# These sound *before* the range (they lead into it).
LEADS_IN = {"swell"}


def sung_end(vocals, sr, start, end, limit=None, max_hold=1.2):
    """Where a sung word actually stops: from `end`, walk on while the vocal stays within 14 dB of
    the word's loudest moment (stop after 60 ms of quiet, `max_hold` s, or `limit`)."""
    hop = int(0.01 * sr)
    mono = vocals.mean(1) if vocals.ndim == 2 else vocals
    a = int(start * sr)
    b = int(min(len(mono) / sr, start + max(end - start, 0) + max_hold, limit if limit else 1e9) * sr)
    if b - a < hop * 3:
        return max(end, start + 0.12)
    seg = mono[a:b]
    n = len(seg) // hop
    env = np.sqrt((seg[: n * hop].reshape(n, hop) ** 2).mean(1)) + 1e-9
    w_end = max(1, int((end - start) / 0.01))
    peak = env[: max(w_end, 3)].max()
    thr = peak * 10 ** (-14 / 20)
    quiet, i = 0, w_end
    while i < n:
        quiet = quiet + 1 if env[i] < thr else 0
        if quiet >= 6:
            i -= 5
            break
        i += 1
    return max(end, start + 0.12, start + i * 0.01)


def wet_track(vocals, sr, fx):
    """vocals: (n, ch) float32 stem. fx: {"kind", "start", "end", "amount" (dB), ...params}, or
    "ranges": [[s, e], ...] to apply it on several short spots (e.g. every time a word is sung).
    Returns a full-length stereo wet track to add to the mix."""
    if fx.get("ranges"):
        total = None
        spots = sorted(fx["ranges"])
        for k, r in enumerate(spots):
            s, e = r[0], r[1]
            # word timing marks where a word starts; a held word ("Ooo") keeps sounding after that.
            # Follow the vocal until it falls quiet, but never into the next word (r[2], if given).
            nxt = spots[k + 1][0] if k + 1 < len(spots) else None
            if len(r) > 2 and r[2]:
                nxt = min(nxt, r[2]) if nxt else r[2]
            e = sung_end(vocals, sr, s, e, limit=nxt)
            one = dict(fx, start=s, end=e)
            one.pop("ranges")
            w = wet_track(vocals, sr, one)
            total = w if total is None else total + w
        return total if total is not None else np.zeros((len(vocals), 2), np.float32)
    n = len(vocals)
    s0 = max(0, int(fx.get("start", 0) * sr))
    s1 = min(n, int(fx.get("end", n / sr) * sr)) if fx.get("end") else n
    if s1 - s0 < int(0.05 * sr):
        return np.zeros((n, 2), np.float32)
    seg = vocals[s0:s1].copy()
    if seg.shape[1] == 1:
        seg = np.repeat(seg, 2, 1)
    params = {k: v for k, v in fx.items() if k not in ("kind", "start", "end", "amount", "ranges")}
    if fx["kind"] in REPLACE:
        # contribution = processed - dry, faded in/out at the edges; the amount is in the effect
        changed = EFFECTS[fx["kind"]](seg, sr, **params) - seg
        changed *= _fade(len(seg), sr, 0.04)[:, None]
        out = np.zeros((n, 2), np.float32)
        out[s0:s0 + len(changed)] = changed
        return out
    seg *= _fade(len(seg), sr)[:, None]
    wet = EFFECTS[fx["kind"]](seg, sr, **params)
    out = np.zeros((n + sr * 4, 2), np.float32)
    if fx["kind"] in LEADS_IN:
        # the swell's reversed tail comes first and its last len(seg) samples sit on the range:
        # keep the lead-up and only a short fade past the range start
        lead = len(wet) - len(seg)
        keep = lead + int(0.06 * sr)
        wet = wet[:keep].copy()
        k_ = min(int(0.06 * sr), len(wet))
        wet[-k_:] *= np.linspace(1, 0, k_)[:, None]
        a_ = s0 - lead
        if a_ < 0:
            wet, a_ = wet[-a_:], 0
        out[a_:a_ + len(wet)] += wet
    else:
        out[s0:s0 + len(wet)] += wet[: len(out) - s0]
    out = out[:n]
    if fx["kind"] in LEADS_IN:
        dry_rms = np.sqrt(np.mean(seg ** 2)) + 1e-9
        loud = np.abs(out).max(1) > 1e-4
        wet_rms = np.sqrt(np.mean(out[loud] ** 2)) + 1e-9 if loud.any() else 1e-9
        return (out * (dry_rms / wet_rms) * 10 ** (fx.get("amount", -6.0) / 20)).astype(np.float32)
    # level: match the dry vocal's loudness in the range, then apply amount (dB). Measure the wet
    # over its own audible part, not just [s0, s1]: an echo on a 0.2 s word starts after the word
    # ends, and measuring inside the word made it look silent and boosted it ~20 dB.
    dry_rms = np.sqrt(np.mean(seg ** 2)) + 1e-9
    w_all = out[s0:]
    loud = np.abs(w_all).max(1) > 1e-4
    wet_rms = np.sqrt(np.mean(w_all[loud] ** 2)) + 1e-9 if loud.any() else 1e-9
    gain = (dry_rms / wet_rms) * 10 ** (fx.get("amount", -8.0) / 20)
    return (out * gain).astype(np.float32)

"""Vocal effects applied to the separated vocal stem (so the beat is untouched), mixed back on
top of the song as a "wet" layer:

  reverb  synthetic room/hall: decaying stereo noise impulse, FFT convolution
  echo    tempo-synced repeats (8th or quarter note) with feedback, alternating left/right
  double  two slightly detuned, slightly late copies panned left and right (thicker vocal)
  backup  harmony copies pitched by an interval (3rd, 5th, octave...), quieter and spread wide

All effects work on a time range with short fades, and return stereo audio at the stem's rate
that is *added* to the mix (the dry vocal stays as it is).
"""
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


def echo(x, sr, bpm=90.0, note="8th", feedback=0.45, wash=0.0, **_):
    step = 60.0 / bpm * (0.5 if note == "8th" else 1.0)
    d = int(step * sr)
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


EFFECTS = {"reverb": reverb, "echo": echo, "double": double, "backup": backup}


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
    seg *= _fade(len(seg), sr)[:, None]
    params = {k: v for k, v in fx.items() if k not in ("kind", "start", "end", "amount")}
    wet = EFFECTS[fx["kind"]](seg, sr, **params)
    out = np.zeros((n + sr * 4, 2), np.float32)
    out[s0:s0 + len(wet)] += wet[: len(out) - s0]
    out = out[:n]
    # level: match the dry vocal's loudness in the range, then apply amount (dB). Measure the wet
    # over its own audible part, not just [s0, s1]: an echo on a 0.2 s word starts after the word
    # ends, and measuring inside the word made it look silent and boosted it ~20 dB.
    dry_rms = np.sqrt(np.mean(seg ** 2)) + 1e-9
    w_all = out[s0:]
    loud = np.abs(w_all).max(1) > 1e-4
    wet_rms = np.sqrt(np.mean(w_all[loud] ** 2)) + 1e-9 if loud.any() else 1e-9
    gain = (dry_rms / wet_rms) * 10 ** (fx.get("amount", -8.0) / 20)
    return (out * gain).astype(np.float32)

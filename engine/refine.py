"""Tighten Whisper's word times against the vocal stem itself.

Whisper's word timestamps are only approximately right (they drift a few hundred ms). Here
each word start is snapped to the strongest syllable onset in the vocal within a small window,
and each word end to the next word's start (words inside a line are back to back) or to where
the voice falls silent before a pause.
"""
import numpy as np, wave

HOP = 0.005  # 5 ms analysis frames


def onset_curve(vocals_path):
    with wave.open(vocals_path) as w:
        sr, ch, sw = w.getframerate(), w.getnchannels(), w.getsampwidth()
        a = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16 if sw == 2 else np.int32)
    a = a.astype(np.float32).reshape(-1, ch).mean(1)
    a /= (np.abs(a).max() or 1)
    hop = int(sr * HOP)
    n = len(a) // hop
    frames = a[: n * hop].reshape(n, hop)
    # spectral flux on 1024-sample windows: sharp rises in energy across frequencies = syllable starts
    win = 1024
    pad = np.concatenate([np.zeros(win // 2, np.float32), a, np.zeros(win, np.float32)])
    idx = np.arange(n) * hop
    spec = np.abs(np.fft.rfft(np.stack([pad[i:i + win] * np.hanning(win) for i in idx]), axis=1))
    logs = np.log1p(100 * spec)
    flux = np.maximum(0, np.diff(logs, axis=0, prepend=logs[:1])).sum(1)
    flux = np.convolve(flux, np.ones(3) / 3, mode="same")
    env = 20 * np.log10(np.sqrt((frames ** 2).mean(1)) + 1e-6)
    return flux, env


def refine(words, vocals_path, window=0.15):
    flux, env = onset_curve(vocals_path)
    n = len(flux)
    loud = np.percentile(env, 95)
    silent = env < loud - 28
    out = [dict(w) for w in words]
    w_frames = int(window / HOP)
    for w in out:
        c = int(w["start"] / HOP)
        a, b = max(0, c - w_frames), min(n, c + w_frames)
        if b > a:
            seg = flux[a:b]
            # prefer onsets close to Whisper's guess: weight by distance
            weight = 1 - 0.5 * np.abs(np.arange(a, b) - c) / max(1, w_frames)
            k = int(np.argmax(seg * weight))
            if seg[k] > np.median(flux) * 2:
                w["start"] = round((a + k) * HOP, 3)
    # keep order, then rebuild ends
    for i in range(1, len(out)):
        if out[i]["start"] <= out[i - 1]["start"]:
            out[i]["start"] = round(out[i - 1]["start"] + 0.04, 3)
    for i, w in enumerate(out):
        nxt = out[i + 1]["start"] if i + 1 < len(out) else w["end"] + 0.5
        orig_gap = (words[i + 1]["start"] - words[i]["end"]) if i + 1 < len(out) else 1
        if orig_gap < 0.08:                       # back to back inside a line
            w["end"] = round(max(w["start"] + 0.05, nxt), 3)
        else:                                      # before a pause: end where the voice stops
            s = int(w["start"] / HOP) + 4
            e = min(int(nxt / HOP), n - 1)
            k = s
            while k < e and not silent[k:k + 6].all():
                k += 1
            w["end"] = round(min(nxt, max(w["start"] + 0.05, k * HOP)), 3)
    return out

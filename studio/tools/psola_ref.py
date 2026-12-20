"""NumPy reference for studio/src/vocalfx/psola.ail (PSOLA retune, formants kept), step for step,
so fx_parity.py can check the AIL auto-tune sample by sample. engine.py ran Rubber Band here;
Rubber Band stays in fx_parity.py as an A/B report only (it is a different algorithm).
"""
import math

import numpy as np


def _round(v):
    # AIL's float.round(): half away from zero
    return int(math.floor(v + 0.5)) if v >= 0 else -int(math.floor(-v + 0.5))


def _period_at(f0, hop, sr, i):
    k = _round(i / hop)
    if k < 0 or k >= len(f0) or f0[k] <= 0.0:
        return 0
    return min(max(_round(sr / f0[k]), sr // 1200), sr // 40)


def _box_same(x, k):
    # dsp.box_same: out[i] = mean of x[i + off - k + 1 ..= i + off], off = (k - 1) // 2
    if k <= 1:
        return x
    n = len(x)
    pre = np.concatenate([[0.0], np.cumsum(x)])
    off = (k - 1) // 2
    i = np.arange(n)
    return (pre[np.minimum(i + off + 1, n)] - pre[np.maximum(i + off - k + 1, 0)]) * (1.0 / k)


def marks(mono, sr, f0, frame_ms):
    n = len(mono)
    hop = frame_ms / 1000.0 * sr
    unv = max(1, sr // 200)
    k = max(1, sr // 1000)
    s = _box_same(_box_same(np.asarray(mono, np.float64), k), k)
    out = []
    p = 0
    in_voice = False
    while p < n:
        T = _period_at(f0, hop, sr, p)
        if T == 0:
            out.append((p, False))
            p += unv
            in_voice = False
            continue
        lo = p - T // 4 if in_voice else p
        hi = min(p + T // 4 + 1 if in_voice else p + T, n)
        best = max(lo, 0)
        for i in range(max(lo, 0), hi):
            if s[i] > s[best]:
                best = i
        prev = out[-1][0] if out else -1
        if best <= prev:
            best = prev + 1
        if best >= n:
            break
        out.append((best, True))
        in_voice = True
        p = best + max(_period_at(f0, hop, sr, best), 1)
        if _period_at(f0, hop, sr, best) == 0:
            in_voice = False
            p = best + unv
    if not out or out[0][0] > 0:
        out.insert(0, (0, False))
    return out


def retune(x, sr, f0, semis, frame_ms):
    """x: (frames, channels) float array; f0, semis: one value per frame_ms frame."""
    x = np.asarray(x, np.float64)
    n = x.shape[0]
    if n == 0:
        return x
    m = marks(x.mean(1), sr, f0, frame_ms)
    hop = frame_ms / 1000.0 * sr
    nm = len(m)
    gap = [m[i + 1][0] - m[i][0] if i + 1 < nm else (m[i][0] - m[i - 1][0] if i > 0 else max(1, sr // 200))
           for i in range(nm)]
    out = np.zeros_like(x)
    norm = np.zeros(n)
    t = 0.0
    j = 0
    while t < n:
        while j + 1 < nm and abs(m[j + 1][0] - t) <= abs(m[j][0] - t):
            j += 1
        a = m[j][0]
        i0 = j - 1 if (m[j][0] > t and j > 0) else j
        sp = float(gap[i0])
        k = int(t / hop)
        st = semis[k] if (m[j][1] and k < len(semis)) else 0.0
        beta = 2.0 ** (st / 12.0)
        s = _round(t)
        L = max(1, max(m[j][0] - m[j - 1][0] if j > 0 else gap[j], gap[j]))
        d = np.arange(-L, L + 1)
        o, src = s + d, a + d
        ok = (o >= 0) & (o < n) & (src >= 0) & (src < n)
        w = 0.5 + 0.5 * np.cos(np.pi * d[ok] / L)
        np.add.at(norm, o[ok], w)
        np.add.at(out, o[ok], w[:, None] * x[src[ok]])
        t += max(sp / beta, 1.0)
    good = norm > 0.001
    res = x.copy()
    res[good] = out[good] / norm[good][:, None]
    return res

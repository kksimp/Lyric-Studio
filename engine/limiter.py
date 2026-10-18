"""A clean, zero-latency look-ahead peak limiter (offline, numpy).

Instead of rounding off each sample that would clip (a soft knee, which is distortion), it turns
the gain down smoothly a few ms *before* a peak and lets it back up over ~80 ms. Everywhere the
audio doesn't come near the ceiling the gain is exactly 1, so those samples stay bit-identical.
"""
import numpy as np


def _min_filter(r, w):
    """Running minimum over a centered window of w samples (van Herk / Gil-Werman, O(n))."""
    if w <= 1:
        return r.copy()
    n = len(r)
    pad = (-n) % w
    x = np.concatenate([r, np.ones(pad + w, r.dtype)])
    blocks = x.reshape(-1, w)
    pre = np.minimum.accumulate(blocks, axis=1).ravel()
    suf = np.minimum.accumulate(blocks[:, ::-1], axis=1)[:, ::-1].ravel()
    # min over [i, i + w - 1] = min(suf[i], pre[i + w - 1])
    m = np.minimum(suf[: n + pad], pre[w - 1: w - 1 + n + pad])[:n]
    shift = w // 2                                    # center the window
    return np.concatenate([np.ones(shift, r.dtype), m])[:n] if shift else m


def limit(x, sr, ceiling=0.94, lookahead_ms=5.0, release_ms=80.0):
    """x: (n, ch) float. Returns x with peaks held under `ceiling` (true-peak-ish headroom)."""
    peak = np.abs(x).max(1) if x.ndim == 2 else np.abs(x)
    if peak.max() <= ceiling:
        return x
    need = np.minimum(1.0, ceiling / np.maximum(peak, 1e-9)).astype(np.float64)
    la = max(1, int(lookahead_ms / 1000 * sr))
    g = _min_filter(need, 2 * la + 1)
    # smooth the attack: a box average of the min-filtered gain never exceeds what a peak needs
    k = np.ones(la, np.float64) / la
    gp = np.concatenate([np.ones(la), g, np.ones(la)])           # pad with "no reduction", not zeros
    g = np.minimum(np.convolve(gp, k, "same")[la:la + len(g)], g)
    g = np.minimum(g, _min_filter(need, 2 * la + 1))
    # release: back up toward 1 with an exponential curve (computed on a decimated envelope)
    hop = 32
    m = len(g) // hop + 1
    gd = np.ones(m)
    gd[: len(g) // hop] = g[: (len(g) // hop) * hop].reshape(-1, hop).min(1)
    if len(g) % hop:
        gd[-1] = g[(len(g) // hop) * hop:].min()
    a = np.exp(-hop / (release_ms / 1000 * sr))
    out = np.empty(m)
    cur = 1.0
    for i in range(m):                                # m ~ n/32: fast enough in Python
        cur = gd[i] if gd[i] < cur else 1.0 - (1.0 - cur) * a
        out[i] = cur
    env = np.minimum(np.repeat(out, hop)[: len(g)], g)
    env = np.where(np.abs(env - 1.0) < 1e-7, 1.0, env)
    return (x * (env[:, None] if x.ndim == 2 else env)).astype(x.dtype)

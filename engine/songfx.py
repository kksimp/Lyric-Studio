"""Song effects: things done to the beat or the whole mix over a time range (all instant, no AI).

  beat_mute     the beat drops out and leaves the vocal (an a cappella moment before a drop)
  filter_sweep  the beat is muffled and opens up (a build-up into a chorus), or closes down
  tape_stop     the song slows to a stop, ending at the range's end
  fade_in       the song fades in over the range
  fade_out      the song fades out over the range

Each returns a *contribution*: what to add to the mix so that range sounds changed (outside the
range it's zero). The beat is mix - vocal, using the separated vocal stem.
"""
import numpy as np

SR = 48000


def _range(fx, n, sr):
    a = max(0, int(fx.get("start", 0) * sr))
    b = min(n, int(fx.get("end", n / sr) * sr))
    return a, b


def _edges(n, sr, fade):
    """Envelope that's 1 inside, with short fades at both ends."""
    k = min(n // 2, int(fade * sr))
    e = np.ones(n, np.float32)
    if k:
        e[:k] = np.linspace(0, 1, k)
        e[-k:] = np.linspace(1, 0, k)
    return e


def beat_mute(mix, vocal, sr, fx):
    """depth dB (default -60 = gone): how far the beat drops."""
    a, b = _range(fx, len(mix), sr)
    out = np.zeros_like(mix)
    if b - a < int(0.05 * sr):
        return out
    # What stays is the vocal, high-passed at 90 Hz: the separated vocal carries some kick/bass bleed
    # that would otherwise keep a ghost of the beat in the drop-out.
    v = vocal[a:b]
    V = np.fft.rfft(v, axis=0)
    f = np.fft.rfftfreq(len(v), 1 / sr)[:, None]
    v_hp = np.fft.irfft(V * (1 / (1 + (90 / np.maximum(f, 1)) ** 6)), n=len(v), axis=0).astype(np.float32)
    keep = 10 ** (fx.get("depth", -60.0) / 20)
    target = v_hp + keep * (mix[a:b] - v_hp)
    out[a:b] = (target - mix[a:b]) * _edges(b - a, sr, 0.03)[:, None]
    return out


def _lowpass_blocks(x, sr, cutoffs, block):
    """Time-varying low-pass: FFT filter per overlapping block (Hann, 50% overlap)."""
    n = len(x)
    out = np.zeros_like(x)
    norm = np.zeros((n, 1), np.float32)
    win = np.hanning(block).astype(np.float32)[:, None]
    hop = block // 2
    f = np.fft.rfftfreq(block, 1 / sr)
    for k, i in enumerate(range(0, max(1, n - hop), hop)):
        seg = x[i:i + block]
        if len(seg) < block:
            seg = np.vstack([seg, np.zeros((block - len(seg), x.shape[1]), np.float32)])
        fc = cutoffs[min(len(cutoffs) - 1, (i + block // 2) * len(cutoffs) // max(1, n))]
        g = (1 / (1 + (f / fc) ** 6))[:, None]
        y = np.fft.irfft(np.fft.rfft(seg * win, axis=0) * g, n=block, axis=0).astype(np.float32)
        m = min(block, n - i)
        out[i:i + m] += y[:m]
        norm[i:i + m] += win[:m] ** 2
    return out / np.maximum(norm, 1e-3)


def filter_sweep(mix, vocal, sr, fx):
    """from_hz -> to_hz across the range (default 300 -> 18000: muffled beat opening up)."""
    a, b = _range(fx, len(mix), sr)
    out = np.zeros_like(mix)
    if b - a < int(0.2 * sr):
        return out
    beat = mix[a:b] - vocal[a:b]
    f0, f1 = float(fx.get("from_hz", 300.0)), float(fx.get("to_hz", 18000.0))
    steps = 64
    cut = np.geomspace(max(40, f0), max(40, f1), steps)
    filt = _lowpass_blocks(beat, sr, cut, 4096)
    out[a:b] = (filt - beat) * _edges(b - a, sr, 0.05)[:, None]
    return out


def tape_stop(mix, vocal, sr, fx):
    """The whole mix slows to a halt over the range (pitch falls with it), silence at the end."""
    a, b = _range(fx, len(mix), sr)
    out = np.zeros_like(mix)
    n = b - a
    if n < int(0.1 * sr):
        return out
    t = np.arange(n) / n
    rate = (1 - t) ** 1.6                      # speed: 1 -> 0
    pos = a + np.cumsum(rate)                  # read position in the original
    pos = np.clip(pos, 0, len(mix) - 2)
    i0 = pos.astype(int)
    frac = (pos - i0)[:, None]
    slowed = mix[i0] * (1 - frac) + mix[i0 + 1] * frac
    slowed *= (np.clip((1 - t) / 0.3, 0, 1) ** 3)[:, None]   # winds down into silence
    out[a:b] = slowed - mix[a:b]
    return out


def fade(mix, vocal, sr, fx, direction):
    a, b = _range(fx, len(mix), sr)
    out = np.zeros_like(mix)
    if b - a < 2:
        return out
    ramp = np.linspace(0, 1, b - a) ** 2 if direction == "in" else (np.linspace(1, 0, b - a) ** 2)
    out[a:b] = (ramp[:, None] - 1) * mix[a:b]
    if direction == "in":
        out[:a] = -mix[:a]                     # silence before a fade-in
    else:
        out[b:] = -mix[b:]                     # silence after a fade-out
    return out


EFFECTS = {
    "beat_mute": beat_mute,
    "filter_sweep": filter_sweep,
    "tape_stop": tape_stop,
    "fade_in": lambda m, v, sr, fx: fade(m, v, sr, fx, "in"),
    "fade_out": lambda m, v, sr, fx: fade(m, v, sr, fx, "out"),
}


def apply(mix, vocal, sr, effects):
    """mix, vocal: (n, 2) float32 at the same rate. Returns the changed mix."""
    total = np.zeros_like(mix)
    for fx in effects:
        # "ranges": the same effect on several short spots (e.g. every time a word is sung)
        for r in fx.get("ranges") or [None]:
            one = dict(fx, start=r[0], end=r[1]) if r else fx
            total += EFFECTS[fx["kind"]](mix, vocal, sr, one)
    return mix + total

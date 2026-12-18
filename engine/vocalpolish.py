"""Make a voice-copied vocal sound like a person, not a model (voice.py convert uses all of this).

Before conversion
  dereverb(x)            take the AI singer's baked-in reverb off: converting reverb sounds metallic
After conversion (src = the dry AI vocal it was made from)
  follow_dynamics(y, src)  keep the performance's moment-to-moment swells (not just one level per piece)
  protect(y, src)          let the original through on breaths and S/T/K sounds (no identity, most artifacts)
  add_breaths(y, ...)      your own breaths, cut from your recordings, 50-200 ms before phrases
  polish(y, amounts)       de-ess 5-8 kHz, small 2-5 kHz harshness dip, 2.5:1 slow compression, light tape warmth
  watchdog(...)            measures each change and backs a step off when it starts to sound processed
Mono float32 at any sample rate (voice.py runs it at 44.1 kHz).
"""
import glob, json, os

import numpy as np


# ---------------------------------------------------------------- STFT helpers

def _stft(x, n=2048, hop=512):
    w = np.hanning(n).astype(np.float32)
    pad = np.concatenate([np.zeros(n // 2, np.float32), x.astype(np.float32), np.zeros(n, np.float32)])
    frames = 1 + (len(pad) - n) // hop
    idx = np.arange(n)[None, :] + hop * np.arange(frames)[:, None]
    return np.fft.rfft(pad[idx] * w, axis=1).astype(np.complex64), w


def _istft(X, w, length, n=2048, hop=512):
    frames = np.fft.irfft(X, n, axis=1).astype(np.float32) * w
    out = np.zeros(hop * (len(X) - 1) + n, np.float32)
    norm = np.zeros_like(out)
    for i in range(len(X)):                    # overlap-add (a few thousand frames: fast enough)
        out[i * hop: i * hop + n] += frames[i]
        norm[i * hop: i * hop + n] += w * w
    out /= np.maximum(norm, 1e-6)
    return out[n // 2: n // 2 + length]


def _env_db(x, sr, hop_s=0.02):
    h = max(1, int(hop_s * sr))
    m = len(x) // h
    return 20 * np.log10(np.sqrt((x[: m * h].reshape(m, h) ** 2).mean(1)) + 1e-9)


def _smooth(a, k):
    if k <= 1:
        return a
    ker = np.ones(k) / k
    return np.convolve(np.pad(a, (k // 2, k - 1 - k // 2), mode="edge"), ker, "valid")


def _per_sample(g, hop, n):
    t = (np.arange(len(g)) + 0.5) * hop
    return np.interp(np.arange(n), t, g).astype(np.float32)


# ---------------------------------------------------------------- dereverb

def dereverb(x, sr, t60=0.6, strength=1.5, floor_db=-14.0):
    """Late-reverb suppression (Lebart-style): the reverb tail now is the power from ~50 ms ago,
    decayed at the room's rate; subtract that (a bit over, strength 1.5), keeping a floor so it never
    turns watery. A light DSP clean-up: ~4-5 dB less tail between phrases, notes keep their body."""
    n, hop = 2048, 512
    X, w = _stft(x, n, hop)
    P = np.abs(X) ** 2
    d = max(1, int(round(0.05 * sr / hop)))
    decay = np.exp(-2 * (3 * np.log(10) / t60) * d * hop / sr)
    late = np.zeros_like(P)
    late[d:] = P[:-d] * decay
    late = np.apply_along_axis(lambda c: _smooth(c, 3), 0, late)
    g = np.maximum(1 - strength * late / (P + 1e-12), 10 ** (floor_db / 10)) ** 0.5
    g = np.apply_along_axis(lambda c: _smooth(c, 3), 0, g)      # no musical noise from frame to frame
    return _istft(X * g.astype(np.float32), w, len(x), n, hop)


# ---------------------------------------------------------------- dynamics + protect

def follow_dynamics(y, src, sr, follow=0.75, limit_db=9.0):
    """Shape y's loudness like src's, 20 ms at a time (follow 0.75 = mostly the performance's own
    swells, like RVC's volume-envelope setting of 0.25). Only where both are sounding."""
    hop = int(0.02 * sr)
    ey, es = _env_db(y, sr), _env_db(src, sr)
    m = min(len(ey), len(es))
    ey, es = ey[:m], es[:m]
    live = (ey > ey.max() - 45) & (es > es.max() - 45)
    diff = np.where(live, np.clip(es - ey, -limit_db, limit_db), 0.0) * follow
    diff = _smooth(diff, 3)                                     # ~60 ms: follows syllables, no zipper
    return y * 10 ** (_per_sample(diff, hop, len(y)) / 20)


def unvoiced_mask(src, sr):
    """Per-sample 0..1: breaths and consonants (sound, but no pitch) in src."""
    import vocalfx
    f0, hop_s = vocalfx.track_f0(src, sr)
    e = _env_db(src, sr, hop_s)
    m = min(len(f0), len(e))
    on = (f0[:m] <= 0) & (e[:m] > e.max() - 40)
    hop = int(hop_s * sr)
    mask = _per_sample(on.astype(np.float32), hop, len(src))
    k = int(0.015 * sr)
    return np.clip(np.convolve(mask, np.ones(k) / k, "same"), 0, 1).astype(np.float32)


def protect(y, src, sr, mix=0.5, mask=None):
    """Like RVC's protect: on breaths and S/T/K sounds, blend the source back in (level-matched)."""
    m = unvoiced_mask(src, sr) if mask is None else mask
    m = m[: len(y)] * mix
    s = src[: len(y)]
    if len(s) < len(y):
        s = np.concatenate([s, np.zeros(len(y) - len(s), np.float32)])
    a = np.sqrt(np.mean((y * (m > 0)) ** 2) + 1e-12) / (np.sqrt(np.mean((s * (m > 0)) ** 2)) + 1e-9)
    return (y * (1 - m) + s * min(2.0, a) * m).astype(np.float32)


# ---------------------------------------------------------------- breaths

def find_breaths(x, sr, most=8):
    """Breaths in one recording: 0.15-0.8 s of unpitched, soft-but-present sound right before talking.
    Returns [(audio, level_db relative to the phrase after it)]."""
    import vocalfx
    f0, hop_s = vocalfx.track_f0(x, sr)
    e = _env_db(x, sr, hop_s)
    m = min(len(f0), len(e))
    f0, e = f0[:m], e[:m]
    hop = int(hop_s * sr)
    floor = np.percentile(e, 10)
    voice = np.percentile(e[f0 > 0], 75) if (f0 > 0).sum() > 20 else e.max()
    cand = (f0 <= 0) & (e > floor + 10) & (e < voice - 8)
    out, i = [], 0
    while i < m and len(out) < most:
        if not cand[i]:
            i += 1
            continue
        j = i
        while j < m and cand[j]:
            j += 1
        dur = (j - i) * hop_s
        nxt = j + int(0.3 / hop_s)
        if 0.15 <= dur <= 0.8 and (f0[j:nxt] > 0).sum() >= 5:         # talking starts within 0.3 s
            a = x[i * hop: j * hop].copy()
            f = int(0.02 * sr)
            a[:f] *= np.linspace(0, 1, f)
            a[-f:] *= np.linspace(1, 0, f)
            phrase = x[j * hop: j * hop + int(0.4 * sr)]
            rel = 20 * np.log10((np.sqrt(np.mean(a ** 2)) + 1e-9) / (np.sqrt(np.mean(phrase ** 2)) + 1e-9))
            out.append((a.astype(np.float32), float(rel)))
        i = j
    return out


def breath_bank(vdir, sr, read):
    """Your breaths, cut from your clips once and kept in <voice>/breaths/ (read(path) -> mono at sr)."""
    bdir = os.path.join(vdir, "breaths")
    idx = os.path.join(bdir, "breaths.json")
    clips = sorted(glob.glob(os.path.join(vdir, "clips", "*.wav")))
    if os.path.exists(idx):
        meta = json.load(open(idx))
        if meta.get("clips") == len(clips):
            return [(read(os.path.join(bdir, b["file"])), b["rel_db"]) for b in meta["breaths"]]
    import voice
    os.makedirs(bdir, exist_ok=True)
    for f in glob.glob(os.path.join(bdir, "*.wav")):
        os.remove(f)
    found = []
    for c in clips:
        found += find_breaths(read(c), sr, most=3)
        if len(found) >= 40:
            break
    meta = {"clips": len(clips), "breaths": []}
    for k, (a, rel) in enumerate(found):
        name = f"{k:03d}.wav"
        voice._write(os.path.join(bdir, name), a, sr)
        meta["breaths"].append({"file": name, "rel_db": round(rel, 1)})
    json.dump(meta, open(idx, "w"), indent=1)
    return found


def add_breaths(y, src, sr, breaths, seed=7):
    """A breath of yours before each phrase that starts after >= 0.35 s of quiet: ending 50-200 ms
    before the first word, quick ones before short gaps, kept 14-24 dB under the phrase. Gaps where
    the source already breathes are left alone. Returns (audio, count)."""
    if not breaths:
        return y, 0
    rng = np.random.default_rng(seed)
    hop_s = 0.02
    hop = int(hop_s * sr)
    e = _env_db(y, sr, hop_s)
    es = _env_db(src[: len(y)], sr, hop_s)
    on = e > e.max() - 35
    out = y.copy()
    n = 0
    i = 1
    while i < len(on):
        if on[i] and not on[i - 1]:
            k = i - 1
            while k >= 0 and not on[k]:
                k -= 1
            gap = (i - 1 - k) * hop_s
            if gap >= 0.35 and k >= 0 and es[k + 1:i].max(initial=-200) < es.max() - 30:
                fits = [b for b in breaths if len(b[0]) / sr <= gap - 0.12]
                if fits:
                    short = gap < 0.7
                    fits.sort(key=lambda b: len(b[0]))
                    b, rel = fits[0] if short else fits[int(rng.integers(len(fits)))]
                    end = i * hop - int(rng.uniform(0.05, 0.2) * sr)
                    start = end - len(b)
                    if start > 0:
                        phrase = y[i * hop: i * hop + int(0.4 * sr)]
                        target = 20 * np.log10(np.sqrt(np.mean(phrase ** 2)) + 1e-9) + float(np.clip(rel, -24, -14))
                        cur = 20 * np.log10(np.sqrt(np.mean(b ** 2)) + 1e-9)
                        out[start:end] += b * 10 ** ((target - cur) / 20)
                        n += 1
        i += 1
    return out.astype(np.float32), n


# ---------------------------------------------------------------- polish

def deess_eq(x, sr, deess=1.0, harsh=1.0):
    """One STFT pass: S sounds (5-8 kHz) turned down only when they jump out (up to 8 dB), plus a
    broad -1.5 dB dip around 3.2 kHz where converted voices get glassy. Amounts 0..1."""
    if deess <= 0 and harsh <= 0:
        return x
    n, hop = 2048, 512
    X, w = _stft(x, n, hop)
    f = np.fft.rfftfreq(n, 1 / sr)
    P = np.abs(X) ** 2
    band = (f >= 5000) & (f <= 8000)
    ratio = 10 * np.log10(P[:, band].sum(1) + 1e-12) - 10 * np.log10(P.sum(1) + 1e-12)
    loud = 10 * np.log10(P.sum(1) + 1e-12) > 10 * np.log10(P.sum(1).max() + 1e-12) - 45
    ref = np.median(ratio[loud]) if loud.any() else np.median(ratio)
    cut = np.clip(ratio - (ref + 6), 0, 8) * deess              # dB, only over the usual S level
    cut = _smooth(cut, 3)
    shape = np.clip((f - 4500) / 500, 0, 1) * np.clip((10000 - f) / 2000, 0, 1)   # 4.5-10 kHz, soft edges
    g_db = -cut[:, None] * shape[None, :]
    bell = -1.5 * harsh * np.exp(-0.5 * (np.log2(np.maximum(f, 1) / 3200) / 0.6) ** 2)
    g_db = g_db + bell[None, :]
    return _istft(X * (10 ** (g_db / 20)).astype(np.float32), w, len(x), n, hop)


def compress(x, sr, amount=1.0, ratio=2.5, attack=0.03, release=0.15):
    """Gentle, slow-attack compression of the loud parts (2.5:1 above the vocal's typical level)."""
    if amount <= 0:
        return x
    hop_s = 0.01
    hop = int(hop_s * sr)
    e = _env_db(x, sr, hop_s)
    live = e > e.max() - 40
    thr = np.median(e[live]) + 3 if live.any() else e.max()
    r = 1 + (ratio - 1) * amount
    want = np.where(e > thr, -(e - thr) * (1 - 1 / r), 0.0)
    g = np.zeros_like(want)
    aa, ar = np.exp(-hop_s / attack), np.exp(-hop_s / release)
    for i in range(1, len(want)):
        c = aa if want[i] < g[i - 1] else ar
        g[i] = c * g[i - 1] + (1 - c) * want[i]
    y = x * 10 ** (_per_sample(g, hop, len(x)) / 20)
    rx, ry = np.sqrt(np.mean(x[: len(y)] ** 2)) + 1e-12, np.sqrt(np.mean(y ** 2)) + 1e-12
    return (y * min(2.0, rx / ry)).astype(np.float32)          # same overall level


def tape(x, amount=1.0, drive=1.6):
    """Light tape-style warmth: a soft-saturated copy blended in (30 % at amount 1)."""
    if amount <= 0:
        return x
    pk = np.abs(x).max() + 1e-9
    s = np.tanh(drive * x / pk) / np.tanh(drive) * pk
    mix = 0.3 * amount
    return ((1 - mix) * x + mix * s).astype(np.float32)


def polish(x, sr, amounts):
    a = amounts
    y = deess_eq(x, sr, a.get("deess", 1.0), a.get("harsh", 1.0))
    y = compress(y, sr, a.get("compress", 1.0))
    return tape(y, a.get("tape", 1.0))


# ---------------------------------------------------------------- watchdog

def measures(x, sr):
    """Numbers that move when a vocal gets over-processed."""
    X = np.abs(np.fft.rfft(x)) ** 2
    f = np.fft.rfftfreq(len(x), 1 / sr)
    band = lambda a, b: X[(f >= a) & (f < b)].sum() + 1e-12
    # dynamics: spread between loud and soft moments (50 ms) while singing; squashed vocals lose it
    e = _env_db(x, sr, 0.05)
    live = e > e.max() - 40
    spread = float(np.percentile(e[live], 90) - np.percentile(e[live], 10)) if live.sum() > 10 else 0.0
    return {"air_db": float(10 * np.log10(band(6000, 12000) / band(300, 4000))),
            "fizz_db": float(10 * np.log10(band(10000, 16000) / band(300, 4000))),
            "range_db": spread}


LIMITS = {"air_db": 4.0, "fizz_db": 3.0, "range_db": 3.0, "change": 0.25, "similarity": 0.02}


def watchdog(raw, sr, amounts=None, similarity=None, tries=3):
    """Polish raw, then check it against raw: duller (de-ess/EQ), fizzier (tape), flatter (compression),
    or just too different overall. Each problem backs its step off by half and polishes again.
    similarity(raw, polished) -> (sim_raw, sim_polished) to your voice (optional): if polishing makes it
    sound less like you, everything backs off. Returns (polished, amounts, notes)."""
    a = dict({"deess": 1.0, "harsh": 1.0, "compress": 1.0, "tape": 1.0}, **(amounts or {}))
    base = measures(raw, sr)
    notes = []
    y = raw
    for k in range(tries + 1):
        y = polish(raw, sr, a)
        if k == tries:
            break                                               # last try: keep the eased-off result
        m = measures(y, sr)
        issues = []
        if base["air_db"] - m["air_db"] > LIMITS["air_db"]:
            issues.append(("deess", "too dull, de-essing eased off"))
        if m["fizz_db"] - base["fizz_db"] > LIMITS["fizz_db"]:
            issues.append(("tape", "fizzy top end, tape warmth eased off"))
        if base["range_db"] - m["range_db"] > LIMITS["range_db"]:
            issues.append(("compress", "squashed, compression eased off"))
        n = min(len(y), len(raw))
        c = float(np.dot(y[:n], raw[:n]) / (np.linalg.norm(y[:n]) * np.linalg.norm(raw[:n]) + 1e-12))
        if 1 - c > LIMITS["change"]:
            issues.append(("all", "changed too much overall, everything eased off"))
        if not issues:
            break
        for k, why in issues:
            for key in (a if k == "all" else [k] + (["harsh"] if k == "deess" else [])):
                a[key] *= 0.5
            if why not in notes:
                notes.append(why)
    if similarity is not None:
        try:
            s_raw, s_new = similarity(raw, y)
            if s_new < s_raw - LIMITS["similarity"]:
                a = {k: v * 0.5 for k, v in a.items()}
                y = polish(raw, sr, a)
                notes.append("sounded less like you after polishing, so it's lighter now")
                s_new = similarity(raw, y)[1]
            notes.append(f"voice match: {s_new:.2f} (before polish {s_raw:.2f})")
        except Exception as ex:  # noqa: BLE001  (the check is a bonus; never fail a song over it)
            notes.append(f"voice match check skipped ({ex.__class__.__name__})")
    return y.astype(np.float32), a, notes


# ---------------------------------------------------------------- neural dereverb (optional model)

DEREVERB_ONNX = os.path.join(os.path.dirname(os.path.abspath(__file__)), "models", "dereverb-room.fp16.onnx")


def _hann(n):
    return (0.5 - 0.5 * np.cos(2 * np.pi * np.arange(n) / n)).astype(np.float32)   # periodic, like torch


def _stft_c(x, n=2048, hop=512):
    """Centered (reflect) STFT -> [bins, frames] complex, torch.stft-style."""
    w = _hann(n)
    p = np.pad(x, n // 2, mode="reflect")
    frames = 1 + (len(p) - n) // hop
    idx = np.arange(n)[None, :] + hop * np.arange(frames)[:, None]
    return np.fft.rfft(p[idx] * w, axis=1).T


def _istft_c(S, length, n=2048, hop=512):
    w = _hann(n)
    fr = np.fft.irfft(S.T, n, axis=1).astype(np.float32) * w
    total = n + hop * (len(fr) - 1)
    out = np.zeros(total, np.float32)
    norm = np.zeros(total, np.float32)
    for i in range(len(fr)):
        out[i * hop: i * hop + n] += fr[i]
        norm[i * hop: i * hop + n] += w * w
    out = out / np.maximum(norm, 1e-8)
    return out[n // 2: n // 2 + length]


def neural_dereverb(x, sr, model=None):
    """anvuew's dereverb_room (BS-RoFormer, 29 M params, GPL-3.0 weights; outputs are yours) as ONNX:
    8.7 s pieces every 4.35 s, 0.87 s fades, ends reflected, like Music-Source-Separation-Training's
    demix. 44.1 kHz mono in and out. Returns None if the model or onnxruntime isn't installed."""
    model = model or DEREVERB_ONNX
    if not os.path.exists(model) or sr != 44100:
        return None
    try:
        import onnxruntime as ort
    except ImportError:
        return None
    sess = None
    for prov in (["CoreMLExecutionProvider", "CPUExecutionProvider"], ["CPUExecutionProvider"]):
        try:
            sess = ort.InferenceSession(model, providers=[p for p in prov if p in ort.get_available_providers()])
            break
        except Exception:  # noqa: BLE001  (CoreML can refuse some graphs: plain CPU then)
            continue
    if sess is None:
        return None
    C, step, fade = 384000, 192000, 38400
    border = C - step
    n0 = len(x)
    xp = np.pad(x.astype(np.float32), border, mode="reflect") if n0 > 2 * border else np.pad(x.astype(np.float32), border)
    win = np.ones(C, np.float32)
    win[:fade] = np.linspace(0, 1, fade)
    win[-fade:] = np.linspace(1, 0, fade)
    out = np.zeros(len(xp) + C, np.float32)
    cnt = np.zeros(len(xp) + C, np.float32)
    i = 0
    while i < len(xp):
        seg = xp[i:i + C]
        L = len(seg)
        if L < C:
            seg = np.pad(seg, (0, C - L), mode="reflect" if L > C // 2 + 1 else "constant")
        S = _stft_c(seg)
        inp = np.stack([S.real, S.imag])[None].astype(np.float32)
        o = sess.run(None, {"mix_spec": inp})[0][0]
        y = _istft_c(o[0] + 1j * o[1], C)
        w = win.copy()
        if i == 0:
            w[:fade] = 1
        if i + step >= len(xp):
            w[-fade:] = 1
        out[i:i + L] += (y * w)[:L]
        cnt[i:i + L] += w[:L]
        i += step
    out = out[: len(xp)] / np.maximum(cnt[: len(xp)], 1e-6)
    return out[border: border + n0]

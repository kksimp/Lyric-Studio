"""Writes src/safety/testdata/close.json: the app's engine/closeness.py on tunes and mixes
both sides make from the same small random generator (an LCG), so the AIL port is checked
against it.   python3 tools/parity/gen_close.py APP_CHECKOUT   (from studio/)"""
import json, os, sys, tempfile

import numpy as np

sys.path.insert(0, os.path.join(sys.argv[1], "engine"))
os.environ["LYRIC_STUDIO_HOME"] = tempfile.mkdtemp(prefix="ls-home-")
import closeness  # noqa: E402


class Lcg:
    """The generator of close_test.ail: x = (x * 1103515245 + 12345) mod 2^31."""
    def __init__(self, seed):
        self.x = seed

    def next(self):
        self.x = (self.x * 1103515245 + 12345) % 2 ** 31
        return self.x

    def int(self, lo, hi):          # lo..hi-1
        return lo + self.next() % (hi - lo)

    def unit(self):                 # 0..1
        return self.next() / 2 ** 31


def tune(seed, n):
    g, out, note = Lcg(seed), [], 62
    for _ in range(n):
        note = min(74, max(52, note + g.int(-3, 4)))
        wobble = (g.unit() - 0.5) * 0.3
        out += [note + wobble] * g.int(2, 8) + [float("nan")] * g.int(0, 3)
    return np.array(out, np.float64)


def song(seed, secs, sr=22050):
    g = Lcg(seed)
    x, t = np.zeros(sr * secs), np.arange(sr // 2) / sr
    for k in range(secs * 2):
        f = 440 * 2 ** (g.int(-12, 12) / 12)
        x[k * sr // 2:(k + 1) * sr // 2] = np.sin(2 * np.pi * f * t) + .5 * np.sin(3 * np.pi * f * t)
    return x


a, b = tune(1, 400), tune(2, 400)
seg = closeness._rescale(a[300:450] + 3, 1.06)
b2 = np.concatenate([b[:500], seg, b[500:]])
rap = np.array([60 + (Lcg(9).unit() if k % 3 else float("nan")) for k in range(2000)])
s1, s2, s3 = song(1, 50), song(2, 50), song(3, 50)
s3[22050 * 20:22050 * 35] = s1[22050 * 5:22050 * 20]
A, B, L = closeness.chroma(s1), closeness.chroma(s2), closeness.chroma(s3)
m = lambda d: {k: float(v) for k, v in d.items()}
out = {
    "tune_lens": [len(a), len(b), len(b2)],
    "ratios": closeness.tempo_ratios(106, 100),
    "melody_diff": m(closeness.melody_match(a, b)),
    "melody_copy": m(closeness.melody_match(a, b2, closeness.tempo_ratios(106, 100))),
    "melody_rap": m(closeness.melody_match(rap, rap)),
    "usable": [closeness.usable_windows(a), closeness.usable_windows(b2)],
    "chroma_rows": len(A), "chroma_10": A[10].tolist(),
    "audio_diff": m(closeness.audio_match(A, B)), "audio_lifted": m(closeness.audio_match(A, L)),
}
v, res = closeness.compare({"contour": a, "chroma": A, "bpm": 106}, [("One.mp3", {"contour": b, "chroma": B, "bpm": 100}),
                                                                       ("Two.mp3", {"contour": b2, "chroma": B, "bpm": 100})])
out["compare"] = {"verdict": v, "message": closeness.explain(v, res)}
v, res = closeness.compare({"contour": a, "chroma": A, "bpm": 106}, [("One.mp3", {"contour": b, "chroma": L, "bpm": 100})])
out["compare_clear"] = {"verdict": v, "message": closeness.explain(v, res)}
f0 = np.repeat([220, 247, 262, 294, 330, 294], 50).astype(float)
f0[::7] = 0
out["contour"] = [None if np.isnan(c) else float(c) for c in
                  closeness.contour.__wrapped__(f0) if hasattr(closeness.contour, "__wrapped__")] if False else None
hop = 0.02
midi = np.where(f0 > 0, 69 + 12 * np.log2(np.maximum(f0, 1e-6) / 440.0), np.nan)
per = max(1, int(round(1 / closeness.FPS / hop)))
k = len(midi) // per
blocks = midi[: k * per].reshape(k, per)
voiced = (~np.isnan(blocks)).sum(1)
med = np.full(k, np.nan)
ok = voiced >= max(2, per // 2)
med[ok] = np.nanmedian(blocks[ok], axis=1)
out["contour"] = [None if np.isnan(c) else float(c) for c in med]
os.makedirs("src/safety/testdata", exist_ok=True)
json.dump(out, open("src/safety/testdata/close.json", "w"), indent=1, ensure_ascii=False)
print(json.dumps({k: v for k, v in out.items() if k not in ("chroma_10", "contour")}, indent=1, ensure_ascii=False))

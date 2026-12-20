"""Checks for vocalpolish (voice copier realism + watchdog), synthetic audio, no models.
Run: .venv-llm/bin/python tests/test_polish_voice.py"""
import os, sys

import numpy as np

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
import vocalpolish as vp  # noqa: E402

results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail else ""), flush=True)


sr = 44100
rng = np.random.default_rng(2)
t = np.arange(sr * 8) / sr


def sung(hz=220.0):
    f = hz * 2 ** (0.3 * np.sin(2 * np.pi * 5 * t) / 12)
    ph = 2 * np.pi * np.cumsum(f) / sr
    x = sum(np.sin(k * ph) / k for k in range(1, 12))
    gate = ((t % 2.0) < 1.4).astype(float)                    # 1.4 s phrases, 0.6 s gaps
    gate = np.convolve(gate, np.ones(400) / 400, "same")
    return (0.2 * x * gate).astype(np.float32), gate


dry, gate = sung()
# reverb: exponential noise tail
ir = rng.standard_normal(int(0.8 * sr)) * np.exp(-6.9 * np.arange(int(0.8 * sr)) / sr / 0.8)
ir[0] = 30
wet = np.convolve(dry, ir)[: len(dry)].astype(np.float32)
wet *= np.abs(dry).max() / np.abs(wet).max()
gaps = gate < 0.01
late_gap = gaps & (((t - 1.4) % 2.0) > 0.12)     # the tail after the first 120 ms of each gap


def tail(x):
    return 20 * np.log10(np.sqrt(np.mean(x[late_gap] ** 2)) / np.sqrt(np.mean(x[~gaps] ** 2)) + 1e-12)


d = vp.dereverb(wet, sr)
check("dereverb: tails in the gaps go down", tail(d) < tail(wet) - 3.5, f"{tail(wet):.1f} -> {tail(d):.1f} dB")
check("dereverb: same length, no blow-up", len(d) == len(wet) and np.abs(d).max() < 2 * np.abs(wet).max())

# the dereverb model (if installed): much drier, dry input stays dry
if os.path.exists(vp.DEREVERB_ONNX):
    try:
        import onnxruntime  # noqa: F401
        nd = vp.neural_dereverb(wet, sr)
        check("dereverb model: much less tail", tail(nd) < tail(wet) - 15, f"{tail(wet):.1f} -> {tail(nd):.1f} dB")
        check("dereverb model: closer to the dry voice", np.corrcoef(nd, dry)[0, 1] > np.corrcoef(wet, dry)[0, 1] + 0.15)
        nd2 = vp.neural_dereverb(dry, sr)
        check("dereverb model: a dry voice stays the same", np.corrcoef(nd2, dry)[0, 1] > 0.97)
    except ImportError:
        print("SKIP dereverb model (no onnxruntime)")
else:
    print("SKIP dereverb model (not downloaded)")

# dynamics: a flat copy picks up the source's swell
src = dry * np.linspace(0.3, 1.0, len(dry)).astype(np.float32)
flat = dry.copy()
y = vp.follow_dynamics(flat, src, sr)
r = lambda x, a, b: np.sqrt(np.mean(x[int(a * sr):int(b * sr)] ** 2))
check("dynamics: follows the swell", r(y, 6, 7.4) / r(y, 0, 1.4) > 1.8, f"ratio {r(y, 6, 7.4) / r(y, 0, 1.4):.2f}")

# protect: noise bursts (consonants) in src come through
cons = dry.copy()
burst = slice(int(1.5 * sr), int(1.6 * sr))
cons[burst] = rng.standard_normal(burst.stop - burst.start).astype(np.float32) * 0.1
conv = dry.copy()
conv[burst] = 0
p = vp.protect(conv, cons, sr)
check("protect: consonant blended back in", np.sqrt(np.mean(p[burst] ** 2)) > 0.02)
check("protect: sung parts untouched", np.abs(p[int(0.3 * sr):int(1.2 * sr)] - conv[int(0.3 * sr):int(1.2 * sr)]).max() < 1e-3)

# breaths: found in a recording, then placed before phrases, quietly
rec = np.zeros(sr * 4, np.float32)
br = (rng.standard_normal(int(1.35 * sr) - int(1.0 * sr)) * 0.01).astype(np.float32)
rec[int(1.0 * sr):int(1.35 * sr)] = br
tt = np.arange(int(2.95 * sr) - int(1.45 * sr)) / sr
rec[int(1.45 * sr):int(2.95 * sr)] = 0.2 * np.sin(2 * np.pi * 150 * tt) + 0.05 * np.sin(2 * np.pi * 300 * tt)
found = vp.find_breaths(rec, sr)
check("breaths: found the breath before talking", len(found) == 1 and 0.25 < len(found[0][0]) / sr < 0.45,
      f"{[round(len(a) / sr, 2) for a, _ in found]}")
out, n = vp.add_breaths(dry, dry, sr, found)
check("breaths: added before the phrases", n >= 3, f"{n} added")
added = out - dry
lv = 20 * np.log10(np.sqrt(np.mean(added[np.abs(added) > 1e-6] ** 2)) / np.sqrt(np.mean(dry[~gaps] ** 2)))
check("breaths: quiet under the singing", -26 < lv < -12, f"{lv:.1f} dB")
check("breaths: never on top of singing", np.abs(added[gate > 0.5]).max() < 1e-6)

# polish + watchdog
x = sung(330)[0] * np.linspace(0.15, 1.0, len(t)).astype(np.float32) + (rng.standard_normal(len(t)) * 0.002).astype(np.float32)
y, a, notes = vp.watchdog(x, sr)
m0, m1 = vp.measures(x, sr), vp.measures(y, sr)
check("polish: within the watchdog's limits", m0["air_db"] - m1["air_db"] <= 4 and m0["range_db"] - m1["range_db"] <= 3
      and m1["fizz_db"] - m0["fizz_db"] <= 3, f"{m0} -> {m1}, {notes}")
y2, a2, notes2 = vp.watchdog(x, sr, amounts={"compress": 30.0, "tape": 3.0})
check("watchdog: backs off overdone settings", a2["compress"] < 30 and len(notes2) > 0, f"{a2} {notes2}")
y3, a3, notes3 = vp.watchdog(x, sr, similarity=lambda r_, n_: (0.80, 0.70))
check("watchdog: backs off when it sounds less like you", all(v <= 0.5 for v in a3.values()) and any("less like you" in s for s in notes3), str(notes3))
y4, _, notes4 = vp.watchdog(x, sr, similarity=lambda r_, n_: 1 / 0)
check("watchdog: a broken voice-match check never fails the song", len(y4) == len(x) and any("skipped" in s for s in notes4))

# de-ess: a loud S burst is turned down, the vowel isn't
s_sig = sung(220)[0].copy()
hiss = np.zeros_like(s_sig)
k = slice(int(0.5 * sr), int(0.6 * sr))
b = rng.standard_normal(k.stop - k.start)
B = np.fft.rfft(b)
f = np.fft.rfftfreq(len(b), 1 / sr)
B[(f < 5000) | (f > 8000)] = 0
hiss[k] = np.fft.irfft(B, len(b)).astype(np.float32) * 6
z = vp.deess_eq(s_sig + hiss, sr, deess=1.0, harsh=0.0)
check("de-ess: S burst turned down", np.sqrt(np.mean(z[k] ** 2)) < 0.8 * np.sqrt(np.mean((s_sig + hiss)[k] ** 2)))
v = slice(int(0.8 * sr), int(1.2 * sr))
check("de-ess: vowels left alone", abs(np.sqrt(np.mean(z[v] ** 2)) / np.sqrt(np.mean(s_sig[v] ** 2)) - 1) < 0.05)

print(f"\n{sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)

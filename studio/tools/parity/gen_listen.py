"""Writes src/listen/testdata/listen.json: the app's engine/reference.py (tempo, key, tone,
words) and numpy's FFTs on signals both sides can make from a formula, so the AIL port is
checked against them.   python3 tools/parity/gen_listen.py APP_CHECKOUT   (from studio/)"""
import json, os, sys

import numpy as np

sys.path.insert(0, os.path.join(sys.argv[1], "engine"))
import reference  # noqa: E402

SR = 22050


def song(bpm, seconds, root_hz, minor):
    """Beat clicks plus a held triad: the same formula as listen_test.ail's `song`."""
    n = int(seconds * SR)
    t = np.arange(n) / SR
    third = 1.189207115 if minor else 1.259921050
    x = 0.2 * (np.sin(2 * np.pi * root_hz * t) + np.sin(2 * np.pi * root_hz * third * t)
               + np.sin(2 * np.pi * root_hz * 1.498307077 * t))
    beat = 60.0 / bpm
    fmod = lambda a, b: a - np.floor(a / b) * b      # the same arithmetic as the AIL test
    ph = fmod(t, beat)
    x += 0.8 * np.exp(-ph / 0.01) * np.sin(2 * np.pi * 60 * ph)
    x += 0.3 * np.exp(-fmod(t + beat / 2, beat) / 0.004) * np.sin(2 * np.pi * 3000 * t)
    return x.astype(np.float64)


def ramp(n):
    k = np.arange(n)
    return np.sin(0.37 * k) + 0.5 * np.cos(0.011 * k * k) + 0.001 * k


out = {"songs": [], "fft": []}
for bpm, secs, root, minor in [(128, 30, 220.0, True), (92, 30, 261.63, False), (140, 20, 196.0, True)]:
    x = song(bpm, secs, root, minor)
    b, c = reference.tempo(x)
    k, kc = reference.key(x)
    t = reference.tone(x)
    out["songs"].append({"bpm_in": bpm, "seconds": secs, "root": root, "minor": minor, "bpm": b, "bpm_conf": c,
                         "key": k, "key_conf": kc, "tone": t, "words": reference.words_for(b, k if kc >= 0.1 else None, t)})
for n in [8, 12, 15, 64, 100, 257]:
    x = ramp(n)
    X = np.fft.rfft(x)
    out["fft"].append({"n": n, "re": X.real.tolist(), "im": X.imag.tolist(), "back": np.fft.irfft(X, n).tolist()})
out["percentile"] = [float(np.percentile([3.0, 1.0, 4.0, 1.5, 9.0, 2.6], q)) for q in (0, 10, 50, 90, 95, 100)]
out["gradient"] = np.gradient(np.array([1.0, 4.0, 9.0, 16.0, 30.0])).tolist()
out["hanning"] = np.hanning(7).tolist()
os.makedirs("src/listen/testdata", exist_ok=True)
json.dump(out, open("src/listen/testdata/listen.json", "w"), indent=1)
print(json.dumps(out["songs"], indent=1))

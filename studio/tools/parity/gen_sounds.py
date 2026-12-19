"""Writes src/sounds/testdata/sounds.json: the app's engine/sounds.py on everything that has no
noise in it (kick, 808, bass drop and impact at punch 0, the band filter, patterns without
humanize, the beat grid and the bass note), so the AIL port is checked sample for sample.
  python3 tools/parity/gen_sounds.py APP_CHECKOUT      (from studio/)"""
import json, os, sys, tempfile, wave

import numpy as np

sys.path.insert(0, os.path.join(sys.argv[1], "engine"))
import sounds  # noqa: E402

PICKS = [0, 1, 7, 100, 999, 4321, 12000, 20000]


def stats(x):
    x = np.asarray(x, float)
    return {"len": len(x), "abs": float(np.abs(x).sum()), "picks": [float(x[i]) for i in PICKS if i < len(x)]}


def clicks(n, period):
    """Integer samples both sides make: a loud low click every `period` samples, quieter noise."""
    i = np.arange(n)
    low = (np.round(12000 * np.sin(2 * np.pi * 55 * (i % period) / 48000)).astype(int) * ((i % period) < 2400))
    return (low + ((i * 37) % 101 - 50) * 20).astype("<i2")


out = {"one": {}}
for kind, kw in [("kick", dict(punch=0)), ("808", dict(punch=0)), ("bassdrop", dict(punch=0, length=1.0)),
                 ("impact", dict(punch=0, length=0.8)), ("kick", dict(punch=0, pitch=62.0, length=0.3, drive=0.7))]:
    out["one"][f"{kind} {json.dumps(kw, sort_keys=True)}"] = stats(sounds.one(kind, **kw))
x = np.sin(0.001 * np.arange(21600) ** 1.5)
out["band"] = stats(sounds._band(x, 300.0, 4000.0))
out["band_hi"] = stats(sounds._band(x, None, 900.0))
out["patterns"] = {}
for rhythm, bars, phase, swing in [("every-beat", 2, 0.0, 0.0), ("8ths", 1, 1.0, 0.3), ("half", 2, 1.5, 0.0),
                                    ("whole", 1, 2.0, 0.0), ("offbeat", 1, 0.0, 0.2), ("triplets", 1, 0.0, 0.0)]:
    y = sounds.pattern("kick", rhythm, bpm=96.0, bars=bars, swing=swing, humanize=0.0, phase_beats=phase, punch=0)
    out["patterns"][f"{rhythm} {bars} {phase} {swing}"] = stats(y)
d = tempfile.mkdtemp()
p = os.path.join(d, "clicks.wav")
period = int(48000 * 60 / 100)
pcm = clicks(48000 * 12, period)
pcm[: period // 3] = 0                                   # the grid is not at 0
with wave.open(p, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000); w.writeframes(pcm.tobytes())
ph = sounds.beat_phase(p, 100.0)
out["grid"] = {"period": period, "phase": ph, "bar": sounds.bar_phase(p, 100.0, ph),
               "snap": [sounds.snap(t, 100.0, ph, 4) for t in (0.0, 1.234, 5.5, 9.99)],
               "bass": sounds.bass_note(p, 1.8)}
os.makedirs("src/sounds/testdata", exist_ok=True)
json.dump(out, open("src/sounds/testdata/sounds.json", "w"), indent=1)
print(json.dumps(out["grid"]), {k: v["len"] for k, v in out["one"].items()})

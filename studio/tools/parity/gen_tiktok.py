"""Writes src/release/testdata/tiktok.json: the app's engine/tiktok.py hook picking and word
nudging on the made-up take of gen_release.py, so the AIL port is checked against it.
  python3 tools/parity/gen_tiktok.py APP_CHECKOUT      (from studio/, after gen_release.py)"""
import json, os, sys, tempfile, wave

import numpy as np

sys.path.insert(0, os.path.join(sys.argv[1], "engine"))
import tiktok  # noqa: E402

D = "src/release/testdata"
timing = json.load(open(os.path.join(D, "take.words.json")))
sr = 22050
n = sr * 30
i = np.arange(n)
loud = 0.1 + 0.4 * ((i // sr) % 13 == 11)              # louder in second 11 (the chorus)
mono = (loud * np.sin(0.05 * i)).astype(float)
audio = np.stack([mono, mono], 1)
blocks = tiktok.candidates(timing, os.path.join(D, "take.lyric"), audio, sr)
out = {"blocks": [{k: (v if k != "breaks" else [list(x) for x in v]) for k, v in b.items()} for b in blocks]}
total = n / sr
out["pick_grid"] = tiktok.pick(blocks, 3, 4.0, 12.0, total, (0.5, 0.13))
out["pick_plain"] = tiktok.pick(blocks, 2, 4.0, 12.0, total, None)
out["starts"] = [tiktok._section_start(w, (0.5, 0.13)) for w in (1.0, 1.21, 3.4, 11.07)]
# a vocal with sharp attacks near some words
v = np.zeros(sr * 25, "<i2")
for at in (1.03, 3.46, 11.06, 12.17):
    k = int(at * sr)
    v[k:k + 3000] = (8000 * np.sin(0.3 * np.arange(3000))).astype("<i2")
d = tempfile.mkdtemp()
p = os.path.join(d, "v.wav")
with wave.open(p, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr); w.writeframes(v.tobytes())
words = [dict(w) for w in timing["words"]]
out["refined"] = [w["start"] for w in tiktok.refine_starts(words, p)]
json.dump(out, open(os.path.join(D, "tiktok.json"), "w"), indent=1)
print(json.dumps({k: out[k] for k in ("pick_grid", "pick_plain", "starts", "refined")}, indent=1))

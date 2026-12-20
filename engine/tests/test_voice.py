"""Voice copier checks without the model (synthetic talking). Run: .venv-llm/bin/python tests/test_voice.py"""
import json, os, sys, tempfile, wave

import numpy as np

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
import voice  # noqa: E402

results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail else ""), flush=True)


sr = 48000
rng = np.random.default_rng(1)


def talk(seconds, hz=120.0, level=0.3, noise=0.0005):
    """Voice-like: harmonics with wandering pitch, in syllables with short pauses, plus room noise."""
    t = np.arange(int(seconds * sr)) / sr
    f = hz * 2 ** (np.sin(2 * np.pi * 0.7 * t) * 4 / 12)
    ph = 2 * np.pi * np.cumsum(f) / sr
    x = sum(np.sin(k * ph) / k for k in range(1, 8))
    syll = (np.sin(2 * np.pi * 3 * t) > -0.3).astype(float)
    words = (np.sin(2 * np.pi * 0.4 * t) > -0.6).astype(float)
    x = x * syll * words * level / 1.5
    return (x + rng.standard_normal(len(t)) * noise).astype(np.float32)


def write(path, x):
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr)
        w.writeframes((np.clip(x, -1, 1) * 32767).astype("<i2").tobytes())


q = voice.clip_quality(talk(5))
check("clean take: no clipping, quiet room", q["clipped"] == 0 and q["snr_db"] > 40, json.dumps({k: round(v, 3) for k, v in q.items()}))
q = voice.clip_quality(np.clip(talk(5, level=3), -1, 1))
check("too loud take counts as clipped", q["clipped"] > 0.0005, f"{q['clipped']:.4f}")
q = voice.clip_quality(talk(5, noise=0.05))
check("noisy room take is noisy", q["snr_db"] < 25, f"snr {q['snr_db']:.1f} dB")

d = tempfile.mkdtemp()
os.makedirs(os.path.join(d, "clips"))
for k in range(6):
    write(os.path.join(d, "clips", f"{k + 1:03d}.wav"), talk(5, hz=110 + 10 * k))
write(os.path.join(d, "clips", "007.wav"), np.clip(talk(5, level=3), -1, 1))   # distorted
write(os.path.join(d, "clips", "008.wav"), talk(5, noise=0.05))                 # noisy
info = voice.prepare(d)
check("prepare writes a ~10 s reference", 9 <= info["ref_seconds"] <= 10.01, json.dumps(info))
check("prepare leaves out distorted and noisy parts",
      any("distorted" in n for n in info["notes"]) and any("noise" in n for n in info["notes"]), str(info["notes"]))
check("speaking pitch near the voice", 100 < info["speaking_hz"] < 180, str(info["speaking_hz"]))
x = voice._read(os.path.join(d, "ref.wav"))
X = np.abs(np.fft.rfft(x)); f = np.fft.rfftfreq(len(x), 1 / voice.SR)
check("reference has no rumble under 40 Hz", X[f < 40].max() < 1e-3 * X.max())

check("auto pitch: high singer, low talker -> octave down", voice.pick_shift(440, 110) == -12)
check("auto pitch: normal male singer -> same notes", voice.pick_shift(230, 115) == 0)
check("auto pitch: low singer, high talker -> octave up", voice.pick_shift(150, 210) == 12)
check("auto pitch: unknown -> same notes", voice.pick_shift(None, 110) == 0)

# preview picks the stretch with the most singing
v = np.zeros(voice.SR * 60, np.float32)
v[30 * voice.SR:50 * voice.SR] = talk(20)[: 20 * voice.SR] if voice.SR == sr else 0.3 * np.sin(np.arange(20 * voice.SR) / 20)
v[2 * voice.SR:4 * voice.SR] = 0.2 * np.sin(np.arange(2 * voice.SR) / 20)
pieces = voice._chunks(v, voice.SR)
i, j = voice._busiest(pieces, v, voice.SR)
a, b = pieces[i][0] / voice.SR, pieces[j - 1][1] / voice.SR
check("preview lands on the busy singing", a <= 32 and b >= 45 and b - a <= 24.01, f"{a:.1f}-{b:.1f} s of {len(pieces)} pieces")

# convert end to end with a stand-in voice model (copies each piece): preview length + auto pitch
import align, guard, shutil  # noqa: E402
fake = tempfile.mkdtemp()
open(os.path.join(fake, "vc_run.py"), "w").write(
    "import json, os, shutil, sys\n"
    "j = json.load(open(sys.argv[1]))\n"
    "for k, (src, out) in enumerate(j['chunks']):\n"
    "    os.makedirs(out, exist_ok=True); shutil.copy(src, os.path.join(out, 'o.wav'))\n"
    "    print(json.dumps({'event': 'chunk', 'done': k + 1, 'of': len(j['chunks'])}), flush=True)\n")
song = os.path.join(fake, "take.wav")
voc = np.zeros(sr * 60, np.float32)
voc[30 * sr:50 * sr] = talk(20, hz=440)
write(song, voc)
align.separate = lambda src, out: {"vocals": song}
import vocalpolish  # noqa: E402
vocalpolish.DEREVERB_ONNX = "/nonexistent"     # the DSP fallback here (the model has its own test)
voice.HERE, voice.VC_PY = fake, sys.executable
guard_fp = guard.footprint
guard.footprint = lambda pid: 0
outd = os.path.join(fake, "out")
r = voice.convert(song, d, outd, "preview", shift="auto", preview=True)
n = len(voice._read(r["wav"])) / voice.SR
check("preview: a short clip of the busy part", 10 < n <= 24.5 and 25 <= r["start"] <= 32, f"{n:.1f} s from {r['start']} s")
check("preview: high singer moved an octave down for this voice", r["shift"] == -12, str(r["shift"]))
check("preview: no take files made", not os.path.exists(os.path.join(outd, "preview.mp3")))
r = voice.convert(song, d, outd, "full", shift="0")
check("full: whole song, same notes when asked", abs(len(voice._read(r["wav"])) / voice.SR - 60) < 0.1 and r["shift"] == 0)

# training: clean short pieces in, a model out, and convert then uses it
ds = voice.training_set(d, os.path.join(fake, "td"))
lens = [len(voice._read(os.path.join(fake, "td", f))) / voice.SR for f in os.listdir(os.path.join(fake, "td"))]
check("training set: equal short pieces", ds["pieces"] >= 3 and max(lens) <= 6.01 and min(lens) >= 5.99, json.dumps(ds))
long = np.concatenate([talk(8, hz=120), np.zeros(sr), talk(8, hz=125), np.zeros(sr), talk(8, hz=118)])
write(os.path.join(d, "clips", "009.wav"), long)
ds2 = voice.training_set(d, os.path.join(fake, "td2"))
lens = [len(voice._read(os.path.join(fake, "td2", f))) / voice.SR for f in os.listdir(os.path.join(fake, "td2"))]
check("training set: a long take is cut into the same pieces", max(lens) <= 6.01 and min(lens) >= 5.99 and ds2["seconds"] > ds["seconds"] + 15, json.dumps(ds2))
open(os.path.join(fake, "vc_train.py"), "w").write(
    "import json, os, sys\n"
    "j = json.load(open(sys.argv[1]))\n"
    "assert len(os.listdir(j['data'])) > 3\n"
    "for s in range(10, j['steps'] + 1, 10): print(f'epoch 0, step {s}, loss: 0.5', flush=True)\n"
    "os.makedirs(j['out'], exist_ok=True)\n"
    "open(os.path.join(j['out'], 'ft_model.pth'), 'wb').write(b'x' * 1000)\n"
    "open(os.path.join(j['out'], 'config.yml'), 'w').write('a: 1')\n")
r = voice.train(d, steps=50)
check("train: model saved, training data cleaned up", os.path.exists(os.path.join(d, "model", "ft_model.pth"))
      and not os.path.exists(os.path.join(d, "train-data")) and not os.path.exists(os.path.join(d, "model-new")), json.dumps(r))
check("train: voice.json remembers it", json.load(open(os.path.join(d, "voice.json")))["trained"]["steps"] == 50)
voice.prepare(d)
check("making the voice again keeps the training record", json.load(open(os.path.join(d, "voice.json"))).get("trained", {}).get("steps") == 50)
open(os.path.join(fake, "vc_run.py"), "a").write("json.dump(j, open(os.path.join(os.path.dirname(sys.argv[1]), '..', 'lastjob.json'), 'w'))\n")
r = voice.convert(song, d, outd, "preview", shift="0", preview=True)
job = json.load(open(os.path.join(outd, "lastjob.json")))
check("convert uses the trained voice", r["trained"] and job["checkpoint"].endswith("ft_model.pth") and job["config"].endswith("config.yml"))
r = voice.convert(song, d, outd, "preview", shift="0", preview=True, model="base")
job = json.load(open(os.path.join(outd, "lastjob.json")))
check("convert --model base skips it", not r["trained"] and job["checkpoint"] is None)

print(f"\n{sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)

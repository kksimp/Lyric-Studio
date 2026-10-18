"""End-to-end checks for the instant (no-AI) features, measured on real audio.

Run:  .venv-llm/bin/python tests/test_features.py  [take.wav]
Needs a take with word timing + stems (defaults to the Von test Final take).
Each check composes one layer through engine.py and measures the result.
"""
import json, os, subprocess, sys, tempfile, wave

import numpy as np

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PY = os.path.join(HERE, ".venv-llm", "bin", "python")
R = os.path.expanduser("~/Music/Lyric Studio/Renders/von test/")
TAKE = sys.argv[1] if len(sys.argv) > 1 else R + "Final 2026-10-17 20.15.00.wav"
TIMING = TAKE[:-4] + ".words.json"
WORK = tempfile.mkdtemp(prefix="feature-tests-")
FFMPEG = "/opt/homebrew/bin/ffmpeg"


def read(p):
    with wave.open(p) as w:
        sw = w.getsampwidth()
        a = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2" if sw == 2 else "<i4").astype(np.float32)
        return a.reshape(-1, w.getnchannels()) / (32768 if sw == 2 else 2 ** 31), w.getframerate()


def db(x):
    return 20 * np.log10(np.sqrt(np.mean(np.square(x))) + 1e-12)


def band(x, sr, lo, hi):
    m = x.mean(1) if x.ndim == 2 else x
    X = np.fft.rfft(m)
    f = np.fft.rfftfreq(len(m), 1 / sr)
    return np.fft.irfft(X * ((f >= lo) & (f < hi)), n=len(m))


def compose(vocal_fx=(), song_fx=(), name="mix"):
    spec = {"take": TAKE, "timing": TIMING, "words": [], "sounds": [],
            "vocal_fx": list(vocal_fx), "song_fx": list(song_fx), "stems_dir": os.path.join(os.path.dirname(TAKE), ".stems")}
    sp = os.path.join(WORK, name + ".json")
    json.dump(spec, open(sp, "w"))
    out = os.path.join(WORK, name + ".wav")
    r = subprocess.run([PY, os.path.join(HERE, "engine.py"), "compose", sp, "--out", out], capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
    return read(out)[0]


ORIG = os.path.join(WORK, "orig48.wav")
subprocess.run([FFMPEG, "-y", "-loglevel", "error", "-i", TAKE, "-ar", "48000", "-ac", "2", ORIG], check=True)
O, SR = read(ORIG)
T = json.load(open(TIMING))
VOC48 = os.path.join(WORK, "voc48.wav")
subprocess.run([FFMPEG, "-y", "-loglevel", "error", "-i", T["stems"]["vocals"], "-ar", "48000", "-ac", "2", VOC48], check=True)
VOC, _ = read(VOC48)
VOC = np.vstack([VOC, np.zeros((max(0, len(O) - len(VOC)), 2), np.float32)])[: len(O)]
BEAT = O - VOC  # the beat, as the engine sees it


def seg(x, a, b, sr=SR):
    return x[int(a * sr):int(b * sr)]


results = []


def check(name, ok, detail):
    results.append((name, ok, detail))
    print(("PASS " if ok else "FAIL ") + name + "  " + detail, flush=True)


def untouched(mix, a, b, margin=0.5):
    """Outside [a - margin, b + margin] the mix must be unchanged."""
    out = np.concatenate([seg(mix - O, 0, max(0, a - margin)), seg(mix - O, b + margin, len(O) / SR)])
    return db(out) < -70, f"outside the range {db(out):.0f} dB"


# 1. beat drop-out: beat gone, vocal kept
m = compose(song_fx=[{"kind": "beat_mute", "start": 70.0, "end": 76.0}], name="mute")
# kick/808/sub range; above ~90 Hz is the singer's own voice, which should stay
low_drop = db(band(seg(O, 71, 75), SR, 30, 80)) - db(band(seg(m, 71, 75), SR, 30, 80))
voc_keep = abs(db(band(seg(m, 71, 75), SR, 300, 3000)) - db(band(seg(O, 71, 75), SR, 300, 3000)))
check("beat drop-out removes the beat", low_drop > 15, f"low end down {low_drop:.1f} dB")
check("beat drop-out keeps the vocal", voc_keep < 6, f"vocal band changed {voc_keep:.1f} dB")
ok, d = untouched(m, 70, 76)
check("beat drop-out leaves the rest alone", ok, d)

# 2. filter build: muffled at the start, open at the end
m = compose(song_fx=[{"kind": "filter_sweep", "start": 60.0, "end": 76.0, "from_hz": 300, "to_hz": 18000}], name="sweep")
# measured on the beat alone (the vocal isn't filtered, and its sibilance would mask the change)
early = db(band(seg(BEAT, 60.5, 63), SR, 4000, 12000)) - db(band(seg(m - VOC, 60.5, 63), SR, 4000, 12000))
late = abs(db(band(seg(BEAT, 74, 75.5), SR, 4000, 12000)) - db(band(seg(m - VOC, 74, 75.5), SR, 4000, 12000)))
check("filter build: highs cut at the start", early > 6, f"highs down {early:.1f} dB")
check("filter build: open by the end", late < 3, f"highs differ {late:.1f} dB")
ok, d = untouched(m, 60, 76)
check("filter build leaves the rest alone", ok, d)

# 3. tape stop: ends in silence
m = compose(song_fx=[{"kind": "tape_stop", "start": 98.0, "end": 100.0}], name="tape")
tail = db(seg(m, 99.9, 99.99))
check("tape stop winds down to silence", tail < -40, f"last 90 ms {tail:.0f} dB")
check("tape stop changes the range", db(seg(m - O, 98.3, 99.5)) > -30, f"difference {db(seg(m - O, 98.3, 99.5)):.0f} dB")
ok, d = untouched(m, 98, 100)
check("tape stop leaves the rest alone", ok, d)

# 4. fades
m = compose(song_fx=[{"kind": "fade_in", "start": 0.0, "end": 4.0}, {"kind": "fade_out", "start": 185.0, "end": len(O) / SR}], name="fades")
check("fade in starts silent", db(seg(m, 0, 0.3)) < -40, f"first 300 ms {db(seg(m, 0, 0.3)):.0f} dB")
check("fade out ends silent", db(seg(m, len(O) / SR - 0.3, len(O) / SR)) < -40,
      f"last 300 ms {db(seg(m, len(O) / SR - 0.3, len(O) / SR)):.0f} dB")
check("fades leave the middle alone", db(seg(m - O, 10, 180)) < -70, f"middle {db(seg(m - O, 10, 180)):.0f} dB")

# 5. radio voice: lows and highs of the vocal cut in the range
m = compose(vocal_fx=[{"kind": "radio", "start": 30.0, "end": 36.0}], name="radio")
# measured on the vocal alone (the beat's bass would mask it)
lows = db(band(seg(VOC, 31, 35), SR, 100, 250)) - db(band(seg(m - BEAT, 31, 35), SR, 100, 250))
check("radio voice thins the vocal", lows > 2, f"100-250 Hz down {lows:.1f} dB")
ok, d = untouched(m, 30, 36)
check("radio voice leaves the rest alone", ok, d)

# 6. vocal volume +6 dB
m = compose(vocal_fx=[{"kind": "vocal_gain", "start": 40.0, "end": 46.0, "gain_db": 6.0}], name="gain")
v_up = db(band(seg(m, 41, 45), SR, 300, 3000)) - db(band(seg(O, 41, 45), SR, 300, 3000))
check("vocal volume up", 3 < v_up < 8, f"vocal band +{v_up:.1f} dB")
ok, d = untouched(m, 40, 46)
check("vocal volume leaves the rest alone", ok, d)

# 7. echo delay: first repeat lands exactly delay_ms (or the tempo-synced note) after a click
sys.path.insert(0, HERE)
import vocalfx  # noqa: E402
click = np.zeros((int(0.05 * SR), 2), np.float32)
click[0] = 1.0
for ms in (180, 300):
    w = vocalfx.echo(click, SR, delay_ms=ms, feedback=0.5)
    first = int(np.argmax(np.abs(w).max(1) > 0.1)) / SR * 1000
    check(f"echo repeats every {ms} ms", abs(first - ms) < 1.5, f"first repeat at {first:.1f} ms")
w = vocalfx.echo(click, SR, bpm=81, note="dotted-8th", feedback=0.5)
first = int(np.argmax(np.abs(w).max(1) > 0.1)) / SR * 1000
check("echo dotted-8th at 81 BPM", abs(first - 60000 / 81 * 0.75) < 1.5, f"first repeat at {first:.1f} ms (expect {60000 / 81 * 0.75:.1f})")
m = compose(vocal_fx=[{"kind": "echo", "start": 23.0, "end": 23.4, "amount": -8, "delay_ms": 180, "feedback": 0.5}], name="echo")
check("echo on a word is added after it", db(seg(m - O, 23.2, 25.0)) > -45, f"echo tail {db(seg(m - O, 23.2, 25.0)):.0f} dB")
ok, d = untouched(m, 23.0, 26.5)
check("echo leaves the rest alone", ok, d)

# 8. export for streaming: -14 LUFS
out = os.path.join(WORK, "master.mp3")
r = subprocess.run([PY, os.path.join(HERE, "engine.py"), "master", TAKE, "--out", out], capture_output=True, text=True)
res = json.loads(r.stdout.strip().splitlines()[-1]) if r.returncode == 0 else {}
check("export for streaming hits -14 LUFS", res.get("lufs_after") is not None and abs(res["lufs_after"] + 14) < 1.0,
      f"before {res.get('lufs_before')}, after {res.get('lufs_after')} LUFS")

failed = [r for r in results if not r[1]]
print(f"\n{len(results) - len(failed)}/{len(results)} passed")
sys.exit(1 if failed else 0)

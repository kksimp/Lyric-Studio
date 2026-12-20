"""Runs compose and bake in the Python engine and in `studio engine` on the same synthetic take
and compares their events and takes (to 1 LSB: the engine mixes in float32, AIL in float64).
Usage: compose_e2e.py WORK STUDIO (WORK holds the engine checked out from .engine-version)."""
import json, os, shutil, stat, subprocess, sys, time, wave
import numpy as np

work, studio = sys.argv[1], sys.argv[2]
eng = os.path.join(work, "engine")
SR = 44100


def write(path, x, sr=SR):
    x = np.atleast_2d(x.T).T if x.ndim == 1 else x
    if x.shape[1] == 1:
        x = np.repeat(x, 2, 1)
    with wave.open(path, "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(sr)
        w.writeframes((np.clip(x, -1, 1) * 32767).round().astype("<i2").tobytes())


def pcm(path):
    with wave.open(path) as w:
        return np.frombuffer(w.readframes(w.getnframes()), "<i2").astype(int), w.getframerate()


def script(path, body):
    with open(path, "w") as f:
        f.write("#!/usr/bin/env python3\n" + body)
    os.chmod(path, os.stat(path).st_mode | stat.S_IEXEC)


# --- stand-ins: the engine's Python is this python3; Demucs copies the vocal; ace-synth halves the window
bin_ = os.path.join(eng, ".venv-llm", "bin")
os.makedirs(bin_, exist_ok=True)
os.symlink(sys.executable, os.path.join(bin_, "python"))
script(os.path.join(bin_, "demucs-mlx"), f"""import os, shutil, sys
a = sys.argv; out, take = a[a.index("-o") + 1], a[-1]
d = os.path.join(out, os.path.splitext(os.path.basename(take))[0]); os.makedirs(d)
for s in ("vocals", "drums", "bass", "other"):
    shutil.copy({os.path.join(work, "vocal.wav")!r} if s == "vocals" else {os.path.join(work, "silence.wav")!r}, os.path.join(d, s + ".wav"))
""")
weights = os.path.join(work, "htdemucs.safetensors")
open(weights, "wb").write(b"stand-in")
acebin = os.path.join(eng, "acestep.cpp", "build")
os.makedirs(acebin, exist_ok=True)
script(os.path.join(acebin, "ace-synth"), """import json, os, sys, wave
import numpy as np
a = sys.argv; req = a[a.index("--request") + 1]; src = a[a.index("--src-audio") + 1]
print("[Store] Load DiT", flush=True)
print("[VAE] Tiled decode: 2 tiles", flush=True)
with wave.open(src) as w:
    x = np.frombuffer(w.readframes(w.getnframes()), "<i2")
n = -(-len(x) // 2 // 1920) * 1920 * 2          # whole 40 ms frames, as the model returns
y = np.zeros(n, "<i2"); y[:len(x)] = x // 2
with wave.open(req[:-5] + "0.wav", "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000); w.writeframes(y.tobytes())
""")
# the AIL side runs ace-synth as `ail-llm ace-synth ...`: the same stand-in behind it
ail_llm = os.path.join(work, "ail-llm")
script(ail_llm, f"""import os, shutil, sys
a = sys.argv
if a[1] == "demucs":
    d = a[a.index("-o") + 1]; os.makedirs(d, exist_ok=True)
    for s in ("vocals", "drums", "bass", "other"):
        shutil.copy({os.path.join(work, "vocal.wav")!r} if s == "vocals" else {os.path.join(work, "silence.wav")!r}, os.path.join(d, s + ".wav"))
    sys.exit(0)
assert a[1] == "ace-synth", a
os.execv({os.path.join(acebin, "ace-synth")!r}, [{os.path.join(acebin, "ace-synth")!r}] + sys.argv[2:])
""")

# --- the take: kicks at 120 bpm (grid 0.13 s late), a sung line, and a harmony stem
t = np.arange(16 * SR) / SR
beat = np.zeros_like(t)
for k in np.arange(0.13, 16, 0.5):
    i = int(k * SR); n = int(0.15 * SR)
    beat[i:i + n] += 0.5 * np.sin(2 * np.pi * 55 * t[:n]) * np.exp(-t[:n] * 25)
vocal = np.zeros_like(t)
words = []
for k, s in enumerate(np.arange(2.0, 14.0, 0.6)):
    e = s + 0.4
    i, j = int(s * SR), int(e * SR)
    f = 220 * (1 + 0.1 * (k % 4))
    vocal[i:j] = 0.3 * np.sin(2 * np.pi * f * t[: j - i]) * np.hanning(j - i)
    words.append({"line": k // 4, "index": k % 4, "word": f"w{k}", "start": round(s, 3), "end": round(e, 3)})
words.insert(5, {"line": 1, "index": -1, "word": "yeah", "start": 4.9, "end": 5.0, "adlib": True})
take = os.path.join(work, "take.wav")
write(os.path.join(work, "silence.wav"), np.zeros((len(t), 2)))
write(os.path.join(work, "vocal.wav"), np.stack([vocal, vocal * 0.9], 1))
write(take, np.stack([beat + vocal, beat + vocal * 0.9], 1))
write(os.path.join(work, "harmony.wav"), np.stack([vocal * 0.5, vocal * 0.5], 1)[: 6 * SR])
stems = os.path.join(work, ".stems", "take")
os.makedirs(stems)
time.sleep(0.01)
for s in ("vocals", "drums", "bass", "other"):
    shutil.copy(os.path.join(work, "vocal.wav" if s == "vocals" else "silence.wav"), os.path.join(stems, s + ".wav"))
json.dump({"bpm": 120, "keyscale": "A minor", "caption": "dark trap", "duration": 16}, open(os.path.join(work, "take.plan.json"), "w"))
timing = os.path.join(work, "take.words.json")
json.dump({"take": take, "stems": {"vocals": os.path.join(stems, "vocals.wav")}, "words": words}, open(timing, "w"))

H = os.path.join(work, "harmony.wav")
CASES = {
    # sounds without noise (punch 0: the click is noise) match the engine sample for sample
    "sounds": {"take": take, "sounds": [
        {"kind": "kick", "at": 3.0, "gain": -9, "punch": 0},
        {"kind": "808", "at": 11.0, "drop": 3.0, "length": 0.8, "gain": -15, "punch": 0, "span": 0.6, "fade_out": 0.2}]},
    # sounds built on noise, and patterns (humanized with random numbers): synth draws its own
    # random streams, so these are compared by loudness
    "noisy": {"take": take, "sounds": [
        {"kind": "kick", "rhythm": "half", "at": 4.0, "bpm": 120, "bars": 2, "pitch": 60, "gain": -12, "span": 3.0, "fade_out": 0.5},
        {"kind": "riser", "at": 8.0, "span": 2.0, "fade_in": 0.5, "fade_out": 0.3},
        {"kind": "hihat", "rhythm": "offbeat", "at": 4.0, "bpm": 120, "bars": 2, "pitch": 9000, "gain": -9}]},
    # hot enough for the limiter, which differs on purpose (no release ripple, the first 5 ms limited)
    "hot": {"take": take, "sounds": [{"kind": "808", "at": 11.0, "drop": 3.0, "length": 0.8, "gain": 3}]},
    "vocal": {"take": take, "timing": timing, "vocal_fx": [
        {"kind": "reverb", "ranges": [[3.2, 3.6], [5.6, 6.0]]},
        {"kind": "echo", "start": 6.0, "end": 8.0, "note": "1/8"},
        {"kind": "stem", "path": H, "offset": 2.0, "amount": -6.0},
        {"kind": "double", "ranges": [[9.2, 9.6, None]]}]},
    "v1": {"take": take, "timing": timing, "vocal_fx": [{"kind": "reverb", "ranges": [[3.2, 3.6], [5.6, 6.0]]}]},
    "v2": {"take": take, "timing": timing, "vocal_fx": [{"kind": "echo", "start": 6.0, "end": 8.0, "note": "1/8"}]},
    "v3": {"take": take, "timing": timing, "vocal_fx": [{"kind": "stem", "path": H, "offset": 2.0, "amount": -6.0}]},
    "v4": {"take": take, "timing": timing, "vocal_fx": [{"kind": "double", "ranges": [[9.2, 9.6, None]]}]},
    "song": {"take": take, "song_fx": [
        {"kind": "beat_pump", "start": 2.0, "end": 10.0},
        {"kind": "filter_sweep", "start": 10.0, "end": 12.0},
        {"kind": "fade_out", "start": 13.0, "end": 16.0}]},
    "words": {"take": take, "timing": timing, "words": [{"i": 3, "start": 3.85, "end": 4.4}],
              "vocal_fx": [{"kind": "radio", "start": 3.0, "end": 5.0}]},
    "split": {"take": take, "stems_dir": "STEMS", "vocal_fx": [{"kind": "vocal_gain", "start": 2.0, "end": 4.0, "gain_db": 4}],
              "song_fx": [{"kind": "beat_mute", "start": 6.0, "end": 8.0}]},
}


def run(cmd, cwd):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, env=dict(os.environ, LYRIC_STUDIO_ENGINE=eng, AIL_LLM=ail_llm, AIL_LLM_DEMUCS=weights))
    events = [json.loads(l) for l in r.stdout.splitlines() if l.startswith("{")]
    return r.returncode, events, r.stderr


def norm(events):
    out = []
    for e in events:
        e = dict(e)
        for k in ("seconds", "peak_gb"):
            e.pop(k, None)
        for k in ("wav", "mp3"):
            if k in e:
                e[k] = os.path.basename(e[k])
        out.append(e)
    return out


KEEP = os.environ.get("E2E_KEEP")
LOUD = {"hot", "noisy", "vocal", "v1"}
# cases with a word edit: seconds of the mix that the stretched word covers (3.85-4.4 s, with its splice fades)
STRETCHED = {"words": (3.80, 4.45)}
failed = 0
only = os.environ.get("E2E_ONLY", "").split(",")
for name, spec in list(CASES.items()) + [("bake", "bake")]:
    if only != [""] and name not in only:
        continue
    takes = {}
    evs = {}
    secs = {}
    for side in ("py", "ail"):
        d = os.path.join(work, f"{name}-{side}")
        os.makedirs(d)
        sp = CASES["sounds"] if spec == "bake" else spec
        if name == "bake":
            sp = dict(sp, sounds=sp["sounds"][:2], plan=os.path.join(work, "take.plan.json"), describe="a kick")
        sp = json.loads(json.dumps(sp).replace('"STEMS"', json.dumps(os.path.join(d, "stems"))))
        spec_path = os.path.join(d, "spec.json")
        json.dump(sp, open(spec_path, "w"))
        if name == "bake":
            args = ["bake", spec_path, "--name", "Baked", "--out", d, "--quality", "fast", "--style", "dark trap"]
            out = os.path.join(d, "Baked.wav")
        else:
            out = os.path.join(d, "out.wav")
            args = ["compose", spec_path, "--out", out]
        cmd = [sys.executable, os.path.join(eng, "engine.py")] + args if side == "py" else [studio, "engine"] + args
        t0 = time.time()
        rc, ev, err = run(cmd, d)
        secs[side] = time.time() - t0
        if os.environ.get("E2E_ERR") and side == "ail":
            print(err)
        if rc != 0:
            print(f"{name} ({side}) failed: {ev[-1:] or err[-600:]}")
        evs[side] = norm(ev)
        takes[side] = pcm(out) if os.path.exists(out) else (np.zeros(0, int), 0)
    if KEEP:
        for side in ("py", "ail"):
            if len(takes[side][0]):
                np.save(os.path.join(KEEP, f"{name}-{side}.npy"), takes[side][0])
    (a, ra), (b, rb) = takes["py"], takes["ail"]
    diff = int(np.abs(a - b).max()) if len(a) == len(b) and len(a) else -1
    if name in STRETCHED and diff >= 0:
        # the edited word is time-stretched by afile's WSOLA, not ffmpeg's atempo: that word by loudness
        # (and by ear on the Mac), every other sample as tightly as the rest
        s0, s1 = (int(t * ra) * 2 for t in STRETCHED[name])
        rest = np.concatenate([np.abs(a - b)[:s0], np.abs(a - b)[s1:]])
        wa, wb = a[s0:s1].astype(float), b[s0:s1].astype(float)
        db = 20 * np.log10(np.sqrt(np.mean(wb ** 2)) / np.sqrt(np.mean(wa ** 2)))
        ok = evs["py"] == evs["ail"] and ra == rb and int(rest.max()) <= 4 and abs(db) <= 1.0
        how = f"max sample difference {int(rest.max())} outside the stretched word, word loudness {db:+.2f} dB"
    elif name in LOUD:
        # noise-built effects and the limiter differ on purpose: compare loudness, and AIL must not clip
        db = 20 * np.log10(np.sqrt(np.mean(b.astype(float) ** 2)) / np.sqrt(np.mean(a.astype(float) ** 2))) if diff >= 0 else 99.0
        ok = evs["py"] == evs["ail"] and ra == rb and abs(db) <= 0.5 and np.abs(b).max() < 32767
        how = f"loudness {db:+.2f} dB, peaks {np.abs(a).max()} / {np.abs(b).max()}"
    else:
        # the engine writes every 16-bit pass times 32767 (moving loud samples a step each time), AIL times 32768
        ok = evs["py"] == evs["ail"] and ra == rb and 0 <= diff <= 4
        how = f"max sample difference {diff}"
    failed += not ok
    print(f"{name}: {'match' if ok else 'DIFFERENT'} ({how}, {len(a) // 2} frames; "
          f"Python {secs['py']:.2f} s, AIL {secs['ail']:.2f} s)")
    if evs["py"] != evs["ail"]:
        print("  python:", evs["py"])
        print("  ail:   ", evs["ail"])
print("all match" if not failed else f"{failed} differ")
sys.exit(1 if failed else 0)

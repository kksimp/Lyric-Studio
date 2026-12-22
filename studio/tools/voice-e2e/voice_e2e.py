#!/usr/bin/env python3
"""Runs the voice copier and line re-sing through the Python engine and through studio with the
same stand-in models, and compares what they print and write. See run.sh."""
import json, os, shutil, stat, struct, subprocess, sys, wave

import numpy as np

WORK, STUDIO = sys.argv[1:3]
ENG = os.path.join(WORK, "engine")
STUBS = os.path.join(WORK, "stubs")
DATA = os.path.join(WORK, "data")
FAILS = []


def check(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        FAILS.append(what)


# ---------------------------------------------------------------- stand-in models

WAVIO = r'''
import numpy as np, struct, wave
def read(p):
    b = open(p, "rb").read()
    pos, fmt, ch, sr, bits = 12, 0, 0, 0, 0
    while pos + 8 <= len(b):
        cid, size = b[pos:pos + 4], struct.unpack("<I", b[pos + 4:pos + 8])[0]
        body = pos + 8
        if cid == b"fmt ":
            fmt, ch, sr = struct.unpack("<HHI", b[body:body + 8])
            bits = struct.unpack("<H", b[body + 14:body + 16])[0]
        elif cid == b"data":
            d = b[body:body + size]
            x = np.frombuffer(d, "<f4").astype(np.float64) if fmt == 3 else \
                np.frombuffer(d, "<i2") / 32768.0 if bits == 16 else np.frombuffer(d, "<i4") / 2147483648.0
            return x.reshape(-1, ch), sr
        pos = body + size + size % 2
def write16(p, x, sr):
    x = x[:, None] if x.ndim == 1 else x
    with wave.open(p, "wb") as w:
        w.setnchannels(x.shape[1]); w.setsampwidth(2); w.setframerate(sr)
        w.writeframes((np.clip(x, -1, 1) * 32767).round().astype("<i2").tobytes())
def writef32(p, x, sr):
    x = x[:, None] if x.ndim == 1 else x
    n, ch = x.shape; d = x.astype("<f4").tobytes()
    h = b"RIFF" + struct.pack("<I", 36 + len(d)) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 3, ch, sr, sr * ch * 4, ch * 4, 32)
    open(p, "wb").write(h + b"data" + struct.pack("<I", len(d)) + d)
'''

HEAR = r'''
import os, numpy as np, wavio
WORDS = "i keep on running through the night".split()
def words(p, offset=0.0):
    if os.environ.get("STANDIN_HEARS"):
        return [[w, offset + i * 0.3, offset + i * 0.3 + 0.25, w] for i, w in enumerate(os.environ["STANDIN_HEARS"].split())]
    x, sr = wavio.read(p)
    n = max(1, min(len(WORDS), int(len(x) / sr)))
    k = int(np.abs(x).mean() * 1000) % 3          # level-dependent: tries are heard differently
    ws = WORDS[:n - k] if n - k > 0 else WORDS[:1]
    return [[w, offset + i * 0.3, offset + i * 0.3 + 0.25, w] for i, w in enumerate(ws)]
'''

HEAD = "#!/usr/bin/env python3\nimport sys, os, json\nsys.path.insert(0, %r)\nimport wavio, numpy as np\n"

DEMUCS = r'''a = sys.argv; o = a[a.index("-o") + 1]; take = a[-1]
x, sr = wavio.read(take)
d = os.path.join(o, os.path.splitext(os.path.basename(take))[0]); os.makedirs(d, exist_ok=True)
for s, g in (("vocals", 0.6), ("drums", 0.2), ("bass", 0.1), ("other", 0.1)):
    wavio.write16(os.path.join(d, s + ".wav"), x * g, sr)
'''

PYTHON = r'''s = os.path.basename(sys.argv[1]); a = sys.argv[2:]
if s == "vc_run.py":
    j = json.load(open(a[0])); n = len(j["chunks"])
    for k, (src, out) in enumerate(j["chunks"]):
        os.makedirs(out, exist_ok=True); x, sr = wavio.read(src)
        y = x[:, 0] * 0.9 + 0.05 * np.sin(np.arange(len(x)) * 2 * np.pi * 220 / sr) * (np.abs(x[:, 0]) > 0.01)
        wavio.writef32(os.path.join(out, "vc_in_ref_1.0_30_0.7.wav"), y, sr)
        print(json.dumps({"event": "chunk", "done": k + 1, "of": n}), flush=True)
elif s == "vc_sim.py":
    print(json.dumps({"sims": [0.8, 0.79]}))
elif s == "vc_train.py":
    j = json.load(open(a[0])); os.makedirs(j["out"], exist_ok=True)
    for st in range(10, j["steps"] + 1, 10):
        print(f"epoch 0, step {st}, loss: 0.5", flush=True)
    open(os.path.join(j["out"], "ft_model.pth"), "wb").write(b"x" * 2000000)
    open(os.path.join(j["out"], "config.yml"), "w").write("a: 1\n")
elif s == "words_models.py":
    import hear
    print(json.dumps(hear.words(a[a.index("whisper") + 1])))
else:
    sys.exit("stand-in python: " + s)
'''

ACE = r'''a = sys.argv; req = a[a.index("--request") + 1]; src = a[a.index("--src-audio") + 1]
r = json.load(open(req)); x, sr = wavio.read(src)
if os.environ.get("REQ_DUMP"):
    open(os.path.join(os.environ["REQ_DUMP"], "req%d.json" % r["seed"]), "w").write(open(req).read())
for k in range(1, 6):
    print(f"[DiT] Step {k * 10}/50", flush=True)
if os.environ.get("STANDIN_SINGS"):               # another melody everywhere, not a scaled copy
    x = x + 0.2 * np.sin(np.arange(len(x)) * 2 * np.pi * 311 / sr)[:, None]
wavio.write16(os.path.join(os.path.dirname(req), "request0.wav"), x * (0.5 + 0.1 * (r["seed"] % 4)), sr)
'''

AIL_LLM = r'''a = sys.argv[1:]
open(os.environ["AIL_LLM_LOG"], "a").write(" ".join(a) + "\n")
mirror = os.environ.get("STANDIN_ROUTE") != "1"   # mirror the Python stand-ins (same results on both sides)
if a[0] == "ace-synth":
    ACE_BODY
elif a[0] == "demucs":
    o = a[a.index("-o") + 1]; x, sr = wavio.read(a[2]); os.makedirs(o, exist_ok=True)
    for s, g in (("vocals", 0.6), ("drums", 0.2), ("bass", 0.1), ("other", 0.1)):
        wavio.write16(os.path.join(o, s + ".wav"), x * g, sr)
elif a[0] == "whisper":
    import hear
    ws = hear.words(a[2])
    print(json.dumps({"text": " ".join(w[3] for w in ws), "segments": [{"start": 0.0, "end": 0.0, "text": "",
        "words": [[" " + w[3], w[1], w[2], 0.9] for w in ws]}]}))
elif mirror and a[:2] == ["seedvc", "run"]:
    j = json.load(open(a[3])); n = len(j["chunks"])
    for k, (src, out) in enumerate(j["chunks"]):
        os.makedirs(out, exist_ok=True); x, sr = wavio.read(src)
        y = x[:, 0] * 0.9 + 0.05 * np.sin(np.arange(len(x)) * 2 * np.pi * 220 / sr) * (np.abs(x[:, 0]) > 0.01)
        wavio.writef32(os.path.join(out, "vc_in_ref_1.0_30_0.7.wav"), y, sr)
        print(json.dumps({"event": "chunk", "done": k + 1, "of": n}), flush=True)
elif mirror and a[:2] == ["seedvc", "sim"]:
    print(json.dumps({"sims": [0.8, 0.79]}))
elif mirror and a[0] == "dereverb":
    sys.exit("stand-in: no dereverb model (as the Python side without onnxruntime)")
elif a[:2] == ["seedvc", "run"]:
    assert os.path.exists(a[2]), a[2]
    j = json.load(open(a[3])); n = len(j["chunks"])
    for k, (src, out) in enumerate(j["chunks"]):
        os.makedirs(out, exist_ok=True); x, sr = wavio.read(src)
        wavio.writef32(os.path.join(out, "vc_in_ref_1.0_30_0.7.wav"), x[:, 0] * 0.85, sr)
        print(json.dumps({"event": "chunk", "done": k + 1, "of": n}), flush=True)
elif a[:2] == ["seedvc", "weights"]:
    assert all(os.path.exists(a[a.index(k) + 1]) for k in ["--dit", "--speaker", "--vocoder", "--pitch", "--content"])
    assert all(os.path.exists(a[a.index(k) + 1]) for k in ["--openvoice", "--se-db"] if k in a)
    open(a[2], "wb").write(b"weights+ov" if "--openvoice" in a else b"weights")
elif a[:2] == ["seedvc", "train"]:
    assert open(a[2], "rb").read() == b"weights+ov", a[2]
    j = json.load(open(a[3])); os.makedirs(j["out"], exist_ok=True)
    assert len(os.listdir(j["data"])) > 0
    for st in range(0, j["steps"], 10):
        print(f"epoch 0, step {st}, loss: 0.5", flush=True)
    m = os.path.join(j["out"], "ft_model.ail.safetensors"); open(m, "wb").write(b"trained")
    print(json.dumps({"event": "trained", "model": m, "alt": True}), flush=True)
elif a[:2] == ["seedvc", "sim"]:
    print(json.dumps({"sims": [0.9, 0.88]}))
elif a[0] == "demucs":   # audiomodels.separate: the stems straight into -o, as the demucs-mlx stand-in makes them
    o = a[a.index("-o") + 1]; x, sr = wavio.read(a[2]); os.makedirs(o, exist_ok=True)
    for s, g in (("vocals", 0.6), ("drums", 0.2), ("bass", 0.1), ("other", 0.1)):
        wavio.write16(os.path.join(o, s + ".wav"), x * g, sr)
elif a[0] == "dereverb":
    x, sr = wavio.read(a[2]); wavio.writef32(a[3], x[:, 0] * 0.95, sr)
else:
    sys.exit("stand-in ail-llm: " + " ".join(a))
'''


def script(path, body):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write(HEAD % STUBS + body)
    os.chmod(path, os.stat(path).st_mode | stat.S_IEXEC)


def stand_ins():
    os.makedirs(STUBS, exist_ok=True)
    open(os.path.join(STUBS, "wavio.py"), "w").write(WAVIO)
    open(os.path.join(STUBS, "hear.py"), "w").write(HEAR)
    script(os.path.join(ENG, ".venv-llm/bin/demucs-mlx"), DEMUCS)
    script(os.path.join(ENG, ".venv-vc/bin/python"), PYTHON)
    script(os.path.join(ENG, ".venv-llm/bin/python"), PYTHON)
    script(os.path.join(ENG, "acestep.cpp/build/ace-synth"), ACE)
    script(os.path.join(WORK, "ail-llm/build/ail-llm"),
           AIL_LLM.replace("    ACE_BODY", "\n".join("    " + l for l in ACE.strip().splitlines())))
    os.makedirs(os.path.join(WORK, "whisper-model"), exist_ok=True)
    for f in ("config.json", "multilingual.tiktoken"):
        open(os.path.join(WORK, "whisper-model", f), "w").write("{}")
    os.makedirs(os.path.join(WORK, "ail-llm/tools/media"), exist_ok=True)
    open(os.path.join(WORK, "ail-llm/tools/media/seedvc_convert.py"), "w").write("")
    open(os.path.join(WORK, "htdemucs.safetensors"), "wb").write(b"stand-in")
    ck = os.path.join(ENG, "seed-vc/checkpoints")
    for f in ["models--Plachta--Seed-VC/snapshots/a/DiT_seed_v2_uvit_whisper_base_f0_44k_bigvgan_pruned_ft_ema_v2.pth",
              "models--funasr--campplus/snapshots/a/campplus_cn_common.bin",
              "models--lj1995--VoiceConversionWebUI/snapshots/a/rmvpe.pt",
              "hf_cache/models--nvidia--bigvgan_v2_44khz_128band_512x/snapshots/a/bigvgan_generator.pt",
              "hf_cache/models--openai--whisper-small/snapshots/a/config.json",
              "models--myshell-ai--OpenVoiceV2/snapshots/a/converter/checkpoint.pth",
              "models--Plachta--Seed-VC/snapshots/a/se_db.pt"]:
        os.makedirs(os.path.dirname(os.path.join(ck, f)), exist_ok=True)
        open(os.path.join(ck, f), "w").write("")
    os.makedirs(os.path.join(ENG, "models"), exist_ok=True)
    open(os.path.join(ENG, "models/dereverb-room.fp16.onnx"), "w").write("")
    # Python's resing hears through align._whisper_words (mlx-whisper): the same stand-in
    open(os.path.join(STUBS, "pyengine.py"), "w").write(
        "import sys\nsys.path.insert(0, %r); sys.path.insert(0, %r)\nimport hear, align\n"
        "align._whisper_words = hear.words\nsys.argv = ['engine.py'] + sys.argv[1:]\nimport engine\nsys.exit(engine.main())\n"
        % (STUBS, ENG))


# ---------------------------------------------------------------- test audio

def write16(p, x, sr):
    x = x[:, None] if x.ndim == 1 else x
    with wave.open(p, "wb") as w:
        w.setnchannels(x.shape[1]); w.setsampwidth(2); w.setframerate(sr)
        w.writeframes((np.clip(x, -1, 1) * 32767).round().astype("<i2").tobytes())


def talk(sec, sr, f_lo, f_hi, seed, noise=0.0005, gain=0.5):
    """Voiced phrases with a gliding pitch, gaps between them."""
    r = np.random.default_rng(seed); n = int(sec * sr); t = np.arange(n) / sr
    f = f_lo + (f_hi - f_lo) * (0.5 + 0.5 * np.sin(2 * np.pi * 0.7 * t + seed))
    ph = 2 * np.pi * np.cumsum(f) / sr
    x = sum(np.sin(k * ph) / k for k in range(1, 8))
    env = np.zeros(n); pos = 0
    while pos < n:
        L, g = int(r.uniform(0.9, 2.2) * sr), int(r.uniform(0.2, 0.6) * sr)
        e = np.hanning(min(L, n - pos)); env[pos:pos + len(e)] = e; pos += L + g
    return gain * x * env / 2 + noise * r.standard_normal(n)


def make_data(root):
    rng = np.random.default_rng(1)
    os.makedirs(os.path.join(root, "voice/clips"))
    for k in range(6):
        x = talk(9, 48000, 95 + 5 * k, 170 + 10 * k, k)
        if k == 2:
            x = np.clip(x * 3, -1, 1)                          # distorted
        if k == 4:
            x = x + 0.03 * rng.standard_normal(len(x))         # noisy
        write16(os.path.join(root, f"voice/clips/{k:03d}.wav"), x, 48000)
    os.makedirs(os.path.join(root, "songs"))
    sr = 48000; t = np.arange(40 * sr) / sr
    voc = talk(40, sr, 200, 330, 9, noise=0.0, gain=0.4)
    beat = 0.2 * np.sin(2 * np.pi * 55 * t) * (np.mod(t, 0.5) < 0.1)
    write16(os.path.join(root, "songs/take.wav"), np.stack([voc + beat, voc * 0.9 + beat], 1), sr)
    lines = ["i keep on running", "through the night", "and i won't stop now", "till the morning light"]
    words, tt = [], 2.0
    for li, l in enumerate(lines):
        for wi, w in enumerate(l.split()):
            words.append({"line": li, "index": wi, "word": w, "start": round(tt, 3), "end": round(tt + 0.4, 3)}); tt += 0.5
        tt += 1.5
    json.dump({"take": "take.wav", "lines": lines, "words": words}, open(os.path.join(root, "songs/take.words.json"), "w"))
    json.dump({"caption": "dark trap, 808s", "bpm": 120, "keyscale": "C minor", "timesignature": "4", "vocal_language": ""},
              open(os.path.join(root, "songs/take.plan.json"), "w"))


# ---------------------------------------------------------------- running both sides

def env_for(side):
    e = dict(os.environ, LYRIC_STUDIO_ENGINE=ENG, LYRIC_ENGINE=ENG,
             REQ_DUMP=os.path.join(DATA, side, "req"), AIL_LLM_LOG=os.path.join(WORK, "ail-llm.log"))
    e.pop("AIL_LLM", None)
    # the splitter goes through ail-llm on the AIL side (audiomodels): found on the PATH, weights a stand-in file
    e["PATH"] = os.path.join(WORK, "ail-llm/build") + os.pathsep + e.get("PATH", "")
    e["AIL_LLM_DEMUCS"] = os.path.join(WORK, "htdemucs.safetensors")
    if side == "ail":
        # every model of the AIL side runs on ail-llm (ace-synth, whisper, seedvc): the stand-in
        # gives what the Python side's stand-ins give
        e["AIL_LLM"] = os.path.join(WORK, "ail-llm/build/ail-llm")
        e["AIL_LLM_WHISPER"] = os.path.join(WORK, "whisper-model")
    return e


def run(side, args, env=None):
    """The done (or error) line of `voice.py ...` / `engine.py resing ...` or `studio engine ...`."""
    root = os.path.join(DATA, side)
    args = [a.replace("@", root) for a in args]
    if side == "py":
        cmd = ["python3", os.path.join(ENG, "voice.py")] + args[1:] if args[0] == "voice" else \
            ["python3", os.path.join(STUBS, "pyengine.py")] + args
    else:
        cmd = [STUDIO, "engine"] + args
    out = subprocess.run(cmd, cwd=ENG, env=env or env_for(side), capture_output=True, text=True, timeout=900).stdout
    last = [l for l in out.splitlines() if l.startswith("{")][-1]
    return json.loads(last.replace(root, "@")), out


def read(p):
    sys.path.insert(0, STUBS)
    import wavio
    return wavio.read(p)


def snr(a, b):
    n = min(len(a), len(b)); d = a[:n] - b[:n]
    return 10 * np.log10((b[:n] ** 2).sum() / ((d ** 2).sum() + 1e-30)), len(a) == len(b)


def same_audio(f, min_db, what):
    a, sa = read(os.path.join(DATA, "ail", f)); b, sb = read(os.path.join(DATA, "py", f))
    s, same_len = snr(a, b)
    check(sa == sb and same_len and s >= min_db, f"{what}: {f} {s:.1f} dB (want >= {min_db})")


# Files that pass through a rate change (48 to 44.1 kHz and back) differ by the resampler: afile's (std.audio
# resampler) in place of ffmpeg's swresample, about -55 to -75 dB. Same-rate audio still matches to >= 90 dB.
RESAMPLED = 50


def main():
    stand_ins()
    make_data(os.path.join(DATA, "base"))
    for side in ("py", "ail"):
        shutil.copytree(os.path.join(DATA, "base"), os.path.join(DATA, side))
        os.makedirs(os.path.join(DATA, side, "req"))

    def both(args, what, drop=()):
        p, _ = run("py", args); a, _ = run("ail", args)
        for k in drop:
            p.pop(k, None); a.pop(k, None)
        check(p == a, f"{what}: same done line" + ("" if p == a else f"\n  py  {p}\n  ail {a}"))
        return a

    both(["voice", "prepare", "@/voice"], "prepare")
    same_audio("voice/ref.wav", RESAMPLED, "prepare")
    both(["voice", "convert", "@/songs/take.wav", "--voice", "@/voice", "--out-dir", "@/np", "--name", "t", "--no-polish"],
         "convert, no polish")
    same_audio("np/t.wav", RESAMPLED, "convert, no polish")
    same_audio("np/t.voice.wav", RESAMPLED, "convert, no polish")
    both(["voice", "convert", "@/songs/take.wav", "--voice", "@/voice", "--out-dir", "@/out", "--name", "t"], "convert")
    same_audio("out/t.voice.wav", RESAMPLED, "convert")
    # the clean room added back is reverb on a noise impulse response: AIL draws other noise (fx_parity.py)
    same_audio("out/t.wav", 12, "convert (reverb noise differs)")
    for side in ("py", "ail"):
        w = json.load(open(os.path.join(DATA, side, "out/t.words.json")))
        check(w["take"].endswith("out/t.wav") and "stems" not in w, f"convert: {side} words.json")
    check(open(os.path.join(DATA, "py/out/t.words.json")).read().replace(DATA + "/py", "")
          == open(os.path.join(DATA, "ail/out/t.words.json")).read().replace(DATA + "/ail", ""), "convert: same words.json")
    both(["voice", "convert", "@/songs/take.wav", "--voice", "@/voice", "--out-dir", "@/pv", "--name", "p", "--preview"], "preview")
    # the AIL side trains through ail-llm (`seedvc train`), the Python side through vc_train.py: the model files differ
    a = both(["voice", "train", "@/voice", "--steps", "30"], "train", drop=("trained", "file", "model_mb"))
    check(os.path.exists(os.path.join(DATA, "ail/voice/model/ft_model.ail.safetensors")),
          "train: the AIL side keeps ail-llm's ft_model.ail.safetensors")
    both(["voice", "list", "@"], "list", drop=("voices",))
    both(["resing", "@/songs/take.wav", "--line", "1", "--timing", "@/songs/take.words.json", "--out", "@/rs", "--name", "r",
          "--plan", "@/songs/take.plan.json", "--seed", "5"], "resing, kept original", drop=("seconds",))
    both(["resing", "@/songs/take.wav", "--line", "2", "--timing", "@/songs/take.words.json", "--out", "@/rs", "--name", "r",
          "--plan", "@/songs/take.plan.json", "--seed", "5", "--force", "--style", "like Drake, dark"], "resing, forced",
         drop=("seconds",))
    same_audio("rs/r.wav", 90, "resing")
    reqs = sorted(os.listdir(os.path.join(DATA, "py/req")))
    check(reqs and all(open(os.path.join(DATA, "py/req", r)).read() == open(os.path.join(DATA, "ail/req", r)).read() for r in reqs),
          f"resing: {len(reqs)} identical ace-synth requests")
    # a changed word (AIL only): the model is told the new line, and a take that doesn't say the word isn't kept
    for f in os.listdir(os.path.join(DATA, "ail/req")):
        os.remove(os.path.join(DATA, "ail/req", f))
    reword = ["resing", "@/songs/take.wav", "--line", "1", "--timing", "@/songs/take.words.json", "--out", "@/rw", "--name", "r",
              "--plan", "@/songs/take.plan.json", "--seed", "5", "--text", "through the storm", "--said", "storm"]
    d, _ = run("ail", reword, env=dict(env_for("ail"), STANDIN_HEARS="through the storm"))
    asked = [json.load(open(os.path.join(DATA, "ail/req", f))).get("lyrics", "") for f in os.listdir(os.path.join(DATA, "ail/req"))]
    check(d.get("event") == "done" and d.get("wav") == "@/rw/r.wav" and d.get("tries") == 1 and d.get("words_right") == 3
          and asked and all("through the storm" in a and "night" not in a for a in asked), f"resing, a changed word: {d}")
    d, _ = run("ail", reword, env=dict(env_for("ail"), STANDIN_HEARS="through the night"))
    check(d.get("event") == "done" and d.get("kept_original") is True and d.get("tries") == 3, f"resing, the changed word never sung: {d}")
    # one word again (AIL only): "the", word 5 (6.0 to 6.4 s) with its neighbours 0.1 s away; every sample outside it is kept
    one = ["resing", "@/songs/take.wav", "--word", "5", "--timing", "@/songs/take.words.json", "--out", "@/rw", "--name", "w",
           "--plan", "@/songs/take.plan.json", "--seed", "5"]
    d, _ = run("ail", one, env=dict(env_for("ail"), STANDIN_HEARS="through the night", STANDIN_SINGS="1"))
    check(d.get("event") == "done" and d.get("wav") == "@/rw/w.wav" and d.get("line") == 1, f"resing, one word: {d}")
    if d.get("wav"):
        x, sr = read(os.path.join(DATA, "ail/songs/take.wav")); y, _ = read(os.path.join(DATA, "ail/rw/w.wav"))
        a0, b0 = (round(v * sr) for v in d["region"])
        moved = np.abs(x - y).max(axis=1) > 1e-4
        check(d["region"] == [5.95, 6.45] and moved[a0:b0].any() and not moved[:a0].any() and not moved[b0:].any(),
              "resing, one word: only the word's samples change")
    # new music under a part (AIL only): the vocal and every sample outside the part are kept. The stand-in splitter
    # calls 60% of everything the voice, so 40% of the song is the music that is swapped.
    d, _ = run("ail", ["newbeat", "@/songs/take.wav", "--from", "8.0", "--to", "12.0", "--timing", "@/songs/take.words.json",
                       "--out", "@/rw", "--name", "b", "--plan", "@/songs/take.plan.json", "--seed", "5"],
               env=dict(env_for("ail"), STANDIN_SINGS="1"))
    check(d.get("event") == "done" and d.get("wav") == "@/rw/b.wav" and d.get("region") == [7.96, 12.0], f"newbeat: {d}")
    if d.get("wav"):
        x, sr = read(os.path.join(DATA, "ail/songs/take.wav")); y, _ = read(os.path.join(DATA, "ail/rw/b.wav"))
        a0, b0 = (round(v * sr) for v in d["region"])
        moved = np.abs(x - y).max(axis=1) > 1e-4
        check(moved[a0:b0].mean() > 0.9 and not moved[:a0].any() and not moved[b0:].any(), "newbeat: only that part's samples change")
        m = slice(a0 + sr // 10, b0 - sr // 10)
        fit = lambda z: abs(np.mean(z[m, 0] * np.exp(-2j * np.pi * 311 * np.arange(len(z))[m] / sr)))
        check(fit(y) > 5 * fit(x), "newbeat: the new music is in it")
        kept = np.dot(y[m, 0], x[m, 0]) / np.dot(x[m, 0], x[m, 0])
        check(kept > 0.6, f"newbeat: the old vocal is still there in full ({kept:.2f})")
    check(os.path.exists(os.path.join(DATA, "ail/rw/b.plan.json")) and not [f for f in os.listdir(os.path.join(DATA, "ail/rw")) if f.startswith("newbeat-")],
          "newbeat: the plan comes along, nothing left over")
    # the ail-llm route: same jobs, through `ail-llm seedvc run`, `seedvc sim` and `dereverb`
    e = dict(env_for("ail"), STANDIN_ROUTE="1")
    d, _ = run("ail", ["voice", "convert", "@/songs/take.wav", "--voice", "@/voice", "--out-dir", "@/al", "--name", "t"], env=e)
    log = open(os.path.join(WORK, "ail-llm.log")).read()
    check(d.get("event") == "done" and d.get("trained") and "dereverb " in log and "seedvc run " in log and "seedvc sim " in log and "seedvc weights " in log
          and f"seedvc run {os.path.join(DATA, 'ail/voice/model/ft_model.ail.safetensors')} " in log,
          "ail-llm route: dereverb, seedvc weights, seedvc run on the trained voice's model, seedvc sim")
    # training through ail-llm (`seedvc train` on the shipped weights plus the training's converter), then converting
    # with the model it wrote, as it is
    d, _ = run("ail", ["voice", "train", "@/voice", "--steps", "30"], env=e)
    model = os.path.join(DATA, "ail/voice/model/ft_model.ail.safetensors")
    log = open(os.path.join(WORK, "ail-llm.log")).read()
    check(d.get("event") == "done" and d.get("file") == "@/voice/model/ft_model.ail.safetensors" and os.path.exists(model) and "seedvc train " in log
          and "--openvoice " in log and "--se-db " in log, "ail-llm route: voice train through seedvc train")
    d, _ = run("ail", ["voice", "convert", "@/songs/take.wav", "--voice", "@/voice", "--out-dir", "@/al2", "--name", "t"], env=e)
    log = open(os.path.join(WORK, "ail-llm.log")).read()
    check(d.get("event") == "done" and d.get("trained") and f"seedvc run {model} " in log,
          "ail-llm route: convert with the model seedvc train wrote")
    # no ail-llm: a clear error of kind "missing", never the PyTorch workers standing in engine/.venv-vc
    e = env_for("ail")
    e.pop("AIL_LLM"); e["PATH"] = os.environ.get("PATH", ""); e["HOME"] = WORK
    for args in (["voice", "convert", "@/songs/take.wav", "--voice", "@/voice", "--out-dir", "@/no", "--name", "t"],
                 ["voice", "train", "@/voice", "--steps", "30"]):
        d, _ = run("ail", args, env=e)
        check(d.get("event") == "error" and d.get("kind") == "missing" and "ail-llm" in d.get("message", ""),
              f"without ail-llm, voice {args[1]} says so: {d}")
    print("PASS" if not FAILS else f"{len(FAILS)} FAILED")
    sys.exit(1 if FAILS else 0)


main()

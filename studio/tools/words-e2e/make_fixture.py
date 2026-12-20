#!/usr/bin/env python3
"""End-to-end check of `studio words align` against engine/align.py on a synthetic take.

  python3 make_fixture.py WORK REV
Builds WORK/engine (the engine's align.py and friends at REV, a stand-in Whisper that hears a
fixed word list, a stand-in Demucs that copies a prepared vocal), a synthetic take and its
lyrics. run.sh then runs both and compares the timing files.
"""
import json, os, subprocess, sys, wave

import numpy as np

work, rev = sys.argv[1], sys.argv[2]
here = os.path.dirname(os.path.abspath(__file__))
eng = os.path.join(work, "engine")
os.makedirs(os.path.join(eng, ".venv-llm", "bin"), exist_ok=True)
os.makedirs(os.path.join(eng, "stub"), exist_ok=True)
for name in ("align", "lyric2req", "vocalfx", "common", "guard", "fa", "wordedit"):
    src = subprocess.run(["git", "show", f"{rev}:engine/{name}.py"], capture_output=True, text=True, check=True,
                         cwd=here).stdout
    open(os.path.join(eng, name + ".py"), "w").write(src)

SR = 44100
LYRICS = "#title: Test\n\n[Verse]\nTook her to the O (yeah)\nWe up in the 808 tonight\nJ-J-Just like that\n\n[Chorus]\nRiding slow with my chillin crew\n"
words = [("took", 1.0), ("her", 1.35), ("to", 1.6), ("the", 1.8), ("o", 2.0), ("yeah", 2.9),
         ("we", 4.0), ("up", 4.3), ("in", 4.6), ("the", 4.8), ("eight", 5.0), ("oh", 5.3), ("eight", 5.55), ("tonight", 5.9),
         ("jjjust", 8.0), ("like", 8.6), ("that", 8.9), ("hey", 9.6),
         ("riding", 12.0), ("slow", 12.5), ("with", 12.9), ("my", 13.1), ("chilling", 13.3), ("crew", 13.9)]
heard = []
x = np.zeros((int(SR * 17), 2), np.float32)
rng = np.random.default_rng(3)
for k, (w, t) in enumerate(words):
    d = 0.22 if len(w) < 4 else 0.35
    heard.append({"word": " " + w.capitalize() if k % 3 == 0 else " " + w, "start": t - 0.04, "end": t + d})
    n = int(d * SR)
    a = int(t * SR)
    tt = np.arange(n) / SR
    f0 = 180 + 40 * (k % 5)
    env = np.minimum(1, tt / 0.01) * np.exp(-tt / (d * 0.8))
    sig = 0.4 * env * (np.sin(2 * np.pi * f0 * tt) + 0.3 * np.sin(4 * np.pi * f0 * tt))
    pan = 0.8 if w in ("yeah", "hey") else 0.0                   # backing words off-centre
    x[a:a + n, 0] += sig * (1 + pan)
    x[a:a + n, 1] += sig * (1 - pan)
# backup vocals the first listen misses: an "ooh" and an echo of "crew", sung off-centre
backing = [{"word": " Ooh", "start": 10.5, "end": 10.9}, {"word": " crew,", "start": 14.6, "end": 14.9},
           {"word": " the", "start": 15.5, "end": 15.6}]
for b in backing[:2]:
    a, n = int(b["start"] * SR), int((b["end"] - b["start"]) * SR)
    tt = np.arange(n) / SR
    sig = 0.3 * np.minimum(1, tt / 0.01) * np.sin(2 * np.pi * 300 * tt)
    x[a:a + n, 0] += sig
    x[a:a + n, 1] -= 0.5 * sig
x += rng.normal(0, 0.001, x.shape).astype(np.float32)


def write(p, y):
    with wave.open(p, "wb") as wv:
        wv.setnchannels(2)
        wv.setsampwidth(2)
        wv.setframerate(SR)
        wv.writeframes((np.clip(y, -1, 1) * 32767).astype("<i2").tobytes())


write(os.path.join(work, "take.wav"), x)
write(os.path.join(work, "vocals-src.wav"), x)
open(os.path.join(work, "song.lyric"), "w").write(LYRICS)
json.dump(heard, open(os.path.join(work, "heard.json"), "w"))
json.dump(backing, open(os.path.join(work, "backing.json"), "w"))

# Whisper stand-in: the fixed words for the whole vocal, the backup words for a second listen
open(os.path.join(eng, "stub", "mlx_whisper.py"), "w").write(f'''
import json, os
def transcribe(path, **kw):
    name = {{"vocals.wav": "heard.json", "backing.wav": "backing.json"}}.get(os.path.basename(path))
    if name is None:
        return {{"segments": [], "text": ""}}
    return {{"segments": [{{"words": json.load(open(os.path.join({work!r}, name)))}}]}}
''')
# The same stand-in as ail-llm's `whisper MODEL WAV --json ...` for the AIL side (AIL_LLM)
ail = os.path.join(work, "ail-llm")
open(ail, "w").write(f'''#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
if a[0] == "demucs":
    import shutil
    out = a[a.index("-o") + 1]
    os.makedirs(out, exist_ok=True)
    for s in ("vocals", "drums", "bass", "other"):
        shutil.copy({os.path.join(work, "vocals-src.wav")!r}, os.path.join(out, s + ".wav"))
    sys.exit(0)
assert a[0] == "whisper", a
name = {{"vocals.wav": "heard.json", "backing.wav": "backing.json"}}.get(os.path.basename(a[2]))
ws = json.load(open(os.path.join({work!r}, name))) if name else []
print(json.dumps({{"text": "", "segments": [{{"start": 0.0, "end": 0.0, "text": "",
    "words": [[w["word"], w["start"], w["end"], w.get("probability", 0.9)] for w in ws]}}] if ws else []}}))
''')
os.chmod(ail, 0o755)
os.makedirs(os.path.join(work, "whisper-model"), exist_ok=True)
open(os.path.join(work, "whisper-model", "config.json"), "w").write("{}")
open(os.path.join(work, "whisper-model", "multilingual.tiktoken"), "w").write("")
open(os.path.join(work, "htdemucs.safetensors"), "w").write("")
# Demucs stand-in: copies the prepared vocal (and silence for the rest) into -o DIR/<take name>/
demucs = os.path.join(eng, ".venv-llm", "bin", "demucs-mlx")
open(demucs, "w").write(f'''#!/bin/sh
out=""; take=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2;; -n|-b|--seed) shift 2;; *) take="$1"; shift;; esac; done
name=$(basename "$take" .wav)
mkdir -p "$out/$name"
for s in vocals drums bass other; do cp {os.path.join(work, "vocals-src.wav")!r} "$out/$name/$s.wav"; done
''')
os.chmod(demucs, 0o755)
# the AIL side splits through ail-llm (audiomodels.demucs: `ail-llm demucs W TAKE -o DIR`, stems straight into DIR)
llm = os.path.join(eng, "ail-llm", "build", "ail-llm")
os.makedirs(os.path.dirname(llm), exist_ok=True)
open(llm, "w").write(f'''#!/bin/sh
[ "$1" = demucs ] || {{ echo "stand-in ail-llm: $1" >&2; exit 1; }}
out=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2;; *) shift;; esac; done
mkdir -p "$out"
for s in vocals drums bass other; do cp {os.path.join(work, "vocals-src.wav")!r} "$out/$s.wav"; done
''')
os.chmod(llm, 0o755)
open(os.path.join(work, "htdemucs.safetensors"), "wb").write(b"stand-in")
py = os.path.join(eng, ".venv-llm", "bin", "python")
open(py, "w").write(f'#!/bin/sh\nPYTHONPATH={os.path.join(eng, "stub")!r} exec python3 "$@"\n')
os.chmod(py, 0o755)

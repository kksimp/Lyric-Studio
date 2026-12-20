#!/usr/bin/env bash
# `studio words align` against engine/align.py on a synthetic take, with stand-ins for Whisper
# (mlx-whisper on the Python side, ail-llm's on the AIL side) and Demucs (the fine aligner is left out on both sides). Needs python3 with numpy.
#   tools/words-e2e/run.sh            (from studio/)
set -euo pipefail
cd "$(dirname "$0")/../.."
rev="${REV:-8461078}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
python3 tools/words-e2e/make_fixture.py "$work" "$rev"
./run.sh build >/dev/null
eng="$work/engine"
( cd "$work" && PYTHONPATH="$eng/stub" python3 "$eng/align.py" take.wav --lyrics song.lyric --stems-dir py-stems --out py.words.json >py.log 2>&1 ) || { cat "$work/py.log"; exit 1; }
export LYRIC_STUDIO_BRIDGE="$PWD/bridge"
export AIL_LLM_DEMUCS="$work/htdemucs.safetensors"
export AIL_LLM="$work/engine/ail-llm/build/ail-llm"
studio="$PWD/build/studio"
( cd "$work" && AIL_LLM="$work/ail-llm" AIL_LLM_WHISPER="$work/whisper-model" AIL_LLM_DEMUCS="$work/htdemucs.safetensors" "$studio" words align take.wav --lyrics song.lyric --stems-dir ail-stems --out ail.words.json --engine "$eng" >ail.log 2>&1 ) || { cat "$work/ail.log"; exit 1; }
python3 tools/words-e2e/compare.py "$work/py.words.json" "$work/ail.words.json" "$work/py.log" "$work/ail.log"
# word edits on the same timing (one stretched, one moved): the takes must agree to 1 LSB (float32 vs float64)
echo '[{"i": 2, "start": 1.546, "end": 1.95}, {"i": 9, "start": 4.7, "end": 4.95}]' >"$work/edits.json"
( cd "$work" && python3 "$eng/wordedit.py" py.words.json --edits edits.json --out py-edit.wav | tail -1 >pye.log )
( cd "$work" && "$studio" words wordedit py.words.json --edits edits.json --out ail-edit.wav | tail -1 >aile.log )
python3 - "$work" <<'PY'
import json, sys, wave
import numpy as np
w = sys.argv[1]
def pcm(p):
    with wave.open(f"{w}/{p}") as f:
        return np.frombuffer(f.readframes(f.getnframes()), "<i2").astype(int)
a, b = pcm("py-edit.wav"), pcm("ail-edit.wav")
ea, eb = json.load(open(f"{w}/pye.log")), json.load(open(f"{w}/aile.log"))
ta, tb = json.load(open(f"{w}/py-edit.words.json")), json.load(open(f"{w}/ail-edit.words.json"))
# the stretched pieces go through afile's WSOLA (ffmpeg's atempo before): inside the edited regions
# compare loudness (and listen on the Mac); everywhere else the samples must agree to 1 LSB
same_shape = len(a) == len(b) and ea["regions"] == eb["regions"] and \
    [(x["start"], x["end"]) for x in ta["words"]] == [(x["start"], x["end"]) for x in tb["words"]]
outside, louds = 0, []
if len(a) == len(b):
    inside = np.zeros(len(a) // 2, bool)
    for r0, r1 in ea["regions"]:
        inside[int(r0 * 44100):int(r1 * 44100)] = True
    d = np.abs(a - b).reshape(-1, 2).max(1)
    outside = int(d[~inside].max()) if (~inside).any() else 0
    for r0, r1 in ea["regions"]:
        wa, wb = (x.reshape(-1, 2)[int(r0 * 44100):int(r1 * 44100)].astype(float) for x in (a, b))
        louds.append(20 * np.log10(np.sqrt(np.mean(wb ** 2)) / np.sqrt(np.mean(wa ** 2))))
ok = same_shape and outside <= 1 and all(abs(x) <= 1.0 for x in louds)
print("wordedit:", "all match" if ok else "DIFFERENT",
      f"(max sample difference {outside} outside the edited regions, their loudness {', '.join(f'{x:+.2f}' for x in louds)} dB)")
sys.exit(0 if ok else 1)
PY

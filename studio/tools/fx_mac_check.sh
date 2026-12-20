#!/bin/bash
# The AI blend and AI harmonies, AIL against the Python engine, on the Mac (the cloud has no
# ace-synth or Demucs models). From the repository root:
#
#   studio/tools/fx_mac_check.sh [TAKE.wav]
#
# TAKE defaults to the newest take in ~/Music/Lyric Studio/Songs. Both sides get the same
# arguments and seed and run the same ace-synth, so the outputs should agree; the script prints
# the done line of each, how long each took and how far the two outputs differ. It writes only
# under a temporary folder and never touches the installed Lyric Studio app.
# Takes about 4 runs of ace-synth (2 blends, 2 harmonies): ~5-10 minutes on an 8 GB Mac.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
engine="${LYRIC_STUDIO_ENGINE:-$HOME/Documents/Projects/music/engine}"
py="$engine/.venv/bin/python"
[ -x "$py" ] || py="$engine/.venv-llm/bin/python"
[ -x "$py" ] || { echo "no Python venv in $engine"; exit 1; }

take="${1:-}"
if [ -z "$take" ]; then
    take="$(ls -t "$HOME/Music/Lyric Studio/Songs"/*/*.wav 2>/dev/null | head -1 || true)"
fi
[ -f "$take" ] || { echo "no take: pass a WAV file"; exit 1; }
echo "take: $take"

(cd "$here" && ./run.sh build >/dev/null)
studio="$here/build/studio"
work="$(mktemp -d /tmp/fxmac.XXXXXX)"
mkdir -p "$work/py" "$work/ail"

# a 4 s window 10 s in (or the middle of a short take)
len="$("$py" -c "import wave,sys; w=wave.open(sys.argv[1]); print(w.getnframes()/w.getframerate())" "$take")"
start="$("$py" -c "import sys; L=float(sys.argv[1]); print(round(min(10.0, max(0.0, L/2-2)), 2))" "$len")"
end="$("$py" -c "import sys; print(round(float(sys.argv[1]) + 4.0, 2))" "$start")"
echo "window: $start-$end s of $len s"
printf 'one more time we rise\nhold it up into the light\n' > "$work/lyrics.txt"

run() {   # run SIDE NAME ARGS...: one command on one side, timed, its last line kept
    side="$1"; name="$2"; shift 2
    t0=$(date +%s)
    if [ "$side" = py ]; then
        (cd "$engine" && "$py" engine.py "$@") > "$work/$side/$name.log" 2>&1 || true
    else
        LYRIC_STUDIO_ENGINE="$engine" "$studio" engine "$@" > "$work/$side/$name.log" 2>&1 || true
    fi
    echo "$side $name: $(( $(date +%s) - t0 )) s  $(grep '"event": "\(done\|error\)"' "$work/$side/$name.log" | tail -1)"
}

for side in py ail; do
    run $side blend blend "$take" --start "$start" --end "$end" --strength medium --quality fast \
        --style "warm soul pop" --name blended --out "$work/$side" --seed 5
    run $side harmonize harmonize "$take" --start "$start" --end "$end" --lyrics "$work/lyrics.txt" \
        --style "warm soul pop" --out "$work/$side/harmony.wav" --seed 1
done

"$py" - "$work" "$start" "$end" <<'EOF'
import sys, wave, numpy as np
work, s, e = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
def read(p):
    with wave.open(p) as w:
        a = np.frombuffer(w.readframes(w.getnframes()), "<i2").astype(float).reshape(-1, w.getnchannels())
        return a, w.getframerate()
for name in ("blended.wav", "harmony.wav"):
    try:
        a, sr = read(f"{work}/py/{name}")
        b, _ = read(f"{work}/ail/{name}")
    except Exception as ex:
        print(f"{name}: not compared ({ex})"); continue
    if a.shape != b.shape:
        print(f"{name}: lengths differ {a.shape} vs {b.shape}"); continue
    d = np.abs(a - b).max(1)
    out = np.ones(len(d), bool); out[int((s - 6) * sr):int((e + 6) * sr)] = False   # outside the blend window and its pad
    print(f"{name}: identical {np.array_equal(a, b)}, max difference {d.max():.0f} steps of 32767, "
          f"{(d > 0).mean():.2%} of samples differ" + (f", outside the window {d[out].max() if out.any() else 0:.0f}" if name == "blended.wav" else ""))
EOF
echo "files: $work"

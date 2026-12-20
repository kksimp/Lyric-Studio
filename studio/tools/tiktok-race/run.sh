#!/usr/bin/env bash
# Times one TikTok clip export three times each way, alternating: the Python engine
# (engine/tiktok.py: Pillow frames + ffmpeg/libx264) against `studio tiktok` (all AIL).
#   tools/tiktok-race/run.sh TAKE.wav PICTURE      (from studio/; TAKE.words.json beside the take)
# AIL_REF picks the AIL commit or branch to build studio with (default: the pin in .ail-version);
# PYTHON the Python with the engine's packages (default python3).
set -euo pipefail
cd "$(dirname "$0")/../.."
take="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
pic="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
py="${PYTHON:-python3}"
ref="${AIL_REF:-$(cat .ail-version)}"
src="$PWD/.ail-race"
[ -d "$src/.git" ] || git clone -q https://github.com/kksimp/ail "$src"
git -C "$src" fetch -q origin
git -C "$src" checkout -q --detach "origin/$ref" 2>/dev/null || git -C "$src" checkout -q --detach "$ref"
echo "AIL $(git -C "$src" rev-parse --short HEAD)"
(cd "$src" && ./ail run examples/hello.ail >/dev/null)
mkdir -p build
"$src/ail" build src -o build/studio-race
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
args=(--starts 0 --min 15 --bg "$pic" --artist "Fearful Avoidant" --title "Race" --hook-text "wait for the drop")
for i in 1 2 3; do
    s=$(date +%s.%N)
    "$py" ../engine/tiktok.py "$take" --out-dir "$work/py$i" "${args[@]}" >"$work/py.log" 2>&1 || { cat "$work/py.log"; exit 1; }
    m=$(date +%s.%N)
    build/studio-race tiktok "$take" --out-dir "$work/ail$i" "${args[@]}" >"$work/ail.log" 2>&1 || { cat "$work/ail.log"; exit 1; }
    e=$(date +%s.%N)
    printf "run %d: python %.1f s, AIL %.1f s\n" "$i" "$(echo "$m - $s" | bc)" "$(echo "$e - $m" | bc)"
done
for f in "$work"/py1/*.mp4 "$work"/ail1/*.mp4; do
    printf "%s: %s bytes\n" "$(basename "$(dirname "$f")")" "$(wc -c <"$f" | tr -d ' ')"
done
# where AIL's time goes, from one more run
s=$(date +%s.%N)
STUDIO_TIMES=1 build/studio-race tiktok "$take" --out-dir "$work/ailt" "${args[@]}" >"$work/ailt.log" 2>&1 || { cat "$work/ailt.log"; exit 1; }
e=$(date +%s.%N)
printf "timed AIL run: %.1f s total\n" "$(echo "$e - $s" | bc)"
grep '^clip ' "$work/ailt.log" || true

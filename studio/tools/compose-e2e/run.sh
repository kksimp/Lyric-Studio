#!/usr/bin/env bash
# `studio engine compose` and `bake` against engine/compose.py on a synthetic take: sound
# layers, vocal effects, a harmony stem, song effects (beat pump with the beat grid found from
# the take), word edits, the vocal splitter, and a bake with a stand-in ace-synth. Needs
# python3 with numpy and ffmpeg.
#   tools/compose-e2e/run.sh            (from studio/)
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git -C .. archive "$(cat .engine-version)" engine | tar -x -C "$work"
./run.sh build >/dev/null
python3 tools/compose-e2e/compose_e2e.py "$work" "$PWD/build/studio"

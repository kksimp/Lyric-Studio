#!/usr/bin/env bash
# `studio engine voice ...` and `studio engine resing` against engine/voice.py and engine/resing.py
# on synthetic recordings and a synthetic take, with stand-in models (vocal splitter, Seed-VC worker,
# voice match, trainer, ace-synth, Whisper) shared by both sides; then the ail-llm route
# (AIL_LLM: seedvc run, seedvc sim, dereverb, weights converted once) with a stand-in ail-llm.
# Needs python3 with numpy and ffmpeg.
#   tools/voice-e2e/run.sh            (from studio/)
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git -C .. archive "$(cat .engine-version)" engine | tar -x -C "$work"
./run.sh build >/dev/null
python3 tools/voice-e2e/voice_e2e.py "$work" "$PWD/build/studio" "$PWD/bridge"

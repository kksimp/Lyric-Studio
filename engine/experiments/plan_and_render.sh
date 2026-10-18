#!/bin/zsh
# usage: plan_and_render.sh <tag> <lm_model> <synth_model> [steps guidance shift]
# Planner runs on the GPU with GGML_METAL_F32_ACT=1 (our ggml patch): stock Metal mat-mul kernels cast
# activations to fp16, which overflows in the 1.7B/4B LMs and makes them emit garbage. LM_DEVICE=CPU also works (slow).
# Runs the planner LM then ace-synth on outputs/von/request.json, both under the memory guard.
cd "$(dirname "$0")/.."
d=outputs/von/$1; mkdir -p $d
python3 - "$d" "$2" "$3" "${4:-8}" "${5:-1.0}" "${6:-3.0}" <<'PY'
import json, sys
d, lm, synth, steps, g, shift = sys.argv[1:]
r = json.load(open("outputs/von/request.json"))
r.update(lm_model=lm, synth_model=synth, inference_steps=int(steps), guidance_scale=float(g), shift=float(shift))
json.dump(r, open(f"{d}/plan.json", "w"), indent=1)
PY
GGML_METAL_F32_ACT=1 python3 guard.py --limit-gb 7 --log $d/lm_mem.log -- acestep.cpp/build/ace-lm --models models/gguf --request $d/plan.json --device ${LM_DEVICE:-MTL0} --max-seq ${LM_MAX_SEQ:-4096} > $d/lm.log 2>&1 || { echo "LM FAILED"; exit 1; }
mv $d/plan0.json $d/request.json
experiments/runcpp.sh von/$1 7 --vae-chunk 256 --vae-overlap 32
mv $d/request0.wav $d/von-test_$1.wav

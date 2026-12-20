#!/bin/zsh
# Set up the music engine from a fresh clone (safe to re-run; skips what's already there).
#   1. acestep.cpp at a pinned commit + our two patches, built with Metal
#   2. ACE-Step GGUF models into models/gguf (checksummed)
#   3. .venv-llm (mlx-lm) + Qwen3.5 4B 4-bit MLX into models/llm (lyric suggestions)
# Needs: Xcode command line tools, cmake, uv, git. Disk: ~13 GB (models ~10.5 GB).
set -euo pipefail
cd "$(dirname "$0")"

ACESTEP_REPO=https://github.com/ServeurpersoCom/acestep.cpp.git
ACESTEP_COMMIT=$(cat patches/ACESTEP_CPP_COMMIT)
GGUF_REPO=https://huggingface.co/Serveurperso/ACE-Step-1.5-GGUF/resolve/main
# name sha256: Draft = turbo + 0.6B planner, Final = SFT + 4B planner, base = instrument edits
MODELS=(
  "acestep-5Hz-lm-0.6B-Q8_0.gguf bdaf9e292d4470f31c19cafeaca1b74936a114667e3a85e5d33b65247e9908ec"
  "acestep-5Hz-lm-4B-Q6_K.gguf d39b8b5070fa617a0f57dcc26e710f8096a293c21721c5f714318bab7b40cfdb"
  "acestep-v15-turbo-Q8_0.gguf 288f708a61cfc241013a98a62f98ba331f83fe34d0d3559acdd9b0f6a2f7cd6b"
  "acestep-v15-sft-Q8_0.gguf 17f1984e48aaab27b3eb8ccbf0b754a6656e677884c60ea7003845cfc0059b70"
  "acestep-v15-base-Q8_0.gguf 10329f321010cedc3571c24b6371d002ce49238f48be47def4a1c76bf27ee150"
  "Qwen3-Embedding-0.6B-Q8_0.gguf 972f23255e46adfe744a0eb9a0039f3c63988f65753b0968d776e8b27168c321"
  "vae-BF16.gguf 0599862ac5d15cd308e1d2e368373aea6c02e25ebd1737ad4a4562a0901b0ef8"
)

echo "== acestep.cpp"
if [[ ! -d acestep.cpp ]]; then
  git clone --recurse-submodules "$ACESTEP_REPO" acestep.cpp
  git -C acestep.cpp checkout "$ACESTEP_COMMIT"
  git -C acestep.cpp submodule update --init --recursive
  git -C acestep.cpp apply ../patches/acestep.cpp-lego-region.patch
  git -C acestep.cpp/ggml apply ../../patches/ggml-metal-f32-act.patch
fi
if [[ ! -x acestep.cpp/build/ace-synth ]]; then
  cmake -S acestep.cpp -B acestep.cpp/build -DGGML_BLAS=ON -DCMAKE_BUILD_TYPE=Release
  cmake --build acestep.cpp/build --config Release -j 4
fi

echo "== models"
mkdir -p models/gguf
for entry in "${MODELS[@]}"; do
  name=${entry% *}; sum=${entry#* }
  f=models/gguf/$name
  if [[ -f $f ]]; then echo "ok   $name"; continue; fi
  echo "get  $name"
  curl -L --fail -o "$f.part" "$GGUF_REPO/$name"
  got=$(shasum -a 256 "$f.part" | cut -c1-64)
  if [[ $got != "$sum" ]]; then echo "checksum mismatch for $name" >&2; rm -f "$f.part"; exit 1; fi
  mv "$f.part" "$f"
done

echo "== lyric assistant (Qwen3.5 4B, Apache-2.0)"
[[ -x .venv-llm/bin/python ]] || uv venv --python 3.12 .venv-llm
.venv-llm/bin/python -c "import mlx_lm" 2>/dev/null || uv pip install --python .venv-llm/bin/python "mlx-lm>=0.30"
if [[ ! -f models/llm/Qwen3.5-4B-MLX-4bit/model.safetensors ]]; then
  .venv-llm/bin/python -c "from huggingface_hub import snapshot_download as d; d('mlx-community/Qwen3.5-4B-MLX-4bit', local_dir='models/llm/Qwen3.5-4B-MLX-4bit')"
fi

echo "== word aligner (wav2vec2 base 960h, MIT weights; needs PyTorch)"
if [[ ! -x ACE-Step-1.5/.venv/bin/python && ! -x .venv-fa/bin/python ]]; then
  uv venv --python 3.12 .venv-fa
  uv pip install --python .venv-fa/bin/python torch torchaudio numpy
fi

.venv-llm/bin/python -c "import demucs_mlx, mlx_whisper" 2>/dev/null || uv pip install --python .venv-llm/bin/python demucs-mlx mlx-whisper

.venv-llm/bin/python -c "import PIL" 2>/dev/null || uv pip install --python .venv-llm/bin/python "pillow<12"
# auto-tune: WORLD vocoder (pyworld, MIT; WORLD is modified BSD). It still imports pkg_resources.
.venv-llm/bin/python -W ignore -c "import pyworld" 2>/dev/null || uv pip install --python .venv-llm/bin/python pyworld "setuptools<81"

# Album art and TikTok backgrounds: mflux + FLUX.2 klein 4B (Apache-2.0, 4-bit, 4.6 GB) and
# Real-ESRGAN (BSD-3) to sharpen to 3000x3000. Pillow is pinned: 12+ needs Python 3.13.
if [[ ! -x .venv-img/bin/mflux-generate-flux2 ]]; then
  uv venv --python 3.12 .venv-img
  uv pip install --python .venv-img/bin/python mflux "pillow<12"
fi
[[ -d models/image/flux2-klein-4b-q4 ]] || \
  .venv-img/bin/python -c "from huggingface_hub import snapshot_download as d; d('mflux-community/flux2-klein-4b-mflux-q4', local_dir='models/image/flux2-klein-4b-q4')"
if [[ ! -x tools/realesrgan/realesrgan-ncnn-vulkan ]]; then
  mkdir -p tools && curl -sL -o tools/esr.zip https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesrgan-ncnn-vulkan-20220424-macos.zip
  unzip -qo tools/esr.zip -d tools/realesrgan && rm tools/esr.zip tools/realesrgan/*.jpg tools/realesrgan/*.mp4
  xattr -dr com.apple.quarantine tools/realesrgan; chmod +x tools/realesrgan/realesrgan-ncnn-vulkan
fi

# Auto-tune pitch shifting (Rubber Band CLI, GPL; using the tool doesn't affect the songs).
command -v rubberband >/dev/null || brew install rubberband

# Voice copier: Seed-VC (GPL-3.0) in its own Python 3.10 env; models download on first use.
[[ -d seed-vc ]] || { git clone -q --depth 1 https://github.com/Plachtaa/seed-vc seed-vc && rm -rf seed-vc/examples \
  && git -C seed-vc apply ../patches/seed-vc-mps-float32.patch; }   # MPS has no float64
if [[ ! -x .venv-vc/bin/python ]]; then
  uv venv --python 3.10 .venv-vc
  uv pip install --python .venv-vc/bin/python torch==2.5.1 torchaudio==2.5.1 accelerate scipy==1.13.1 librosa==0.10.2 \
    "huggingface-hub>=0.28.1" munch==4.0.0 einops==0.8.0 descript-audio-codec==1.0.0 pydub==0.25.1 \
    transformers==4.46.3 soundfile==0.12.1 numpy==1.26.4 pyyaml python-dotenv hydra-core==1.3.2 matplotlib
fi

# Dereverb model for the voice copier: anvuew's dereverb_room as ONNX (60 MB, GPL-3.0 weights; outputs are yours)
.venv-llm/bin/python -c "import onnxruntime" 2>/dev/null || uv pip install --python .venv-llm/bin/python onnxruntime
mkdir -p models
[[ -f models/dereverb-room.fp16.onnx ]] || curl -sSL -o models/dereverb-room.fp16.onnx \
  "https://huggingface.co/audiojs/dereverb-room/resolve/main/dereverb-room.fp16.onnx?download=true"

.venv-llm/bin/python engine.py check

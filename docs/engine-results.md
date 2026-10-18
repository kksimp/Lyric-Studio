# Music engine feasibility test — 2026-10-17

**Verdict:** local lyrics-to-song generation works on this Mac. The best setup is
**ACE-Step 1.5 XL-turbo (4B) at Q6_K through acestep.cpp on Metal**: a 3-minute song in
about 4 minutes, with a memory peak of 3.3 GB.

## System
- Apple M2, 8 GB unified memory, macOS 27.0.1 (26A434)
- Disk: 22 GB free after setup (was 3.5 GB before Kaleb cleared space)
- Homebrew 7.0.9, git 2.54, ffmpeg 8.1.2, uv 0.13.1 (installed), Python 3.12.15 (venv via uv), CMake (Homebrew)

## What's installed (all in `~/Documents/Projects/music/engine`)
| Path | What | Size |
|---|---|---|
| `ACE-Step-1.5/` + `.venv` | Official Python repo (PyTorch 2.10, MLX), Python 3.12 venv | 1.2 GB venv |
| `ACE-Step-1.5/checkpoints/` | 2B turbo, VAE, Qwen3-Embedding-0.6B, and 5Hz-LM-1.7B, which the repo auto-downloaded unasked and is unused (3.5 GB, safe to delete) | 9.4 GB |
| `acestep.cpp/` | C++/GGML port (commit de858d8), built with Metal and Accelerate | small |
| `gguf/` | XL-turbo Q6_K DiT (4.1 GB), Qwen3-Embedding Q8 (0.8 GB), VAE BF16 (0.3 GB), 5Hz LM 0.6B Q8 (0.7 GB, not used yet) | 5.9 GB |
| `guard.py` | Memory guard: kills the job when its phys_footprint (the "Memory" column in Activity Monitor, counting compressed and swapped pages) passes a limit. Tested. | |
| `run.sh`, `gen.py` | Python pipeline (2B) under the guard | |
| `runcpp.sh` | acestep.cpp pipeline under the guard: `./runcpp.sh <tag> [limit_gb] [ace-synth args]` | |

## Runs
Prompt: style "bass-heavy rock pop rap blend, punchy 808s, distorted guitar, energetic, 95 bpm",
plus the four-line rap verse and sung chorus. Settings: 8 steps, shift 3.0, seed 42, no LM ("thinking" off).

| # | Engine / model | Length | Wall time | Peak footprint | Swap (before → peak → after) | Result |
|---|---|---|---|---|---|---|
| A | Python, 2B turbo, DiT 8-bit MLX, rest bf16 MPS | 30 s | 93 s (load 17, gen 70) | 6.44 GB | 3.1 → 6.5 → 3.3 GB | ✅ `song30s/ace2b-turbo-q8_30s.{wav,mp3}` |
| B | Python, same | 180 s | — | >7 GB | — | ❌ the guard killed it during diffusion |
| C | **acestep.cpp, XL-turbo 4B Q6_K, Metal** | 30 s | 71 s | **3.28 GB** | 2.8 → 4.2 → 3.8 GB | ✅ `xl30s/ace-xl-turbo-q6k_30s.mp3` |
| D | acestep.cpp, same, default VAE tiles | 180 s | 102 s | 3.31 GB | — | ❌ Metal GPU out-of-memory in VAE decode (output discarded) |
| E | **acestep.cpp, same, `--vae-chunk 256 --vae-overlap 32`** | 180 s | 250 s | **3.31 GB** | 2.8 → 3.7 → 2.5 GB | ✅ `xl3min/ace-xl-turbo-q6k_3min.mp3` |

Stage times for run E: text encoder load 3.5 s, condition encoder load 1.4 s, DiT load 24 s,
**DiT 8 steps 78 s**, VAE decoder load 1.2 s, **VAE decode 137 s**, MP3 encode 3.6 s.
Run C (30 s): DiT 12.4 s, VAE decode 31 s. The first run also compiled Metal shaders.

## Output checks (ffmpeg; I can't listen)
- A: 30.0 s, 48 kHz stereo WAV, mean −16.4 dB, peak −1.0 dB, no silences. The spectrogram shows a rhythmic intro, a fuller section after that, harmonic lines near the end, and a fade.
- C: 30.0 s MP3, mean −14.1 dB, peak 0.0 dB. The only silence is the final 2 s (song end).
- E: 180.0 s MP3, mean −12.8 dB, peak 0.0 dB. The only silence is the final 2 s. The spectrogram shows distinct sections with breaks at about 0:20, 0:55, 1:30 and 2:10, then an outro fade.
- **Needs a human listen:** whether the rap verse and the sung chorus are intelligible and follow the lyrics.
  The lyrics are only four lines, so most of a 3-minute song will be instrumental or repeated. Use a full set of lyrics for a real test.

## Problems hit and fixes
1. Stock ACE-Step on MPS loads everything in fp32 (about 9 GB), which caused an OOM and 12 GB of swap. Fixes in `gen.py`, all done as runtime patches without editing the repo:
   - bf16 weights
   - DiT on MLX at 8-bit, read lazily from the safetensors file
   - The PyTorch DiT copy dropped before moving anything to the GPU
   - Text encoder loaded in half precision
   - Duplicate VAE dropped, MLX VAE in fp16
   - DiT and text encoder freed before the VAE decode
2. `vector_quantize_pytorch`'s FSQ feeds fp32 into a half-precision Linear layer. On macOS 27 MPS that aborts the process with a Metal assertion ("Destination NDArray and Accumulator NDArray cannot have different datatype"). Patched with a cast.
3. fp16 in the PyTorch parts produced NaN latents, so bf16 is required.
4. The torch MPS memory cap counts MLX allocations too, and the fraction can exceed 1.0.
5. acestep.cpp's default VAE tile (1024 frames) runs out of Metal memory on a 3-minute decode. 256 tiles with 32 overlap work but are slow. 512 is worth trying.

## Recommendation / next steps
- Use **acestep.cpp** as the engine. In its default mode only one model is in memory at a time, it uses Metal, and the 4B XL model peaks at half the memory of my patched 2B Python setup.
- Next A/B tests:
  - Q8_0 XL-turbo (5.3 GB file; should still fit one model at a time) vs Q6_K
  - With vs without the 0.6B 5Hz LM planner (`ace-lm` then `ace-synth`)
  - `--vae-chunk 512` for faster decode
  - mlx-whisper lyric-match scoring to check lyrics objectively
- Neural Engine: not usable. None of these models have Core ML conversions, and it would free no RAM, since it shares the same unified memory.
- YuE2-3B claims higher quality, but it's built for NVIDIA cards with no verified Metal support, and its license is non-commercial. It's an experiment for later, not the engine.

---

# Full-song comparison on `von test.lyric` (2026-10-17, later run)

Pipeline: `lyric2req.py` (.lyric → request) → `ace-lm` planner (5Hz LM 0.6B Q8) → `ace-synth` with each model → `lyric_score.py` (Whisper).
All three renders use the **same planner output**: the same audio codes, caption, 143 BPM, "B# major", time signature "2", 196 s. So the differences come from the models.

- **.lyric parsing:** 62 lines became Intro, Chorus, Verse 1, Chorus, Verse 2, Chorus, Outro. The 8-line hook was detected even though its ad-libs differ between repeats. 753 lyric words without ad-libs.
- **Planner:** 23 s, peak 2.63 GB. It wrote its own caption: melancholic piano loop, producer tags, trap drums and 808s, aggressive male rapper, layered ad-libs.
- **Whisper:** mlx-community/whisper-large-v3-turbo on MLX, about 15 s per song, peak 2.54 GB. Whisper is not given the lyrics, so a match means the words are really being sung.

| Model | DiT load | DiT (8 steps) | VAE decode | Wall total | Peak footprint | Swap peak | WER ↓ | Word recall ↑ |
|---|---|---|---|---|---|---|---|---|
| XL-turbo 4B **Q8_0** | 114 s* | 89 s | 138 s | 353 s | 4.32 GB | 4.4 GB | **0.195** | **0.858** |
| XL-turbo 4B Q6_K | 70 s* | 106 s | 144 s | 335 s | 3.38 GB | 5.7 GB | 0.251 | 0.843 |
| 2B turbo Q8_0 | 7 s | 34 s | 144 s | 193 s | **1.76 GB** | 2.5 GB | 0.244 | 0.839 |

\* XL load times were inflated by downloads competing for the disk (Q6_K) and by page-cache pressure on the 5.3 GB file (Q8). The earlier clean Q6_K load took 13–24 s.

All three files are 195.4 s, 48 kHz stereo, mean −13.6 to −16.9 dB, peak 0 dB, and silent only in the last 1 s.
Files are in `outputs/von/<model>/von-test_<model>.{wav,mp3}`. Each has a `.transcript.txt` next to it.

**Takeaways**
- XL Q8 follows the lyrics best and still fits easily: a 4.3 GB peak, with only one model loaded at a time. It's the recommended default if it also sounds best to Kaleb.
- 2B Q8 is about 2× faster and uses about 40% of the memory, with nearly the same lyric accuracy. It's a good "fast draft" mode.
- VAE decode (about 140 s, with 256-frame tiles) is now the biggest cost for every model. Tuning it is next: try 512 tiles or decoding on the CPU.
- These lyrics are an existing commercial song. This was a private engine test only, and anything the app releases needs rights or original lyrics.

---

# Planner + 2B variant comparison on `von test.lyric` (2026-10-17, evening)

Kaleb's ratings from the first round: 2B turbo Q8 8/10, XL Q8 8/10 (flat inflections), XL Q6_K 6/10 (flat).
Because flow and inflection come mostly from the planner LM, this round varied the planner and kept the 2B.

### GPU fix for the bigger planners
On the M2's GPU (Metal), the 1.7B and 4B 5Hz LMs produced gibberish, and the 4B also ran out of GPU memory. The CPU worked but was too slow (4B: about 1 token/s).

- **Cause:** ggml's Metal `mul_mm` kernel and its few-row MMA mat-mul kernels convert activations (src1) to **fp16** in threadgroup memory. The 1.7B and 4B Qwen3-based LMs have activations above the fp16 range, so those values overflow. ggml `test-backend-ops -o MUL_MAT` passes all 2,454 cases on random data, so the kernels are correct for normal-range inputs.
- **Patch:** in `acestep.cpp/ggml/src/ggml-metal/ggml-metal-common.cpp`, setting `GGML_METAL_F32_ACT=1` turns off the mm and mma paths, so mat-muls use the fp32-activation `mul_mv` kernels. `--clamp-fp16` makes it worse, so don't use it.
- **Result:** the 4B planner runs at about 13–16 tokens/s on the GPU. `--max-seq 4096` keeps the KV cache inside the M2's Metal working-set limit, which fixed the out-of-memory error.
- `plan_and_render.sh` turns on both settings for the planner only.

### Results
All runs use the same lyrics, seed 42, 196 s target length, and 8-step turbo unless noted.

| Planner | Music model | Plan | Planner time / peak | Render time / peak | WER ↓ | Word recall ↑ | Kaleb |
|---|---|---|---|---|---|---|---|
| 0.6B Q8 | 2B turbo Q8 | 143 BPM, "B# major" | 23 s / 2.6 GB | 193 s / 1.8 GB | 0.244 | 0.839 | 8/10, 2nd |
| 1.7B Q8 (CPU) | 2B turbo Q8 | 88 BPM, B minor | 195 s / 3.8 GB | 183 s / 1.8 GB | 0.321 | 0.798 | 3rd |
| **4B Q6_K (GPU)** | 2B turbo Q8 | 81 BPM, D minor | 167 s / 4.55 GB | 193 s / 1.76 GB | 0.187 | 0.870 | **best** |
| **4B Q6_K (GPU)** | **2B SFT Q8, 50 steps, CFG 7, shift 1** | same plan | (same plan) | 578 s / 1.86 GB | **0.124** | **0.942** | pending |

Files are in `outputs/von/<tag>/von-test_<tag>.{wav,mp3}`. Each has a Whisper `.transcript.txt` next to it.

### Takeaways
- The planner size matters more than the music model size. The 4B planner with the 2B beat every XL run on lyric match, and Kaleb rated it the best by ear.
- SFT is a big step up in lyric fidelity: 94% of words sung, against 87% for turbo on the same plan. It costs about 7 more minutes of DiT time (the music step: 422 s, against 34 s for turbo) and uses no more memory.
- Peak memory for the whole pipeline is the 4B planner at 4.55 GB. Every other stage stays under 2 GB.
- Models removed to save disk: XL Q6_K, XL Q8, 2B BF16, 1.7B LM, and the Python checkpoints.
  Kept: 2B turbo Q8, 2B SFT Q8, the 4B Q6_K and 0.6B Q8 planners, the text encoder, the VAE, and Whisper.

**Kaleb (by ear): 2B SFT on the 4B plan is "by far the best, especially the beat". Chosen engine: 4B Q6_K planner → 2B SFT Q8 (50 steps, CFG 7, shift 1).**

---

# Edit test: "add a bass drop here" (lego with the 2B base model)

The 2B SFT and turbo models can repaint and cover, but per-instrument edits (lego/extract/complete) need **`acestep-v15-base-Q8_0.gguf`**: 2.55 GB, sha256 verified. The first download was corrupted, so I re-fetched it.

**Target:** the start of chorus 2 in the SFT song, 1:16–1:32, right after the "boom, boom" line, which Whisper places at 74.5 s.

**Windowed edit** (to keep it fast):
1. Cut a 48 s window (1:00–1:48).
2. Run `lego` with `track: bass`, region 16–32 s inside the window, 50 steps, CFG 1, caption "massive 808 bass drop, deep distorted sub bass, sliding 808s, chicago drill".
3. Layer the generated bass stem onto the original song (0.6 s fade-out, limiter).

**Two engine issues found and fixed:**
1. **acestep.cpp bug.** In `pipeline-synth-ops.cpp`, `ops_build_context` computed the latent frame range only for `repaint`. For lego with a region it stayed `[0, 0)`, so the output was the source copied verbatim (diff −73 dB everywhere). The fix computes it for `is_lego_region` too. Afterwards: frames [400, 800) are generated, and the zone diff is −14.6 dB against −52 dB outside.
2. **Lego output is the new stem on its own, not a mix.** Inside the zone, the output was the bass track only: mids and highs dropped 15–18 dB and the vocals disappeared. So "add" means layering that stem onto the original, which is what step 3 above does.

**Measurements:**
- Edit time: 121 s wall for the window. That's 41 s of DiT (50 steps on 48 s) plus VAE encode and decode with 256-frame tiles; most of the rest is load and the VAE.
- Peak footprint 1.94 GB.
- Default VAE tiles hit Metal OOM in the *encoder* too, so always pass `--vae-chunk 256 --vae-overlap 32`.
- Result: 1:16–1:32 sub-bass (<60 Hz) went from −16.5 to −11.0 dB, and the full mix from −13.3 to −9.2 dB. Everything outside the zone is the original audio.

**Files** (`outputs/von/edit_bassdrop/`):
- `von-test_sft_bassdrop.mp3`: full song with the drop
- `preview_1m06-1m42.mp3`: just the edit area
- `lego_window_raw.mp3`: raw lego output for the window, showing the stem-only zone

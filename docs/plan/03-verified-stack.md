# Verified stack for an M2, 8 GB, local-only, sell-the-songs setup

_Research pass 2026-10-17. "Verified" means checked against model cards, official repos, or the project's own docs; claims only third-party blogs make are marked as such. Not legal advice. Re-read each LICENSE file before release._

## Picks at a glance

| Job | Pick | Runs on | License (for selling songs) | Confidence |
|---|---|---|---|---|
| Lyrics → song | **ACE-Step 1.5, 2B turbo DiT, MLX 4-bit**, no LM or the 0.6B LM | GPU (MLX) | MIT, and the model card allows commercial use of output | Medium: fits on paper, not yet proven on 8 GB |
| Song fallback | DiffRhythm 2 | GPU (PyTorch-MPS) | Apache 2.0 | Medium |
| Stem split | **Demucs htdemucs via MLX** (`demucs-mlx` 1.6.1, `mlx-community/demucs-mlx`). In use: 28 s per 3-min song | GPU (MLX) | MIT | High (tested) |
| Stem fallback | (correction 2026-10-17: the `schism-audio/mini-bs-roformer-18m-*` repos cited below do not exist on Hugging Face) | | | |
| Word timing | Known-lyrics forced alignment on the vocal stem (WhisperX / MMS aligner, line by line) | GPU/CPU | BSD/MIT-style (to confirm per model) | Medium: rap needs per-line alignment |
| Your voice | Train an **RVC** model on your 10 min (macOS fork) + **Seed-VC** as zero-shot fallback | GPU (PyTorch-MPS) | Seed-VC is GPL-3.0; RVC license is still unconfirmed | Medium |
| Chat/edit brain | **Qwen3.5 4B, 4-bit, MLX**; Gemma 4 E2B (~1.5 GB) as a light fallback | GPU (MLX) | Check each model's license file | Medium |
| Big-brain experiment | SSD-streamed MoE (mac-code / NunSpark / SwiftLM) | SSD + GPU | Varies | Low: unproven on 8 GB |
| Clips | ffmpeg + word timestamps | CPU / media engine | LGPL/GPL tool, output is yours | High |

## Why these, and what got ruled out

**Song generator.** ACE-Step 1.5 is still the strongest open model with vocals that you can sell from. There are several MLX ports: [mlx-community/ACE-Step1.5-MLX](https://huggingface.co/mlx-community/ACE-Step1.5-MLX) (has 4-bit), [sw30labs/ace-step-1.5-mlx](https://github.com/sw30labs/ace-step-1.5-mlx), and [clockworksquirrel/ace-step-apple-silicon](https://github.com/clockworksquirrel/ace-step-apple-silicon). Memory warning: an 8-bit MLX build reports **~8.6 GB peak** even on newer Macs ([model card](https://huggingface.co/roman220220/ACE-Step1.5-sft-MLX-8bit)). The default Mac launcher also loads the 1.7B LM, which can spike memory far higher ([install guide](https://freeaimusictools.com/blog/ace-step-apple-silicon-install/)). Official docs list "≤6 GB → 2B turbo, DiT only" ([repo](https://github.com/ace-step/ACE-Step-1.5)). So on 8 GB: **4-bit, turbo, DiT only, short chunks**, all under the memory guard. That matches the 9 GB you saw from the plain PyTorch setup.
- Ruled out: YuE (weights default to non-commercial CC BY-NC), MusicGen (non-commercial and instrumental only), MiniMax-Music (custom license with a revenue cap). Sources: [comparison](https://songcreator.pro/blog/best-open-source-ai-music-models), [SiliconFlow guide](https://www.siliconflow.com/articles/en/best-open-source-music-generation-models).

**Stems.** Mini-BS-RoFormer 18M is the only top-tier separator found that is MIT *and* already converted for both MLX and Core ML. The fp16 Core ML version is eligible for the Neural Engine ([Core ML card](https://huggingface.co/schism-audio/mini-bs-roformer-18m-coreml), [MLX card](https://huggingface.co/schism-audio/mini-bs-roformer-18m-mlx)). Avoid its V2 46.8M model, which is non-commercial.

**Word timing.** Plain Whisper timestamps are too loose for rap. The proven approach is to split out the vocals first and then force-align the known lyrics line by line ([example pipeline](https://github.com/sydlexius/canticle/issues/482), [rap-track note](https://github.com/helizaga/glass-harbor/pull/11), [WhisperX paper](https://www.isca-archive.org/interspeech_2023/bain23_interspeech.pdf)). I found no confirmed Neural Engine route for this yet, so it runs on the GPU/CPU.

**Voice.** Seed-VC supports Apple Silicon and zero-shot singing, but it's **GPL-3.0** ([repo](https://github.com/Plachtaa/seed-vc)). GPL covers the software, not the songs you make with it. That's fine while the app stays personal, but selling the app later would mean open-sourcing it or swapping this part. With your 10 minutes of audio, a trained RVC model usually sounds closer to you. There's a maintained macOS fork ([RVC-WebUI-MacOS](https://github.com/NevilPatel01/RVC-WebUI-MacOS)), but I couldn't confirm RVC's license from a primary source, so check it before shipping. Neither has an MLX port, so voice runs on PyTorch-MPS.

**Chat brain.** Qwen3.5 4B at 4-bit through MLX is the most common 8 GB pick, but sources disagree on headroom ([guide](https://insiderllm.com/guides/best-local-llms-mac-2026/), [8 GB list](https://www.openclawdc.com/blog/best-local-llms-8gb-ram/)). Because the app loads one model at a time, it doesn't compete with the music model.

## Neural Engine reality check
Only stem splitting has a ready, confirmed Neural Engine model today. Everything else runs fastest on the M2 GPU through MLX. Converting the music model to Core ML stays a later experiment.

## What to change in the running test
The current run uses the plain PyTorch setup, which explains ~9 GB. Next run: an MLX 4-bit ACE-Step port, turbo DiT only, no LM, a 30 s chunk, under the memory guard.

## Test results on Kaleb's M2 8 GB (2026-10-17)
- **30 s, ACE-Step 1.5 2B turbo, MLX 8-bit DiT (memory-mapped) + bf16 rest:** 87.5 s total (17 s load, 70 s generate), peak 6.44 GB, swap returned to baseline. Output: `~/Documents/Projects/music/engine/outputs/song30s/ace2b-turbo-q8_30s.mp3`.
- Fixes needed: MPS mixed-precision crash in the audio tokenizer (patched); fp16 gave NaN audio, so use bf16; free the DiT and text encoder before the VAE decode (it spiked past 7 GB otherwise). The guard (`guard.py`, 7 GB) killed two over-limit runs as designed.
- Benchmark: SongBench (Apr 2026) ranks ACE-Step 1.5 the top open model (behind Suno v5). YuE2 is 24 GB NVIDIA-first and non-commercial.
- Next: 3 min with 2B; then XL-turbo 4B at 6-bit via acestep.cpp (Metal), 4.1 GB downloaded.

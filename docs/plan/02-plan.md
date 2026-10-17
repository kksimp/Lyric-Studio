# AI music app: plan v1

_Written 2026-10-17 from Kaleb's answers in rounds 1–3 (see [01-research-and-questions.md](01-research-and-questions.md))._

## What we're building
A **native macOS app** (SwiftUI, macOS 26 Tahoe, M2 with 8 GB) that runs **100% locally**:
paste lyrics → describe the style (own words, presets, or a reference track) → AI makes a ~3 min song with **rapped verses and sung hooks** in an AI voice or Kaleb's cloned voice → edit word by word → export the song plus **TikTok clips**.

## Hard constraints
- Local only, no cloud spend. Built so a bigger Mac (16 GB+) later "just works" with bigger models.
- Songs will be sold, so **every model's license must allow commercial use of its output**.
- Kaleb is new to music and coding: plain-language UI, no jargon, and Claude writes all the code.
- Long renders are fine (overnight queue OK).

## Architecture
- **SwiftUI app**: lyrics editor, timeline, chat box, render queue, library, taste index.
- **Python engine** (bundled helper process, started and stopped by the app): loads **one model at a time** and unloads it after, so we stay inside 8 GB.
- Swappable model slots: generator, voice, aligner, separator, LLM. A bigger Mac only changes settings.

## Features → components
| Feature | Component | Notes |
|---|---|---|
| Lyrics → song | ACE-Step 1.5 (MIT), DiffRhythm (Apache) as fallback | Section tags `[verse - rap]`, `[chorus - sung]`. Overnight queue for quality settings. |
| Lyric polish | Small local LLM (MLX, 3–4B, 4-bit) | Suggests rhymes and fixes lines that don't fit the beat. Never rewrites lines unless asked. |
| Style input | LLM turns words/presets into a generator prompt; reference track → tempo/key/energy analysis | Influenced by the taste index. |
| Your voice | Train a voice model on ~10 min of AirPods audio (after denoise/enhance); zero-shot Seed-VC as fallback | **License check required** before choosing RVC vs Seed-VC. |
| Word timeline | Stem split + forced alignment → word timestamps; L# = lyric line, B# = bar | Drag to stretch/shorten, add pauses: instant rough preview (time-stretch), then a "polish" button re-sings via Repaint. |
| Plain-English edits | LLM → structured edit commands (e.g. `insert(fx="bass drop", at="L12.w4")`) | Typed chat box. |
| Taste index | Local profile from keep/skip/edit behaviour + thumbs up/down (ratings weigh more) | Biases style prompts toward bass-heavy rock/pop/rap blends. Never names or imitates artists. |
| TikTok clips | Hook finder + ffmpeg 9:16 render | Default: animated lyric captions. Options: AI visuals (slow, overnight), or his own video with captions/music. Also captions/hashtags. |

## Milestones
1. **Lyrics-to-song test on his Mac** (now). Install ACE-Step 1.5, generate a ~3 min rap/sung test song, and measure time and peak memory. This decides which generator and settings we use.
2. Minimal SwiftUI app: paste lyrics, style box, render queue, playback.
3. Word timeline: alignment, L#/B# grid, rough stretch + Repaint polish.
4. Chat edits + lyric polish (local LLM).
5. Voice cloning (record 10 min, train, apply).
6. TikTok clips.
7. Taste index (logging starts in milestone 2 so it has data).

## Open risks
- ACE-Step on 8 GB is unverified; community reports show OOM on M2 Air without tweaks. Fallbacks: shorter segments stitched together, DiffRhythm, or CPU offload with overnight renders.
- Voice-model licenses (Seed-VC, RVC, pretrained bases) for commercial use.
- Not using the `PYTORCH_MPS_HIGH_WATERMARK_RATIO=0.0` trick by default, since it can destabilize macOS.

## Memory guard (Kaleb's request, 2026-10-17)
Seen during the first test: Python went over 9 GB on the 8 GB Mac (macOS lets it spill into compressed memory and swap). Every model run gets a guard:
- A watchdog outside the model process checks its memory footprint and macOS memory pressure about once a second. At a soft limit (~6 GB) it pauses or cancels the job cleanly; at a hard limit (~7.5 GB) or critical memory pressure it kills the job and reports why.
- It also stops the job if free disk drops under ~5 GB (swap lives on disk).
- PyTorch's own GPU cap stays on: `PYTORCH_MPS_HIGH_WATERMARK_RATIO` is set below 1.0, never 0.0.
- macOS ignores the usual Unix memory limits (setrlimit), so the watchdog is required.
- When a job hits the limit, it retries automatically with lighter settings (shorter chunks, CPU offload).

## Use the whole M2 chip + keep models on SSD (Kaleb's request, 2026-10-17)
- **GPU:** run models on MLX (Apple's own framework) wherever possible instead of PyTorch-MPS. Port ACE-Step's DiT to MLX (its LM side already uses MLX on Mac).
- **Quantize:** 8-bit (and 4-bit trial) weights for the music model. Expected cut from ~4.8 GB to ~1.5–2.5 GB. Biggest single memory win; quality to be checked by ear.
- **Neural Engine:** only reachable through Core ML conversion. Use it where proven: speech/lyric alignment (WhisperKit / Core ML Whisper), possibly stem separation and the text encoder. A Core ML port of the music model is a later experiment (Apple did it for Stable Diffusion).
- **SSD streaming:** the new projects we found (mac-code, NunSpark, flash-moe, SwiftLM) stream "mixture of experts" LLM weights. Use them for the chat/edit LLM, so a bigger model can run in ~1.5 GB of RAM. The music model is a dense model, so for it use memory-mapped weights + layer-by-layer loading from SSD (only the active block in RAM). That's slower, but overnight renders are fine.
- Engine order of preference per component: MLX quantized → Core ML (ANE) → PyTorch-MPS with offload.

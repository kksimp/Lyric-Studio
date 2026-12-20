# Rewriting Lyric Studio in AIL: an estimate for 20 lanes

Research only, 2026-12-19. Nothing was rewritten. Measured against the newest app
branch (`claude/project-thread-iqdd3z`), AIL `main` (fb62a4c7) and ail-llm `main` (3252f1b).

## Short answer

| how far "in AIL" goes | lane-weeks | calendar with 20 lanes |
|---|---|---|
| A. App and glue in AIL; the AI models stay as they are (acestep.cpp, Python) and are called as programs | 28 to 38 | **3 to 5 weeks** |
| B. A, plus the models ail-llm nearly runs already (lyric assistant, ACE-Step planner and text encoder) | 32 to 44 | **4 to 6 weeks** |
| C. Everything in AIL: every model, codec and the voice training | 85 to 110 | **2.5 to 3.5 months**, with real risk on speed and voice training |

Twenty lanes do not divide the work by twenty. The limits are the one 8 GB Mac (the only
place a GPU result or a "does it sound the same" check can run), the order things must be
built in, and Kaleb's ears as the final test of every model.

## What there is to port

| part | size | leans on |
|---|---|---|
| App (`app/`, SwiftUI) | 15,700 lines, 67 files; about 90 uses of sliders, lists, sheets, menus, drag and drop, text editors | AppKit, AVFoundation, CoreAudio, notifications, `.lyric` file type |
| Glue (`engine/*.py`) | 11,400 lines, 46 files | NumPy, librosa, pyworld, PIL, ffmpeg (MP3, AAC, H.264 MP4, FLAC, 16/24/32-bit WAV) |
| Engine patches | 70 lines on acestep.cpp and ggml | |
| AI models | 11 | see below |

The models: ACE-Step 1.5 (2B diffusion transformer, 4B and 0.6B planners, Qwen3 text
encoder, audio VAE, with repaint and the lego region patch), Qwen3.5 4B lyric assistant,
Whisper large-v3-turbo, wav2vec2 word aligner, htdemucs vocal split, Seed-VC voice copier
(and its fine-tuning), CLAP listener, FLUX.2 klein 4B cover art, the dereverb net.

## What AIL has today

- **Windows:** `std.app` draws with a native host (on macOS that host is itself SwiftUI). It
  has 8 building blocks (label, button, one-line field, toggle, row, column, spacer, canvas).
  There's no slider, list, sheet, menu bar, multi-line editor, drag and drop or file type.
  They would be drawn on the canvas, as ail-edit and garlic do, or added to AIL first.
- **Sound:** `std.audio` mixes, reads and writes 16-bit WAV, reads FLAC, resamples linearly,
  and plays or streams through a host. No FFT, no MP3, AAC or FLAC writer, no 24-bit or
  float WAV.
- **Video:** decodes WebM/VP9 only. No H.264 or MP4 writer for the TikTok clips.
- **Models:** ail-llm runs language models fast (decode matches or beats mlx-lm and
  llama.cpp on the M2) and already reads Qwen 3.5 and Qwen3 files. Its fast GPU path is
  built for quantized decoding one token at a time. Its batched (prompt) speed is 30 to 55%
  behind, and diffusion, VAEs, Whisper and Demucs are all batched float work. Nothing in
  ail-llm runs audio or image models yet.
- **Pace for reference:** ail-llm grew to 75,000 lines of AIL and 442 pull requests in 21
  days. The AIL language repo merges about 36 pull requests a day.

## Work, in lane-weeks

| work | lane-weeks | in option |
|---|---|---|
| UI blocks AIL lacks (slider, list, sheet, menu, editor with styled words, drag and drop, file type) | 4 to 6 | A, B, C |
| Port the 67 screens and app logic | 10 to 12 | A, B, C |
| Port the 46 glue scripts, with a sound toolkit (FFT and STFT, good resampler, pitch, limiter, loudness) | 10 to 14 | A, B, C |
| Wire it up, keep the tests, listening checks | 4 to 6 | A, B, C |
| Lyric assistant, planner and text encoder on ail-llm | 4 to 6 | B, C |
| Fast float GPU kernels for batched work (matrix, attention, 1-D convolution) | 6 to 8 | C, first on the critical path |
| ACE-Step diffusion transformer, sampler, repaint, lego | 8 to 10 | C |
| ACE-Step VAE (encode and decode within 8 GB) | 3 to 4 | C |
| Whisper, wav2vec2 aligner | 5 | C |
| htdemucs | 4 | C |
| Seed-VC voice copier (running it) | 5 to 6 | C |
| Seed-VC training (needs training support in AIL, which doesn't exist) | 8 to 12 | C, riskiest |
| CLAP, FLUX.2 klein, dereverb | 9 to 10 | C |
| MP3, AAC and H.264/MP4 writers, FLAC writer | 6 to 8 | C (else keep ffmpeg) |

## How the work runs (Kaleb, 2026-12-19)

- Cloud containers write and test most of the code. GPU kernels are checked for
  correctness there on lavapipe (Mesa's CPU Vulkan driver), as AIL's own `std.gpu` tests
  are; screens are checked headless with `std.app`'s `script` (std.app.11).
- The Mac runs only the final gates: Metal speed, memory within 8 GB, and the listening
  checks.
- Anything missing in AIL or ail-llm is fixed by a pull request to kksimp/ail or
  kksimp/Ail-LLM, through their own gates.

The calendar figures above assume this.

## Why 20 lanes don't make it 20 times faster

1. **One Mac with 8 GB.** Correctness checks run in the cloud, but speed and memory can only
   be measured on Kaleb's M2, one big model at a time, so tuning queues there.
2. **Order.** The float GPU kernels come before the fast models. The UI blocks come before
   most screens.
3. **Sound must match by ear.** ail-llm checks itself token for token against a reference.
   Diffusion can't match bit for bit, so every model needs an A/B listen by Kaleb.
4. **Speed.** acestep.cpp takes about 10 minutes a song now. A first AIL version is likely
   slower until tuned, as ail-llm's prompts still are.
5. **AIL changes go through the AIL repo** and its Mac gate, so missing language features
   queue there.
6. **A moving target.** The Swift app gets new features daily. A port needs a freeze, or it
   chases them.

## Recommendation

Start with option A, then B, and treat C as a later, separate project. Before committing 20
lanes, run a one-week pilot with 3 lanes: one real screen (the beat step) on `std.app`, one
glue script with the FFT toolkit, and the ACE-Step VAE decoder on the GPU. The pilot gives
real numbers for UI effort and diffusion speed, and the estimate above can be redone from
them.

Before C: check the licence of each model's code before porting it (Seed-VC especially),
and whether AGPL (ail-llm) fits the app.

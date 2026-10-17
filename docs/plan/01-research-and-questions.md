# AI music app: first research pass and Round 1 questions

_Started 2026-10-17. Goal: a macOS app where you paste lyrics, pick a style, and AI makes the song (sung in an AI voice or an AI version of your voice). You edit it on a word-by-word timeline, address spots like "bar 12, word 4", talk to it in plain English, and it cuts TikTok clips for every song._

## The honest headline about 8 GB

8 GB is tight for this, but workable if the app runs **one model at a time** and unloads it before the next step. The song generator is the hungriest piece. Community reports say even a 16 GB Mac only runs ACE-Step 1.5's small "turbo" model without its helper language model, and people on M2 Airs have hit out-of-memory errors ([M2 Air report](https://en.bioerrorlog.work/entry/ace-step-15-local-m2-macbook), [ACE-Step UI write-up](https://lilting.ch/en/articles/ace-step-ui-local-music-generation)). That's unverified on 8 GB, so the first real task is a quick benchmark on your actual Mac.

My suggestion: design the app so every heavy step can run **either locally or on a rented GPU** (pay-per-minute, cents per song). Start local for the light steps, test how far the heavy ones get on your machine, and keep cloud as a switch, not a dependency.

## The building blocks (all open source)

| Job | Best current pick | Why / notes |
|---|---|---|
| Lyrics + style → full song with vocals | **ACE-Step 1.5** ([repo](https://github.com/ace-step/ACE-Step), [paper](https://arxiv.org/pdf/2602.00744)) | MIT license, supports Mac, fast. Has **Repaint** (regenerate one time range in place), **Retake**, **Cover** (restyle), and lyric-line edits ([feature guide](https://help.scenario.com/articles/8442039029-ace-step-1-5-edit-the-essentials)). Repaint is the key to "change just bar 12". |
| Backup song generators | DiffRhythm (Apache 2.0, ~8 GB, fast drafts), YuE / LeVo 2 (good lyric-following but ~16–24 GB, Linux-first) | [comparison](https://songcreator.pro/blog/best-open-source-ai-music-models), [YuE/ACE-Step cloud guide](https://www.spheron.network/blog/deploy-open-source-ai-music-generation-gpu-cloud-2026/) |
| Turn the AI vocal into **your** voice | **Seed-VC** singing model (~200M params, 44.1 kHz, zero-shot from a short clip of you, has a Mac install path) | [paper](https://arxiv.org/pdf/2411.09943). Repo looks archived (last push Apr 2025), so we'd fork it, which your rules allow. RVC is the alternative if we train a model on ~10 min of you talking/humming. |
| Split vocals from instruments | Demucs / similar stem separators | Lets us edit the vocal and the beat separately. |
| Find exactly when each word is sung | WhisperX-style forced alignment | Gives word-level timestamps, which power the line-by-line editor, "word 4" addressing, and TikTok captions. |
| Stretch / shorten a word, add pauses | Rubber Band (time-stretch library) + crossfades | Small stretches done directly; big changes re-sung via ACE-Step Repaint. |
| Understand "at bar 12, word 4, add a bass drop" | A small local LLM, or Claude via API | The LLM doesn't make audio; it translates your sentence into a structured edit ("insert bass-drop sample at 0:41.2, duck vocals 2 beats"). |
| TikTok clips | ffmpeg + the word timestamps + a "hook finder" (loudness/chorus detection) | Auto-picks the catchiest 15–30 s, burns in animated karaoke captions, renders 9:16 video. |

## Big-models-in-small-RAM (your rule #2)

New projects stream model weights from the SSD instead of holding them all in RAM, building on Apple's "LLM in a flash" research. Most promising for 8 GB:

- **mac-code**: ran a 35B MoE model on a 16 GB Mac using ~1.4 GB of RAM at ~1.5 tokens/sec ([link](https://www.sourcepulse.org/projects/26942292)).
- **NunSpark**: streams MoE experts from disk, built around Qwen3-30B-A3B ([PyPI](https://pypi.org/project/nunspark/0.8.0/)).
- **SwiftLM**: Swift + Metal server with experimental SSD streaming, a natural fit for a native Mac app ([link](https://www.sourcepulse.org/projects/27728520)).
- **flash-moe**: the 400B-on-iPhone demo, too big for us but the same idea ([TweakTown](https://tweaktown.com/news/110610/the-iphone-17-pro-can-run-a-400b-parameter-large-language-model-on-device-by-streaming-weights-from-the-ssd/index.html)).

None has a confirmed 8 GB benchmark. For our use (turning short sentences into edit commands) speed matters more than size, so a 3–4B model in MLX at 4-bit (~2–3 GB) is the safe default, with a streamed 30B as an experiment. Background: [MLX/local LLM on Mac guide](https://hermes-agent.nousresearch.com/docs/guides/local-llm-on-mac).

## How the app could work (first sketch)

1. **Write**: paste lyrics. App labels sections (verse, chorus, bridge) and numbers every bar and word.
2. **Style chat**: it asks a few questions (genre, mood, tempo, reference artists, male/female/your voice) and proposes a style prompt you can tweak.
3. **Generate**: ACE-Step makes 2–3 takes; you pick one.
4. **Analyze**: split stems, align every word to the audio, detect bars and beats.
5. **Edit timeline**: lyrics shown line by line on a grid. Drag a word longer/shorter, drop in pauses, click a bar to Repaint it, or type/say "make the chorus hit harder" or "x12 word 4: bass drop".
6. **Your voice**: run the vocal stem through Seed-VC with your voice sample.
7. **Export**: full mix, stems, and auto-cut TikTok clips with captions.

Native SwiftUI front end, with the AI models in a Python helper process the app starts and stops (keeps RAM free).

## Round 1 questions

Answer as briefly as you like, e.g. "1b, 2: M2, 3c...". Skip anything you're unsure of.

**Your machine**
1. Which Mac and chip? (e.g. MacBook Air M1/M2/M3/M4, or Intel)
2. How much free disk space? (models can take 10–40 GB)
3. Is spending a little on cloud GPU OK for the heavy steps? a) no, local only  b) yes, a few dollars a month  c) whatever it takes

**Your music**
4. What genres? (list a few, or name 2–3 artists you'd want to sound like)
5. Mostly full songs, or also short hooks/snippets made for TikTok?
6. Do you have lyrics written already, or do you want AI help writing/polishing them too?

**Your voice**
7. Voice preference: a) AI voices only  b) AI version of my voice  c) both, choose per song
8. Can you record ~1–10 min of yourself talking or humming for voice cloning?

**Control vs automation**
9. For a new song, how hands-on? a) one click, then tweak  b) step-by-step with choices at each stage  c) both modes
10. Should "bar 12, word 4" count bars of music (musician style) or lines of lyrics (line 12, word 4)? Or both?
11. Talk to it by typing, by voice, or both?

**Skills**
12. Any music experience? (instruments, GarageBand/FL/Logic, music theory) None is fine.
13. Coding: should I build it all, or do you want to code parts yourself?

**TikTok**
14. What should clips look like? a) lyric captions over a simple animated background  b) AI-generated visuals  c) clips of you (app adds captions/music)
15. Do you want the app to also write captions/hashtags and suggest which clip to post?

**Scope**
16. Is this just for you, or might you share/sell it later? (affects which licenses we can use)

## Kaleb's answers (Round 1)

- Q1 chip: M2 (8 GB)
- Q2 cloud: Local only (no cloud GPU spend)
- Q3 output: Both (full songs + auto-cut hooks)
- Q4 lyrics help: Polish only
- Q5 voice: Both (AI voices + his cloned voice, per song)
- Q6 voice sample: About 10 min (train a closer clone)
- Q7 workflow: Both modes (quick one-click default + detailed step-by-step)
- Q8 addressing: Both (L12 = lyric line, B12 = music bar)
- Q9 interface: Typing (chat box)
- Q10 experience: New to both music and coding (plain-language app; Claude builds all code)
- Q11 TikTok look: Mix (lyric captions default; AI visuals and own-video as options)
- Q12 scope: Sell the songs (app stays personal; every model must allow commercial use of output)

Still open (typed): free disk space; genres / reference artists.

### What Round 1 means for the plan
- Local-only on an M2 with 8 GB: the make-or-break test is whether ACE-Step 1.5's small turbo model runs on his Mac at all, and how slow it is. Everything else (alignment, stems, voice conversion, small LLM, ffmpeg) is known to fit when run one at a time.
- Selling songs: only commercially usable models. ACE-Step 1.5 (MIT) and DiffRhythm (Apache 2.0) qualify; YuE2 (reportedly non-commercial weights) is out. Seed-VC and RVC licenses need checking before use.
- About 10 min voice sample: train a dedicated voice model (RVC-style) rather than relying only on zero-shot.
- AI-visual TikTok clips will be slow locally; captions-first is the default.
- Disk space: not a constraint (Kaleb will free space as needed)
- Genre: bass-heavy rock/pop/rap blends; no copying specific artists. Wants a **personal taste index**: the app learns what he keeps, rates, and edits, and biases future style suggestions toward it.

## Kaleb's answers (Round 2)

- R2-1 wait time: Overnight is fine (queue songs, slower high-quality settings OK)
- R2-2 fallback: Upgrade Mac later (build local-first, plan for 16GB+ eventually; keep model choice swappable)
- R2-3 style input: All (own words first, plus presets and reference tracks)
- R2-4 stretch preview: Rough instant preview, then polish button re-sings
- R2-5 app type: Native Mac app (SwiftUI front end + Python model helper)
- R2-6 first milestone: Lyrics to song (also the 8GB feasibility test)
- R2-7 recording mic: AirPods (add noise cleanup / enhancement before voice training)

## Kaleb's answers (Round 3)

- R3-1 macOS: Tahoe (26)
- R3-2 vocals: Mix in one song (rapped verses + sung hooks, per-section tags)
- R3-3 song length: About 3 min
- R3-4 taste index learning: Both (implicit keep/skip/edit + explicit thumbs, ratings weighted more)
- R3-5 run on Mac: Yes, Claude runs setup and tests directly on his Mac (Remote Control in ~/Documents/Projects)

Full plan: [02-plan.md](02-plan.md)

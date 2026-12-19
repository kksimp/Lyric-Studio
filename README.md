# Music

A native macOS app for making music with AI, built to run entirely on an M2 Mac with 8 GB of RAM: paste lyrics, pick a style, and get a full song sung by an AI voice or a clone of your own. Then edit it word by word, give changes in plain English, and cut TikTok clips.

- Plan: [docs/plan/02-plan.md](docs/plan/02-plan.md)
- Verified model picks and test results: [docs/plan/03-verified-stack.md](docs/plan/03-verified-stack.md)
- Research and Q&A: [docs/plan/01-research-and-questions.md](docs/plan/01-research-and-questions.md)

## What's here
- `app/`: **Lyric Studio**, the SwiftUI app. Songs sit in a sidebar under In progress and Released. A song opens on the lyric builder, where the AI suggests sections and you tap to accept. Next goes to the beat step: style, Draft or Final, progress, play, export. Songs are `.lyric` files, registered as the app's file type.
  Build and install it with `app/build.sh --install` (to `~/Applications`). Tests: `cd app && swift test`.
  Safety nets: every save keeps a copy of the version it replaces (History button, top right of a song, has Restore), and the Disk and models button in the sidebar toolbar shows what takes space and deletes it after asking. Edit step shortcuts: Space plays or pauses, ← and → step between words, ⌘B bakes (Best quality), ⇧⌘B bakes (Fast).
- `engine/`: the local music engine, acestep.cpp on Metal plus a memory guard. Set it up with `engine/setup.sh`. See [engine/README.md](engine/README.md).
- `.github/workflows/ci.yml`: on every push and pull request, `swift test` for the app (macOS runner) and `pytest` for the engine's fast checks (`engine/tests/test_fast.py` runs `test_units.py`; no models needed). `test_chat.py` and `test_features.py` need the real models and a rendered take, so they stay manual on the Mac.
- `docs/engine-results.md`: every test run on the M2 with 8 GB: times, memory, Whisper lyric scores, and the fixes.

Songs live in `~/Music/Lyric Studio/Songs/`, and their renders in `~/Music/Lyric Studio/Renders/`.

## Third-party models and licenses

The songs are meant to be sold, so every model that shapes the audio must allow commercial use of its output. This table is what the repo already records; it is not legal advice, and each LICENSE file should be re-read before a real release (see [docs/plan/03-verified-stack.md](docs/plan/03-verified-stack.md)).

| Piece | Used for | License | Recorded in |
|---|---|---|---|
| ACE-Step 1.5 (via acestep.cpp) | The song itself: planner, song model, sound decoder | MIT; the model card allows commercial use of output | engine/README.md, docs/plan/03-verified-stack.md |
| Qwen3.5 4B (MLX, 4-bit) | Lyric suggestions, chat edits | Apache-2.0 | engine/setup.sh |
| Demucs (MLX) | Splitting vocals from the music | MIT | engine/README.md |
| Whisper large-v3-turbo | Hearing which words were sung | MIT (OpenAI release), not yet written down in the repo: check the model card | n/a |
| wav2vec2 base 960h (torchaudio) | Putting words on their syllables | MIT weights | engine/README.md |
| FLUX.2 klein 4B (mflux, 4-bit) | Album art and TikTok backgrounds | Apache-2.0 | engine/release.py, engine/setup.sh |
| Real-ESRGAN (ncnn) | Sharpening covers to 3000x3000 | BSD-3 | engine/setup.sh |
| WORLD vocoder (pyworld) | Auto-tune pitch tracking | pyworld MIT; WORLD modified BSD | engine/setup.sh |
| Rubber Band (CLI) | Auto-tune pitch shifting | GPL; using the tool doesn't affect the songs | engine/setup.sh |
| ffmpeg | Mastering, clips, video | LGPL/GPL tool; the output is yours | docs/plan/03-verified-stack.md |
| Seed-VC | Singing a take in your own voice | GPL-3.0 code and weights; the songs are yours to sell, but redistributing the app would carry GPL terms | engine/README.md |
| Built-in drum kit and effects | Sounds added in the editor | Synthesized here, no samples, so no license | engine/README.md |
| CMU Pronouncing Dictionary (optional, not shipped) | Lyric map: which syllable of a long word is stressed (`--dict`, off by default) | BSD-style: use and redistribution allowed, commercial included, keep the copyright notice with any copy | studio/src/lyricmap/dict.ail |

Left out on purpose: YuE (non-commercial weights), MusicGen (non-commercial, instrumental only), MiniMax-Music (revenue cap), and MMS_FA (non-commercial).

## License

All rights reserved: see [LICENSE](LICENSE). The app stays personal. Third-party pieces keep their own licenses (table above).

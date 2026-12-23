# Third-party pieces in Lyric Studio (the AIL app)

What the AIL app (`studio/`) is built from and what it runs, with each licence. The songs
are meant to be sold, so every model that shapes the audio must allow commercial use of
its output. Checked 2026-12-20 against `main` and each model's Hugging Face card; this is
not legal advice, and each licence should be read again before a real release.

The app stays personal (see [LICENSE](LICENSE)). The notice duties below only start if
the app or its model files are ever given to someone else.

## Built from

| Piece | Used for | Licence | Notes |
|---|---|---|---|
| [AIL](https://github.com/kksimp/ail) and its std (pinned in `studio/.ail-version`) | The language, the compiler and every std module the app uses (`std.kit` widgets, `std.audio` FFT, limiter, resampler, WAV/FLAC/MP3 writers, pitch, `std.image`, `std.font`, `std.jpeg`, `std.video`) | Apache-2.0 with a Runtime Library Exception | The exception covers std code compiled into the app. Some std files are ports of other projects (fdlibm, WORLD, Brotli, libopus and libvpx tables, Unicode data and others), listed with their notices in AIL's `NOTICE`; keep that file with any copy of the app. |
| [ail-llm](https://github.com/kksimp/Ail-LLM) | Runs the models below as a separate program (`ail-llm demucs`, `clap`, `dereverb`, `fa-serve`, `seedvc`) | AGPL-3.0 | Kaleb's own project. The app starts it as a program and doesn't link it, so the app's licence is unaffected. Its output (stems, tags, timings, audio) is yours. |
| Built-in drum kit, 808s, synths and effects | Sounds in the editor and the score-first beats | No licence needed | Synthesized in code, no samples. "Keep this beat" cuts its kit from your own take. |

## Models

Each runs locally. "How it runs" is what `main` does today.

| Model | Used for | Licence (weights) | How it runs |
|---|---|---|---|
| ACE-Step 1.5 (2B SFT, turbo, 4B and 0.6B planners, GGUF) | The song: planner, music model, blends, re-sings | MIT; output may be sold | ail-llm (`ail-llm ace-lm/ace-synth`) |
| Qwen3.5 4B (MLX, 4-bit) | Lyric suggestions, chat edits, lyric map mood | Apache-2.0 | ail-llm (`ail-llm --chat`) |
| HTDemucs (`adefossez/HTDemucs`) | Splitting vocals, drums, bass and other | MIT (Demucs) | ail-llm |
| LAION CLAP (`laion/larger_clap_general`) | Instrument, sound and mood words for profiles and deep listen | Apache-2.0 | ail-llm |
| dereverb_room (anvuew, BS-RoFormer ONNX) | Removing room sound before the voice copier | GPL-3.0 weights; the audio it makes is yours | ail-llm |
| Whisper large-v3-turbo | Hearing which words were sung | MIT | ail-llm (`ail-llm whisper`) |
| wav2vec2 base 960h (`facebook/wav2vec2-base-960h`) | Putting words on their syllables | Apache-2.0 | ail-llm (`fa-serve`). The old engine used torchaudio's copy, recorded as MIT. |
| FLUX.2 klein 4B | Album art and TikTok backgrounds | Apache-2.0 | ail-llm (`ail-llm flux`) |
| Real-ESRGAN x4plus | Sharpening covers to 3000x3000 | BSD-3-Clause | ail-llm (`ail-llm esrgan`) |
| Seed-VC (singing DiT, BigVGAN, CAMPPlus, RMVPE, Whisper-small encoder) | Singing a take in your own voice | GPL-3.0 code and weights; the songs are yours to sell, but giving the model to others carries GPL terms | ail-llm (`seedvc weights`, `run`, `sim`, `train`) |

Left out on purpose: YuE (non-commercial weights), MusicGen (non-commercial), MiniMax-Music
(revenue cap), MMS_FA (non-commercial).

## Data and fonts

| Piece | Used for | Licence | Notes |
|---|---|---|---|
| Whisper's word list (`studio/data/multilingual.tiktoken`, OpenAI) | Turning what Whisper hears into words | MIT (`multilingual.tiktoken.LICENSE` beside it) | Shipped with the app, unchanged from openai-whisper 20250625 |
| Rhyme list (`studio/data/rhymes.txt`): words from SCOWL grouped by their sounds in the CMU Pronouncing Dictionary | Rhyme ideas and checks (`studio/src/glue/sounds`) | Both allow use, change and sale with their notices kept (`rhymes.LICENSE` beside it) | Shipped with the app; made by `studio/tools/gen_rhymes.py` |
| Anton and Poppins ExtraBold fonts (`studio/data/fonts`) | The lettering of the TikTok video looks other than Classic (`studio/src/release/clip_style.ail`) | SIL Open Font License 1.1 (`Anton.LICENSE`, `Poppins.LICENSE` beside them): free to use, ship and embed in videos, commercial ones too; the fonts can't be sold on their own | Shipped with the app, unchanged, from github.com/google/fonts |
| CMU Pronouncing Dictionary (optional, not shipped) | Lyric map stress (`--dict`, off by default) | BSD-style; keep its copyright notice with any copy | `studio/src/lyricmap/dict.ail` |
| Arial Black, Arial Bold Italic (macOS system fonts) | Lettering on covers and TikTok clips | Apple's macOS licence; read from the system, not shipped | Text drawn into an image is fine for personal and commercial art. Linux falls back to DejaVu Sans (free licence). |
| Lora, cut to ASCII (`studio/src/release/testdata/lora-ascii.ttf`) | The cover lettering test only | SIL OFL 1.1 (`OFL.txt` beside it) | Not used by the app. |

## Gone from the app

The Swift app and Python engine used these; the AIL app no longer runs them.

| Was | Replaced by |
|---|---|
| ffmpeg and ffprobe (LGPL/GPL) | `studio/src/afile` and AIL `std.audio`: decode, encode, resample, cut, splice, loudness, stretch. The resampler matches ffmpeg's output from measurements, with no ffmpeg code. |
| Rubber Band (GPL) | PSOLA auto-tune in AIL (`studio/src/vocalfx/psola.ail`) |
| pyworld / WORLD (MIT / BSD) | AIL's `std.audio.pitch` DIO and StoneMask, a port of WORLD (its BSD notice is in AIL's `NOTICE`) |
| Pillow, sips | `std.image`, `std.font`, `std.jpeg` |
| PyTorch for Demucs, CLAP, dereverb, the aligner and Seed-VC | ail-llm |
| `mlx_lm` and `mflux` (MIT), acestep.cpp and `realesrgan-ncnn-vulkan` (MIT) | ail-llm |
| `defaults` | `studio/src/plist` reads the settings file directly |

Still macOS programs until AIL has them (kksimp/ail#2843): `open`, `caffeinate`, `sysctl`.
The Vorbis, Ogg and AIFF readers (AIL's `std.audio.vorbis`, `ogg`, `aiff`) are written from the public
specifications, with no third-party code. The Apple Lossless decoder
(`std.audio.alac`) is a port of [Apple's reference source](https://github.com/macosforge/alac)
(Apache-2.0).

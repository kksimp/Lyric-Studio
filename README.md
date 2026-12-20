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

The AIL app's models, tools, data and fonts, each with its licence, are in [THIRD-PARTY.md](THIRD-PARTY.md), with what the port removed (ffmpeg, Rubber Band, pyworld, Pillow, PyTorch for most models). The songs are meant to be sold, so every model that shapes the audio must allow commercial use of its output. The Swift app and Python engine on the `swift-legacy` branch keep the old table in their README.

## License

All rights reserved: see [LICENSE](LICENSE). The app stays personal. Third-party pieces keep their own licenses ([THIRD-PARTY.md](THIRD-PARTY.md)).

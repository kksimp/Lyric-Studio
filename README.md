# Lyric Studio

A macOS app for making music with AI, built to run entirely on an M2 Mac with 8 GB of RAM: paste lyrics, pick a style, and get a full song sung by an AI voice or a clone of your own. Then edit it word by word, give changes in plain English, and cut TikTok clips.

Since 2026-12-20 the app on `main` is written in [AIL](https://github.com/kksimp/ail) (`studio/`). The SwiftUI app and Python engine it replaced are on the `swift-legacy` branch.

## What's here

- `studio/`: **Lyric Studio in AIL**, the app. See [studio/README.md](studio/README.md).
  - Build and install on the Mac: `studio/run.sh app --install` puts `Lyric Studio AIL.app` in `~/Applications` (see [docs/ail-cutover.md](docs/ail-cutover.md)).
  - Download the models on a new computer: `studio/run.sh models`. They go in the engine folder, set in Settings (default `~/Documents/Projects/music/engine`).
  - Run it from the checkout: `studio/run.sh --window`. Tests: `studio/run.sh test`.
  - The first run clones and builds the AIL commit pinned in `studio/.ail-version` (a few minutes).
- `.github/workflows/ci.yml`: on `main` and pull requests, `studio/run.sh test` on Linux.

Songs live in `~/Music/Lyric Studio/Songs/`, and their renders in `~/Music/Lyric Studio/Renders/`.

## Docs

- Current: [studio/README.md](studio/README.md) (the code, module by module), [docs/ail-cutover.md](docs/ail-cutover.md) (installing the AIL app and what is left before it replaces the Swift app), [THIRD-PARTY.md](THIRD-PARTY.md).
- The port: [docs/ail-port-plan.md](docs/ail-port-plan.md) (the bar, the lanes) and [docs/ail-rewrite-estimate.md](docs/ail-rewrite-estimate.md) (the estimate it started from).
- History, written for the Swift app and kept as they were: [docs/plan/](docs/plan/) (01 research and Q&A, 02 plan, 03 verified models, 04 Amuse release rules, which still apply, 08 the line editor and re-sing, 09 track layout) and [docs/engine-results.md](docs/engine-results.md) (test runs on the M2).

## Third-party models and licenses

The AIL app's models, tools, data and fonts, each with its licence, are in [THIRD-PARTY.md](THIRD-PARTY.md), with what the port removed (ffmpeg, Rubber Band, pyworld, Pillow, PyTorch for most models). The songs are meant to be sold, so every model that shapes the audio must allow commercial use of its output. The Swift app and Python engine on the `swift-legacy` branch keep the old table in their README.

## License

All rights reserved: see [LICENSE](LICENSE). The app stays personal. Third-party pieces keep their own licenses ([THIRD-PARTY.md](THIRD-PARTY.md)).

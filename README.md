# Lyric Studio

A macOS app for making music with AI, built to run entirely on an M2 Mac with 8 GB of RAM: paste lyrics, pick a style, and get a full song sung by an AI voice or a clone of your own. Then edit it word by word, give changes in plain English, and cut TikTok clips.

Since 2026-12-20 the app on `main` is written in [AIL](https://github.com/kksimp/ail) (`studio/`). `main` holds everything the app needs; the SwiftUI app and Python engine it replaced are kept in `app/` and `engine/` (also on the `swift-legacy` branch).

## What's here

- `studio/`: **Lyric Studio in AIL**, the app. See [studio/README.md](studio/README.md).
  - Build and install on the Mac: `studio/run.sh app --install` puts `Lyric Studio AIL.app` in `~/Applications`, beside the Swift `Lyric Studio.app` (see [docs/ail-cutover.md](docs/ail-cutover.md)).
  - Run it from the checkout: `studio/run.sh --window`. Tests: `studio/run.sh test`.
  - The first run clones and builds the AIL commit pinned in `studio/.ail-version` (a few minutes).
- `engine/`: the engine folder. The AIL app uses it for acestep.cpp, the models and the Python jobs not ported yet (listed in [docs/ail-cutover.md](docs/ail-cutover.md)). Set it up with `engine/setup.sh` (builds acestep.cpp and downloads the models). The app finds the folder through Settings (default `~/Documents/Projects/music/engine`). [engine/README.md](engine/README.md) describes the Python engine as the Swift app used it.
- `app/`: the SwiftUI app the port replaced, the same as on `swift-legacy`, kept so it can come back. It is no longer built or tested on `main`; work on it happens on `swift-legacy`.
- `.github/workflows/ci.yml`: on `main` and pull requests into it, `studio/run.sh test` on Linux. The Swift and engine checks run only for `swift-legacy` and the old app branches.

Songs live in `~/Music/Lyric Studio/Songs/`, and their renders in `~/Music/Lyric Studio/Renders/`. Both apps use the same folders.

## Docs

- Current: [studio/README.md](studio/README.md) (the code, module by module), [docs/ail-cutover.md](docs/ail-cutover.md) (installing the AIL app and what is left before it replaces the Swift app), [THIRD-PARTY.md](THIRD-PARTY.md).
- The port: [docs/ail-port-plan.md](docs/ail-port-plan.md) (the bar, the lanes) and [docs/ail-rewrite-estimate.md](docs/ail-rewrite-estimate.md) (the estimate it started from).
- History, written for the Swift app and kept as they were: [docs/plan/](docs/plan/) (01 research and Q&A, 02 plan, 03 verified models, 04 Amuse release rules, which still apply, 08 the line editor and re-sing, 09 track layout) and [docs/engine-results.md](docs/engine-results.md) (test runs on the M2).

## Third-party models and licenses

The AIL app's models, tools, data and fonts, each with its licence, are in [THIRD-PARTY.md](THIRD-PARTY.md), with what the port removed (ffmpeg, Rubber Band, pyworld, Pillow, PyTorch for most models). The songs are meant to be sold, so every model that shapes the audio must allow commercial use of its output. The Swift app and Python engine on the `swift-legacy` branch keep the old table in their README.

## License

All rights reserved: see [LICENSE](LICENSE). The app stays personal. Third-party pieces keep their own licenses ([THIRD-PARTY.md](THIRD-PARTY.md)).

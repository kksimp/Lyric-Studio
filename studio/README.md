# Lyric Studio in AIL

The port of Lyric Studio (`../app`, Swift, and `../engine`, Python) to
[AIL](https://github.com/kksimp/ail). Plan, the bar (looks and performs identical or
better) and the 20 lanes: [../docs/ail-port-plan.md](../docs/ail-port-plan.md).

    ./run.sh test        every test
    ./run.sh build       build/studio
    ./run.sh FILE.lyric  a song's summary (for now)

AIL is pinned in `.ail-version` (the commit ail-llm pins). The first run builds it into
`.ail-src` (a few minutes).

## Layout

| folder | what | ported from |
|---|---|---|
| `src/song/` | the `.lyric` file: parse, save, repeat markers, sections, stats | `LyricFile.swift` |
| `src/engine/` | engine.py calls: quick commands, section suggestions, render jobs streaming JSON lines, crash explanations, the one-big-job gate, stopping every engine process on quit | `Engine.swift` |
| `src/guard/` | the memory guard: runs a command, stops it (SIGTERM, then SIGKILL) past a footprint limit; `studio guard ... -- CMD` is guard.py's command line | `engine/guard.py`, `Guarded` in `engine/common.py` |
| `src/playback/` | the player (play, pause, seek, scrub, 0.25x to 2x with the pitch kept), WAV streaming from disk, heard-time delay math, transport labels | `Player` in `BeatView.swift`, `OutputDelay.swift` |
| `procx/` | its own package, the only `unsafe` code: SIGTERM and a process's memory footprint through C, until std.proc has them | (new) |
| `src/theme/` | colors (macOS light and dark), fonts, text sizes, section colors, cover gradients | `Theme.swift` |

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

## Lane 12 notes (engine bridge and playback)

- The player plays a take's WAV (the render writes it beside the MP3): lossless. An MP3
  with no WAV beside it is decoded once to a cached WAV by ffmpeg.
- `./run.sh test` builds AIL's audio host once and plays through its silent device.
- Waiting on AIL (pull requests to kksimp/ail): float output and the output delay from the
  audio host (the measured delay is 0 until then; the Settings fine-tune works), carrying on
  when headphones are plugged in or out, an MP3 decoder, `proc` SIGTERM and memory footprint
  (then `procx/` goes away).
- Speed changes use WSOLA in AIL (the Swift app used Apple's time-pitch unit); Kaleb's ear
  decides on the Mac.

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
| `src/theme/` | colors (macOS light and dark), fonts, text sizes, section colors, cover gradients | `Theme.swift` |
| `src/beat/` | the Beat step: style chips, song settings, tempo control and the Double time switch, Draft and Final cards, takes, now-playing bar, the render queue (Queue.json in the Swift app's format) and its sheet; `studio --beat-demo empty\|takes\|job\|queue` opens a demo state. Drawn on stub widgets (`widgets.ail`) until lanes 2 to 4 land | `BeatView.swift`, `BeatPieces.swift`, `TempoControl.swift`, `RenderQueue.swift` |

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

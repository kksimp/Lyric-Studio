# Lyric Studio in AIL

The port of Lyric Studio (`../app`, Swift, and `../engine`, Python) to
[AIL](https://github.com/kksimp/ail). Plan, the bar (looks and performs identical or
better) and the 20 lanes: [../docs/ail-port-plan.md](../docs/ail-port-plan.md).

    ./run.sh test        every test
    ./run.sh build       build/studio
    ./run.sh FILE.lyric  a song's summary (for now)
    ./run.sh lines-demo  the line page with a demo take (lane 9)

AIL is pinned in `.ail-version` (the commit ail-llm pins). The first run builds it into
`.ail-src` (a few minutes).

## Layout

| folder | what | ported from |
|---|---|---|
| `src/song/` | the `.lyric` file: parse, save, repeat markers, sections, stats | `LyricFile.swift` |
| `src/theme/` | colors (macOS light and dark), fonts, text sizes, section colors, cover gradients | `Theme.swift` |
| `src/timing/` | a take's word timing (`.words.json`): read, write, the word under the clock; word edits with ripple | `WordTiming.swift`, the WordEdits helpers in `Layers.swift` |
| `src/tracks/` | the beat grid, `tracks.json`, `rows.json`, `lines/lines.json` and where a take's track folder is | `Tracks.swift` (data; the split job is lane 12's) |
| `src/lines/` | the line-by-line Edit page: card layout, rows, card models, line cards, the word panel, the page (scroll, follow, clicks, drags), demo states (`./run.sh lines-demo [light\|dark] [word] [time]`) | `LineLayout.swift`, `LineCard.swift`, `LineInspector.swift`, `LineEditorView.swift` |

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

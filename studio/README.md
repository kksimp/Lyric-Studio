# Lyric Studio in AIL

The port of Lyric Studio (`../app`, Swift, and `../engine`, Python) to
[AIL](https://github.com/kksimp/ail). Plan, the bar (looks and performs identical or
better) and the 20 lanes: [../docs/ail-port-plan.md](../docs/ail-port-plan.md).

    ./run.sh test        every test
    ./run.sh build       build/studio
    ./run.sh FILE.lyric  a song's summary (for now)
    ./run.sh demo editor a window with the lyric editor and style chips

AIL is pinned in `.ail-version` (the commit ail-llm pins). The first run builds it into
`.ail-src` (a few minutes).

## Layout

| folder | what | ported from |
|---|---|---|
| `src/song/` | the `.lyric` file: parse, save, repeat markers, sections, stats | `LyricFile.swift` |
| `src/theme/` | colors (macOS light and dark), fonts, text sizes, section colors, cover gradients | `Theme.swift` |
| `src/textedit/` | the lyrics editor (text, caret, selection, undo, wrapping, numbered gutter with section bars, macOS keys and mouse), text widths from the host, style and word chips with their flow layout | `LyricTextView.swift`, `BeatPieces.swift` (FlowLayout, StyleChip, style helpers), `Profiles.swift` (chips) |

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

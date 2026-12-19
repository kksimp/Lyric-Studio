# Lyric Studio in AIL

The port of Lyric Studio (`../app`, Swift, and `../engine`, Python) to
[AIL](https://github.com/kksimp/ail). Plan, the bar (looks and performs identical or
better) and the 20 lanes: [../docs/ail-port-plan.md](../docs/ail-port-plan.md).

    ./run.sh test        every test
    ./run.sh build       build/studio
    ./run.sh FILE.lyric  a song's summary (for now)
    ./run.sh demo lyrics suggestions [dark]   a screen's demo state in a window

AIL is pinned in `.ail-version` (the commit ail-llm pins). The first run builds it into
`.ail-src` (a few minutes).

## Layout

| folder | what | ported from |
|---|---|---|
| `src/song/` | the `.lyric` file: parse, save, repeat markers, sections, stats | `LyricFile.swift` |
| `src/theme/` | colors (macOS light and dark), fonts, text sizes, section colors, cover gradients | `Theme.swift` |
| `src/lyrics/` | step 1, the lyric builder: section suggestions with Accept and Undo, Flow & rhyme notes and syllables, the lyrics chat, the editor's numbered gutter; demo states (`studio demo lyrics NAME [dark]`) | `LyricBuilderView.swift`, `LyricPolish.swift`, `LyricChat.swift`, `LyricTextView.swift` |

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

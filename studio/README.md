# Lyric Studio in AIL

The port of Lyric Studio (`../app`, Swift, and `../engine`, Python) to
[AIL](https://github.com/kksimp/ail). Plan, the bar (looks and performs identical or
better) and the 20 lanes: [../docs/ail-port-plan.md](../docs/ail-port-plan.md).

    ./run.sh test        every test
    ./run.sh build       build/studio
    ./run.sh FILE.lyric  a song's summary (for now)
    ./run.sh --window [--demo empty|library|disk]   the window: sidebar, library, disk screen

AIL is pinned in `.ail-version` (the commit ail-llm pins). The first run builds it into
`.ail-src` (a few minutes).

## Layout

| folder | what | ported from |
|---|---|---|
| `src/song/` | the `.lyric` file: parse, save, repeat markers, sections, stats | `LyricFile.swift` |
| `src/theme/` | colors (macOS light and dark), fonts, text sizes, section colors, cover gradients | `Theme.swift` |
| `src/library/` | the song library (list, new, open, save, status, trash, settings, takes and cover facts) and each song's version history | `Library.swift`, `Backups.swift` |
| `src/disk/` | what takes space (models, songs' files, tools), sizes as Finder shows them, delete only inside the app's folders | `DiskUsage.swift` |
| `src/shell/` | the window frame: sidebar (search, area picker, sections, rows, right-click menu), toolbar, song header and step indicator, empty screens, "Disk and models" sheet, demo states | `ContentView.swift`, `DiskView.swift` |

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

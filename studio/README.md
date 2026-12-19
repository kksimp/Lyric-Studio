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
| `src/ui/` (lane 3) | `scroll.ail` scroll views, scrollTo, lazy stacks, overlay scroller; `list.ail` sidebar and inset lists, sections, selection, DisclosureGroup; `menu.ail` menus and context menus (native, std.app.18); `sheet.ail` sheets, alerts, confirmation dialogs; `drag.ail` drags and row reordering | SwiftUI's `ScrollView`, `List`, `Menu`, `.contextMenu`, `.sheet`, `.alert`, `.confirmationDialog`, `DragGesture` as used across the app |

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

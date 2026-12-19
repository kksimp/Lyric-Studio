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
| `src/jsonx/` | JSON object builder (leaves out missing optionals, like Swift), atomic writes | (shared helper) |
| `src/layers/` | a take's layers (sounds, vocal and song effects, word edits; `<take>.layers.json`, engine spec) and effect presets | `Layers.swift`, `Presets.swift` (data) |
| `src/profiles/` | sound profiles: model, store (`Profiles/*.json`), merged style, tempo range and keys synced into the song | `Profiles.swift` (model, store) |
| `src/taste/` | the taste index (`Taste.json`): ratings, liked and skipped phrases, usual tempo | `Taste.swift` |
| `src/sounds/` | the Add-a-sound editor: kinds, patterns, knob defaults, snapping, layer and engine arguments | `SoundEditorView.swift` (logic) |
| `src/fxedit/` | the effect editor: per-effect defaults, range rules, knob labels, AI harmonies, presets | `VocalFXEditorView.swift` (logic) |
| `src/export/` | Export & release: release folder, song file, Amuse files, album art, TikTok hooks, `Release info.json` | `ExportView.swift` (logic) |

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

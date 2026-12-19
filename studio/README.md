# Lyric Studio in AIL

The port of Lyric Studio (`../app`, Swift, and `../engine`, Python) to
[AIL](https://github.com/kksimp/ail). Plan, the bar (looks and performs identical or
better) and the 20 lanes: [../docs/ail-port-plan.md](../docs/ail-port-plan.md).

    ./run.sh test        every test
    ./run.sh build       build/studio
    ./run.sh FILE.lyric  a song's summary (for now)
    ./run.sh --gallery   every widget in a window (--light for light mode)
    ./run.sh demo editor a window with the lyric editor and style chips
    ./run.sh demo lyrics suggestions [dark]   a screen's demo state in a window
    ./run.sh voice [demo:NAME]   the voice copier in a window (NAME: setup, bluetooth,
                                 record, recording, voice, song)
    ./run.sh lines-demo  the line page with a demo take (lane 9)
    ./run.sh --window [--demo empty|library|disk]   the window: sidebar, library, disk screen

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
| `src/jsonx/` | JSON object builder (leaves out missing optionals, like Swift), atomic writes | (shared helper) |
| `src/layers/` | a take's layers: sounds, vocal and song effects, word edits; `<take>.layers.json` and the engine spec | `Layers.swift` (data types) |
| `src/edit/` | the Edit step: sections and sung position, karaoke focus, word stepping, timeline geometry (`layout.ail`); the take's state, undo and redo, word layers, Layers panel rows, mix, bake and re-sing notes (`state.ail`); the chat: song map for the model, actions to steps, do it, undo, explain (`chat.ail`, `resolve.ail`) | `EditView.swift` and its extensions, `EditPieces.swift`, `TimelinePieces.swift`, `EditShortcuts.swift`, `LayersPanel.swift`, `Chat.swift` |
| `src/ui/` | widget kit A: drawing base (`draw.ail`, shared with lane 3), `Ui` state and events (`style.ail`), buttons in six looks and four sizes, checkbox, switch, toggle button, slider, stepper, segmented and pop-up pickers, progress bar and spinner (`controls.ail`), card, section title, badge, cover thumb, empty hero, group box (`panels.ail`), the 53 icons the app uses (`icons.ail`) | `Theme.swift` and the AppKit controls SwiftUI draws |
| `src/gallery/` | the widget gallery (`./run.sh --gallery`), for comparing with the Swift app | new |

Import the kit as `use ui as wk` (any alias): a plain `use ui` gets AIL's `std.ui` at the
pinned commit ([kksimp/ail#2758](https://github.com/kksimp/ail/issues/2758)). A screen keeps
one `wk.Ui`, passes every event to `Ui.handle` with its frame's hits, acts on the `Act`s it
returns, and answers `measures`, `measured` and `popup` from it (see `src/gallery/`).
| `src/textedit/` | the lyrics editor (text, caret, selection, undo, wrapping, numbered gutter with section bars, macOS keys and mouse), text widths from the host, style and word chips with their flow layout | `LyricTextView.swift`, `BeatPieces.swift` (FlowLayout, StyleChip, style helpers), `Profiles.swift` (chips) |
| `src/jsonx/` | JSON object builder (leaves out missing optionals, like Swift), atomic writes | (shared helper) |
| `src/layers/` | a take's layers (sounds, vocal and song effects, word edits; `<take>.layers.json`, engine spec) and effect presets | `Layers.swift`, `Presets.swift` (data) |
| `src/profiles/` | sound profiles: model, store (`Profiles/*.json`), merged style, tempo range and keys synced into the song | `Profiles.swift` (model, store) |
| `src/taste/` | the taste index (`Taste.json`): ratings, liked and skipped phrases, usual tempo | `Taste.swift` |
| `src/sounds/` | the Add-a-sound editor: kinds, patterns, knob defaults, snapping, layer and engine arguments | `SoundEditorView.swift` (logic) |
| `src/fxedit/` | the effect editor: per-effect defaults, range rules, knob labels, AI harmonies, presets | `VocalFXEditorView.swift` (logic) |
| `src/export/` | Export & release: release folder, song file, Amuse files, album art, TikTok hooks, `Release info.json` | `ExportView.swift` (logic) |
| `src/beat/` | the Beat step: style chips, song settings, tempo control and the Double time switch, Draft and Final cards, takes, now-playing bar, the render queue (Queue.json in the Swift app's format) and its sheet; `studio --beat-demo empty\|takes\|job\|queue` opens a demo state. Drawn on stub widgets (`widgets.ail`) until lanes 2 to 4 land | `BeatView.swift`, `BeatPieces.swift`, `TempoControl.swift`, `RenderQueue.swift` |
| `src/lyrics/` | step 1, the lyric builder: section suggestions with Accept and Undo, Flow & rhyme notes and syllables, the lyrics chat, the editor's numbered gutter; demo states (`studio demo lyrics NAME [dark]`) | `LyricBuilderView.swift`, `LyricPolish.swift`, `LyricChat.swift`, `LyricTextView.swift` |
| `src/voice/` | the voice copier: YIN pitch, range, take checks and grading, the script, the four-step screen (state, flows, drawing on stub widgets, demo states) | `VoiceView.swift`, `PitchTools.swift` |
| `src/timing/` | a take's word timing (`.words.json`): read, write, the word under the clock; word edits with ripple | `WordTiming.swift`, the WordEdits helpers in `Layers.swift` |
| `src/tracks/` | the beat grid, `tracks.json`, `rows.json`, `lines/lines.json` and where a take's track folder is | `Tracks.swift` (data; the split job is lane 12's) |
| `src/lines/` | the line-by-line Edit page: card layout, rows, card models, line cards, the word panel, the page (scroll, follow, clicks, drags), demo states (`./run.sh lines-demo [light\|dark] [word] [time]`) | `LineLayout.swift`, `LineCard.swift`, `LineInspector.swift`, `LineEditorView.swift` |
| `src/library/` | the song library (list, new, open, save, status, trash, settings, takes and cover facts) and each song's version history | `Library.swift`, `Backups.swift` |
| `src/disk/` | what takes space (models, songs' files, tools), sizes as Finder shows them, delete only inside the app's folders | `DiskUsage.swift` |
| `src/shell/` | the window frame: sidebar (search, area picker, sections, rows, right-click menu), toolbar, song header and step indicator, empty screens, "Disk and models" sheet, demo states | `ContentView.swift`, `DiskView.swift` |
| `src/listen/` | audio for the engine ports: ffmpeg decode, 16/32-bit WAVs, FFTs (temporary, until `std.audio.fft` lands), the reference listen (tempo, key, tone, style words) | `engine/reference.py` (all but `--deep`) |
| `src/safety/` | the artist-name block (built-in list, catalog tags and file names, allow list, cues, clean captions) and the "too close" check (melody and recording match against My Catalog, with its cache) | `engine/safety.py`, `engine/closeness.py` |
| `src/synth/` | made sounds (kick to riser), rhythm patterns, the beat and bar grid of a take, snapping, the bass note under a point | `engine/sounds.py` |
| `src/release/` | streaming masters, instrumentals, album art, the release folder and checklist (Amuse), swears, TikTok hook clips and captions; `cli.ail` is the `studio release\|safety\|tiktok\|reference\|sound\|beatgrid\|bassnote` commands, with engine.py's arguments and JSON lines | `engine/release.py`, `engine/tiktok.py`, `sound`/`beatgrid` in `engine/blend.py`, `bassnote` in `engine/tools.py` |



Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

## Lane 18 notes (release and safety scripts)

- Each module's tests check it against the Python engine on the same inputs
  (`tools/parity/gen_*.py APP_CHECKOUT` writes the `testdata/` files).
- Still programs, as the port plan says: ffmpeg and ffprobe, sips, the image model (mflux),
  Real-ESRGAN, the cover lettering and TikTok frame drawing (Pillow: AIL's std.font has no
  glyph outlines yet), Demucs and WORLD pitch for the "too close" check (`safety.python_ears`),
  and the deep reference listen (`--deep`, CLAP).
- Made sounds use their own noise (SplitMix64), not numpy's: the tonal parts match exactly,
  the noise bursts sound the same but aren't sample-identical.
- `src/listen/fft.ail` is a stand-in with `std.audio.fft`'s names (mixed radix 2/3/4/5 and
  small primes, Bluestein for the rest, real FFTs packed as half-length complex ones, plans
  reused across frames); it goes when that lands, if that one is as fast.
- The low-pass under the bar grid (`synth.band_long`) filters 65536-sample overlapping
  blocks instead of numpy's 30 s ones: the same filter, 25x faster; the bar phase agrees.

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

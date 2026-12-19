# Lyric Studio in AIL

The port of Lyric Studio (`../app`, Swift, and `../engine`, Python) to
[AIL](https://github.com/kksimp/ail). Plan, the bar (looks and performs identical or
better) and the 20 lanes: [../docs/ail-port-plan.md](../docs/ail-port-plan.md).

    ./run.sh test        every test
    ./run.sh build       build/studio
    ./run.sh FILE.lyric  a song's summary (for now)
    ./run.sh --gallery   every widget in a window (--light for light mode)
    ./run.sh --kit-b [--light] [sheet|alert]   lists, menus, sheets and alerts in a window
    ./run.sh demo editor a window with the lyric editor and style chips
    ./run.sh demo fields the kit's text fields (one line, a growing box, a chat box)
    ./run.sh demo lyrics suggestions [dark]   a screen's demo state in a window
    ./run.sh voice [demo:NAME]   the voice copier in a window (NAME: setup, bluetooth,
                                 record, recording, voice, song)
    ./run.sh lines-demo  the line page with a demo take (lane 9)
    ./run.sh edit-demo [timeline|select|layers|chat|lines|empty] [dark]   the Edit step (lane 8)
    ./run.sh --window [--demo empty|library|disk]   the window: sidebar, library, disk screen
    ./run.sh fx ...      vocal and song effects on WAV files (lane 17); python3 tools/fx_parity.py
                         compares them with the Python engine, tools/fx_speed.py times both
    ./run.sh goldens     rewrite the glue modules' goldens from the Python engine (lane 15)

AIL is pinned in `.ail-version` (the commit ail-llm pins). The first run builds it into
`.ail-src` (a few minutes).

## Layout

| folder | what | ported from |
|---|---|---|
| `src/song/` | the `.lyric` file: parse, save, repeat markers, sections, stats | `LyricFile.swift` |
| `src/engine/` | engine.py calls: quick commands, section suggestions, render jobs streaming JSON lines, crash explanations, the one-big-job gate, stopping every engine process on quit | `Engine.swift` |
| `src/guard/` | the memory guard: runs a command, stops it (SIGTERM, then SIGKILL) past a footprint limit; `studio guard ... -- CMD` is guard.py's command line | `engine/guard.py`, `Guarded` in `engine/common.py` |
| `src/glue/` | the engine's song scripts, run natively by `studio engine CMD ...` (the same arguments and JSON lines as `engine.py CMD ...`; commands not ported yet go to engine.py): `lyric2req` (.lyric to request), `render` (planner, music model, export, memory-guard retries), `suggest`, `polish`, `chat`, `check`, `compose` and `bake` (a take's layers: word edits, vocal effects, harmony stems, sound layers, song effects, the beat grid; then AI blends of the changed spots); `common` (modes, events, the guarded runner, the local AI child), `syllables`, and `py` (Python's json.dumps/loads, random and rounding, so output matches byte for byte). Tests compare with the Python engine's own output on six songs (`testdata/`, rewritten by `./run.sh goldens` from `.engine-version`); `tools/compose-e2e/run.sh` runs compose and bake against engine/compose.py on a synthetic take | `engine/lyric2req.py`, `render.py`, `suggest.py`, `polish.py`, `chat.py`, `common.py`, `compose.py`, `engine.py`, `tools.py` (`check`) |
| `src/playback/` | the player (play, pause, seek, scrub, 0.25x to 2x with the pitch kept), WAV streaming from disk, heard-time delay math, transport labels | `Player` in `BeatView.swift`, `OutputDelay.swift` |
| `procx/` | its own package, the only `unsafe` code: SIGTERM and a process's memory footprint through C, until std.proc has them | (new) |
| `src/theme/` | colors (macOS light and dark), fonts, text sizes, section colors, cover gradients | `Theme.swift` |
| `src/jsonx/` | JSON object builder (leaves out missing optionals, like Swift), atomic writes | (shared helper) |
| `src/layers/` | a take's layers: sounds, vocal and song effects, word edits; `<take>.layers.json` and the engine spec | `Layers.swift` (data types) |
| `src/edit/` | the Edit step: sections and sung position, karaoke focus, word stepping, timeline geometry (`layout.ail`); the take's state, undo and redo, word layers, Layers panel rows, mix, bake and re-sing notes (`state.ail`); the chat: song map for the model, actions to steps, do it, undo, explain (`chat.ail`, `resolve.ail`); what each control asks the shell to do (`screen.ail`); the screen drawn with the widget kit, clicks, drags and keys (`view.ail`); demo states (`demo.ail`) | `EditView.swift` and its extensions, `EditPieces.swift`, `TimelinePieces.swift`, `EditShortcuts.swift`, `LayersPanel.swift`, `Chat.swift` |
| `src/editstep/` | the Edit step's window: edit's view plus lane 9's line page in the Lines layout, the page's requests carried out on the Edit screen, the take's track files (`app.ail`, `lines.ail`); `./run.sh edit-demo` | `EditView.swift` (shortcuts), the glue half of `LineEditorView.swift` |
| `src/ui/` | widget kit A: drawing base (`draw.ail`, shared with lane 3), `Ui` state and events (`style.ail`), buttons in six looks and four sizes, checkbox, switch, toggle button, slider, stepper, segmented and pop-up pickers, progress bar and spinner (`controls.ail`), card, section title, badge, cover thumb, empty hero, group box (`panels.ail`), the 53 icons the app uses (`icons.ail`, with the voice copier's mic, record, stop and tip icons) | `Theme.swift` and the AppKit controls SwiftUI draws |
| `src/ui/` (widget kit B) | `scroll.ail` scroll views, scrollTo, lazy stacks, overlay scroller; `list.ail` sidebar and inset lists, sections, selection, DisclosureGroup; `menu.ail` menus and context menus (native, std.app.18); `sheet.ail` sheets, alerts, confirmation dialogs; `drag.ail` drags and row reordering | SwiftUI's `ScrollView`, `List`, `Menu`, `.contextMenu`, `.sheet`, `.alert`, `.confirmationDialog`, `DragGesture` as used across the app |
| `src/kitb/` | widget kit B's demo window (`./run.sh --kit-b`): song sidebar, long list with drag, speed and row menus, history sheet, trash alert | new |
| `src/gallery/` | the widget gallery (`./run.sh --gallery`), for comparing with the Swift app | new |

Import the kit as `use ui as wk` (any alias): a plain `use ui` gets AIL's `std.ui` at the
pinned commit ([kksimp/ail#2758](https://github.com/kksimp/ail/issues/2758)). A screen keeps
one `wk.Ui`, passes every event to `Ui.handle` with its frame's hits, acts on the `Act`s it
returns, and answers `measures`, `measured` and `popup` from it (see `src/gallery/`).
| `src/textedit/` | the lyrics editor (text, caret, selection, undo, wrapping, numbered gutter with section bars, macOS keys and mouse), text widths from the host, style and word chips with their flow layout | `LyricTextView.swift`, `BeatPieces.swift` (FlowLayout, StyleChip, style helpers), `Profiles.swift` (chips) |
| `src/ui/field.ail`, `src/fields/` | the kit's text field: one line (`TextField`) or a short box that grows to `max_lines` rows then scrolls (`TextField(axis: .vertical)`); caret anywhere, selection, word and line clicks, drags, macOS and Emacs keys, undo, Cut/Copy/Select All; `text_field` draws the rounded-border look; demo `./run.sh demo fields [dark]` | SwiftUI `TextField` as the chat boxes, the Beat step and the edit screen use it |
| `src/jsonx/` | JSON object builder (leaves out missing optionals, like Swift), atomic writes | (shared helper) |
| `src/layers/` | a take's layers (sounds, vocal and song effects, word edits; `<take>.layers.json`, engine spec) and effect presets | `Layers.swift`, `Presets.swift` (data) |
| `src/profiles/` | sound profiles: model, store (`Profiles/*.json`), merged style, tempo range and keys synced into the song; the Sound profiles tab with the learned-taste box and the Beat step's profile picker (`view.ail`); `studio sheet-demo profiles empty\|open\|measured\|bottom [dark]` | `Profiles.swift` |
| `src/taste/` | the taste index (`Taste.json`): ratings, liked and skipped phrases, usual tempo | `Taste.swift` |
| `src/sounds/` | the Add-a-sound sheet: kinds, patterns, knob defaults, snapping, layer and engine arguments; the window (`view.ail`); `studio sheet-demo sound pattern\|hit\|layer\|blending [dark]` | `SoundEditorView.swift` |
| `src/fxedit/` | the effect editor: per-effect defaults, range rules, knob labels, AI harmonies, presets; the window with the Presets menu (`view.ail`); `studio sheet-demo fx reverb\|echo\|spots\|harmonies\|pan\|name [dark]` | `VocalFXEditorView.swift` |
| `src/export/` | Export & release: release folder, song file, Amuse files, album art, TikTok hooks, `Release info.json`; the sheet (`view.ail`, a PNG cover is turned into JPEG with std `jpeg.encode`); `studio sheet-demo export new\|ready\|checks\|job\|failed [dark]` | `ExportView.swift` |
| `src/beat/` | the Beat step: style chips, song settings, tempo control and the two Double time switches (bass `#double_time_beat`, lyrics `#double_time`), Draft and Final cards, takes, now-playing bar, the render queue (Queue.json in the Swift app's format) and its sheet; `studio --beat-demo empty\|takes\|job\|queue\|typing` opens a demo state. Drawn with widget kit A; the Style, Tempo and custom Length boxes are the kit's text field (`box` in `widgets.ail`); `widgets.ail` has what the kit lacks (waveform, play and thumbs icons, hare and tortoise) | `BeatView.swift`, `BeatPieces.swift`, `TempoControl.swift`, `RenderQueue.swift` |
| `src/forms/` | form pieces for the sheets above: wrapped captions, one-line fields and text boxes (until the kit has a text field), chip rows, tag capsules, status lines, typing keys | (new; SwiftUI's TextField, TextEditor, FlowLayout) |
| `src/sheets/` | `studio sheet-demo ...`: opens the export, profiles, sound and effect windows on demo states | (new) |
| `src/lyrics/` | step 1, the lyric builder: section suggestions with Accept and Undo, Flow & rhyme notes and syllables, the lyrics chat; drawn on the widget kit with the lyrics editor (`src/textedit/`) inside its canvas and the kit's text field (`src/ui/field.ail`) as the chat box; the engine calls it needs listed in `jobs.ail`; demo states (`studio demo lyrics NAME [dark]`) | `LyricBuilderView.swift`, `LyricPolish.swift`, `LyricChat.swift` |
| `src/voice/` | the voice copier: YIN pitch, range, take checks and grading, the script, the four-step screen (state, flows, drawn on widget kit A, demo states), the live mic (`mic.ail`: takes, level meter, pitch, mic name, through std.audio.device input), playback through lane 12's player and the voice engine jobs through its engine bridge | `VoiceView.swift`, `PitchTools.swift` |
| `src/timing/` | a take's word timing (`.words.json`): read, write, the word under the clock; word edits with ripple | `WordTiming.swift`, the WordEdits helpers in `Layers.swift` |
| `src/tracks/` | the beat grid, `tracks.json`, `rows.json`, `lines/lines.json` and where a take's track folder is | `Tracks.swift` (data; the split job is lane 12's) |
| `src/lines/` | the line-by-line Edit page: card layout, rows, card models, line cards, the word panel, the page (scroll, follow, clicks, drags) on the widget kit (`use ui as wk`), sections from `edit.groups`, demo states (`./run.sh lines-demo [light\|dark] [word] [time]`) | `LineLayout.swift`, `LineCard.swift`, `LineInspector.swift`, `LineEditorView.swift` |
| `src/library/` | the song library (list, new, open, save, status, trash, settings, takes and cover facts) and each song's version history | `Library.swift`, `Backups.swift` |
| `src/disk/` | what takes space (models, songs' files, tools), sizes as Finder shows them, delete only inside the app's folders | `DiskUsage.swift` |
| `src/listen/` | audio for the engine ports: ffmpeg decode, 16/32-bit WAVs, FFTs (temporary, until `std.audio.fft` lands), the reference listen (tempo, key, tone, style words) | `engine/reference.py` (all but `--deep`) |
| `src/safety/` | the artist-name block (built-in list, catalog tags and file names, allow list, cues, clean captions) and the "too close" check (melody and recording match against My Catalog, with its cache) | `engine/safety.py`, `engine/closeness.py` |
| `src/synth/` | made sounds (kick to riser), rhythm patterns, the beat and bar grid of a take, snapping, the bass note under a point | `engine/sounds.py` |
| `src/release/` | streaming masters, instrumentals, album art, the release folder and checklist (Amuse), swears, TikTok hook clips and captions; `cli.ail` is the `studio release\|safety\|tiktok\|reference\|sound\|beatgrid\|bassnote` commands, with engine.py's arguments and JSON lines | `engine/release.py`, `engine/tiktok.py`, `sound`/`beatgrid` in `engine/blend.py`, `bassnote` in `engine/tools.py` |
| `src/dsp/` | signal helpers: FFT of any length, windows, interp, convolution, percentiles, seeded noise, `Audio` (one list per channel), WAV read and 32-bit writers; FFT and STFT move to std.audio (lane 13) | the NumPy calls in the files below |
| `src/limiter/` | the look-ahead peak limiter (holds steady on a repeated block minimum and limits the first 5 ms, where the Python rippled and let peaks through); moves to std.audio.limiter (lane 13) | `engine/limiter.py` |
| `src/songfx/` | song effects over a range: beat mute, filter sweep, tape stop, fades, beat pump, volume | `engine/songfx.py` |
| `src/vocalfx/` | vocal wet tracks: reverb, echo, double, backup, radio, gain, stutter, swell, pan, tone, autotune (Rubber Band), YIN pitch, sung word ends; `world.ail` is WORLD's DIO + StoneMask pitch tracker (modified BSD, notice in the file) for autotune | `engine/vocalfx.py`, pyworld |
| `src/vocalpolish/` | voice-copy polish: dereverb, dynamics, protect, breaths, de-ess, compress, tape, watchdog (not the ONNX dereverb model, lane 20) | `engine/vocalpolish.py` |
| `src/mixing/` | takes as the engine reads and writes them (16-bit stereo), mixing a layer in under the limiter | `_wav_read`, `_wav_write`, `_mix_add` in `engine/common.py` |
| `src/blend/`, `src/harmony/` | AI blends and backing vocals: windows, ace-synth requests, the splice filter graph, word groups and kept slices (the commands are wired once lanes 15, 16 and 18 land) | `engine/blend.py`, `engine/harmony.py` |
| `src/fxcmd/` | `studio engine layer`, `blend`, `harmonize`: a sound layered on a take, an AI blend over a window, AI backing vocals (captions cleaned by `safety`) | `layer`, `blend`, `harmonize` in `engine/engine.py` |
| `src/fxcli/` | `studio fx ...`: the effects on WAV files; `python3 tools/fx_parity.py` checks them against the Python engine | (new) |
| `src/shell/` | the window frame on the widget kit: sidebar (search, area picker, sections, rows, right-click menu), toolbar, song header and step indicator, empty screens, "Disk and models" sheet, demo states | `ContentView.swift`, `DiskView.swift` |
| `src/words/` | word timing: align a take's words to its vocal (Whisper matching, ad-libs, backing words, the fine forced-alignment pass, onset snap, locks, confidence), word edits (warp and mix), re-sing line regions and the vocal swap, track analysis (notes, drum hits, envelopes), lyric score, rows.json (waveforms, drum hits, bass and melody notes on std.audio.fft and std.audio.pitch); `studio words align\|lock\|wordedit\|score\|rows`. Whisper and wav2vec2 run through `bridge/words_models.py` until lane 20 lands. Golden tests: `tools/words_golden.py`; end to end: `tools/words-e2e/run.sh` | `engine/align.py`, `fa.py`, `wordedit.py`, `resing.py` (logic), `tracks.py` (analysis), `lyric_score.py` at 8461078 |



Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

## Lane 18 notes (release and safety scripts)

- Each module's tests check it against the Python engine on the same inputs
  (`tools/parity/gen_*.py APP_CHECKOUT` writes the `testdata/` files).
- Still programs, as the port plan says: ffmpeg and ffprobe, sips, the image model (mflux),
  Real-ESRGAN, Demucs and WORLD pitch for the "too close" check (`safety.python_ears`),
  and the deep reference listen (`--deep`, CLAP).
- Cover lettering is AIL (`release/letter.ail` on std.font outlines, no Pillow): the same
  sizes and placement as the engine's Pillow code to the pixel; glyph edges differ slightly
  because FreeType hints and std.font doesn't (`letter_test`, `tools/parity/gen_letter.py`).
  `read_font`, `text_length`, `fit`, `text_layers` and `draw_text` can be shared with the TikTok frames.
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

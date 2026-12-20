# Porting Lyric Studio to AIL: plan and lanes

Started 2026-12-19 on Kaleb's go; code in `studio/`. On 2026-12-20 the port became `main`
(the Swift app and Python engine moved to `swift-legacy`). It still never replaces the
installed Swift app without Kaleb's go ([ail-cutover.md](ail-cutover.md)).

## The bar (Kaleb, 2026-12-19)

1. **Looks identical or better** than the Swift app, screen by screen.
2. **Performs identical or better**: launch time, memory, how fast screens respond, and
   song render time and quality.

**Deliberate differences from the Swift app (Kaleb):**

- A new song starts with an **empty Style box and no preselected genre**. The Swift app's
  default ("bass-heavy rock pop rap blend, punchy 808s, distorted guitar, energetic",
  `BeatView.defaultStyle`) is not carried over. Applies to lanes 1 (`.lyric` model) and 7
  (Beat step). (2026-12-19)

A piece of the port replaces its Swift or Python twin only once it meets both.

## Source of truth

The Swift and Python code on the newest app branch (`claude/project-thread-iqdd3z` as of
2026-12-19, 67 Swift files, 46 Python files). Lanes port from that branch and note the
commit they ported, so later app changes can be carried over.

## How the work runs

- Cloud containers write and test the code. GPU kernels are checked on lavapipe there.
- Kaleb's Mac runs only the final gates: look, speed, memory, listening.
- A missing AIL or ail-llm feature is a pull request to kksimp/ail or kksimp/Ail-LLM, not
  a workaround here.
- AIL is pinned in `studio/.ail-version`, the same commit ail-llm pins, so ail-llm's model
  code can be used as a library.

## What belongs in AIL's std (Kaleb, 2026-12-19)

Anything built in `studio/` that other AIL programs would want goes to kksimp/ail as a pull
request, and studio switches to it once it lands. Candidates found on 2026-12-19:

| studio code | belongs in | state |
|---|---|---|
| `procx/` (SIGTERM, a process's memory footprint) | `std.proc` | done: `proc.memory` (std.proc.21) is in the pin; `procx/` deleted |
| `guard/` (run a command under a memory limit) | `std.proc` option | in the pin as `memory_limit` (std.proc.22); `guard/` still runs its own loop (its own tick, SIGTERM then SIGKILL) |
| `ui/`, `textedit/`, `fields/` (canvas widget kit: buttons, sliders, pickers, lists, scroll, menus, sheets, text field and editor) | `std.kit`, a widget kit beside `std.app` | kksimp/ail#2803; landed on AIL main 438831b9 (ADR 1637); studio switched; lane 4 |
| `jsonx/` (atomic file writes; JSON objects that leave out `none`) | `std.fs`, `Json` | done: kksimp/ail#2791 (`fs.write_atomic`), #2798 (`Json.with_opt`, `strs`); studio switched, `jsonx/` deleted |
| `dsp/` `interp`, `gradient`, `argmax`, `nanmedian` | `std.stats` | partly: vocalfx and vocalpolish use `std.stats` |
| `listen/`, `dsp/` FFT, STFT, windows; `limiter/` | already in `std.audio` (chain 2) | done: studio uses `std.audio.fft`; `limiter/` wraps `std.audio.limiter` |

## Decisions

- **The whole UI is drawn on `std.app` canvases** (as ail-llm's chat window does), with a
  small widget kit (first in `studio/ui/`, now AIL's `std.kit`). `std.app`'s own controls are too few to look like the
  Swift app; drawing gives full control of the look, and the host's `AIL_APP_SHOT` gives
  screenshots to compare against the Swift app's.
- **Look check:** each screen has demo states; the Swift app's screenshots of the same
  states are the goldens, compared side by side on the Mac.
- **Engine speed:** the port calls acestep.cpp and the Python model scripts as programs
  first, so render speed is identical from day one. A model moves into AIL only when it is
  as fast or faster on the M2 and sounds the same to Kaleb.

## Lanes

| # | lane | ports |
|---|---|---|
| 1 | Foundation | `studio/` package, pin, `run.sh`, `.lyric` file model, theme |
| 2 | Widget kit A | buttons, toggles, sliders, steppers, pickers, cards, badges, section titles |
| 3 | Widget kit B | scroll views, lists, sheets, popovers, menus, context menus, drag and drop |
| 4 | Text editing | multi-line lyric editor with styled words, word chips |
| 5 | Sidebar and library | ContentView, Library, DiskUsage |
| 6 | Lyric builder | LyricBuilderView, LyricPolish, LyricChat, LyricTextView |
| 7 | Beat step | BeatView, BeatPieces, TempoControl, RenderQueue |
| 8 | Edit view | EditView and its extensions, Timeline, Layers, Mix, Chat |
| 9 | Line editor | LineEditorView, LineCard, LineInspector, LineLayout, WordTiming |
| 10 | Voice | VoiceView, PitchTools |
| 11 | Export, profiles, sounds | ExportView, Profiles, SoundEditorView, VocalFXEditorView, Taste |
| 12 | Engine bridge and playback | Engine, Tracks, the memory guard, audio playback and scrubbing |
| 13 | Sound toolkit | FFT and STFT, resampler, loudness, limiter, pitch (PRs to AIL `std.audio`) |
| 14 | Audio files | 24- and 32-bit WAV, FLAC and MP3 writers (PRs to AIL) |
| 15 | Glue: songs | lyric2req, compose, render, engine, common, chat, suggest, polish |
| 16 | Glue: words | align, fa, wordedit, resing, tracks, lyric_score |
| 17 | Glue: vocals | vocalfx, vocalpolish, songfx, harmony, blend, limiter |
| 18 | Glue: release | release, tiktok, safety, closeness, reference, sounds |
| 19 | Video | H.264 and MP4 writer for TikTok clips (PR to AIL) |
| 20 | Models | lyric assistant, ACE-Step planner and text encoder on ail-llm; then speed work on the rest |

Lanes 2 to 4 come first for the screens; lanes 5 to 11 can start on layout and logic
against stub widgets.

## Branches

`main` is the integration branch since 2026-12-20 (before that, `claude/ail-port`). Each
lane works on its own short-lived branch from `main` and merges back through a pull request.
Lanes 13, 14 and 19 open their pull requests on kksimp/ail; lane 20 on kksimp/Ail-LLM where
ail-llm needs changes. Work on the Swift app goes to `swift-legacy`.

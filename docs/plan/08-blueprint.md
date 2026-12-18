# Plan 08 blueprint: shared file layout and who builds what

Technical companion to [08-editor-resing-sync.md](08-editor-resing-sync.md). Every build lane follows this so the pieces meet. All new JSON fields are OPTIONAL: old takes without them must keep loading (Swift: `decodeIfPresent` / optional properties; Python: `.get`).

Rules for every lane: local only, no new model downloads without asking, no artist names in prompts, never copy a reference song, fit the 8 GB Mac (one model in memory at a time, everything through the memory guard), plain-language text in the UI (Kaleb is new to music and coding), never censor lyrics. Keep `engine/tests/test_units.py` (plain script, numpy only, synthetic audio, no models) and `swift test` green; add checks for what you build.

## 1 to 4. Files and commands
The file layout and engine commands are in [09-track-layout.md](09-track-layout.md) (tracks.json, rows.json, lines/lines.json, the words.json additions `conf` / `locked` / `note` / `timing_score`, and the commands `tracks split`, `tracks rows`, `words-lock`, `resing`, `resing-pick`, `clicktest`). That file is the contract; change it in the same commit if something has to change.

Extra rules on top of it:
- A locked word is never moved by relearn, `merge_region`, snapping, or a re-sing of another line.
- Snapping moves a word start onto the nearest real syllable onset of the vocal within a small limit (about 60 ms), never past its neighbours.
- Ad-libs and extra words get the same fine timing pass as lyric words.
- `rows.json` is made with numpy only (band energy, onset picking, `vocalfx.track_f0`), no AI model, well under a minute for a 3 minute song.
- Until line takes land, `resing` may still write a new take file (see the re-sing thread); the editor must work with zero line takes.

## 5. Editor (Swift)
New Edit step = a vertical page of line cards as in the mockup (`08-editor-mockup.png`): section headers, per line the lyric text, then rows Words, Melody, Drums; an opened line adds Bass, Music, Effects and its buttons; right-hand panel for the selected word or line; chat bar at the bottom. Each card maps time to x as `(t - cardStart) / (cardEnd - cardStart)` where the card spans whole bars around the line (from `tracks.json` bpm, beat and bar_phase), so there is no horizontal scrolling. All existing tools (layers, undo, effects, sounds, chat, bake, shortcuts) keep working. The old horizontal timeline stays reachable behind a switch until the new one is proven.
Playback delay: `Player` gains `heardTime: Double` = `currentTime` minus the output device's latency minus a manual offset from Settings (re-queried when the output device changes). Everything that lights up words or moves a playhead reads `heardTime`; seeking and scheduling keep using `currentTime`.

## 6. Ownership (to avoid two people editing one file)
| Area | Files | Owner |
|---|---|---|
| Vocal-only re-sing, line takes, `resing`, `resing-pick`, safety checks | `engine/resing.py`, `engine/safety.py`, `engine/closeness.py`, `engine/compose.py`, `engine/blend.py`, `engine/render.py`, `engine/release.py`, `EditView+Controls.swift`, `Engine.swift` | re-sing thread (branch `claude/project-thread-wsvmlx`) |
| Timing accuracy, `conf` / `locked` / `note`, `words-lock`, `clicktest` | `engine/align.py`, `engine/fa.py`, `engine/clicktest.py` (new) | editor thread (branch `claude/project-thread-e1t40n`) |
| Tracks and rows data | `engine/tracks.py` (new) | editor thread |
| New editor screen | new `app/Sources/LyricStudio/Line*.swift`, `Tracks.swift`, `WordTiming.swift`, `EditView.swift` (the switch only), `EditView+Timeline.swift` | editor thread |
| Playback delay | `BeatView.swift` (Player only), `SettingsView.swift` | editor thread |
| `engine/engine.py` | each lane adds only its own sub-command lines | both, small edits |

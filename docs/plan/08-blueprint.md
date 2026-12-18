# Plan 08 blueprint: shared file layout and who builds what

Technical companion to [08-editor-resing-sync.md](08-editor-resing-sync.md). Every build lane follows this so the pieces meet. All new JSON fields are OPTIONAL: old takes without them must keep loading (Swift: `decodeIfPresent` / optional properties; Python: `.get`).

Rules for every lane: local only, no new model downloads without asking, no artist names in prompts, never copy a reference song, fit the 8 GB Mac (one model in memory at a time, everything through the memory guard), plain-language text in the UI (Kaleb is new to music and coding), never censor lyrics. Keep `engine/tests/test_units.py` (plain script, numpy only, synthetic audio, no models) and `swift test` green; add checks for what you build.

## 1. Tracks (stems)
Already produced by `align.separate(take, stems_dir)`: `<renders>/.stems/<take name>/{vocals,drums,bass,other}.wav` (Demucs, 44.1 kHz stereo). These are "the tracks". UI names: Vocal, Drums, Bass, Music (= `other`). Nothing new is stored; when an exact sum is needed use `rest = take - vocals` (as `wordedit.py` does), never the sum of four stems.

## 2. Word timing: new optional fields in `<take>.words.json`
Per word:
- `conf` (float 0..1): how sure the timing is. Under 0.5 = "check this word" (yellow in the editor).
- `locked` (bool): the user confirmed or fixed this word's timing. NOTHING may move a locked word: not relearn, not `merge_region`, not snapping, not a re-sing of another line.
- `snapped` (bool): the start was moved onto a real syllable onset.
Top level:
- `timing_score`: `{"sure": N, "total": N, "median_onset_ms": X}` (distance from word starts to the nearest vocal onset).
Engine: `engine.py words` writes them. New `engine.py clicktest <take> --timing T --out click.wav` = vocal stem plus a short tick at every shown word start.

## 3. Lanes (drawing data): `<take>.lanes.json`, written by `engine.py lanes <take> --timing T [--stems-dir D] --out FILE`
```
{"version": 1, "duration": 184.2,
 "bpm": 95.0, "beat": 0.6316, "phase": 0.12, "bar_phase": 0.12,      // same meaning as `beatgrid`
 "drums": {"kick": [t, ...], "snare": [t, ...], "hat": [t, ...]},  // hit times in seconds, sorted
 "bass":  [{"start": s, "end": s, "midi": 37.0}, ...],             // held bass notes
 "music": {"hop": 0.05, "env": [0..1, ...]},                        // loudness of the Music track, one value per hop
 "vocal": {"hop": 0.05, "env": [0..1, ...]},
 "melody": [{"i": wordIndex, "midi": 61.2, "hz": 277.2} | {"i": wordIndex, "midi": null}, ...]}  // median pitch per word; null = unpitched/rapped
```
No AI model: band energy and onset picking with numpy on the stems, `vocalfx.track_f0` for pitch. Must finish in well under a minute for a 3 minute song and be cached (skip if newer than the take and the timing).

## 4. Line takes (vocal-only re-sing)
Folder `<renders>/.stems/<take name>/lines/`:
- `L<line>.takes.json`: `{"line": 12, "slot": [start, end], "in_use": 2, "takes": [{"n": 0, "original": true}, {"n": 1, "wav": "L12.take1.wav", "words_right": 5, "words_total": 6, "onbeat_ms": 41.0, "seed": 7, "method": "repaint"|"lego", "created": "ISO"}, ...]}`
- `L<line>.take<N>.wav`: the NEW VOCAL ONLY for the slot, 44.1 kHz stereo, exactly `end - start` long, already loudness and tone matched.
`line` is the same 0-based line index as in words.json. `slot` runs from the silence before the line to the silence after it.
Compose spec gains `"line_takes": [{"line": 12, "start": s, "end": e, "wav": path}]`. `compose` applies it first: `mix[slot] = take[slot] - vocals[slot] + new`, with 20 to 40 ms fades on the vocal only, and later vocal effects must see the new vocal. The beat outside AND inside the slot stays the original audio.
Engine: `engine.py resing <take> --timing T --line N [--word I] [--tries 3] [--text "new words"]` streams progress and ends with `{"event":"done","line":N,"takes":[...],"best":n}`; it re-times only that line (`merge_region`) and respects `locked` words on other lines.

## 5. Editor (Swift)
New Edit step = a vertical page of line cards as in the mockup (`08-editor-mockup.png`): section headers, per line the lyric text, then rows Words, Melody, Drums; an opened line adds Bass, Music, Effects and its buttons; right-hand panel for the selected word or line; chat bar at the bottom. Each card maps time to x as `(t - cardStart) / (cardEnd - cardStart)` where the card spans whole bars around the line (from `lanes.json` bpm and bar_phase), so there is no horizontal scrolling. All existing tools (layers, undo, effects, sounds, chat, bake, shortcuts) keep working. The old horizontal timeline stays reachable behind a switch until the new one is proven.
Playback delay: the highlight uses `player.currentTime - outputLatency` (query the output device, re-query on route change), with a manual offset in Settings.

## 6. Ownership (to avoid two people editing one file)
| Area | Files | Owner |
|---|---|---|
| Vocal-only re-sing, line takes, `line_takes` in compose | `engine/resing.py` (new), `engine/compose.py`, `engine/blend.py` | re-sing thread |
| Timing accuracy, conf/locked/snapped, click test | `engine/align.py`, `engine/fa.py`, `engine/clicktest.py` (new) | editor thread (this branch) |
| Lanes data | `engine/lanes.py` (new) | editor thread |
| New editor screen, playback delay | new `app/Sources/LyricStudio/Line*.swift`, `Lanes.swift`, `BeatView.swift` (Player only), `EditView.swift` (the switch) | editor thread |
| `WordTiming.swift` new optional fields | `WordTiming.swift` | editor thread |
| `engine/engine.py` | each lane adds only its own sub-command lines | both, small edits |

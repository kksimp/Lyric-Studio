# Track, line-take and timing files (v1)

_The contract between the engine (Phases 1–2 of plan 08) and the editor screen (Phase 3). Written
2026-12-18. If something here has to change, change this file in the same commit._

Everything lives next to the take. For a take `Renders/<Song>/<Take>.wav`:

```
Renders/<Song>/
  <Take>.wav / .mp3            the song as you hear it (rebuilt in place when a line take changes)
  <Take>.words.json            word timing (below)
  <Take>.plan.json             tempo, key, caption the song was made with
  <Take>.layers.json           layers (unchanged)
  .stems/<Take>/
    vocals.wav                 the CURRENT vocal (original with the active line takes spliced in)
    drums.wav  bass.wav  other.wav     the beat; "other" is the Music row. Never modified.
    tracks.json                what is here + beat grid
    rows.json                  ready-to-draw data for the rows under each line
    original/mix.wav           the take before its first re-sing   (only once a line was re-sung)
    original/vocals.wav        the untouched original vocal         (only once a line was re-sung)
    lines/lines.json           takes per lyric line
    lines/L<line>-<n>.wav      one vocal-only clip per line take
```

All track and clip WAVs are 44.1 kHz, stereo, 16-bit, and (except line clips) run the full length of
the song. `vocals + drums + bass + other` adds back up to the take (the leftover from the split is
folded into `other.wav`; `tracks.json.residual_db` says how close, normally under −60 dB).

## tracks.json

```json
{"version": 1, "take": "/abs/…/Take.wav", "sample_rate": 44100, "duration": 187.42,
 "tracks": {"vocals": "vocals.wav", "drums": "drums.wav", "bass": "bass.wav", "music": "other.wav"},
 "bpm": 117.0, "beat": 0.5128, "beat_phase": 0.213, "bar_phase": 0.213, "beats_per_bar": 4,
 "residual_db": -71.3, "resung": false}
```

Beat k is at `beat_phase + k * beat`; bar b starts at `bar_phase + b * beats_per_bar * beat`.
`bpm` is null when there is no plan and the tempo could not be measured (draw seconds instead).

## rows.json

```json
{"version": 1, "hop": 0.02,
 "env": {"vocals": [0.0, 0.12, …], "drums": […], "bass": […], "music": […]},
 "drums": [{"t": 12.431, "kind": "kick", "level": 0.9}, {"t": 12.69, "kind": "hat", "level": 0.4}],
 "bass": [{"start": 12.43, "end": 12.91, "midi": 34}],
 "melody": [{"start": 12.51, "end": 12.74, "midi": 61.2}]}
```

- `env`: peak level 0–1 every `hop` seconds per track, for drawing waveforms.
- `drums`: hits. `kind` is `kick`, `snare` or `hat`; `level` 0–1.
- `bass`: bass notes (MIDI numbers, 60 = middle C).
- `melody`: sung notes from the current vocal, in pieces of steady pitch. Per-word notes are also
  on each word (`note`, below), which is what the closed Melody row should draw.

`rows.json.env.vocals` and `melody` are rewritten when a line take changes; the rest never changes.

## lines/lines.json

```json
{"version": 1, "lines": {
  "12": {"active": "t2", "start": 41.20, "end": 44.85,
         "takes": [
           {"id": "original"},
           {"id": "t1", "file": "L12-1.wav", "seed": 4411, "score": 0.71, "words_right": 6, "words": 8,
            "heard": "what the checker heard", "made": "2026-12-18T22:10:03Z"},
           {"id": "t2", "file": "L12-2.wav", "seed": 4412, "score": 0.96, "words_right": 8, "words": 8,
            "heard": "…", "made": "…"}]}}}
```

Keys are lyric line numbers as in `words.json` (`word.line`, counted from 0 over lyric lines).
`start`/`end` is the stretch of the song the takes of that line replace (it sits in the silences
either side of the line). A clip is exactly `end - start` long. A line with no entry has only its
original. `score` is 0–1 (words right, fit, on the beat); higher is better.

## <Take>.words.json (additions)

Existing fields are unchanged (`line`, `index`, `word`, `start`, `end`, `matched`, `adlib`, `extra`,
`skipped`, `heard`, `use`). New, all optional (older files don't have them):

| Field | Meaning |
|---|---|
| `word.conf` | 0–1, how sure the timing is. Under 0.6 = "not sure" (yellow). |
| `word.locked` | true once you fixed this word by hand. No re-measure or re-sing may move it. |
| `word.note` | the note it is sung on (MIDI number, may be fractional), or null when spoken/unclear. |
| `timing_score` | top level, 0–1: share of sung words that are confirmed (conf ≥ 0.6 or locked). |
| `tracks` | top level: absolute path of `.stems/<Take>/`. |

A word counts as **confirmed** when `locked == true` or `conf >= 0.6`.

## Engine commands

All print JSON lines; the last one is `{"event": "done", …}` or `{"event": "error", "message": …}`.

| Command | Does |
|---|---|
| `engine.py tracks split <take> --stems-dir D [--plan P]` | split into the four tracks, write tracks.json + rows.json. About a minute, once per take. `done.tracks` = the folder. |
| `engine.py tracks rows <take> --stems-dir D [--plan P]` | rebuild rows.json only (seconds). |
| `engine.py words <take> --lyrics L --stems-dir D --out T` | as before; now also snaps words, writes `conf`/`note`, keeps `locked` words where they are. |
| `engine.py words-lock T --word I [--start S --end E] [--unlock]` | set a word's time by hand and lock it. |
| `engine.py resing <take> --line N --timing T --lyrics L --stems-dir D [--tries 3] [--style S] [--plan P]` | re-sing one line (voice only), keep every try as a line take, switch to the best, rebuild the take and re-time that line. `done`: `line`, `take_id`, `score`, `region`, `takes`. Heavy (the AI): a few minutes. |
| `engine.py resing-pick <take> --line N --take-id original\|tK --timing T --lyrics L --stems-dir D` | switch a line to another take. Seconds for the audio; the line's words are re-timed. |
| `engine.py clicktest <take> --timing T --out X.wav [--start A --end B]` | the vocal with a tick at every word start. |
| `engine.py safety names --text S …` / `safety allow NAME` / `safety close <take>` | artist-name check and the "too close to a catalog song" check. |

The app sets `LYRIC_STUDIO_HOME` (the folder that holds Songs, Profiles, My Catalog) for the engine.

# Lyric Studio in AIL

Lyric Studio, written in [AIL](https://github.com/kksimp/ail): the app on `main` since
2026-12-20, ported from the Swift app (`../app`) and the Python engine (`../engine`), which
are kept on the `swift-legacy` branch. Plan, the bar (looks and performs identical or
better) and the 20 lanes: [../docs/ail-port-plan.md](../docs/ail-port-plan.md).

    ./run.sh test        every test
    ./run.sh build       build/studio
    ./run.sh app [--install]   macOS: build/Lyric Studio AIL.app (--install: into ~/Applications)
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
    ./run.sh --window [--demo empty|library|disk] [--start-step beat|edit] [--area voice|profiles|history|queue|export|sound]   the app: one window with every screen
    ./run.sh sheet-demo history list|empty|confirm|selected [dark]   the History sheet
    ./run.sh sheet-demo settings found|missing|long [dark]           the Settings window on demo folders
    ./run.sh settings [dark]   the Settings window on the saved settings
    ./run.sh fx ...      vocal and song effects on WAV files (lane 17); python3 tools/fx_parity.py
                         compares them with the Python engine, tools/fx_speed.py times both
    ./run.sh goldens     rewrite the glue modules' goldens from the Python engine (lane 15); prompts are no longer pinned to it

AIL is pinned in `.ail-version`. The first run builds it into `.ail-src` (a few minutes).
The models run through [ail-llm](https://github.com/kksimp/Ail-LLM), found through `$AIL_LLM`,
`PATH` or `Ail-LLM/build` beside the music folder. How to install the app, and what still runs outside AIL:
[../docs/ail-cutover.md](../docs/ail-cutover.md).

## Layout

| folder | what | ported from |
|---|---|---|
| `src/song/` | the `.lyric` file: parse, save, repeat markers, sections, stats | `LyricFile.swift` |
| `src/engine/` | the engine bridge: quick commands, section suggestions, render jobs streaming JSON lines, crash explanations, the one-big-job gate, stopping every engine process on quit. Commands run as `studio engine CMD` (the program in `LYRIC_STUDIO_BIN`, which `run.sh` sets; else studio finds itself). Nothing starts Python. `Config.lacks` tells Settings whether the engine folder has its models and ail-llm is there | `Engine.swift` |
| `src/voicecopy/` | the voice copier, `studio engine voice prepare\|convert\|train\|list` (the same arguments and JSON lines as `engine.py voice`): picking the ~10 s reference from the recordings, the octave shift, the vocal cut into pieces, the converted pieces put back with the vocal polish (`src/vocalpolish/`), the vocal swapped into the take, training clips (`prep.ail`, `voice.ail`). The singing model, the dereverb model and the voice match run on ail-llm (`common.ail_llm`: `AIL_LLM`, the PATH, or Ail-LLM/build beside the music folder; `seedvc run`, `dereverb`, `seedvc sim`; `seedvc train`, which on a Mac is asked for the GPU by `"gpu": true` in its job file, so an ail-llm from before GPU training trains on the CPU as before, and a GPU run that fails is done again on the CPU; `voice train` ends with `gpu` and `took_seconds`, where its time went; a checkpoint is turned into ail-llm's weights once; `models.ail`). Without ail-llm a voice job says so. `tools/voice-e2e/run.sh` runs it and re-sing against the Python engine with stand-in models | `engine/voice.py`, `vc_run.py`, `vc_sim.py` (callers) |
| `src/pipeout/` | sends each engine JSON line to the app at once; AIL holds printed lines back in a pipe, so without the flush (`io.flush`) progress stood still and then jumped | (Python's `print(..., flush=True)`) |
| `src/resing/` | `studio engine resing`: one lyric line sung again (ace-synth repaint under the memory guard, best of a few tries heard by Whisper, only the new voice kept, never worse than before); `--text LINE --said WORDS` sings a changed line, kept only when those words are heard; `--word I` swaps just one word; the region, request words, scoring and swap are `src/words/resing.ail`. `studio engine newbeat TAKE --from A --to B` is the other way round ("Change the beat here" on a take without notes): new music for those bars, the take's own vocal kept | `engine/resing.py` |
| `src/guard/` | the memory guard: runs a command, stops it (SIGTERM, then SIGKILL) past a footprint limit; `studio guard ... -- CMD` is guard.py's command line | `engine/guard.py`, `Guarded` in `engine/common.py` |
| `src/glue/` | the engine's song scripts, run natively by `studio engine CMD ...` (the same arguments and JSON lines as `engine.py CMD ...`): `lyric2req` (.lyric to request; a song with no `#duration` gets whole bars for every line at its tempo, so the singer has room for all of them), `render` (planner, music model, export, memory-guard retries; `--profile P.json` measures the finished take against the profile's songs, which the Beat step's "closest to your sound" mark reads), `suggest`, `polish`, `chat`, `check`, `compose` and `bake` (a take's layers: word edits, vocal effects, harmony stems, sound layers, song effects, the beat grid; then AI blends of the changed spots); `common` (modes, events, the guarded runner, the local AI child), `syllables`, and `py` (Python's json.dumps/loads, random and rounding, so output matches byte for byte). Tests compare with the Python engine's own output on six songs (`testdata/`, rewritten by `./run.sh goldens` from `.engine-version`); `tools/compose-e2e/run.sh` runs compose and bake against engine/compose.py on a synthetic take | `engine/lyric2req.py`, `render.py`, `suggest.py`, `polish.py`, `chat.py`, `common.py`, `compose.py`, `engine.py`, `tools.py` (`check`) |
| `src/answers/` | the AI's answers checked on the real model: `build/studio answers run OUT` puts 111 requests about five made-up songs (section ideas, rewrites, rhymes, beat brief, lyric chat, edit chat, beat chat) to the 4B model, `answers score OUT` reads them with the app's own code and says what's wrong with each. Run it after any change to a prompt, example or parser. `answers_test.ail` replays recorded answers in `./run.sh test`, without the model |
| `src/playback/` | the player (play, pause, seek, scrub, 0.25x to 2x with the pitch kept), WAV streaming from disk, a clock that follows what is heard, transport labels | `Player` in `BeatView.swift`, `OutputDelay.swift` |
| `src/theme/` | colors (macOS light and dark), fonts, text sizes, section colors, cover gradients | `Theme.swift` |
| `src/edit/` | the Edit step: sections and sung position, karaoke focus, word stepping, timeline geometry (`layout.ail`); the take's state, undo and redo, word layers, Layers panel rows, mix, bake and re-sing notes (`state.ail`); the chat: song map for the model, actions to steps, do it, undo, explain (`chat.ail`, `resolve.ail`); what each control asks the shell to do (`screen.ail`); the screen drawn with the widget kit, clicks, drags and keys (`view.ail`); demo states (`demo.ail`) | `EditView.swift` and its extensions, `EditPieces.swift`, `TimelinePieces.swift`, `EditShortcuts.swift`, `LayersPanel.swift`, `Chat.swift` |
| `src/scorechat/` | the edit chat's score steps (score-first lane 7): on a take with a `.score.json`, the chat's model picks from a fixed list (`score_level`, `score_mute`, `score_sound`, `score_pick`, `score_rewrite`, `score_hits`, `score_notes`, `score_track`, `score_why`; prompt in `glue/chat/score_text.ail`) and this code checks each against the score and the contract's setting ranges (a plain refusal saying what is possible otherwise) and applies it exactly; each chat turn is one undo step and only the changed tracks play again. `studio engine score edit S --action JSON` and `score why S` run them from the command line | new |
| `src/markname/`, `src/marks/`, `src/pauses/` | pauses and cuts written in the lyrics: `[pause 2s]` (0.1 to 15 s; `[pause]` is 1 s), `[music stops]` and `[music back]`, on a line of their own or inside a line. The song model never sees them. Once a take's words are found (or on "Use my marks" in Edit) each becomes a layer at the word it stands before: a pause is exactly that much silence with everything stopped, a cut leaves only the voice until `[music back]` or the end. One track at a time: `[drums in]` (silent before), `[drums out]`, `[bass back]`, `[only piano]`, `[drums quieter]`, `[music down 3 db]`; drums and percussion, bass and 808s, and everything else (piano, guitar, synth, strings) are the three tracks. A bake or save writes its pauses into the new take's `.plan.json` (`pauses`), so the beat grid, snapping, added rhythms and TikTok cuts stay on the beat after them | new |
| `src/glue/markplan/` | a production plan pasted in the lyrics chat (or "pause 2 seconds after line 8") read into those marks: `markname.asks_for_marks` sends it here instead of to the lyric chat, the local model names each mark and its place, the code checks them, puts back what a section changed, and says what marks can't do. `piece.ail` reads each piece of the plan by rules as well, and goes before the model where every word of the piece is one it knows and can mean one thing only; each is a card in the lyrics chat. `studio answers run OUT --only marks` tests it on the real model | new |
| `src/editstep/` | the Edit step's window: edit's view plus lane 9's line page in the Lines layout, the page's requests carried out on the Edit screen, the take's track files (`app.ail`, `lines.ail`); `./run.sh edit-demo` | `EditView.swift` (shortcuts), the glue half of `LineEditorView.swift` |
| AIL `std.kit` | the widget kit, moved into AIL's std ([kksimp/ail#2803](https://github.com/kksimp/ail/pull/2803)): `std.kit` (canvas, `Ui` state and events, palette, fonts), `controls`, `panels`, `icons`, `scroll`, `list`, `menu`, `sheet`, `drag`, `chips`, `textedit`, `field` and `editor`. Studio keeps its own look in `src/theme/` (`theme.new_ui` sets the amber accent, `theme.cover`, section colors) and the lyric gutter in `lyrics.lyric_marks` | `Theme.swift`, the AppKit controls SwiftUI draws, `LyricTextView.swift`, FlowLayout and chips |
| `src/kitb/` | widget kit B's demo window (`./run.sh --kit-b`): song sidebar, long list with drag, speed and row menus, history sheet, trash alert | new |
| `src/instruments/` | the score's instruments (score-first lane 2): `instruments.render(ins, notes, rate, frames)` plays one score track. `sampler` (a kit folder or `synth:default`, the app's synthesized drums tuned for hard 808 rap, made at the take's rate; a closed hat chokes an open one), `808` (held for the note's length, `slide` glides from the last note; continuous settings with `punchy`, `long` and `warm` as named points), `synth` (the melodic sounds, all made here: `pluck` `bell` `pad` `keys` (electric piano) `piano` (felt) `guitar` (clean) `choir` `strings` `distorted` (guitar); tone, attack, decay, sustain, release, drive, width, room, tail, echo, echo_time); the settings and ranges are in the score-first contract, `fx` (riser, impact, crash, bassdrop). `./run.sh build && build/studio instruments demo DIR` writes a 8-bar demo, one WAV per track and a mix; `instruments sounds DIR` each melodic sound on its own; `instruments play TRACK.json OUT.wav` one score track | new (sounds from `src/synth/`) |
| `src/gallery/` | the widget gallery (`./run.sh --gallery`), for comparing with the Swift app | new |
| `src/fields/` | demos of `std.kit.field` (one line or a box that grows to `max_lines` rows then scrolls) and `std.kit.editor` with the lyric gutter and style chips: `./run.sh demo fields [dark]`, `--demo editor` | SwiftUI `TextField`, `LyricTextView.swift` |
| `src/layers/` | a take's layers (sounds, vocal and song effects, word edits; `<take>.layers.json`, engine spec) and effect presets | `Layers.swift`, `Presets.swift` (data) |
| `src/profiles/` | sound profiles: model, store (`Profiles/*.json`), merged style, tempo range and keys synced into the song; the Sound profiles tab with the learned-taste box and the Beat step's profile picker (`view.ail`); `studio sheet-demo profiles empty\|open\|measured\|bottom [dark]` | `Profiles.swift` |
| `src/soundprint/` | how a mix sounds in numbers (27 bands of tone, loudness, dynamics, stereo width, hits a second) and matching a take's mix to its sound profile: `studio engine tone read FILE`, `tone compare TAKE --profile P.json`, `tone match TAKE --profile P.json [--strength 0.7]` (writes a new take, `<Take> + mix like <profile>`; the original stays). A profile aims for the songs in its `soundFrom` (picked under "Sounds like these songs"), else its measured ones, read from My Catalog once and kept as numbers only in `Profiles/Prints/`. Limits: at most +4.5 dB and -5 dB a band, loudness within 6 dB and never past -8.5 LUFS, peaks under -1 dB | new |
| `src/taste/` | the taste index (`Taste.json`): ratings, liked and skipped phrases, usual tempo | `Taste.swift` |
| `src/sounds/` | the Add-a-sound sheet: kinds, patterns, knob defaults, snapping, layer and engine arguments; the window (`view.ail`); `studio sheet-demo sound pattern\|hit\|layer\|blending [dark]` | `SoundEditorView.swift` |
| `src/fxedit/` | the effect editor: per-effect defaults, range rules, knob labels, AI harmonies, presets; the window with the Presets menu (`view.ail`); `studio sheet-demo fx reverb\|echo\|spots\|harmonies\|pan\|name [dark]` | `VocalFXEditorView.swift` |
| `src/export/` | Export & release: release folder, song file, Amuse files, album art, TikTok hooks, `Release info.json`; the sheet (`view.ail`, a PNG cover is turned into JPEG with std `jpeg.encode`); `studio sheet-demo export new\|ready\|checks\|job\|failed [dark]` | `ExportView.swift` |
| `src/beat/` | the Beat step: style chips, song settings, tempo control and the two Double time switches (bass `#double_time_beat`, lyrics `#double_time`), Draft and Final cards, takes, now-playing bar, the render queue (Queue.json in the Swift app's format) and its sheet; `studio --beat-demo empty\|takes\|job\|queue\|typing` opens a demo state. Drawn with widget kit A; the Style, Tempo and custom Length boxes are the kit's text field (`box` in `widgets.ail`); `widgets.ail` has what the kit lacks (waveform, play and thumbs icons, hare and tortoise) | `BeatView.swift`, `BeatPieces.swift`, `TempoControl.swift`, `RenderQueue.swift` |
| `src/forms/` | form pieces for the sheets above: wrapped captions, one-line fields and text boxes, chip rows, tag capsules, status lines, typing keys | (new; SwiftUI's TextField, TextEditor, FlowLayout) |
| `src/sheets/` | `studio sheet-demo ...`: opens the export, profiles, sound and effect windows on demo states | (new) |
| `src/lyrics/` | step 1, the lyric builder: section suggestions with Accept and Undo, Flow & rhyme notes and syllables, the lyrics chat; drawn on the widget kit with `std.kit.editor` inside its canvas (gutter marks from `lyric_marks`) and `std.kit.field` as the chat box; the engine calls it needs listed in `jobs.ail`; demo states (`studio demo lyrics NAME [dark]`) | `LyricBuilderView.swift`, `LyricPolish.swift`, `LyricChat.swift` |
| `src/voice/` | the voice copier: YIN pitch, range, take checks and grading, the script, the four-step screen (state, flows, drawn on widget kit A, demo states), the live mic (`mic.ail`: takes, level meter, pitch, mic name, through std.audio.device input), playback through lane 12's player and the voice engine jobs through its engine bridge | `VoiceView.swift`, `PitchTools.swift` |
| `src/timing/` | a take's word timing (`.words.json`): read, write, the word under the clock; word edits with ripple | `WordTiming.swift`, the WordEdits helpers in `Layers.swift` |
| `src/tracks/` | the beat grid, `tracks.json`, `rows.json`, `lines/lines.json` and where a take's track folder is | `Tracks.swift` (data; the split job is lane 12's) |
| `src/lines/` | the line-by-line Edit page: card layout, rows, card models, line cards, the word panel (timing, note, volume, change or sing a word again), the page (scroll, follow, clicks, drags) on `std.kit`, sections from `edit.groups`, demo states (`./run.sh lines-demo [light\|dark] [word] [time]`) | `LineLayout.swift`, `LineCard.swift`, `LineInspector.swift`, `LineEditorView.swift` |
| `src/library/` | the song library (list, new, open, save, status, trash, settings, takes and cover facts) and each song's version history; `folders.ail` gives songs of the same file name their own Renders and Backups folders | `Library.swift`, `Backups.swift` |
| `src/history/` | the History sheet: a song's earlier versions newest first ("Today, 9:12 PM", first line, line count), Restore with its confirmation, Show in Finder; restore, reveal and close go to the window as `Action`s (the window saves the song before opening it); demo states (`sheet-demo history NAME`) | `HistoryView.swift` |
| `src/settings/` | the Settings window: library folder, engine folder with the engine check, notifications, as a grouped form; folder choosers through std.app's picker; `Window` saves choices to the prefs file (`engineFolder` joins `libraryFolder`); `studio settings`, demo states (`sheet-demo settings NAME`). Allow Notifications is live when the app's window opened Settings and its host can notify; the window asks the system | `SettingsView.swift` |
| `src/disk/` | what takes space (models, songs' files, tools), sizes as Finder shows them, delete only inside the app's folders | `DiskUsage.swift` |
| `src/listen/` | audio for the engine ports: afile decode, 16/32-bit WAVs, numpy-style statistics, the reference listen (tempo, key, tone, style words); `parts.ail` finds a song's hooks (the vocal that comes back), verses, first vocal and beat drops, for the profile's part directions | `engine/reference.py` |
| `src/setup/` | `studio engine setup` (`./run.sh models`): downloads every model into the engine folder, going on where a broken download stopped and checking SHA-256 where the host publishes one (the splitter's and word aligner's weights come on first use) | `engine/setup.sh`, the old engine's first-use downloads |
| `src/safety/` | the artist-name block (built-in list, catalog tags and file names, allow list, cues, clean captions) and the "too close" check (melody and recording match against My Catalog, with its cache) | `engine/safety.py`, `engine/closeness.py` |
| `src/lyricmap/` | score-first lyric map: `studio engine lyricmap TAKE --timing W --lyrics L --out M [--tracks D] [--no-model] [--dict F]` writes `<Take>.lyricmap.json` (score-first contract): stress, rhyme and hit words, gaps, bars with stressed steps and density, sections from the sheet's tags; the bar grid from tracks.json moved onto the drum hits; mood and energy from one optional lyric-assistant question, cached in the file | `lyric_map` in the score-first prototype (compose.py) |
| `src/synth/` | made sounds (kick to riser), rhythm patterns, the beat and bar grid of a take, snapping, the bass note under a point | `engine/sounds.py` |
| `src/release/` | streaming masters, instrumentals, album art, the release folder and checklist (Amuse), swears, TikTok hook clips and captions (five looks, `studio tiktok --style classic\|pop\|flow\|stack\|bars`: `clip_style.ail` lays each frame out, `clip_beat.ail` finds the kicks, the 808 and the spectrum in the take's own mix, `clip_render.ail` draws and codes; Classic is the default: a line stays up until its last word is sung, short lines share a screen, and `tiktok.ail` (`timed_screens`) decides when each comes on; the other looks use the fonts in `data/fonts`); `cli.ail` is the `studio release\|safety\|tiktok\|reference\|sound\|beatgrid\|bassnote` commands, with engine.py's arguments and JSON lines | `engine/release.py`, `engine/tiktok.py`, `sound`/`beatgrid` in `engine/blend.py`, `bassnote` in `engine/tools.py` |
| `src/dsp/` | signal helpers: FFT of any length, windows, interp, convolution, percentiles, seeded noise, `Audio` (one list per channel), WAV read and 32-bit writers (FFT and STFT are `std.audio.fft`) | the NumPy calls in the files below |
| `src/limiter/` | the look-ahead peak limiter (holds steady on a repeated block minimum and limits the first 5 ms, where the Python rippled and let peaks through), on `std.audio.limiter` | `engine/limiter.py` |
| `src/songfx/` | song effects over a range: beat mute, filter sweep, tape stop, fades, beat pump, volume | `engine/songfx.py` |
| `src/vocalfx/` | vocal wet tracks: reverb, echo, double, backup, radio, distortion (`distort.ail`: warm, gritty or fuzz, bent at four times the rate so nothing folds back, level kept), gain, note moves, stutter, swell, pan, tone, autotune (`std.audio.pitch.retune`: PSOLA pitch map, formants kept, where engine.py ran Rubber Band), YIN pitch, sung word ends; autotune tracks pitch with `std.audio.pitch`'s `dio` and `stonemask` (WORLD); each effect returns only the stretches it adds (`dsp.Part`), so a word's reverb costs no full-length track | `engine/vocalfx.py`, pyworld |
| `src/vocalpolish/` | voice-copy polish: dereverb, dynamics, protect, breaths, de-ess, compress, tape, watchdog (not the ONNX dereverb model, lane 20) | `engine/vocalpolish.py` |
| `src/composer/` | score-first's rule composer: `studio engine score write TAKE --lyricmap M [--recipe R] [--seed N] [--blind]` writes "<Take> (new beat N)" (score, lyric map, words, plan, vocal) and `score rewrite S --track ID --bars A-B [--seed N]` writes one track again over some bars (`--track all`: the whole beat), everything else untouched; both then call lane 1's `score render`. Recipes are data (`recipes/hard-808-rap.json`, built in as `builtin.ail`; more in `<home>/Recipes/`): progressions, seeded styles, section roles, and every lyric rule switchable. The key is the plan's, checked against the sung notes. `score write --writing song` writes the beat by the song (`follow.ail`: sections that develop, drops and fills placed by the words, a motif instead of one repeated bar, notes kept clear of the voice); `--writing classic` is the way every beat saved before was written, and a saved beat is always written again its own way. `score measure S [--against T]` (`measure.ail`) prints how much a beat's bars repeat, how its sections differ, how it fits the key and the words, and how far two beats on the same lyrics are apart | `/mnt/project-files/score-first/prototype/compose.py` (experiment 2) |
| `src/score/` | score-first's score (`<Take>.score.json`, the shared contract in `/mnt/project-files/score-first/contract.md`) and `studio engine score render`, which plays a score's tracks through `src/instruments/` into a take; notes are played on all cores, and each track goes from memory into its group (a 195 s beat with 8 tracks: 17 s before, 7.5 s now, on 4 cloud cores). `score/played.json` notes what each track file plays, so an edit whose render failed or never ran is played with the next one | new |
| `src/mixing/` | takes as the engine reads and writes them (16-bit stereo), mixing a layer in under the limiter | `_wav_read`, `_wav_write`, `_mix_add` in `engine/common.py` |
| `src/blend/`, `src/harmony/` | AI blends and backing vocals: windows, ace-synth requests, the splice filter graph, word groups and kept slices (the commands are `src/fxcmd/`) | `engine/blend.py`, `engine/harmony.py` |
| `src/fxcmd/` | `studio engine layer`, `blend`, `harmonize`: a sound layered on a take, an AI blend over a window, AI backing vocals (captions cleaned by `safety`) | `layer`, `blend`, `harmonize` in `engine/engine.py` |
| `src/fxcli/` | `studio fx ...`: the effects on WAV files; `python3 tools/fx_parity.py` checks them against the Python engine | (new) |
| `src/mainwin/` | the one app window: the shell's frame with the open song's step (lyrics, beat, edit), the voice copier or the sound profiles drawn into its content area; events routed by position, the song kept in step with the library; the screens' engine calls, renders, render queue, player, waveform peaks and the Edit step's files and alert (`runs.ail`, `edit_runs.ail`); ⌘, opens Settings as its own window | `ContentView.swift` (`detail:`, `SongView`) |
| `src/shell/` | the window frame on the widget kit: sidebar (search, area picker, sections, rows, right-click menu), toolbar, song header and step indicator, empty screens, "Disk and models" sheet, demo states | `ContentView.swift`, `DiskView.swift` |
| `src/audiomodels/` | the engine's audio models run by ail-llm (kksimp/Ail-LLM) as a program, no Python: the htdemucs track splitter (every Demucs caller; on the GPU on a Mac, on the CPU if that fails, `LYRIC_STUDIO_SPLIT=cpu\|gpu` overrides), the CLAP sound tagger, the dereverb model (`neural_dereverb`). Finds `ail-llm` ($AIL_LLM, PATH, Ail-LLM/build) and each model's file (header of `audiomodels.ail`) | `engine/align.py` `separate`, `clap_tags.py`, `vocalpolish.py` `neural_dereverb` |
| `src/words/` | word timing: align a take's words to its vocal (Whisper matching, ad-libs, backing words, the fine forced-alignment pass, onset snap, locks, confidence), word edits (warp and mix), re-sing line regions and the vocal swap, track analysis (notes, drum hits, envelopes), lyric score, rows.json (waveforms, drum hits, bass and melody notes on std.audio.fft and std.audio.pitch); `studio words align\|fine\|lock\|wordedit\|score\|rows\|split` (`split` = `engine.py tracks split`: the four tracks, fold, beat grid, tracks.json and rows.json). The fine aligner (wav2vec2) runs on ail-llm (`ail-llm fa-serve`, `fa_model.ail`; its weights from `$AIL_LLM_W2V`, the engine's models or the Hugging Face cache, else downloaded once); Whisper too (`whisper.ail`: `ail-llm whisper` on mlx-whisper's own model folder, with the word list the app ships, `data/multilingual.tiktoken`). Golden tests: `tools/words_golden.py`; end to end: `tools/words-e2e/run.sh` | `engine/align.py`, `fa.py`, `wordedit.py`, `resing.py` (logic), `tracks.py` (analysis), `lyric_score.py` at 8461078 |
| `src/keepbeat/` | Score-first "Keep this beat": `studio engine score keep TAKE --stems-dir D` makes `<Take> (kept beat)` (then `(kept beat 2)`, never over an earlier one) from a take's tracks: a drum kit cut from its own drum track (`kit.ail`), drums and 808 as score notes, the 808's knobs fitted to the take's bass (`fit.ail`), each replayed track matched in tone and level, and the two closeness measures (`measure.ail`: tone difference in dB, loudness match) deciding notes or audio (over 4 dB or under 0.6 stays audio; `--force-notes`). The score is played through `score render`, which applies each track's `tone_match` (`keepbeat/tone/`, its own module so the renderer needn't import keepbeat). `score closeness A B` prints the measures. `--players proto --tone proto` replays the prototype's way (`replay.ail`) | the score-first prototype's `rebuild.py`, `post.py` |



Import the kit's modules by name (`use std.kit`, `use std.kit.controls`, ...; alias one with `as` when a local has the same name). A screen keeps
one `kit.Ui` from `theme.new_ui(dark)`, passes every event to `Ui.handle` with its frame's hits, acts on the `Act`s it
returns, and answers `measures`, `measured` and `popup` from it (see `src/gallery/`).

Each lane adds its module under `src/` and a row here. Note the app commit you ported from
at the top of each file.

## Lane 18 notes (release and safety scripts)

- Each module's tests check it against the Python engine on the same inputs
  (`tools/parity/gen_*.py APP_CHECKOUT` writes the `testdata/` files).
- Pictures are AIL (`release/picture.ail` on std.image: size, format, Lanczos scaling, JPEG 92), not sips.
- The models run on ail-llm (kksimp/Ail-LLM, found by `glue/common.ail_llm`): the lyric
  assistant (Qwen3.5 4B, `common.generate`), the planner and music model (`ail-llm ace-lm`,
  `ace-synth`; on a Mac the music model runs on the GPU when `ail-llm features` lists `ace-synth-gpu`, else on the CPU; Real-ESRGAN, Whisper and the word aligner do the same with `esrgan-gpu`, `whisper-gpu` and `fa-serve-gpu`, and try again on the CPU if the GPU run fails; `LYRIC_STUDIO_GPU=0` keeps all four, the track splitter and voice training on the CPU), the image model and Real-ESRGAN (`release.art`), Whisper (`words/whisper.ail`)
  the wav2vec2 word aligner (`words/fa_model.ail`) and the audio models (`audiomodels`:
  htdemucs, CLAP, dereverb). The "too close" check's vocal split and pitch
  are AIL (`safety.ail_ears`); `safety.python_ears` stays for side-by-side checks.
- Cover lettering is AIL (`release/letter.ail` on std.font outlines, no Pillow): the same
  sizes and placement as the engine's Pillow code to the pixel; glyph edges differ slightly
  because FreeType hints and std.font doesn't (`letter_test`, `tools/parity/gen_letter.py`).
  `read_font`, `text_length`, `fit`, `text_layers` and `draw_text` can be shared with the TikTok frames.
- Made sounds use their own noise (SplitMix64), not numpy's: the tonal parts match exactly,
  the noise bursts sound the same but aren't sample-identical.
- FFTs, windows and short-time transforms are `std.audio.fft` (the stand-in `listen/fft.ail`
  is gone): the same JSON out, `reference` 0.80 s and `beatgrid` 0.42 s on a 3-minute song
  (stand-in 0.90 and 0.45, Python 1.35 and 1.03; 4 cores).
- The low-pass under the bar grid (`synth.band_long`) filters 65536-sample overlapping
  blocks instead of numpy's 30 s ones: the same filter, 25x faster; the bar phase agrees.

## No ffmpeg (afile)

- `src/afile/` reads, writes and edits audio files in AIL on std.audio, in place of ffmpeg
  and ffprobe (Kaleb 2026-12-19: all of the app in AIL): WAV, AIFF, FLAC, MP3, AAC and Apple
  Lossless (M4A, .aac) and Ogg (Vorbis, Opus, FLAC) decode, WAV/FLAC/MP3 encode, band-limited resampling, cuts, fades, the blend splice
  (`acrossfade`), header info and durations, artist tags (ID3, FLAC, M4A, Ogg, AIFF) and loudness
  normalising. Word edits stretch with `std.audio.pitch.stretch` (`atempo` before).
- `loudnorm` is one gain to the target, as ffmpeg's linear mode; where that would push the
  true peak over -1 dBTP (ffmpeg then went dynamic) a look-ahead limiter holds the peaks and
  the gain is raised until the loudness is on target.
  `loudnorm.ail` does it for whole songs: the same samples as std.audio's limiter, true peak
  and loudness called in turn (`loudnorm_gives_the_samples_of_its_steps`), about 5x faster.
- MP3 and AAC decode with `std.audio.mp3` and `std.audio.aac`, the encoder's delay and padding
  left out. Still unreadable (ffmpeg read it): HE-AAC.
- AIFF, Ogg (Vorbis, Opus, FLAC) and Apple Lossless decode with `std.audio.aiff`, `ogg` and
  `alac`, which began here (kksimp/ail#3016). Apple Lossless gives
  the same samples as ffmpeg. Against ffmpeg 6.1 and the Xiph decoders: AIFF and FLAC are the same
  samples, Vorbis is within 4e-7 (a 200 s stereo song in 0.75 s on 4 cores), and Opus matches
  libopus to 16-bit rounding. Refused by name: Vorbis files from before 2002 (floor type 0),
  Opus with more than two channels, Speex, and AIFF-C compression other than G.711.

## Lane 12 notes (engine bridge and playback)

- The player plays a take's WAV (the render writes it beside the MP3): lossless. An MP3
  with no WAV beside it is decoded once to a cached WAV (afile).
- `./run.sh test` builds AIL's audio host once and plays through its silent device.
- The playback position is what has been heard: the audio host counts its output's own delay
  (std.audio.41), and after play, seek or resume the clock waits that long for the first sound.
  The fine-tune comes on top.
  SIGTERM and a process's memory come from std.proc (std.proc.18-21).
- Speed changes use WSOLA in AIL (the Swift app used Apple's time-pitch unit); Kaleb's ear
  decides on the Mac.

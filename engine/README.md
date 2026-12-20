# Music engine

Local lyrics-to-song engine for an 8 GB M2, used by the Swift Lyric Studio app (`../app`).

> On `main` (2026-12-20) the app is the AIL port in `../studio`. It runs most of these commands itself (`studio engine CMD`, same arguments and JSON lines) and uses this folder for acestep.cpp, the models and the Python jobs not ported yet. See [../docs/ail-cutover.md](../docs/ail-cutover.md).
It runs [acestep.cpp](https://github.com/ServeurpersoCom/acestep.cpp) (ACE-Step 1.5, MIT) on Metal,
with only one model in memory at a time, and every model run goes through a memory guard.

Set up from scratch: `./setup.sh` (about 13 GB on disk). It builds the patched engine and downloads the checksummed models.

## Modes
| Mode | Planner (5Hz LM) | Music model | Time for a 3-min song | Peak memory |
|---|---|---|---|---|
| Draft | 0.6B Q8 | 2B turbo Q8, 8 steps | ~3 min | ~2.6 GB |
| Final | 4B Q6_K | 2B SFT Q8, 50 steps, CFG 7 | ~10 min | ~4.6 GB |

In Kaleb's listening tests, Final was "by far the best, especially the beat". Its Whisper lyric match was 94% of words.
For instrument edits like "add a bass drop here", there's the 2B base model with lego mode. See `../docs/engine-results.md`.

## CLI (what the app calls)
```
.venv-llm/bin/python engine.py render song.lyric --mode draft|final --out DIR [--style TEXT]
.venv-llm/bin/python engine.py suggest song.lyric|-        # section suggestions, JSON
.venv-llm/bin/python engine.py check                       # binaries + models present?
.venv-llm/bin/python engine.py sound --kind kick|snare|clap|hihat|openhat|crash|808|bassdrop|impact|riser [--pitch --length --drop --punch --drive]
        [--rhythm one|every-beat|8ths|16ths|triplets|trap-rolls|backbeat|offbeat --bpm BPM --bars N --swing 0..0.5] --out s.wav
.venv-llm/bin/python engine.py beatgrid take.wav --bpm BPM [--at SEC]   # where the beats fall; snap a time
.venv-llm/bin/python engine.py layer take.wav --sound s.wav --at SEC [--gain dB] [--ends-at-point] --out L.wav [--preview clip.wav]
.venv-llm/bin/python engine.py blend L.wav --start SEC --end SEC --strength light|medium|strong --describe TEXT --name NAME --out DIR [--plan take.plan.json]
```
**Add a sound, then AI-blend it** (the app's "Add sound…" on a take):
1. `sounds.py` synthesizes a tunable drum or effect locally: no samples, so no licenses. It plays as one hit, or as a pattern on the song's beat grid for N bars.
   `beatgrid` finds the grid phase from onset strength. A 0.300 s synthetic offset was found at 0.301 s, and the Von take locks 13× above the noise floor at its planned 81 BPM.
2. `layer` mixes it in instantly so you can tune it by ear.
3. `blend` re-renders only a window of [sound − 6 s, sound + 6 s] with ACE-Step `cover-nofsq` on the turbo model, which stays close to the source. `cover_noise_strength` is 0.7, 0.4 or 0.0 for light, medium or strong. The result is spliced back with 0.75 s crossfades.
   - Outside the window the song is bit-identical (−91 dB difference).
   - About 45 s and ~2 GB per blend.
   - In tests the drop survived at every strength, and the vocals stayed within 1 dB.
`render` streams JSON lines (`progress`, `plan`, `done`, `error`) on stdout.
`suggest` runs an instant repeat-finder, then Qwen3.5 4B (local, ~25 s, ~3 GB). Repeated blocks found by the repeat-finder always win for choruses.

## The AI's own choices
`align.creative_changes`: lyric words the AI left out get `skipped` (no time for them between their neighbours);
runs of heard words no lyric word accounts for (none between the lyric words matched on either side, or a repeat of
a lyric line) become `extra` words on that line. Misheard lyrics stay lyrics; nothing after the last sung word (fade-out
hallucinations). Written stutters ("J-J-J-Just" or "J J J Just") are split per part and matched against Whisper's
"JJJ"/"jjjjust" (`split_stutters`); an unheard stutter sits just before its word. The app shows extras green with "+",
skipped words crossed out; TikTok captions show what was sung.
Per word the app offers "My lyric / What was sung" (`heard` = a near-sounding word Whisper heard; `use` = the pick,
kept across relearns); `release.shown_words` applies it for captions and `lyrics_sung` writes Lyrics.txt from it.

## Relearning words
Held notes: after forced alignment, `align.extend_held` follows each word through the vocal until it really stops
(`vocalfx.sung_end`, max 3 s, never into the next word); CTC alignment alone ends held words early.

`words ... --region A B` re-times only the words sung in [A, B] (a part the AI re-sang); every other word keeps
its timing (`align.merge_region`), so layers there don't move. Takes record AI re-sung parts in `words.json` "resung"
(bakes add their blended regions); Edit mix → Relearn words offers them, the line at the playhead, or everything.

## Exact word timing
After forced alignment and `extend_held`, `words` does four more things (all numpy, about a second for a 3 minute song):
- **Snapping** (`align.snap_starts`): each sung word's start moves onto the nearest real syllable onset of the vocal stem
  within 60 ms (`vocal_onsets`: spectral flux or a 10 ms level rise, then refined to the attack on a 1 ms level curve).
  Never before the previous word's start (it keeps 50 ms), never past its own end or the next word's start. Lyric and added
  words are one stream, ad-libs another. Moved words get `snapped: true`.
- **Ad-libs and added words** go through `fa.py`'s fine pass too, in a window around their rough time (a result more than
  0.4 s from it is not used). Anything it can't place keeps its rough time.
- **Confidence** `conf` 0..1 per sung word (`align.word_confidence`): 0.45 x how clearly wav2vec2 heard the word's letters
  (`ctc`, written by `fa.py`, full from 0.5 up; 0 if it wasn't aligned) + 0.25 if Whisper heard the word (`matched`) +
  0.30 x how close the start is to an onset (full within 20 ms, none past 80 ms). Under 0.6 = "not sure".
  `timing_score` = share of sung words that are confirmed (locked or conf >= 0.6); `timing_detail` = `{sure, total,
  median_onset_ms}`.
- **Note** per word: median pitch (`vocalfx.track_f0`) as a fractional MIDI number, or null when mostly unvoiced or the
  pitch wanders more than a semitone (rapped).

**Locks.** `engine.py words-lock T --word I [--start S --end E] [--unlock]` sets word I (its number in the file, which
does not change) by hand and locks it. A locked word is never moved by `fa.py`, `extend_held`, snapping, `merge_region`
or a relearn: `words` carries `locked` and its times over by (line, index, word), like the `use` picks; a locked ad-lib or
added word that isn't heard again is kept.

**Click test.** `engine.py clicktest <take> --timing T --out X.wav [--start A --end B]`: the vocal (track folder, else the
timing's stem, else the take) with a 6 ms 2 kHz tick at every word start the app shows. Ticks on the words = timing right.

## Word editor (step 3)
- `words`: runs `align.py`. Demucs (MLX, MIT, fixed seed) splits the vocals, then Whisper large-v3-turbo with word timestamps transcribes them.
  Whisper runs with `no_speech_threshold=None` and `hallucination_silence_threshold=2.0` (stock settings dropped whole 30 s windows of rap); its transcript is cached as `whisper.json` beside the vocal stem (keyed by stem size+mtime and these options), so a relearn with the same stems skips Whisper.
  The transcript is globally aligned to the known lyrics (edit distance, so a repeated chorus can't lock onto the wrong repeat). Every lyric word gets a time.
  `fa.py` spells digits out ("808" -> eight oh eight) before aligning.
  Then `fa.py` force-aligns each line's letters with wav2vec2 base 960h (torchaudio, MIT weights; MMS_FA was avoided because it's non-commercial). That moves words onto their syllables: Whisper alone runs ~0.25 s early. Silent edges are trimmed, and a line's first word is capped so it can't swallow ad-libs.
  On the Von take: 95% of 753 words heard, 100% force-aligned, ~60 s the first time per take (stems are cached), ~3.6 GB peak.
- `wordedit`: runs `wordedit.py`. It time-warps only the vocal stem between word anchors (ffmpeg `atempo` keeps the pitch) and remixes it over the untouched instrumental stems.
  Only the edited window replaces the original take, so the rest is bit-identical. It also writes the new take's `.words.json`. About 7 s.
- The app does the "ripple": a longer word pushes the rest of its line later, and the next pause absorbs it, so the beat never moves.

## Tracks and rows for the line editor (`tracks.py`)
```
engine.py tracks split take.wav --stems-dir Renders/Song/.stems [--plan take.plan.json]   # once per take
engine.py tracks rows  take.wav --stems-dir Renders/Song/.stems                         # rebuild rows.json only
```
File layout and JSON keys: [docs/plan/09-track-layout.md](../docs/plan/09-track-layout.md). Tracks go in `<stems-dir>/<take name>/`.
- `split`: Demucs (`align.separate`, cached) makes vocals/drums/bass/other. The leftover of the split (take minus the
  four, after resampling the take to 44.1 kHz stereo) is folded into `other.wav`, so the four add back up to the take
  (`residual_db`, −120 = identical). Tempo: the plan's `bpm` (plan found next to the take when `--plan` is left out),
  else measured (`reference.tempo`); grid from `sounds.beat_phase` / `bar_phase`. Skips what is already newer than the
  take, stems and plan. A take with `original/vocals.wav` (a line was re-sung) is never split or refolded again.
- `rows`: numpy only, no AI. `env` = peak per 20 ms scaled to each track's own loud level; `drums` = onsets per band
  (30–150 Hz, 150 Hz–5 kHz, 6–16 kHz), kick when most new energy is under 150 Hz, hat when 6 kHz+ beats 1–5 kHz and dies
  within ~50 ms, else snare (thresholds commented in `tracks.py`; tuned to miss a ghost note rather than draw noise);
  `bass` = YIN at 4 kHz with a 100 ms window (30–250 Hz; `vocalfx.track_f0` can't hear under ~60 Hz), notes ≥ 80 ms;
  `melody` = `vocalfx.track_f0` on the vocal, pieces of steady pitch ≥ 60 ms.
- Synthetic checks: hits found with the right kind within 4 ms (kick + hat together = two hits), 55/82 Hz bass =
  MIDI 33/40. A 3 minute song (without Demucs): split ~8 s, rows ~5 s, rows.json ~200 KB.

## Layers (Photoshop-style, per take)
A take's rough changes live in `<take>.layers.json`: one word-edit layer plus any number of sound layers, each switchable.
- `compose <spec.json> --out mix.wav`: applies the visible layers with no AI (word edits via `wordedit`, then each sound). About 12 s for words plus 2 sounds.
- `bake <spec.json> --strength … --quality fast|best --name … --out DIR`: composes, merges nearby changed spots (within 12 s), and AI-blends each one into a new take.
  `--quality fast` blends with the 2B turbo model (~45 s per spot). `--quality best` uses the 2B SFT model (50 steps, CFG off, ~55 s per spot).
  CFG 7 diverged more from the source and pulled the vocal down ~3 dB, so it's off; with it off, SFT keeps the vocal, highs and added sound closest to the mix.
  Splices are sample-exact, so everything outside the blend windows is bit-identical to the mix. Tested: 2 spots in 119 s, ~2 GB.

## Vocal effects (layers)
`vocalfx.py`: reverb (synthetic stereo impulse, FFT convolution), tempo-synced ping-pong echo, double (±10 cent, 17/26 ms, panned), and backup harmonies (pitch-shifted 3rd/5th/octave voices, spread wide).
Each works on a time range of the separated vocal (the warped one if words were edited) and is *added* to the mix as a wet layer. Bake doesn't AI-blend effect ranges, since they already sound natural.
Mixing is plain addition with a soft knee only on samples that would clip: an ffmpeg limiter over the whole song had delayed everything by a few ms. Outside a layer the audio is unchanged (≤ −85 dB difference from fade tails).

## AI harmonies
`harmonize <take> --start --end --lyrics lines.txt [--plan] --out stem.wav`: the base model's lego mode generates a `backing_vocals` part over a window around the range.
Its output in the zone is a re-generated section, not a clean stem, so Demucs keeps only its vocals. The stem is saved next to the take and mixed as a layer.
Tested on chorus 2: a distinct voice (correlation 0.005 with the lead), ~2 semitones above it. About 62 s, ~1.7 GB.

## Chat
`engine.py chat` takes JSON on stdin (`message`, `context`, `history`) and runs Qwen3.5 4B with a fixed tool list (`chat.py`). It outputs `{"reply", "actions"}`.
The context includes numbered lines with times, sections from the .lyric tags with times, tempo, the playhead, and the layers.
The app resolves each action into a concrete step ("Add crash at the start of Chorus #2 (1:16.2)") and runs nothing until you tap "Do it". Each request peaks at ~4.5 GB.

## Song effects and export
`songfx.py` works on the beat or the whole mix over a range, using the separated vocal (beat = mix − vocal):
- beat_mute: a beat drop-out (keeps a 90 Hz high-passed vocal)
- filter_sweep: a build-up from muffled to open, or closing down
- tape_stop: everything slows to a stop
- fade_in / fade_out

vocalfx adds radio (telephone voice) and vocal_gain. Echo takes tempo divisions (16th … quarter) or `delay_ms`.
`master <take> --out x.mp3 [--lufs -14]`: two-pass EBU R128 loudness normalization (true peak −1 dB) for streaming.

## Release, album art, TikTok (`release.py`, `tiktok.py`)
In the app: a take's "Export & release…" button. The release folder ("Artist - Title") is made first; the WAVs,
art and TikToks are saved straight into it.
- `release export <take> --out x.wav [--bits 16|24] [--version main|instrumental]`: streaming WAV,
  44.1 kHz, −14 LUFS, true peak −1 dB (16-bit dithered; 24-bit counts as Hi-Res on Amuse).
- `release release <take> --meta m.json --out-dir D [--cover c.jpg] [--instrumental] [--lyric L]`:
  fills the release folder: master WAV, instrumental WAV, 3000×3000 sRGB Cover.jpg, Lyrics.txt (for
  Musixmatch), release.json, and "Release info.txt" with the fields to type in and a checklist (explicit flag
  from the swears heard, legal songwriter names, Apple credits, Amuse's AI rules).
- Lyrics are never censored (Kaleb's rule): swears are only detected, for the Explicit flag. Instrumental = mix − vocal stem.
- `release art --prompt P --out cover.jpg [--letter ARTIST TITLE]`: FLUX.2 klein 4B (mflux, 4-bit, 4 steps,
  `--low-ram`, under the guard) at 1024², Real-ESRGAN ×4, then 3000² sRGB JPG. About 2.5 min. The prompt asks for
  no text (the model misspells it, and Amuse only allows exact artist/title text); `--letter` writes the exact
  names on it and keeps a "(no text)" copy. `release prompt song.lyric` suggests a prompt (drops words stores reject
  on covers).
- `tiktok <take> --out-dir D [--count 3] [--bg img | --prompt P] [--hook-text T]`: picks hooks
  (each different chorus once, at its loudest, then the loudest other sections; 15–30 s). A clip starts on the
  section's first beat and ends on the bar line after a whole lyric line (plus a faded beat, never into the next
  words); word highlights are snapped to the vocal's attacks and lead by 70 ms. It masters them, and draws
  1080×1920 30 fps H.264 High/AAC videos: the background slowly zooms, the current line sits mid-screen (clear of
  TikTok's UI), sung words white, the current word yellow, ad-libs in small italics.
  Writes "Post captions.txt" too. About 35 s per 25 s video.

## More effects (layers) and presets
Vocal (`vocalfx.py`): `autotune` (pitch tracked with WORLD/pyworld, shifted with Rubber Band R3 + formants via a
pitch map; only held sung notes that are > 4 cents off are touched, the rest of the vocal passes through untouched;
`strength` 1 = hard / robotic on everything voiced, 0.4 = natural), `stutter` (the range's first 32nd/16th/8th repeated, gated), `swell` (reverse reverb rising
into the range), `pan` (`position` −1..1 or `auto` sweep), `tone` (`bass`/`treble` shelves, dB).
Song (`songfx.py`): `beat_pump` (beat ducks `depth` dB on every beat, needs `bpm` + `phase`), `volume` (`gain_db`
on the whole mix or `part: "beat"`). `_compose` fills `key`, `bpm` and the beat `phase` from the take's plan.
Presets live in the app (`Presets.swift`, built-ins + ~/Music/Lyric Studio/FX Presets.json); chat can `apply_preset`.

## Voice copier (`voice.py`, `vc_run.py`)
Record yourself talking in the app (My voice: one line at a time, 48 kHz 24-bit clips in
~/Music/Lyric Studio/Voices/<name>/clips). The app walks through 4 steps: set up + 6 s mic check (Bluetooth mic
warning; room noise from the silent lead), record (each take checked for distortion / too quiet / noise, Redo goes back
to that line), make the voice (hear `ref.wav`), try it on a take (`--preview` quick test, then the whole song).
`voice prepare <dir>` picks the liveliest, cleanest ~10 s as `ref.wav` (clipped or noisy clips left out when there is
enough clean talking; held vowels score higher; rumble under ~70 Hz cut); voice.json gets `notes`.
`voice convert <take> --voice <dir> --out-dir D --name N [--shift auto|0|±12] [--steps 30|50] [--preview]` (auto: an
octave down only when the take's sung pitch is >3x your speaking pitch, up when <0.8x; preview: only the ~24 s with the
most singing, written as D/N.wav alone) splits the take's vocal stem
at quiet points into ≤12 s pieces (10 s reference; peak ~6.4 GB, ~7x real time), runs Seed-VC (44.1 kHz singing model, f0-conditioned, auto-f0-adjust off) once
for all pieces under the guard, levels each piece to the original, and writes a new take = mix − AI vocal + your
voice (+ `.voice.wav`, the converted vocal alone). Seed-VC: `seed-vc/` + `.venv-vc` (Python 3.10, torch 2.5.1);
GPL-3.0 code/weights (the songs are yours to sell; redistributing Seed-VC carries GPL terms). Its checkpoints
download into `seed-vc/checkpoints` on first use.

Mixing: layers are added by plain addition; where a layer would push the mix over 0.94 a look-ahead limiter
(`limiter.py`, zero latency) turns just that stretch down. (It replaced a per-sample soft knee, which distorted.)

Realism (`vocalpolish.py`, on by default; `--no-polish` to compare): the AI vocal is de-reverbed (Lebart late-reverb
suppression) before conversion; after it the copy follows the source's 20 ms loudness (follow 0.75), breaths and
S/T/K sounds blend 50 % of the source back in (like RVC protect), your own breaths (cut from your clips into
<voice>/breaths/) go 50-200 ms before phrases at -14..-24 dB, then de-ess 5-8 kHz, -1.5 dB at 3.2 kHz, 2.5:1 slow
compression and light tape. The watchdog measures air (6-12 kHz), fizz (10-16 kHz), loudness range and overall
change, halves a step that goes past its limit (up to 3 times), and checks the CAMPPlus voice match to your reference
(`vc_sim.py`): if polishing lowers it by > 0.02 everything is halved. A light room reverb (-18 dB) goes back on.
Training clips are de-essed. Auto-tune (natural) leaves each held note's first 60 ms and last 150 ms free to scoop/drift.

Tests (run after changes): `tests/test_voice.py` (voice copier, no model needed); `tests/test_polish_voice.py`;
- `tests/test_units.py`: fast checks with synthetic audio (word-edit warp drift, song FX ranges, swears, export).
- `tests/test_features.py`: 22 measured checks on real audio, about 20 s.
- `tests/test_chat.py`: 10 typical requests, about 5 min.

## .lyric files
Plain text. `#key: value` header lines (`title`, `status`, `style`, `bpm`, `duration`, `key`) come first, then the lyrics.
`[Section]` lines mark sections. Untagged lyrics get sections inferred: the most-repeated block becomes the chorus.
`lyric2req.py` converts a .lyric file into an acestep.cpp request.

## Patches we carry (`patches/`)
- `ggml-metal-f32-act.patch`: setting `GGML_METAL_F32_ACT=1` keeps mat-mul activations in fp32. Stock Metal kernels cast them to fp16, which overflows in the 1.7B/4B planners, so they output garbage. The engine sets this for the planner only.
- `acestep.cpp-lego-region.patch`: lego with a time range never computed its frame range, so the output was the input unchanged.

Other rules: always pass `--vae-chunk 256 --vae-overlap 32`, because default tiles run out of Metal memory in both encode and decode. The planner runs with `--max-seq 4096`.

## Files
- `engine.py`: CLI. `guard.py`: memory guard (phys_footprint watchdog, default 7 GB). `lyric2req.py`: .lyric to request (a blank line is written before every section tag, as ACE-Step expects). `common.ask_llm` is greedy by default; polish's line fixes and rhyme ideas pass `sampler=True` (temp 0.7, top_p 0.8, top_k 20, presence penalty 1.2). Its answer is read after a `<<<ANS>>>` marker so stderr warnings can't corrupt the JSON. `lyric_score.py`: Whisper lyric-match scoring (needs the `ACE-Step-1.5/.venv`).
- `experiments/`: scripts from the 2026-10-17 tests. `gen.py` is the old Python/MPS pipeline; its checkpoints were deleted, so it won't run without re-downloading them.
- Not in git: `models/`, `outputs/`, `acestep.cpp/` (rebuilt by setup.sh), `.venv-llm/`, `.venv-img/`, `.venv-vc/`, `seed-vc/`, `tools/`, `ACE-Step-1.5/`.

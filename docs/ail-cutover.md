# Cutover: from the Swift app to the AIL app

Kaleb (2026-12-19): replace the Swift app as soon as the AIL app works; speed comes after.

## Rules

- The AIL app installs as **Lyric Studio AIL.app**, beside the Swift **Lyric Studio.app**. Nothing
  quits, replaces or reinstalls the Swift app until Kaleb says "go".
- Both apps use the same songs folder (`~/Music/Lyric Studio/Songs`), so open a song in only one app
  at a time. Neither app locks files.

## Build and install (Mac)

From `studio/`: `./run.sh app --install`. It builds the pinned AIL, the app and audio hosts, and
`build/studio`, then puts `~/Applications/Lyric Studio AIL.app` together:

- `Contents/MacOS/LyricStudioAIL`: `macos/launcher.sh`. It points `AIL_APP_HOST`,
  `AIL_AUDIO_HOST` and `LYRIC_STUDIO_BIN` into the bundle, adds Homebrew to `PATH`, and runs
  `studio --window`. Its errors go to `~/Library/Logs/Lyric Studio AIL.log`.
- `Contents/Helpers/`: `AIL App Host.app` and `ail-audio-host`.
- `Info.plist`: `LSUIElement`, so the only Dock icon is the window's, named "Lyric Studio AIL"
  (`AIL_APP_NAME`). It also carries the microphone prompt text.

Once AIL PR 2835 (`env.executable`) is in the pin, `studio` can find its bundle itself, and the
launcher shrinks to one `exec`.

## Still blocking day-to-day use

1. **The Mac check.** It's running now, and the screens it finds broken go to their lanes.
2. **Opening a .lyric file from Finder.** The app host had no open-document event, so a
   double-click couldn't reach the app. kksimp/ail#2837 (std.app.46, ADR 1644) adds one: the host
   becomes the bundle's own executable ("launcher mode", `AILProgram` in Info.plist), starts
   `studio --window` itself, and sends each file Finder opens as an `open` event. Once it is in the
   pin, the bundle drops `launcher.sh` and `LSUIElement`, the window handles `open`, and the bundle
   claims `.lyric` (only after "go"; until then Finder keeps opening them with the Swift app).
3. **Settings carry-over (done).** On its first start (no
   `~/Library/Application Support/Lyric Studio AIL/prefs` yet) the AIL app reads the Swift app's
   settings file (`~/Library/Preferences/com.kksimp.lyricstudio.plist`, with `studio/src/plist`)
   and saves the library folder, engine folder, last song and songs opened from outside the
   library as its own prefs. Nothing is written back. Later changes in either app stay in that
   app. To import again, delete that prefs file.
   Everything else is shared already: songs, renders, backups, voices, Queue.json, Taste.json, FX
   presets and sound profiles live in `~/Music/Lyric Studio` (the library's parent), the same files
   for both apps.
4. **Some jobs still run outside AIL** (main, 2026-12-20), so the engine folder, its
   `.venv-llm` and `.venv-vc`, `acestep.cpp/build` and `models/` must stay where they are:
   - the song models through acestep.cpp's `ace-lm` and `ace-synth`;
   - the lyric assistant (Qwen3.5 4B through `mlx_lm`), Whisper (`studio/bridge/words_models.py`)
     and cover art (`mflux`) in the engine's Python, and Real-ESRGAN as `realesrgan-ncnn-vulkan`;
   - the voice copier's model when `AIL_LLM` isn't set, its weight conversion, and teaching it a
     voice (Seed-VC's PyTorch scripts).

   Lyric-Studio PR 86 moves the song models, lyric assistant, Whisper, FLUX and Real-ESRGAN to
   ail-llm, and PR 85 the voice weight conversion. Demucs, CLAP, the dereverb model and the
   wav2vec2 word aligner already run on ail-llm. Voice training has no ail-llm version yet.

   The engine folder must come from `swift-legacy`'s `engine/`: the copy on `main` is older and
   lacks files the AIL app calls (`vc_sim.py`, `vc_train.py`, `data/artist_names.txt`) and the
   dereverb download in `setup.sh`.
5. **Queue-done notification:** waits on AIL PR 2832.
6. **Playback crackle.** Playback crackles, worse on AirPods. `.lyric` stays with the Swift app
   until that is fixed and the Finder-open packaging passes a Mac re-check.

## The swap (after Kaleb's go)

Done in git on 2026-12-20: `main` is the AIL app, and the Swift app and Python engine are on
`swift-legacy`. Still to do on the Mac:

1. Use Lyric Studio AIL day to day for a while, with the Swift app still installed.
2. On "go": rename it to Lyric Studio, take over `.lyric` (once items 2 and 6 above are fixed),
   and move the Swift app out of `~/Applications`. It can be rebuilt from `swift-legacy` (or
   `app/`) if it is needed again.

## Not done yet

- Speed parity: model decode, std StoneMask on one core (AIL chain176), and the TikTok renderer.
- An app icon: put `studio/macos/icon.png` (512 px) in place and `run.sh app` will include it.

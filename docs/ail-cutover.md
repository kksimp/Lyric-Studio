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
2. **Opening a .lyric file from Finder.** The app host has no open-document event, so a
   double-click can't reach the app. The AIL app is not registered for `.lyric`, so Finder keeps
   opening those files with the Swift app. The library lists the same songs, so this doesn't block
   use. Fixing it takes a std.app PR (an open-files event in the macOS host).
3. **Settings carry-over.** The AIL app keeps its prefs in
   `~/Library/Application Support/Lyric Studio AIL/prefs`. The Swift app's settings aren't
   imported, so set them, including the engine folder, once in Settings (⌘,).
4. **Python still runs some jobs:** voice, line re-sing, the tracks split and `reference --deep`.
   So do the models (ACE-Step, the planner, Whisper, Demucs, Seed-VC) until the ail-llm work
   lands. The engine folder and its `.venv-llm` must stay where they are.
5. **Queue-done notification:** waits on AIL PR 2832.

## The swap (after Kaleb's go)

1. Use Lyric Studio AIL day to day for a while, with the Swift app still installed.
2. On "go": rename it to Lyric Studio, take over `.lyric` (once item 2 above is fixed), and move
   the Swift app out of `~/Applications`. Keep it in `app/` so it can come back.

## Not done yet

- Speed parity: model decode, std StoneMask on one core (AIL chain176), and the TikTok renderer.
- An app icon: put `studio/macos/icon.png` (512 px) in place and `run.sh app` will include it.

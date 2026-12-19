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

- `Contents/MacOS/LyricStudioAIL`: AIL's app host in launcher mode (kksimp/ail#2837, std.app.46).
  Finder starts it; it runs `Contents/MacOS/studio --window` through `ail-app-relay`, so the
  Dock icon, the name "Lyric Studio AIL", the `.lyric` files Finder opens and the microphone prompt
  all belong to this bundle. studio's errors go to `~/Library/Logs/Lyric Studio AIL.log`.
- studio finds the rest from `AIL_APP_BUNDLE`: itself for the engine commands, the audio host in
  `Contents/Helpers/`, and Homebrew on `PATH` (ffmpeg, rubberband).
- `Info.plist` imports the Swift app's `.lyric` type and is an **Alternate** handler: the AIL app is
  in Finder's Open With menu, and a double-click still opens the Swift app.
- An icon: put a 1024 px `studio/macos/icon.png` in place and `run.sh app` makes `AppIcon.icns`.

## Still blocking day-to-day use

1. **The Mac check.** It's running now, and the screens it finds broken go to their lanes.
2. **Opening a .lyric file from Finder.** Needs kksimp/ail#2837 in the pin (it waits for an AIL
   batch after AIL's pause). Then Open With > Lyric Studio AIL, a drop on its Dock icon and
   `open -a "Lyric Studio AIL" song.lyric` open the song in the window (outside songs join the
   list as in the Swift app).
3. **Settings carry-over (done).** On its first start (no
   `~/Library/Application Support/Lyric Studio AIL/prefs` yet) the AIL app reads the Swift app's
   settings with `defaults export com.kksimp.lyricstudio` and saves the library folder, engine
   folder, last song and songs opened from outside the library as its own prefs. Nothing is written
   back. Later changes in either app stay in that app. To import again, delete that prefs file.
   Everything else is shared already: songs, renders, backups, voices, Queue.json, Taste.json, FX
   presets and sound profiles live in `~/Music/Lyric Studio` (the library's parent), the same files
   for both apps.
4. **Python still runs some jobs:** voice, line re-sing, the tracks split and `reference --deep`.
   So do the models (ACE-Step, the planner, Whisper, Demucs, Seed-VC) until the ail-llm work
   lands. The engine folder and its `.venv-llm` must stay where they are.
5. **Queue-done notification:** waits on AIL PR 2832.

## The swap (after Kaleb's go)

1. Use Lyric Studio AIL day to day for a while, with the Swift app still installed.
2. On "go": rename it to Lyric Studio (`CFBundleName`, bundle file name), export the `.lyric` type
   and set `LSHandlerRank` to Owner in `studio/macos/Info.plist`, move the Swift app out of
   `~/Applications` (keep `app/` so it can come back), and run `./run.sh app --install`. Finder
   then opens songs with the AIL app. The AIL app's prefs, already carried over, stay.

## Not done yet

- Speed parity: model decode, std StoneMask on one core (AIL chain176), and the TikTok renderer.
- An app icon: none yet; `studio/macos/icon.png` (1024 px) is picked up when it exists.

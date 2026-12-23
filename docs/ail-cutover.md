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
   settings file (`~/Library/Preferences/com.kksimp.lyricstudio.plist`, with `std.plist`)
   and saves the library folder, engine folder, last song and songs opened from outside the
   library as its own prefs. Nothing is written back. Later changes in either app stay in that
   app. To import again, delete that prefs file.
   The voice's name and range and the export and release choices (not the genre) come over once
   too, also when the AIL app has run before.
   Everything else is shared already: songs, renders, backups, voices, Queue.json, Taste.json, FX
   presets and sound profiles live in `~/Music/Lyric Studio` (the library's parent), the same files
   for both apps.
   Each app can read what the other saves: effects only the AIL app has are kept in a list of
   their own (`moreFX`), because the Swift app drops every edit of a take with one it doesn't know.
   Saving such a take's edits in the Swift app drops those effects. Fields the AIL app doesn't know
   are written back as they were, and a file it can't read is copied to `NAME (unreadable).json`
   before it is written over.
4. **The AIL app starts no Python** (2026-12-22). From the engine folder it reads only models and
   data: `models/`, `seed-vc/checkpoints`, `tools/realesrgan/models` and `data/`. Every model runs on
   ail-llm. The Swift app still needs `engine.py`, `.venv-llm`, `.venv-vc` and `acestep.cpp/build`,
   and so do the old-versus-new timings, so keep them until both are done.
   On a new computer, `./run.sh models` in `studio/` downloads the models; `engine/setup.sh` is
   only needed for the Swift app.
5. **Queue-done notification:** done; needs a Mac check (permission prompt, banner).
6. **Playback crackle.** Playback crackles, worse on AirPods. `.lyric` stays with the Swift app
   until that is fixed and the Finder-open packaging passes a Mac re-check.

## The swap (after Kaleb's go)

Done in git on 2026-12-20: `main` is the AIL app, and the Swift app and Python engine are on
`swift-legacy`. Still to do on the Mac:

1. Use Lyric Studio AIL day to day for a while, with the Swift app still installed.
2. On "go": rename it to Lyric Studio (`CFBundleName`, bundle file name), export the `.lyric` type
   and set `LSHandlerRank` to Owner in `studio/macos/Info.plist` (once item 6 above is fixed),
   move the Swift app out of `~/Applications`, and run `./run.sh app --install`. Finder then opens
   songs with the AIL app. The AIL app's prefs, already carried over, stay. The Swift app can be
   rebuilt from `app/` (or `swift-legacy`) if it is needed again.

## Not done yet

- Speed parity: model decode, std StoneMask on one core (AIL chain176), and the TikTok renderer.
- An app icon: none yet; `studio/macos/icon.png` (1024 px) is picked up when it exists.

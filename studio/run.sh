#!/usr/bin/env bash
# Lyric Studio in AIL: one entry point for macOS and Linux, from studio/.
# Builds with the AIL commit pinned in .ail-version (cloned into .ail-src on first use).
#   ./run.sh test            every @test
#   ./run.sh build           build/studio
#   ./run.sh models      download the models into the engine folder
#   ./run.sh FILE.lyric      the song's summary (for now)
#   ./run.sh demo NAME       a window with one lane's widgets (editor, fields)
#   ./run.sh app [--install]  macOS: build/Lyric Studio AIL.app (--install: into ~/Applications)
#   ./run.sh goldens         rewrite src/glue/testdata/golden from the Python engine at .engine-version
# Set AIL=/path/to/ail to use an AIL you already have.
set -euo pipefail
cd "$(dirname "$0")"
pin="$(cat .ail-version)"

ail_bin() {
    if [ -n "${AIL:-}" ]; then echo "$AIL"; return; fi
    if [ ! -d .ail-src/.git ]; then
        git clone -q https://github.com/kksimp/ail .ail-src >&2
    fi
    if [ "$(git -C .ail-src rev-parse HEAD)" != "$pin" ]; then
        git -C .ail-src fetch -q origin >&2
        git -C .ail-src checkout -q "$pin" >&2
    fi
    # The first call builds AIL's native CLI from its published seed (a few minutes).
    if [ ! -x .ail-src/.native/ail ]; then
        (cd .ail-src && ./ail run examples/hello.ail >/dev/null)
    fi
    echo "$PWD/.ail-src/ail"
}

# The std.audio host the player plays through (built beside the AIL tree);
# exported as AIL_AUDIO_HOST. A machine where it can't be built still runs: the
# player tests that need it say "skipped".
audio_host() {
    local root host
    root="$(dirname "$1")"
    case "$(uname -s)" in
        Darwin) host="$root/tools/audio-host/macos/build/ail-audio-host"; script="$root/tools/audio-host/macos/run.sh" ;;
        Linux) host="$root/tools/audio-host/linux/build/ail-audio-host"; script="$root/tools/audio-host/linux/run.sh" ;;
        *) return 0 ;;
    esac
    # Built again when its source changed with the AIL pin.
    if [ ! -x "$host" ] || [ -n "$(find "$(dirname "$script")" -name build -prune -o -type f -newer "$host" -print | head -n 1)" ]; then
        "$script" >&2 || { echo "run.sh: the audio host didn't build; playback is off" >&2; return 0; }
    fi
    [ -x "$host" ] && export AIL_AUDIO_HOST="$host"
    return 0
}

case "${1:-}" in
    test)
        ail="$(ail_bin)"
        [ -n "${AIL_AUDIO_HOST:-}" ] || audio_host "$ail"
        # The player tests' stand-in audio hosts, one program under two names.
        mkdir -p build && "$ail" build testhost -o build/route-host >&2
        cp build/route-host build/late-host
        "$ail" test src ;;
    build) mkdir -p build && "$(ail_bin)" build src -o build/studio ;;
    demo) shift; mkdir -p build && "$(ail_bin)" build src -o build/studio >&2 && AIL_ROOT="$PWD/.ail-src" LYRIC_STUDIO_BIN="$PWD/build/studio" build/studio --demo "$@" ;;
    app)
        # macOS: a double-clickable "Lyric Studio AIL.app" with the app and audio hosts inside.
        # It sits beside the Swift "Lyric Studio.app" and never replaces it.
        [ "$(uname -s)" = Darwin ] || { echo "run.sh app: macOS only" >&2; exit 2; }
        ail="$(ail_bin)"; root="$(dirname "$ail")"
        "$root/tools/app-host/macos/run.sh" >&2
        "$root/tools/audio-host/macos/run.sh" >&2
        mkdir -p build && "$ail" build src -o build/studio >&2
        app="build/Lyric Studio AIL.app"
        host="$root/tools/app-host/macos/build/AIL App Host.app/Contents/MacOS"
        rm -rf "$app"
        mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
        cp macos/Info.plist "$app/Contents/Info.plist"
        # Launcher mode (AIL std.app.46): the app host is the bundle's executable and starts
        # studio --window through the relay; studio finds the rest from AIL_APP_BUNDLE.
        cp "$host/AILAppHost" "$app/Contents/MacOS/LyricStudioAIL"
        cp "$host/ail-app-relay" "$app/Contents/MacOS/ail-app-relay"
        cp build/studio "$app/Contents/MacOS/studio"
        cp -R data "$app/Contents/Resources/data"      # Whisper's word list, the artist names (common.app_file)
        cp "$root/tools/audio-host/macos/build/ail-audio-host" "$app/Contents/Helpers/"
        # The plain app host, for the windows studio opens as other processes (Settings).
        cp -R "$root/tools/app-host/macos/build/AIL App Host.app" "$app/Contents/Helpers/"
        if [ -f macos/icon.png ]; then
            # A 1024 px PNG becomes AppIcon.icns.
            set_dir="$(mktemp -d)/AppIcon.iconset"; mkdir -p "$set_dir"
            for sz in 16 32 128 256 512; do
                sips -z $sz $sz macos/icon.png --out "$set_dir/icon_${sz}x${sz}.png" >/dev/null
                sips -z $((sz * 2)) $((sz * 2)) macos/icon.png --out "$set_dir/icon_${sz}x${sz}@2x.png" >/dev/null
            done
            iconutil -c icns "$set_dir" -o "$app/Contents/Resources/AppIcon.icns"
        fi
        codesign --force --deep --sign - "$app" >/dev/null
        dest="$app"
        if [ "${2:-}" = "--install" ]; then
            mkdir -p "$HOME/Applications"
            rm -rf "$HOME/Applications/Lyric Studio AIL.app"
            cp -R "$app" "$HOME/Applications/"
            dest="$HOME/Applications/Lyric Studio AIL.app"
        fi
        # Tell Launch Services now, so Finder's Open With and drops on the Dock icon know the
        # .lyric type at once (the Swift app's build.sh does the same).
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister" -f "$dest" || true
        echo "Built: $dest" ;;
    models)
        # Downloads the models into the engine folder (Settings' choice is LYRIC_STUDIO_ENGINE here).
        mkdir -p build && "$(ail_bin)" build src -o build/studio >&2
        build/studio engine setup ;;
    goldens)
        # The Python engine the glue modules were ported from, checked out from git.
        tmp="$(mktemp -d)"
        git -C .. archive "$(cat .engine-version)" engine | tar -x -C "$tmp"
        python3 tools/engine_goldens.py "$tmp/engine"
        python3 tools/gen_chat_text.py "$tmp/engine"
        rm -rf "$tmp" ;;
    "") echo "usage: ./run.sh test | build | models | demo NAME | FILE.lyric" >&2; exit 2 ;;
    *)
        ail="$(ail_bin)"
        [ -n "${AIL_AUDIO_HOST:-}" ] || audio_host "$ail"
        # The window runs the ported engine commands as `build/studio engine CMD`.
        mkdir -p build && "$ail" build src -o build/studio >&2 && \
            AIL_ROOT="$PWD/.ail-src" LYRIC_STUDIO_BIN="$PWD/build/studio" build/studio "$@" ;;
esac

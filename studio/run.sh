#!/usr/bin/env bash
# Lyric Studio in AIL: one entry point for macOS and Linux, from studio/.
# Builds with the AIL commit pinned in .ail-version (cloned into .ail-src on first use).
#   ./run.sh test            every @test
#   ./run.sh build           build/studio
#   ./run.sh FILE.lyric      the song's summary (for now)
#   ./run.sh demo NAME       a window with one lane's widgets (editor, fields)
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

# The std.audio host the player plays through (built once beside the AIL tree);
# exported as AIL_AUDIO_HOST. A machine where it can't be built still runs: the
# player tests that need it say "skipped".
audio_host() {
    local root host script src
    root="$(dirname "$1")"
    case "$(uname -s)" in
        Darwin) host="$root/tools/audio-host/macos/build/ail-audio-host"; script="$root/tools/audio-host/macos/run.sh"; src="$root/tools/audio-host/macos/Sources" ;;
        Linux) host="$root/tools/audio-host/linux/build/ail-audio-host"; script="$root/tools/audio-host/linux/run.sh"; src="$root/tools/audio-host/linux/host.c" ;;
        *) return 0 ;;
    esac
    # rebuilt when the pin brings a newer host (the voice screen needs its input)
    if [ ! -x "$host" ] || [ -n "$(find "$src" -newer "$host" -print -quit 2>/dev/null)" ]; then
        "$script" >&2 || { echo "run.sh: the audio host didn't build; playback is off" >&2; return 0; }
    fi
    [ -x "$host" ] && export AIL_AUDIO_HOST="$host"
    return 0
}

case "${1:-}" in
    test)
        ail="$(ail_bin)"
        [ -n "${AIL_AUDIO_HOST:-}" ] || audio_host "$ail"
        "$ail" test src
        "$ail" test procx ;;
    build) mkdir -p build && "$(ail_bin)" build src -o build/studio ;;
    demo) shift; mkdir -p build && "$(ail_bin)" build src -o build/studio >&2 && AIL_ROOT="$PWD/.ail-src" build/studio --demo "$@" ;;
    goldens)
        # The Python engine the glue modules were ported from, checked out from git.
        tmp="$(mktemp -d)"
        git -C .. archive "$(cat .engine-version)" engine | tar -x -C "$tmp"
        python3 tools/engine_goldens.py "$tmp/engine"
        python3 tools/gen_chat_text.py "$tmp/engine"
        rm -rf "$tmp" ;;
    "") echo "usage: ./run.sh test | build | demo NAME | FILE.lyric" >&2; exit 2 ;;
    *)
        ail="$(ail_bin)"
        [ -n "${AIL_AUDIO_HOST:-}" ] || audio_host "$ail"
        mkdir -p build && "$ail" build src -o build/studio >&2 && AIL_ROOT="$PWD/.ail-src" build/studio "$@" ;;
esac

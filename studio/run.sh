#!/usr/bin/env bash
# Lyric Studio in AIL: one entry point for macOS and Linux, from studio/.
# Builds with the AIL commit pinned in .ail-version (cloned into .ail-src on first use).
#   ./run.sh test            every @test
#   ./run.sh build           build/studio
#   ./run.sh FILE.lyric      the song's summary (for now)
#   ./run.sh demo NAME       a window with one lane's widgets (editor)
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

case "${1:-}" in
    test) "$(ail_bin)" test src ;;
    build) mkdir -p build && "$(ail_bin)" build src -o build/studio ;;
    demo) shift; mkdir -p build && "$(ail_bin)" build src -o build/studio >&2 && AIL_ROOT="$PWD/.ail-src" build/studio --demo "$@" ;;
    "") echo "usage: ./run.sh test | build | demo NAME | FILE.lyric" >&2; exit 2 ;;
    *) mkdir -p build && "$(ail_bin)" build src -o build/studio >&2 && build/studio "$@" ;;
esac

#!/bin/bash
# The bundle's executable: points the AIL app at the hosts inside the bundle,
# then runs the window. Finder starts it with no arguments.
here="$(cd "$(dirname "$0")" && pwd)"
contents="$(dirname "$here")"
export AIL_APP_HOST="$contents/Helpers/AIL App Host.app/Contents/MacOS/AILAppHost"
export AIL_AUDIO_HOST="$contents/Helpers/ail-audio-host"
export AIL_APP_NAME="${AIL_APP_NAME:-Lyric Studio AIL}"
[ -f "$contents/Resources/icon.png" ] && export AIL_APP_ICON="$contents/Resources/icon.png"
export LYRIC_STUDIO_BIN="$here/studio"
# Homebrew and the engine's tools, which a Finder launch leaves off the PATH.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
log="$HOME/Library/Logs/Lyric Studio AIL.log"
mkdir -p "$(dirname "$log")"
exec "$here/studio" --window "$@" 2>>"$log"

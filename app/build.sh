#!/bin/zsh
# Build "Lyric Studio.app" from the Swift package and register its .lyric file type.
#   ./build.sh            build into app/build/
#   ./build.sh --install  also copy to ~/Applications (so Finder opens .lyric files with it)
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/LyricStudio"

APP="build/Lyric Studio.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LyricStudio"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null

DEST="$APP"
if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Lyric Studio.app"
  cp -R "$APP" "$HOME/Applications/"
  DEST="$HOME/Applications/Lyric Studio.app"
fi

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -f "$DEST"
echo "Built: $DEST"

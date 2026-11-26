#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
TARGET=/Applications/SplitConnect.app
BUILT=build/DerivedData/Build/Products/Release/SplitConnect.app
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

[ -f build/deps/lib/libopenconnect.a ] || Scripts/build-openconnect.sh

echo "Building Release…"
xcodegen generate > /dev/null
mkdir -p build
if ! xcodebuild -project SplitConnect.xcodeproj -scheme SplitConnect -configuration Release -derivedDataPath build/DerivedData build > build/last-build.log 2>&1; then
    grep -E 'error:' build/last-build.log | sort -u | head -20
    echo "Build failed, full log: build/last-build.log"
    exit 1
fi

if pgrep -xq SplitConnect; then
    echo "Quitting the running SplitConnect (VPN will disconnect)…"
    osascript -e 'tell application id "io.github.davidnum.splitconnect" to quit' 2> /dev/null || true
    waited=0
    while pgrep -xq SplitConnect; do
        if [ "$waited" -eq 10 ]; then
            echo "Please quit SplitConnect manually: menu bar icon → Quit. Waiting…"
        fi
        sleep 1
        waited=$((waited + 1))
        if [ "$waited" -ge 300 ]; then
            echo "SplitConnect did not quit, installation aborted"
            exit 1
        fi
    done
fi

rm -rf "$TARGET"
ditto "$BUILT" "$TARGET"
find build -name SplitConnect.app -type d -prune -exec "$LSREGISTER" -u {} \; 2> /dev/null || true
"$LSREGISTER" -f "$TARGET"
echo "Installed: $TARGET"
open "$TARGET"

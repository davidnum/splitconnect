#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
APP=build/DerivedData/Build/Products/Release/SplitConnect.app
HELPER="$APP/Contents/Library/HelperTools/io.github.davidnum.splitconnect.helper/SplitConnectHelper"
STAGE=build/package/SplitConnect

[ -f build/deps/lib/libopenconnect.a ] || Scripts/build-openconnect.sh

echo "Building Release…"
xcodegen generate > /dev/null
mkdir -p build
if ! xcodebuild -project SplitConnect.xcodeproj -scheme SplitConnect -configuration Release -derivedDataPath build/DerivedData build > build/last-build.log 2>&1; then
    grep -E 'error:' build/last-build.log | sort -u | head -20
    echo "Build failed, full log: build/last-build.log"
    exit 1
fi

for binary in "$APP/Contents/MacOS/SplitConnect" "$HELPER"; do
    external=$(otool -L "$binary" | tail -n +2 | grep -vE '^[[:space:]]*(/usr/lib/|/System/)' || true)
    if [ -n "$external" ]; then
        echo "$(basename "$binary") links libraries outside the system:"
        echo "$external"
        exit 1
    fi
    minos=$(otool -l "$binary" | awk '/LC_BUILD_VERSION/ { found = 1 } found && /minos/ { print $2; exit }')
    echo "$(basename "$binary"): macOS $minos+, system libraries only"
done
codesign --verify --deep --strict "$APP"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
OUT="build/SplitConnect-$VERSION.zip"
rm -rf "$STAGE" "$OUT"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/SplitConnect.app"
cp Resources/INSTALL.txt "$STAGE/"
ditto -c -k --keepParent "$STAGE" "$OUT"
echo "Done: $OUT ($(du -h "$OUT" | cut -f1))"

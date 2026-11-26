#!/bin/sh
set -eu

LABEL=io.github.davidnum.splitconnect.helper
APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
HELPER_BIN="$BUILT_PRODUCTS_DIR/SplitConnectHelper"
DEST="$APP/Contents/Library/HelperTools/$LABEL"
VPNC_SOURCE="$SRCROOT/Resources/vpnc-script"

if [ ! -x "$HELPER_BIN" ]; then
    echo "warning: $HELPER_BIN not built, skipping helper embedding"
    exit 0
fi

rm -rf "$DEST"
mkdir -p "$DEST"
cp "$HELPER_BIN" "$DEST/SplitConnectHelper"
sed -e '/networksetup -setdnsservers/d' "$VPNC_SOURCE" > "$DEST/vpnc-script"
chmod 755 "$DEST/vpnc-script"
codesign --force --sign - --identifier "$LABEL" "$DEST/SplitConnectHelper" 2>/dev/null

if otool -L "$DEST/SplitConnectHelper" | tail -n +2 | grep -vqE '^[[:space:]]*(/usr/lib/|/System/)'; then
    echo "error: SplitConnectHelper links libraries outside the system:"
    otool -L "$DEST/SplitConnectHelper"
    exit 1
fi

mkdir -p "$APP/Contents/Resources"
cp "$SRCROOT/Scripts/install-helper.sh" "$SRCROOT/Scripts/uninstall-helper.sh" "$APP/Contents/Resources/"

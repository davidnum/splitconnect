#!/bin/sh
set -eu

LABEL=io.github.davidnum.splitconnect.helper
SRC="$1"
REQUIREMENT_FILE="$2"
DEST="/Library/PrivilegedHelperTools/$LABEL"
PLIST="/Library/LaunchDaemons/$LABEL.plist"

[ "$(id -u)" = 0 ] || { echo "must run as root" >&2; exit 1; }
[ -x "$SRC/SplitConnectHelper" ] || { echo "helper binary not found in $SRC" >&2; exit 1; }
[ -s "$REQUIREMENT_FILE" ] || { echo "client requirement is empty" >&2; exit 1; }

launchctl bootout "system/$LABEL" 2>/dev/null || true

rm -rf "$DEST.new"
mkdir -p "$DEST.new"
cp -R "$SRC/." "$DEST.new/"
cp "$REQUIREMENT_FILE" "$DEST.new/client-requirement"
chown -R root:wheel "$DEST.new"
chmod -R go-w "$DEST.new"
chmod 755 "$DEST.new" "$DEST.new/SplitConnectHelper" "$DEST.new/vpnc-script"
chmod 644 "$DEST.new/client-requirement"
rm -rf "$DEST"
mv "$DEST.new" "$DEST"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$DEST/SplitConnectHelper</string>
    </array>
    <key>MachServices</key>
    <dict>
        <key>$LABEL</key>
        <true/>
    </dict>
    <key>StandardOutPath</key>
    <string>/Library/Logs/SplitConnectHelper.log</string>
    <key>StandardErrorPath</key>
    <string>/Library/Logs/SplitConnectHelper.log</string>
</dict>
</plist>
EOF
chown root:wheel "$PLIST"
chmod 644 "$PLIST"

launchctl bootstrap system "$PLIST"

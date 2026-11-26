#!/bin/sh
set -eu

LABEL=io.github.davidnum.splitconnect.helper

[ "$(id -u)" = 0 ] || { echo "must run as root" >&2; exit 1; }

launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL.plist"
rm -rf "/Library/PrivilegedHelperTools/$LABEL"

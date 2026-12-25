#!/bin/sh
# A temporary test of control at the login window.
#   ./spike.sh build          (not as root: signing needs your keychain)
#   sudo ./spike.sh install   then log out, wait half a minute, log in again
#   ./spike.sh result
#   sudo ./spike.sh remove
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out="$here/../../build/spike"
app="Clacks Helper.app"
root="/Library/Application Support/ClacksSpike"
plist=/Library/LaunchAgents/com.richardsutcliffe.farside.loginspike.plist
log=/Library/Logs/ClacksLoginSpike.log

case "${1:-}" in
build)
    mkdir -p "$out/$app/Contents/MacOS"
    swiftc -swift-version 6 -target arm64-apple-macos15.0 "$here/main.swift" -o "$out/$app/Contents/MacOS/Clacks Helper"
    # The installed helper's identifier and signing, so its permissions cover this too.
    cat > "$out/$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.richardsutcliffe.farside.helper</string>
<key>CFBundleExecutable</key><string>Clacks Helper</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
P
    identity=$(codesign -dv --verbose=2 "${2:-$HOME/Applications/$app}" 2>&1 | sed -n 's/^Authority=//p' | head -1)
    [ -n "$identity" ] || { echo "No installed Clacks Helper to copy the signing from."; exit 1; }
    codesign --force --options runtime --sign "$identity" "$out/$app"
    echo "Built. Signed as: $identity"
    ;;
install)
    [ "$(id -u)" = 0 ] || { echo "Run with sudo."; exit 1; }
    [ -d "$out/$app" ] || { echo "Run ./spike.sh build first."; exit 1; }
    rm -rf "$root"; mkdir -p "$root"
    ditto "$out/$app" "$root/$app"
    chown -R root:wheel "$root"; chmod -R go-w "$root"
    rm -f "$log"
    cat > "$plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>com.richardsutcliffe.farside.loginspike</string>
<key>ProgramArguments</key><array><string>$root/$app/Contents/MacOS/Clacks Helper</string></array>
<key>LimitLoadToSessionType</key><string>LoginWindow</string>
<key>RunAtLoad</key><true/>
<key>StandardOutPath</key><string>$log</string>
<key>StandardErrorPath</key><string>$log</string>
</dict></plist>
P
    chown root:wheel "$plist"; chmod 644 "$plist"
    echo "Installed. Now log out, wait half a minute, and log in again."
    ;;
result)
    [ -f "$log" ] && cat "$log" || echo "No result: the agent did not run."
    ;;
remove)
    [ "$(id -u)" = 0 ] || { echo "Run with sudo."; exit 1; }
    rm -rf "$root" "$plist" "$log"
    echo "Removed."
    ;;
*)
    sed -n 2,7p "$0"; exit 64
    ;;
esac

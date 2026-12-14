#!/bin/sh
# Builds "Menubar.app" (menu bar items, left to right: CROSSES keyboard battery, RAM, GPU, CPU; the keymap window) into
# ~/Applications and starts it at login through launchd. Run again after changing any .swift file.
# Uninstall: ./install.sh --uninstall
set -e
here=$(cd "$(dirname "$0")" && pwd)
app="$HOME/Applications/Menubar.app"
agent="$HOME/Library/LaunchAgents/local.menubar.plist"
domain="gui/$(id -u)"

# Migration: the keyboard battery used to be its own app.
old_agent="$HOME/Library/LaunchAgents/local.kb-battery.plist"
launchctl bootout "$domain" "$old_agent" 2>/dev/null || launchctl bootout "$domain/local.kb-battery" 2>/dev/null || true
rm -rf "$old_agent" "$HOME/Applications/KB Battery.app"

launchctl bootout "$domain" "$agent" 2>/dev/null || true
if [ "$1" = "--uninstall" ]; then
    rm -rf "$app" "$agent"
    echo "menubar removed"
    exit 0
fi

mkdir -p "$app/Contents/MacOS" "$HOME/Library/LaunchAgents"
cp "$here/Info.plist" "$app/Contents/Info.plist"
swiftc -O -o "$app/Contents/MacOS/menubar" "$here"/*.swift
codesign --force --sign - "$app"

cat > "$agent" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>local.menubar</string>
    <key>ProgramArguments</key>
    <array>
        <string>$app/Contents/MacOS/menubar</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
PLIST
launchctl bootstrap "$domain" "$agent"
echo "menubar running (CROSSES, RAM, GPU, CPU; keymap window on ⌃⌥K). macOS asks for Bluetooth access the first time."

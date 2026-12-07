#!/bin/bash
# Installs the skill for both Claude config dirs and the daily launchd job.
#   install.sh            install / update
#   install.sh uninstall  remove the launchd job (keeps the skill and the state)
set -eu
S="$(cd "$(dirname "$0")/.." && pwd -P)"
LABEL="dev.keveen.onvue-timesheet"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_=$(id -u)

if [ "${1:-}" = uninstall ]; then
  launchctl bootout "gui/$UID_/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"; echo "launchd job removed"; exit 0
fi

for d in "$HOME/.claude/skills" "$HOME/.claude-wiipo/skills"; do
  [ -d "$d" ] || continue
  ln -sfn "$S" "$d/onvue-timesheet"; echo "linked $d/onvue-timesheet"
done
chmod +x "$S/scripts/"*.sh "$S/scripts/ot.py"

read -r H MI < <(python3 -c 'import json,sys;t=json.load(open(sys.argv[1]))["trigger"];print(t["hour"],t["minute"])' "$S/config.json")
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.local/share/onvue-timesheet"
cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$S/scripts/trigger.sh</string></array>
  <key>StartCalendarInterval</key>
  <dict><key>Hour</key><integer>$H</integer><key>Minute</key><integer>$MI</integer></dict>
  <key>StandardOutPath</key><string>$HOME/.local/share/onvue-timesheet/launchd.out</string>
  <key>StandardErrorPath</key><string>$HOME/.local/share/onvue-timesheet/launchd.err</string>
</dict>
</plist>
EOF
launchctl bootout "gui/$UID_/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_" "$PLIST"
echo "launchd job $LABEL: every day at $(printf '%02d:%02d' "$H" "$MI"); it only acts on the trigger day"
python3 "$S/scripts/ot.py" days

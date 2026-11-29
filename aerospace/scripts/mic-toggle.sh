#!/bin/bash
# Toggles the microphone: muted (input volume 0) ↔ previous volume. Shows a notification.
# AeroSpace: ctrl-alt-cmd-shift-m (the keyboard sends it from the "mic" key of the Func layer).
STATE="${XDG_CACHE_HOME:-$HOME/.cache}/mic-volume"
mkdir -p "$(dirname "$STATE")"

cur=$(osascript -e 'input volume of (get volume settings)')
if [[ ${cur:-0} -gt 0 ]]; then
  echo "$cur" >"$STATE"
  osascript -e 'set volume input volume 0'
  msg="muted"
else
  vol=$(cat "$STATE" 2>/dev/null)
  [[ ${vol:-0} -gt 0 ]] || vol=75
  osascript -e "set volume input volume $vol"
  msg="on ($vol%)"
fi
osascript -e "display notification \"Microphone $msg\" with title \"Microphone\""

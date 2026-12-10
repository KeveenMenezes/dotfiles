#!/bin/bash
# AeroSpace ⌃⌥⌘4/5/6 (the keyboard's Fluxo layer): goes to the workspace of a Chrome profile and, when it has no
# Chrome window yet, opens one of that profile there. The profile is looked up by its display name (case
# ignored) in Chrome's Local State, so the folder (Default, Profile N) does not need to be known.
#   chrome-profile.sh <workspace> <profile name>
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
ws=${1:?workspace} name=${2:?profile name}

aerospace workspace "$ws"
[[ -n $(aerospace list-windows --workspace "$ws" --app-bundle-id com.google.Chrome --format '%{window-id}') ]] && exit 0

dir=$(python3 -I -c '
import json, os, sys
state = os.path.expanduser("~/Library/Application Support/Google/Chrome/Local State")
cache = json.load(open(state))["profile"]["info_cache"]
print(next(k for k, v in cache.items() if (v.get("name") or "").casefold() == sys.argv[1].casefold()))
' "$name" 2>/dev/null) || {
    osascript -e "display notification \"No Chrome profile named $name\" with title \"AeroSpace\""
    exit 1
}
# the Chrome binary hands the window to the running Chrome and exits (`open -na` would leave a second Chrome
# app in the Dock)
nohup "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --profile-directory="$dir" --new-window >/dev/null 2>&1 &

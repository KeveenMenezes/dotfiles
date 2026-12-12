#!/bin/bash
# Opens one of the which-key fzf pickers (whichkey.py pick <type>) straight away, without the menu.
# Action keveen.workflow.tab-pick = prefix+ctrl+a, the keyboard's Fluxo "switch tab" thumb (also ctrl+a t t).
# Same popup as the menu's pick leaves ("tool" pane); the focused pane's context goes in WK_CTX.
herdr="${HERDR_BIN_PATH:-/opt/homebrew/bin/herdr}"
dir="$(cd "$(dirname "$0")" && pwd)"
cmd="/opt/homebrew/bin/python3 -I -S $(printf %q "$dir/whichkey.py") pick $(printf %q "${1:?usage: pick-open.sh <type>}")"
args=(plugin pane open --plugin keveen.workflow --entrypoint tool --focus
      --env "WK_CTX=${HERDR_PLUGIN_CONTEXT_JSON:-}" --env "TOOL_CMD=$cmd")
# a popup still closing answers ui_busy: retry with backoff for up to ~0.5 s (same as whichkey-open.sh)
# backoff 10, 20, 40, 80, 80… ms for up to ~0.5 s: a few herdr calls instead of up to 40
wait=10 left=500
while :; do
    err=$("$herdr" "${args[@]}" 2>&1 >/dev/null) && exit 0
    [[ $err == *ui_busy* ]] || { echo "$err" >&2; exit 1; }
    ((left > 0)) || exit 1
    sleep "0.$(printf %03d "$wait")"
    ((left -= wait, wait = wait < 80 ? wait * 2 : 80))
done

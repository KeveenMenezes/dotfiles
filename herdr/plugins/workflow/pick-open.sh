#!/bin/bash
# Opens one of the which-key fzf pickers (whichkey.py pick <type>) straight away, without the menu.
# Action keveen.workflow.tab-pick = prefix+ctrl+a, the keyboard's Fluxo "switch tab" thumb (also ctrl+a t t).
# Same popup as the menu's pick leaves ("tool" pane); the focused pane's context goes in WK_CTX.
herdr="${HERDR_BIN_PATH:-/opt/homebrew/bin/herdr}"
dir="$(cd "$(dirname "$0")" && pwd)"
cmd="/opt/homebrew/bin/python3 -I -S $(printf %q "$dir/whichkey.py") pick $(printf %q "${1:?usage: pick-open.sh <type>}")"
args=(plugin pane open --plugin keveen.workflow --entrypoint tool --focus
      --env "WK_CTX=${HERDR_PLUGIN_CONTEXT_JSON:-}" --env "TOOL_CMD=$cmd")
# a popup still closing answers ui_busy: retry for up to ~0.4 s (same as whichkey-open.sh)
for _ in {1..40}; do
    err=$("$herdr" "${args[@]}" 2>&1 >/dev/null) && exit 0
    [[ $err == *ui_busy* ]] || { echo "$err" >&2; exit 1; }
    sleep 0.01
done
exit 1

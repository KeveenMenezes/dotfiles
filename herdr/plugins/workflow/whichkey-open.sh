#!/bin/bash
# Opens the which-key popup (action keveen.workflow.whichkey, bound to ctrl+a). In bash so it opens
# fast: the focused pane's context goes to the popup in WK_CTX; an optional $1 opens straight into a group.
# If the previous popup is still closing (ctrl+a right after esc), herdr answers ui_busy:
# retries for up to ~0.4 s instead of dropping the key. WK_TREE is the test tree (tests/e2e.sh).
herdr="${HERDR_BIN_PATH:-/opt/homebrew/bin/herdr}"
args=(plugin pane open --plugin keveen.workflow --entrypoint whichkey --focus
      --env "WK_CTX=${HERDR_PLUGIN_CONTEXT_JSON:-}")
[[ -n ${1:-} ]] && args+=(--env "WK_START=$1")
[[ -n ${WK_TREE:-} ]] && args+=(--env "WK_TREE=$WK_TREE")
for _ in {1..40}; do
    err=$("$herdr" "${args[@]}" 2>&1 >/dev/null) && exit 0
    [[ $err == *ui_busy* ]] || { echo "$err" >&2; exit 1; }
    sleep 0.01
done
exit 1

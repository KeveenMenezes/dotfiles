#!/bin/sh
# nvim-tab.sh <file or folder>...: opens nvim in a new herdr tab named after the folder (the folder itself, or the
# folder of the first file). The tab keeps its nu shell after :q, in that folder. Called by yazi.sh and `y` (nushell).
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
[ $# -eq 0 ] && exit 0

if [ $# -eq 1 ] && [ -d "$1" ]; then
  dir=$(cd "$1" && pwd)
  args=" ."
else
  dir=$(cd "$(dirname "$1")" && pwd)
  args=""
  for f in "$@"; do
    case "$f" in /*) ;; *) f="$PWD/$f" ;; esac
    # single quotes: literal in nushell and in POSIX shells alike
    args="$args '$f'"
  done
fi

tab=$(herdr tab create ${HERDR_WORKSPACE_ID:+--workspace "$HERDR_WORKSPACE_ID"} --cwd "$dir" --label "$(basename "$dir")" --focus) || exit 1
pane=$(printf '%s' "$tab" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["root_pane"]["pane_id"])') || exit 1
herdr pane run "$pane" "nvim$args" >/dev/null

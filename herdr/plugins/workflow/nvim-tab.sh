#!/bin/sh
# nvim-tab.sh <file or folder>...: opens nvim in a new herdr tab named after the folder (the folder itself, or the
# folder of the first file). The tab keeps its nu shell after :q, in that folder. Called by yazi.sh and `y` (nushell).
# nvim-tab.sh --run CMD [file or folder]: the same new tab, running CMD instead of nvim (yazi's C runs claude).
# Outside herdr, CMD runs right here, in that folder.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"

run=""
if [ "$1" = "--run" ]; then
  run=$2
  shift 2
  [ $# -eq 0 ] && set -- "$PWD"
fi
[ $# -eq 0 ] && exit 0

if [ -d "$1" ]; then
  dir=$(cd "$1" && pwd)
else
  dir=$(cd "$(dirname "$1")" && pwd)
fi

if [ -n "$run" ]; then
  cmd=$run
  if [ "${HERDR_ENV:-}" != 1 ]; then
    cd "$dir" && exec /bin/sh -c "$cmd"
  fi
elif [ $# -eq 1 ] && [ -d "$1" ]; then
  cmd="nvim ."
else
  cmd="nvim"
  for f in "$@"; do
    case "$f" in /*) ;; *) f="$PWD/$f" ;; esac
    # single quotes: literal in nushell and in POSIX shells alike
    cmd="$cmd '$f'"
  done
fi

tab=$(herdr tab create ${HERDR_WORKSPACE_ID:+--workspace "$HERDR_WORKSPACE_ID"} --cwd "$dir" --label "$(basename "$dir")" --focus) || exit 1
pane=$(printf '%s' "$tab" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["root_pane"]["pane_id"])') || exit 1
herdr pane run "$pane" "$cmd" >/dev/null

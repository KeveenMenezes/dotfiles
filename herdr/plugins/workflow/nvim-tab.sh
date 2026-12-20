#!/bin/sh
# nvim-tab.sh <file or folder>...: opens nvim in a new herdr tab named after the folder (the folder itself, or the
# folder of the first file). The tab keeps its nu shell after :q, in that folder. Called by yazi.sh and `y` (nushell).
# Files (not a folder) go first to the nvim already open in the same git worktree, if there is one: its pane gets the
# focus and no tab is created (`rider-bridge nvim --reuse`, the same pane choice as Rider's "open in nvim").
# nvim-tab.sh --run CMD [file or folder]: the same new tab, running CMD instead of nvim (yazi's C runs claude).
# Outside herdr, CMD runs right here, in that folder.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
# HERDR_BIN and RIDER_BRIDGE: for the tests (bin/tests/rider-bridge.test.py)
herdr=${HERDR_BIN:-herdr}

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
  if [ "${HERDR_ENV:-}" = 1 ]; then
    reuse=1
    for f in "$@"; do [ -f "$f" ] || reuse=0; done
    if [ "$reuse" = 1 ] && "${RIDER_BRIDGE:-$HOME/dotfiles/bin/rider-bridge}" nvim --reuse "$@" 2>/dev/null; then
      exit 0
    fi
  fi
  cmd="nvim"
  for f in "$@"; do
    case "$f" in /*) ;; *) f="$PWD/$f" ;; esac
    # single quotes: literal in nushell and in POSIX shells alike
    cmd="$cmd '$f'"
  done
fi

tab=$("$herdr" tab create ${HERDR_WORKSPACE_ID:+--workspace "$HERDR_WORKSPACE_ID"} --cwd "$dir" --label "$(basename "$dir")" --focus) || exit 1
pane=$(printf '%s' "$tab" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["root_pane"]["pane_id"])') || exit 1
"$herdr" pane run "$pane" "$cmd" >/dev/null

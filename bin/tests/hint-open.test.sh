#!/usr/bin/env bash
# Tests for bin/hint-open with a fake herdr, nvim, pr-view, open and chrome-open that log their arguments.
#   bash bin/tests/hint-open.test.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cmd=$(readlink -f "$here/../hint-open")
tmp=$(mktemp -d "${TMPDIR:-/tmp}/hint-open-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1"; printf '     got:  %s\n     want: %s\n' "$2" "$3"; fails=$((fails + 1)); fi; }
export LOG="$tmp/log"
for name in herdr nvim pr-view open chrome-open; do
    printf '#!/bin/bash\n{ printf "%s"; printf " <%%s>" "$@"; echo; } >>"$LOG"\n[[ $1$2 == panesplit ]] && echo '"'"'{"result":{"pane":{"pane_id":"w1:p9"}}}'"'"'\nexit 0\n' "$name" >"$tmp/$name"
    chmod +x "$tmp/$name"
done
export HERDR_BIN="$tmp/herdr" HINT_NVIM="$tmp/nvim" HINT_PR_VIEW="$tmp/pr-view" HINT_OPEN="$tmp/open" HINT_CHROME_OPEN="$tmp/chrome-open"
export HERDR_ENV=1 HERDR_PANE_ID=w1:p1
run() { : >"$LOG"; bash "$cmd" "$@" 2>/dev/null; rc=$?; out=$(cat "$LOG"); }

evil="$tmp/a'; touch pwned; \$(id).txt"
: >"$evil"
run file "$evil" 12
check "a file: the path travels in the environment, the typed line is fixed" "$out" \
    "herdr <pane> <split> <--pane> <w1:p1> <--direction> <right> <--focus> <--cwd> <$tmp> <--env> <HINT_KIND=file> <--env> <HINT_PATH=$evil> <--env> <HINT_LINE=12>
herdr <pane> <run> <w1:p9> <exec $cmd --run>"
HINT_KIND=file HINT_PATH="$evil" HINT_LINE=12 run --run
check "--run: nvim at the line" "$out" "nvim <+12> <--> <$evil>"
run pr o/r 7 https://github.com/o/r/pull/7
check "a pull request" "$(head -1 "$LOG" | grep -o '<HINT_.*')" "<HINT_KIND=pr> <--env> <HINT_REPO=o/r> <--env> <HINT_NUMBER=7>"
HINT_KIND=pr HINT_REPO=o/r HINT_NUMBER=7 run --run
check "--run: pr-view" "$out" "pr-view <o/r> <7>"
run file "$tmp/none"
check "a missing file opens nothing" "$rc:$out" "1:"
run pr '--x/y' 7 u
check "a repo that reads as an option is refused" "$rc:$out" "2:"
export HERDR_ENV=
run file "$evil"
check "outside herdr: the text editor" "$out" "open <-t> <$evil>"
run pr o/r 7 https://github.com/o/r/pull/7
check "outside herdr: the browser" "$out" "chrome-open <https://github.com/o/r/pull/7>"
((fails == 0)) && echo "all passed" || { echo "$fails failed"; exit 1; }

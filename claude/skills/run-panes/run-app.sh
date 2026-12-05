#!/usr/bin/env bash
# Runs one app in the pane it was typed into (run-pool.sh types `bash run-app.sh <state-file>` there), so the user
# sees its output, scrolls, presses ctrl+c and restarts it with the up arrow. The state file (written by run-pool.sh
# with printf %q) holds RUN_LABEL, RUN_CWD and RUN_CMD; RUN_CMD runs through `bash -lc` (the pane shell may be
# nushell). The pane label shows the state: "<label>" while it runs, "<label> · exited <code>" once it ends
# ("<label> · ready" is set by `run-pool.sh wait`).
set -u
f=${1:?state file}
# shellcheck source=/dev/null
. "$f"
herdr=${HERDR_BIN_PATH:-herdr}
pane=${HERDR_PANE_ID:-}
label() { [ -n "$pane" ] && "$herdr" pane rename "$pane" "$1" >/dev/null 2>&1; }

cd "$RUN_CWD" || { echo "[run-panes] $RUN_LABEL: no folder $RUN_CWD"; label "$RUN_LABEL · exited 1"; exit 1; }
label "$RUN_LABEL"
printf '\033[2J\033[H' # a clean screen for this run (the previous run stays in the scrollback)
printf '\033[38;2;41;184;219m▶ %s\033[0m \033[38;2;107;107;107m%s · %s\033[0m\n' "$RUN_LABEL" "${RUN_CWD/#$HOME/\~}" "$RUN_CMD"
# ctrl+c reaches the app (same foreground group); this shell only waits for it to end and then reports the code. A
# handler, not an ignore: an ignored SIGINT would be inherited by the app.
trap ':' INT
bash -lc "$RUN_CMD"
code=$?
label "$RUN_LABEL · exited $code"
printf '\033[38;2;107;107;107m[run-panes] %s exited (%s) · ↑ enter runs it again\033[0m\n' "$RUN_LABEL" "$code"
exit 0

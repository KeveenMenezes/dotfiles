#!/opt/homebrew/bin/bash
# shellcheck disable=SC2016,SC2034 # check() evaluates its condition later
# Two writers on one task while the strangler lasts (task v2, Fase 2): baton and the bash path (TASK_BATON=0) at
# the same time, on the same TASK.md and state.json, through the lock files they share.
#   - N `baton log` + N `task log` in parallel: 2N entries across TASK.md + LOG.md, each once
#   - N `baton stage` + N `task stage` in parallel: state.json stays JSON and its stage_log has 2N entries
#
#   task/tests/baton-concurrency.sh <baton binary> [N=50]
set -uo pipefail
DOT=$(cd "$(dirname "$0")/../.." && pwd)
BATON=$(cd "$(dirname "$1")" && pwd)/$(basename "$1") N=${2:-50}
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/baton-conc.XXXXXX")" && pwd -P)
PASS=0 FAIL=0
trap 'if ((FAIL == 0)); then rm -rf "$T"; echo "── $PASS ok"; else echo "── $PASS ok, $FAIL failed (kept: $T)"; exit 1; fi' EXIT # (a false here would not set the exit code)
check() { if eval "$2"; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m %s\n' "$1"; fi; }

mkdir -p "$T"/{r/t1,bin,cache}
printf 'TASK_ROOT="%s"\nTASK_REPOS_DIR="%s"\nTASK_PROJECT_DIRS=()\n' "$T/r" "$T/projects" >"$T/config.sh"
printf '#!/bin/bash\nexit 1\n' >"$T/bin/herdr"
chmod +x "$T/bin/herdr"
export XDG_CACHE_HOME="$T/cache" HERDR_BIN_PATH="$T/bin/herdr" TASK_DOTFILES="$DOT" TASK_CONFIG="$T/config.sh" \
    TASK_DIRENV=0 TASK_NOTIFY=0 TASK_CYCLE_ROLES=0 TASK_VISUAL=0 TASK_PREFLIGHT=off PATH="$T/bin:$PATH" \
    TASK_LOG_KEEP=10 BATON_ROOTS="$T/r" BATON_PROG=task
unset TASK_PERSONAL_ROOT HERDR_ENV
sed -e 's/{{TICKET}}/-/' -e 's/{{TITLE}}/Concurrency/' -e 's/{{EPIC}}/-/' -e 's/{{DATE}}/2026-12-12/' \
    -e 's/{{LABEL}}/t1/' -e 's/{{NOW}}/2026-12-12 10:00/' "$DOT/task/templates/TASK.md" >"$T/r/t1/TASK.md"

echo "$N + $N Log writers"
for i in $(seq "$N"); do
    "$BATON" log t1 "entry baton $i" >/dev/null 2>>"$T/err" &
    TASK_BATON=0 "$DOT/bin/task" log t1 "entry bash $i" >/dev/null 2>>"$T/err" &
done
wait
entries=$(cat "$T/r/t1/TASK.md" "$T/r/t1/LOG.md" 2>/dev/null | grep -oE 'entry (baton|bash) [0-9]+$' | sort)
check "$((2 * N)) entries" '[[ $(wc -l <<<"$entries") -eq $((2 * N)) ]]'
check "none duplicated" '[[ -z $(uniq -d <<<"$entries") ]]'
check "every writer's entries" '[[ $(grep -c baton <<<"$entries") -eq $N && $(grep -c bash <<<"$entries") -eq $N ]]'
check "Log keeps the newest $TASK_LOG_KEEP" '[[ $(sed -n "/^## Log/,\$p" "$T/r/t1/TASK.md" | grep -cE "^- [0-9]{4}") -eq $TASK_LOG_KEEP ]]'
check "no errors" '[[ ! -s $T/err ]]'
[[ -s $T/err ]] && head -5 "$T/err"

echo "$N + $N state writers"
: >"$T/err"
stages=(build check ship)
for i in $(seq "$N"); do
    { "$BATON" stage t1 "${stages[i % 3]}" >/dev/null 2>>"$T/err" || echo "baton $?" >>"$T/rc"; } &
    { TASK_BATON=0 "$DOT/bin/task" stage t1 "${stages[(i + 1) % 3]}" >/dev/null 2>>"$T/err" || echo "bash $?" >>"$T/rc"; } &
done
wait
st="$T/r/t1/.task/state.json"
check "state.json is JSON" 'jq -e . "$st" >/dev/null'
check "stage_log has $((2 * N)) entries" '[[ $(jq ".stage_log | length" "$st") -eq $((2 * N)) ]]'
check "every writer exits 0" '[[ ! -s $T/rc ]]'
check "stderr only the stage lines and their warnings" '! grep -vE " t1: " "$T/err" >/dev/null'
grep -vE " t1: " "$T/err" | head -5

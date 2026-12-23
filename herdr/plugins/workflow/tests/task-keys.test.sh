#!/usr/bin/env bash
# Tests for task-keys.sh (ctrl+a e a/s/y/x/X) with a fake baton and a fake fzf in PATH; nothing real is touched.
#   bash herdr/plugins/workflow/tests/task-keys.test.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
keys="$here/../task-keys.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/task-keys-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fails=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else fail "$1"; echo "     log: $(tr '\n' '|' <"$log")"; fi; }

mkdir -p "$tmp/bin" "$tmp/big" "$tmp/small" "$tmp/gone"
rmdir "$tmp/gone"
dd if=/dev/zero of="$tmp/big/f" bs=1024 count=3072 2>/dev/null
dd if=/dev/zero of="$tmp/small/f" bs=1024 count=8 2>/dev/null
log="$tmp/baton.log"
export BATON_LOG=$log FZF_IN="$tmp/fzf.in" FZF_ARGS="$tmp/fzf.args"
export TASK_KEYS_CURRENT="$tmp/current"
printf '#!/bin/bash\n[[ ${1:-} == repos ]] && echo repo-a && echo repo-b && exit\necho t-1\n' >"$TASK_KEYS_CURRENT"
chmod +x "$TASK_KEYS_CURRENT"
cat >"$tmp/list.json" <<EOF
[{"id":"t-active","status":"active","dir":"$tmp/small","title":"open one"},
 {"id":"t-closed","status":"closed","dir":"$tmp/small","title":"closed one"},
 {"id":"t-big","status":"done","dir":"$tmp/big","title":"big done"},
 {"id":"t-small","status":"done","dir":"$tmp/small","title":"small done"},
 {"id":"t-gone","status":"done","dir":"$tmp/gone","title":"no folder"}]
EOF
export NO_PROPOSAL='{"stage":"build","ready":null}'
export LIST_JSON="$tmp/list.json" NOTIFY_LOG="$tmp/notify.log" HERDR_BIN_PATH="$tmp/bin/herdr"
# fake baton: logs each call; list/stage --json answer; close fails for $CLOSE_FAIL
cat >"$tmp/bin/baton" <<'EOF'
#!/bin/bash
echo "$*" >>"$BATON_LOG"
case "$1 $*" in
"list "*) cat "$LIST_JSON" ;;
"stage "*--json*) echo "${STAGE_JSON:-$NO_PROPOSAL}" ;;
"stage "*) [[ -z ${STAGE_FAIL:-} ]] || { echo "stage refused" >&2; exit 1; }
    printf '\033[31m!\033[0m acceptance 0/3 passing\n' >&2; echo "stage: $3" ;;
"close "*)
    [[ $2 != "${CLOSE_FAIL:-}" ]] || { echo "worktree dirty" >&2; exit 1; }
    [[ $* == *--yes* ]] && exit 0
    printf 'Close %s? [y/N] ' "$2" >&2; read -r a
    [[ $a == y ]] || { echo "cancelled (no terminal? …)" >&2; exit 1; } ;;
"add-repo "*) [[ -z ${ADD_FAIL:-} ]] || { echo "clone missing" >&2; exit 1; } ;;
esac
EOF
# fake fzf: keeps its input and args, prints the lines that match $FZF_PICK (none: as Esc, exit 130)
cat >"$tmp/bin/fzf" <<'EOF'
#!/bin/bash
cat >"$FZF_IN"
echo "$*" >"$FZF_ARGS"
grep -E "$FZF_PICK" "$FZF_IN" || exit 130
EOF
# fake herdr: only the notifications
cat >"$tmp/bin/herdr" <<'EOF'
#!/bin/bash
echo "$*" >>"$NOTIFY_LOG"
EOF
chmod +x "$tmp/bin/baton" "$tmp/bin/fzf" "$tmp/bin/herdr"
export PATH="$tmp/bin:$PATH"
run() { : >"$log"; : >"$NOTIFY_LOG"; "$keys" "$@" >"$tmp/out" 2>&1; }

# stage: the given one, --yes, no question; what baton said is the notification
run stage check </dev/null
rc=$?
check "stage: baton stage t-1 check --yes, no fzf" '[[ $rc == 0 && $(cat "$log") == "stage t-1 check --yes" && ! -e $FZF_IN ]]'
check "stage: success is a notification, warnings in, colors out" \
    'grep -qx "notification show t-1: check --body ! acceptance 0/3 passing stage: check --sound none" "$NOTIFY_LOG"'
STAGE_FAIL=1 run stage check </dev/null
rc=$?
check "stage: an error exits 1, its text last, no notification" '[[ $rc == 1 && $(tail -1 "$tmp/out") == "stage refused" && ! -s $NOTIFY_LOG ]]'
run stage
rc=$?
check "stage: without one, usage and nothing runs" '[[ $rc == 2 && ! -s $log ]]'

# approve: only the plan or nothing proposed
run approve
check "approve: nothing proposed → baton approve t-1" 'grep -qx "approve t-1" "$log" && grep -q "plan approved" "$NOTIFY_LOG"'
STAGE_JSON='{"stage":"build","ready":{"next":"build","kind":"plan"}}' run approve
check "approve: the plan proposed → baton approve t-1" 'grep -qx "approve t-1" "$log"'
for p in check:c ship:s paused:p discarded:x; do
    STAGE_JSON='{"stage":"build","ready":{"next":"'${p%:*}'","kind":""}}' run approve
    rc=$?
    check "approve: ${p%:*} proposed → not approved, says the key" '[[ $rc == 1 ]] && ! grep -q "^approve" "$log" && grep -q "${p%:*} is proposed (e s ${p#*:} " "$tmp/out"'
done
STAGE_JSON='not json' run approve
rc=$?
check "approve: unreadable state → not approved" '[[ $rc != 0 ]] && ! grep -q "^approve" "$log"'

# add-repo: pick, Esc, error
FZF_PICK='^repo-b$' run add-repo
check "add-repo: adds the picked one, notification" '[[ $(cat "$log") == "add-repo t-1 repo-b" ]] && grep -q "repo-b added" "$NOTIFY_LOG"'
FZF_PICK='^nothing$' run add-repo
rc=$?
check "add-repo: Esc exits 0, nothing added" '[[ $rc == 0 && ! -s $log && ! -s $NOTIFY_LOG ]]'
FZF_PICK='^repo-b$' ADD_FAIL=1 run add-repo
rc=$?
check "add-repo: an error exits non-zero" '[[ $rc != 0 && ! -s $NOTIFY_LOG ]] && grep -q "clone missing" "$tmp/out"'

# close: without --yes (baton asks); no is not an error
run close <<<"y"
rc=$?
check "close: baton close t-1, no --yes" '[[ $rc == 0 && $(cat "$log") == "close t-1" ]] && grep -q "t-1 closed" "$NOTIFY_LOG"'
run close <<<"n"
rc=$?
check "close: n exits 0, no notification" '[[ $rc == 0 && ! -s $NOTIFY_LOG ]] && grep -q "Close t-1?" "$tmp/out"'
CLOSE_FAIL=t-1 run close <<<"y"
rc=$?
check "close: an error exits non-zero and shows" '[[ $rc != 0 && ! -s $NOTIFY_LOG ]] && grep -q "worktree dirty" "$tmp/out"'

# not in a task: nothing runs, error out
printf '#!/bin/bash\necho "not in a task" >&2; exit 1\n' >"$tmp/nocurrent"
chmod +x "$tmp/nocurrent"
: >"$log"
TASK_KEYS_CURRENT="$tmp/nocurrent" "$keys" close >"$tmp/out" 2>&1
rc=$?
check "close outside a task: exit 1, baton not called" '[[ $rc == 1 && ! -s $log ]]'

# sweep: only the done ones, biggest first, with sizes; marked ones closed with --yes, a failure does not stop
FZF_PICK='t-(big|small|gone)' CLOSE_FAIL=t-big run sweep <<<"y"
rc=$?
check "sweep: only status done listed" '! grep -qE "t-active|t-closed" "$FZF_IN" && [[ $(wc -l <"$FZF_IN") -eq 3 ]]'
check "sweep: biggest first, sizes shown" '[[ $(head -1 "$FZF_IN" | cut -f2) == *"3M  t-big  big done" ]] && grep -q "0K  t-gone" "$FZF_IN"'
check "sweep: fzf --multi" 'grep -q -- "--multi" "$FZF_ARGS"'
check "sweep: each closed with --yes, in order" '[[ $(grep "^close" "$log" | tr "\n" "|") == "close t-big --yes|close t-small --yes|close t-gone --yes|" ]]'
check "sweep: summary counts the failure" 'grep -q "closed 2 of 3 · failed: t-big" "$tmp/out" && [[ $rc != 0 ]]'
check "sweep: batch size in the question" 'grep -q "Close these 3 task(s) (~3M on disk)" "$tmp/out"'

FZF_PICK='t-small' run sweep <<<"n"
rc=$?
check "sweep: no to the batch closes nothing" '! grep -q "^close" "$log" && [[ $rc == 0 ]]'
FZF_PICK='^nothing$' run sweep </dev/null
rc=$?
check "sweep: Esc closes nothing, exits 0" '[[ $rc == 0 ]] && ! grep -q "^close" "$log"'

FZF_PICK='t-small' run sweep <<<"y"
rc=$?
check "sweep: all closed → exit 0, notification" '[[ $rc == 0 ]] && grep -q "closed 1 task(s) --body t-small" "$NOTIFY_LOG"'

echo '[]' >"$LIST_JSON"
run sweep </dev/null
check "sweep: no done task, says so" 'grep -q "no done task left" "$NOTIFY_LOG"'

((fails == 0)) && echo "all passed" || echo "$fails failed"
((fails == 0))

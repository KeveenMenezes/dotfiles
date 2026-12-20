#!/usr/bin/env bash
# Tests for task-keys.sh (ctrl+a e s/y/x/X) with a fake baton and a fake fzf in PATH; nothing real is touched.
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
printf '#!/bin/bash\necho t-1\n' >"$TASK_KEYS_CURRENT"
chmod +x "$TASK_KEYS_CURRENT"
cat >"$tmp/list.json" <<EOF
[{"id":"t-active","status":"active","dir":"$tmp/small","title":"open one"},
 {"id":"t-closed","status":"closed","dir":"$tmp/small","title":"closed one"},
 {"id":"t-big","status":"done","dir":"$tmp/big","title":"big done"},
 {"id":"t-small","status":"done","dir":"$tmp/small","title":"small done"},
 {"id":"t-gone","status":"done","dir":"$tmp/gone","title":"no folder"}]
EOF
export LIST_JSON="$tmp/list.json"
# fake baton: logs each call; list/stage --json answer; close fails for $CLOSE_FAIL
cat >"$tmp/bin/baton" <<'EOF'
#!/bin/bash
echo "$*" >>"$BATON_LOG"
case "$1 $*" in
"list "*) cat "$LIST_JSON" ;;
"stage "*--json*) echo '{"stage":"build"}' ;;
"close "*) [[ $2 != "${CLOSE_FAIL:-}" ]] || { echo "worktree dirty" >&2; exit 1; } ;;
esac
EOF
# fake fzf: keeps its input and args, prints the lines that match $FZF_PICK (none: as Esc, exit 130)
cat >"$tmp/bin/fzf" <<'EOF'
#!/bin/bash
cat >"$FZF_IN"
echo "$*" >"$FZF_ARGS"
grep -E "$FZF_PICK" "$FZF_IN" || exit 130
EOF
chmod +x "$tmp/bin/baton" "$tmp/bin/fzf"
export PATH="$tmp/bin:$PATH"
run() { : >"$log"; "$keys" "$@" >"$tmp/out" 2>&1; }

# stage: the four stages in fzf, the current one in the header, then baton stage <id> <picked>
FZF_PICK='^check$' run stage
check "stage: baton stage t-1 check" 'grep -qx "stage t-1 check" "$log"'
check "stage: fzf offers build/check/ship/done" '[[ $(tr "\n" " " <"$FZF_IN") == "build check ship done " ]]'
check "stage: header shows the current stage" 'grep -q "now: build" "$FZF_ARGS"'
FZF_PICK='^nothing$' run stage
check "stage: Esc changes nothing" '! grep -q "^stage t-1 [a-z]*$" "$log"'

# approve and close: the focused task, close without --yes (baton asks)
run approve
check "approve: baton approve t-1" '[[ $(cat "$log") == "approve t-1" ]]'
run close
check "close: baton close t-1, no --yes" '[[ $(cat "$log") == "close t-1" ]]'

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
check "sweep: no to the batch closes nothing" '! grep -q "^close" "$log" && grep -q "nothing closed" "$tmp/out"'
FZF_PICK='^nothing$' run sweep </dev/null
check "sweep: Esc closes nothing" '! grep -q "^close" "$log"'

echo '[]' >"$LIST_JSON"
run sweep </dev/null
check "sweep: no done task, says so" 'grep -q "no done task left" "$tmp/out"'

((fails == 0)) && echo "all passed" || echo "$fails failed"
((fails == 0))

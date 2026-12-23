#!/bin/bash
# Tests for auto-panes.sh, apply.sh and the pane pool, with a fake herdr (no real pane is touched). ~30s.
# The fake keeps its panes in $T/panes and really runs what `pane run` gets, so the monitors close their own pane.
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); T=$(cd "$T" && pwd -P)
fails=0
trap 'touch "$T/stop"; kill $(cat "$T"/pids 2>/dev/null) 2>/dev/null; rm -rf "$T"' EXIT
ok() { if [ "$2" = 0 ]; then echo "ok    $1"; else echo "FAIL  $1"; fails=$((fails + 1)); fi; }
is() { [ "$2" = "$3" ]; ok "$1" $?; [ "$2" = "$3" ] || echo "      got: $2 · want: $3"; }
until_ok() { local n=$1 i; shift; for ((i = 0; i < n * 5; i++)); do "$@" && return 0; sleep 0.2; done; return 1; }

mkdir -p "$T/bin" "$T/home/.claude" "$T/panes" "$T/cwd"
cat >"$T/bin/herdr" <<'F'
#!/bin/bash
echo "$*" >>"$T/calls"
[ -e "$T/herdr-down" ] && exit 1
case "$1 $2" in
  "pane layout")
    (echo me; ls "$T/panes") | jq -R . | jq -s --argjson z "$([ -e "$T/zoom" ] && echo true || echo false)" '{result: {layout: {zoomed: $z, panes: [to_entries[] | {pane_id: .value, rect: {x: (if .key == 0 then 0 else 50 end), height: 10}}]}}}' ;;
  "pane split")
    mkdir -p "$T/ids"; n=1; until mkdir "$T/ids/$n" 2>/dev/null; do n=$((n + 1)); done; touch "$T/panes/p$n"   # splits run at the same time
    echo "{\"result\":{\"pane\":{\"pane_id\":\"p$n\"}}}" ;;
  "pane run") bash -c "$4" >"$T/screen.$3" 2>/dev/null & echo $! >>"$T/pids" ;;
  "pane get") [ -e "$T/panes/$3" ] || [ -e "$T/moved/$3" ] || exit 1; f=false; [ -e "$T/focus.$3" ] && f=true; echo "{\"result\":{\"pane\":{\"focused\":$f}}}" ;;
  "pane close") rm -f "$T/panes/$3" "$T/moved/$3" ;;
esac
F
chmod +x "$T/bin/herdr"
export T PATH="$T/bin:$PATH" HOME="$T/home" HERDR_ENV=1 HERDR_PANE_ID=me TERM=xterm
export AUTO_PANES_WAIT=1 BG_DONE_HOLD=2 BG_FAIL_HOLD=2 AUTO_PANES_ZOOM_WAIT=1
unset CLAUDE_CONFIG_DIR

session() { S="$T/tmp/$1"; mkdir -p "$S/tasks"; D="$S/bg-panes"; }
bash_in() { # <task-id>
  jq -nc --arg f "$S/tasks/$1.output" --arg d "label $1" --arg c "$T/cwd" '{session_id: "s", transcript_path: "/x/slug/s.jsonl", cwd: $c, tool_name: "Bash",
    tool_input: {command: "x", description: $d, run_in_background: true}, tool_response: {stdout: "", backgroundTaskId: "b", backgroundOutputPath: $f}}'
}
hook() { bash "$here/auto-panes.sh"; }
panes() { ls "$T/panes" | wc -l | tr -d ' '; }
has_panes() { [ "$(panes)" = "$1" ]; }
rows() { grep -c . "$D/bg-tasks.tsv" 2>/dev/null || true; }

echo "# nothing happens"
session quiet
echo run >"$S/tasks/b1.output"
bash_in b1 | HERDR_ENV='' hook
bash_in b1 | jq -c '.agent_id = "a1"' | hook
jq -nc '{tool_name: "Bash", tool_input: {command: "ls"}, tool_response: {stdout: "\"backgroundOutputPath\"", backgroundTaskId: null}}' | hook
jq -nc '{tool_name: "Agent", tool_input: {description: "x"}, tool_response: {status: "completed", agentId: "a"}}' | hook
printf 'hi\n\n[exited with code 0]\n' >"$S/tasks/b2.output"; bash_in b2 | hook
printf 'hi\n\n[killed]\n' >"$S/tasks/b3.output"; bash_in b3 | hook
echo garbage '"async_launched"' | hook
sleep 2.5
is "outside herdr, in a subagent, plain Bash, sync agent, short tasks: no pane" "$(panes)" 0
[ ! -e "$D" ]; ok "and no state" $?

echo "# the turn"
ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }
touch "$T/herdr-down"
out=$(bash_in b1 | hook 2>&1); is "silent, exit 0 with herdr failing" "$out/$?" "/0"
big=$(jq -nc '{tool_name: "Bash", tool_input: {}, tool_response: {stdout: ("x" * 30000)}}')
t0=$(ms); for _ in 1 2 3 4 5; do printf '%s' "$big" | hook; done; t1=$(ms)
echo "      plain Bash: $(((t1 - t0) / 5)) ms"; [ $(((t1 - t0) / 5)) -lt 100 ]; ok "plain Bash under 100 ms" $?
t0=$(ms); for _ in 1 2 3 4 5; do bash_in b1 | hook; done; t1=$(ms)
echo "      background: $(((t1 - t0) / 5)) ms (with the jq that builds the input)"; [ $(((t1 - t0) / 5)) -lt 100 ]; ok "background under 100 ms" $?
sleep 2; rm "$T/herdr-down"

echo "# a task gets a pane, and the pane closes by itself"
session one
echo compiling >"$S/tasks/b1.output"
bash_in b1 | hook; bash_in b1 | hook
until_ok 5 has_panes 1; ok "one pane for the same task sent twice" $?
is "one row" "$(rows)" 1
grep -q -- '--no-focus' "$T/calls"; ok "split without focus" $?
until_ok 4 grep -q compiling "$T/screen.p1"; ok "the monitor shows the output" $?
touch "$T/focus.p1"; printf '\n[killed]\n' >>"$S/tasks/b1.output"
sleep 8; is "focused: stays open" "$(panes)" 1
grep -q stopped "$T/screen.p1"; ok "[killed] shows as stopped" $?
rm "$T/focus.p1"; until_ok 8 has_panes 0; ok "without focus: closes" $?
is "registry has no pane left" "$(grep -c . "$D/panes.tsv")" 0

echo "# zoom and moved panes"
session zoom; touch "$T/zoom"
echo run >"$S/tasks/b1.output"; bash_in b1 | hook; sleep 3
is "zoomed tab: no split" "$(panes)" 0
rm "$T/zoom"; until_ok 4 has_panes 1; ok "zoom off: the pane opens" $?
p=$(ls "$T/panes"); touch "$T/zoom"; printf '\n[exited with code 0]\n' >>"$S/tasks/b1.output"
sleep 8; is "zoomed tab: no close" "$(panes)" 1
rm "$T/zoom"; mkdir "$T/moved"; mv "$T/panes/$p" "$T/moved/$p"; touch "$T/focus.$p"   # another tab, still open
echo run >"$S/tasks/b2.output"; bash_in b2 | hook; until_ok 4 grep -q b2.output "$D/bg-tasks.tsv"; sleep 1
grep -q "^$p	" "$D/panes.tsv"; ok "a moved pane stays ours" $?
rm "$T/focus.$p"; echo 99999999 >"$D/owner"
moved_gone() { [ -z "$(ls "$T/moved" "$T/panes")" ] || [ "$(ls "$T/moved" "$T/panes" | grep -c '^p')" = 0 ]; }
until_ok 8 moved_gone; ok "and closes when the session dies" $?

echo "# Ctrl+C in a pane"   # TERM here: a job started with & ignores INT, and the monitor treats both alike
session ctrlc
echo run >"$S/tasks/b1.output"; bash_in b1 | hook; until_ok 5 has_panes 1; p=$(ls "$T/panes")
until_ok 4 grep -q run "$T/screen.$p"
pkill -TERM -f -- "--pane $p $D"
until_ok 5 has_panes 0; ok "the pane closes, its task still running" $?
is "and leaves the registry" "$(grep -c . "$D/panes.tsv")/$(cut -f5 "$D/bg-tasks.tsv")" "0/-"
echo "second task" >"$S/tasks/b2.output"; bash_in b2 | hook; until_ok 5 has_panes 1
until_ok 4 grep -q "second task" "$T/screen.$(ls "$T/panes")"; ok "the next task gets a pane that shows it" $?
echo 99999999 >"$D/owner"; until_ok 8 has_panes 0

echo "# launches at the same moment inside a task"
session par; : >"$T/calls"
printf '#!/bin/bash\necho x >>"$T/bgtab"; echo other\n' >"$T/bin/baton"; cp "$T/bin/baton" "$T/bin/task"; chmod +x "$T/bin/baton" "$T/bin/task"
for i in 1 2 3; do echo run >"$S/tasks/b$i.output"; bash_in b$i | hook; done
until_ok 8 has_panes 3; ok "a pane each" $?
[ ! -e "$T/bgtab" ]; ok "in Claude's own tab, not the task's bg tab" $?
is "Claude's pane is split once, and keeps 65%" "$(grep "^pane split --pane me " "$T/calls" | cut -d' ' -f5-8)" "--direction right --ratio 0.65"
rm "$T/bin/baton" "$T/bin/task"; echo 99999999 >"$D/owner"; until_ok 8 has_panes 0

echo "# pool: 6 tasks, Monitor and subagent"
session slug/s
a=aaa; tr="$T/proj/agent-$a.jsonl"; mkdir -p "$T/proj"
msg() { jq -nc --arg c "$T/cwd" --argjson b "$1" --arg r "${2:-tool_use}" '{type: "assistant", cwd: $c, timestamp: "2026-12-22T12:00:00.000Z", message: {model: "claude-haiku", stop_reason: $r, content: [$b]}}'; }
msg '{"type":"tool_use","name":"Bash","input":{"description":"reading things"}}' >"$tr"
ln -s "$tr" "$S/tasks/$a.output"
jq -nc --arg f "$S/tasks/$a.output" --arg c "$T/cwd" '{cwd: $c, tool_name: "Agent", tool_input: {description: "probe agent"},
  tool_response: {status: "async_launched", agentId: "aaa", outputFile: $f}}' | hook
uid=$(id -u); mkdir -p "$T/tmp/claude-$uid/slug/s/tasks"   # no output file yet: a quiet Monitor
jq -nc --arg c "$T/cwd" '{session_id: "s", transcript_path: "/x/slug/s.jsonl", cwd: $c, tool_name: "Monitor", tool_input: {description: "probe mon"},
  tool_response: {taskId: "m1", timeoutMs: 1, persistent: false}}' | CLAUDE_CODE_TMPDIR="$T/tmp" hook
jq -nc --arg c "$T/cwd" '{session_id: "s", transcript_path: "/x/slug/s.jsonl", cwd: $c, tool_name: "Monitor", tool_input: {description: "probe ws", ws: {url: "wss://x"}},
  tool_response: {taskId: "w1", timeoutMs: 1, persistent: false}}' | CLAUDE_CODE_TMPDIR="$T/tmp" hook
until_ok 6 has_panes 2; ok "a pane each for the subagent and the Monitor" $?
until_ok 5 grep -q "reading things" "$T"/screen.*; ok "the subagent's pane shows its activity" $?
for i in 1 2 3 4; do echo run >"$S/tasks/b$i.output"; bash_in b$i | hook; done
rows_are() { [ "$(rows)" = "$1" ]; }
until_ok 8 rows_are 5; ok "all registered" $?
until_ok 5 has_panes 3; ok "never more than 3 panes" $?
until_ok 5 grep -q dashboard "$D/panes.tsv"; ok "the rest goes to the dashboard" $?
! grep -rq w1.output "$T" --include=bg-tasks.tsv; ok "a WebSocket Monitor (no output file) gets none" $?

echo "# subagent states"
. "$here/../skills/background-panes/bg-lib.sh"
track="$here/../skills/multi-agent-panes/track-monitor.sh"
state() { # <name> <want> <word in track-monitor's title>
  touch -t 202601010000 "$tr"; task_state "$tr" agent; is "$1" "$st" "$2"
  MONITOR_ONCE=1 MONITOR_TRANSCRIPT=$tr bash "$track" t aaa 2>/dev/null | head -n 1 | grep -q " $3 "; ok "  and in its pane: $3" $?
}
state "tool call long ago: stalled" stale stalled
msg '{"type":"text","text":"now a big file"}' >>"$tr"; state "text before a tool call: still active" stale stalled
msg '{"type":"text","text":"all done"}' end_turn >>"$tr"
task_state "$tr" agent; is "text just written: still running" "$st" run
state "end of the turn: done" ok finished
echo '{"type":"user","message":{"content":"go on"}}' >>"$tr"; state "prompted again: active" stale stalled
echo '{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}' >>"$tr"; state "TaskStop: stopped" stop interrupted
msg '{"type":"tool_use","name":"SubagentHandback","input":{"message":"x"}}' >>"$tr"
echo '{"type":"user","message":{"content":[{"type":"tool_result"}]}}' >>"$tr"; state "handed back: done" ok finished
echo '{"stoppedByUser":true}' >"${tr%.jsonl}.meta.json"; state "stopped by the user" stop interrupted

echo "# the session dies"
printf '99999999\n' >"$D/owner"; printf '99999999\n' >"$T/tmp/claude-$uid/slug/s/bg-panes/owner"
until_ok 15 has_panes 0; ok "its panes close with tasks still running" $?

echo "# apply.sh"
f="$HOME/.claude/settings.json"
echo '{"model":"x","hooks":{"SessionStart":[{"matcher":"s","hooks":[{"type":"command","command":"herdr"}]}]}}' | jq . >"$f"
cp "$f" "$T/before"
bash "$here/apply.sh"; cp "$f" "$T/once"; bash "$here/apply.sh"
cmp -s "$f" "$T/once"; ok "twice = once" $?
is "one entry of ours" "$(jq '[.hooks.PostToolUse[].hooks[]] | length' "$f")" 1
is "the other hook is intact" "$(jq -c .hooks.SessionStart "$f")" "$(jq -c .hooks.SessionStart "$T/before")"
[ ! -e "$HOME/.claude-wiipo" ]; ok "no folder made for an account that is not there" $?
printf '%s' "$big" | sh -c "$(jq -r '.hooks.PostToolUse[0].hooks[0].command' "$f")"; ok "the installed command runs" $?
bash "$here/apply.sh" --remove; cmp -s "$f" "$T/before"; ok "--remove leaves the file as before" $?
[ ! -e "$HOME/.claude/hooks/auto-panes.sh" ]; ok "and drops the link" $?
echo '{broken' >"$f"; bash "$here/apply.sh" 2>/dev/null; is "invalid JSON is not touched" "$(cat "$f")" "{broken"

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

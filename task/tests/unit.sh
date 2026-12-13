#!/opt/homebrew/bin/bash
# Unit tests of `task` that need neither herdr nor Claude: the hooks (fed their JSON input), the cycle summary and
# the generated Next step block, task hooks, task watch (--once, install/uninstall into a temp folder), task stats
# on a fake transcript, and the role prompts. Everything lives in a throwaway folder; herdr, gh and az are fakes.
#
#   task/tests/unit.sh [baton binary]   (anywhere; ~10 s); with a baton, task watch runs through it too
set -uo pipefail
UNIT_BATON=${1:+$(cd "$(dirname "$1")" && pwd)/$(basename "$1")}
DOT=$(cd "$(dirname "$0")/../.." && pwd)
TASK="$DOT/bin/task"
T=$(mktemp -d "${TMPDIR:-/tmp}/task-unit.XXXXXX")
PASS=0 FAIL=0
trap 'rm -rf "$T"; echo "── $PASS ok, $FAIL failed"; [[ $FAIL -eq 0 ]] || exit 1' EXIT # (a bare test would not set it)

ok() { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m %s%s\n' "$1" "${2:+ — $2}"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
eq() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }
has() { if grep -qE -- "$3" <<<"$2"; then ok "$1"; else bad "$1" "no /$3/ in: $(head -c 300 <<<"$2")"; fi; }
hasnt() { if grep -qE -- "$3" <<<"$2"; then bad "$1" "unexpected /$3/ in: $(grep -E -- "$3" <<<"$2" | head -2)"; else ok "$1"; fi; }

# ── fixtures: one space, an epic, a task with a git worktree; fake herdr / gh / az ────────────────────────────────
mkdir -p "$T"/{bin,cache,la,tasks/_epics/e1,projects,claude/projects/p1}
cat >"$T/config.sh" <<EOF
TASK_ROOT="$T/tasks"
TASK_REPOS_DIR="$T/projects"
TASK_PROJECT_DIRS=()
EOF
cat >"$T/bin/herdr" <<'EOF'
#!/bin/bash
# fake herdr: answers only when $HERDR_UP exists; agents come from $HERDR_AGENTS; notifications go to $HERDR_LOG
[[ -e $HERDR_UP ]] || exit 1
case "$1 $2" in
"workspace list") echo '{"result":{"workspaces":[]}}' ;;
"agent list") cat "$HERDR_AGENTS" 2>/dev/null || echo '{"result":{"agents":[]}}' ;;
"notification show") [[ -e $HERDR_NOTIFY_FAIL ]] && exit 3; echo "$3" >>"$HERDR_LOG" ;;
*) echo '{"result":{}}' ;;
esac
EOF
cat >"$T/bin/gh" <<'EOF'
#!/bin/bash
case "$1 $2" in
"pr view") echo '{"url":"https://github.com/o/r/pull/7","number":7,"state":"OPEN","isDraft":false,"mergedAt":null,"reviews":[],"comments":[]}' ;;
"api user"*) echo me ;;
api*) echo '[]' ;;
*) exit 1 ;;
esac
EOF
printf '#!/bin/bash\nexit 1\n' >"$T/bin/az"
chmod +x "$T"/bin/*
export TASK_CONFIG="$T/config.sh" XDG_CACHE_HOME="$T/cache" HERDR_BIN_PATH="$T/bin/herdr" HERDR_UP="$T/herdr.up" \
    HERDR_AGENTS="$T/agents.json" HERDR_LOG="$T/notifications" HERDR_NOTIFY_FAIL="$T/notify.fail" TASK_DOTFILES="$DOT" TASK_GH="$T/bin/gh" TASK_DIRENV=0 TASK_NOTIFY=1 \
    TASK_CYCLE_ROLES=0 TASK_STOP_HOOK=on PATH="$T/bin:$PATH" TASK_LAUNCHAGENTS="$T/la" TASK_WATCH_LAUNCHCTL=0
unset TASK_PERSONAL_ROOT HERDR_ENV
cat >"$T/tasks/_epics/e1/EPIC.md" <<'EOF'
---
source: local
ref: "-"
short: E1
title: "Unit epic"
status: active
created: 2026-12-12
---
# E1 · Unit epic

## Goal
Test the task tool.

## Shared decisions
- none

## Log
EOF
A="$T/tasks/t1"
mkdir -p "$A"
git init -q -b feature/t1 "$A/repo" && git -C "$A/repo" commit -q --allow-empty -m init
sed -e 's/{{TICKET}}/-/' -e 's/{{TITLE}}/Unit task/' -e 's/{{EPIC}}/e1/' -e 's/{{DATE}}/2026-12-12/' -e 's/{{LABEL}}/t1/' \
    -e 's/{{NOW}}/2026-12-12 10:00/' "$DOT/task/templates/TASK.md" >"$A/TASK.md"
perl -0pi -e 's/## Next step\n\n/## Next step\nWrite the code, then the tests.\n/' "$A/TASK.md"
first_line() { awk '/^## Next step/{f=1; next} /^## /{f=0} f && NF {print; exit}' "$1"; }

echo "cycle state and the generated Next step block"
"$TASK" stage t1 build --yes >/dev/null 2>&1
"$TASK" accept t1 add "the thing works" --step "run it" >/dev/null 2>&1
"$TASK" accept t1 add "the docs say how" >/dev/null 2>&1
check "the block is under Next step" grep -q '^<!-- auto:start' "$A/TASK.md"
eq "the agent's sentence stays first" "$(first_line "$A/TASK.md")" "Write the code, then the tests."
has "the block: stage and acceptance" "$(sed -n '/auto:start/,/auto:end/p' "$A/TASK.md")" '^- stage build · plan not approved yet · acceptance 0/2'
has "the block: pending criteria" "$(sed -n '/auto:start/,/auto:end/p' "$A/TASK.md")" '^- todo a1: the thing works'
"$TASK" accept t1 pass a1 --note "ran it" >/dev/null 2>&1
has "accept pass refreshes the block" "$(sed -n '/auto:start/,/auto:end/p' "$A/TASK.md")" 'acceptance 1/2'
hasnt "a passing criterion leaves the pending list" "$(sed -n '/auto:start/,/auto:end/p' "$A/TASK.md")" 'todo a1'
has "accept pass is logged" "$(sed -n '/^## Log/,$p' "$A/TASK.md")" 'acceptance: a1 passes \(1/2\) — ran it'
"$TASK" review-finding t1 add blocking src/x.go:3 "nil deref" >/dev/null 2>&1
has "a finding shows in the block" "$(sed -n '/auto:start/,/auto:end/p' "$A/TASK.md")" '^- finding f1 blocking src/x.go:3: nil deref'
eq "one block, however many refreshes" "$(grep -c '^<!-- auto:start' "$A/TASK.md")" 1
out=$("$TASK" status --json 2>/dev/null | jq -r '.. | objects | select(.id? == "t1") | .next' 2>/dev/null | head -1)
eq "task status shows the agent's sentence, not the block" "$out" "Write the code, then the tests."
printf '' | python3 -I "$DOT/task/memory.py" next "$A/TASK.md"
check "an empty block removes it" bash -c "! grep -q 'auto:start' '$A/TASK.md'"
eq "removing it keeps the sentence" "$(first_line "$A/TASK.md")" "Write the code, then the tests."

echo "cycle summary: briefings and session start"
out=$(bash "$DOT/task/cycle-summary.sh" --brief "$A")
has "the brief: the cycle line" "$out" '^Cycle now: stage build · plan not approved yet · acceptance 1/2 · 1 open finding \(1 blocking\)'
has "the brief: every criterion" "$out" 'a1 pass: the thing works; a2 todo: the docs say how'
has "the brief: the open findings" "$out" 'Open findings: f1 blocking src/x.go:3: nil deref'
check "cycle_briefing appends the brief" grep -q 'TASK_CYCLE_SUMMARY" --brief' "$DOT/task/cycle.sh"
out=$(jq -n --arg c "$A/repo" '{cwd: $c, source: "startup"}' | bash "$DOT/task/hooks/session-start.sh")
has "SessionStart: one cycle line" "$out" '^Task cycle now: stage build · plan not approved yet · acceptance 1/2'
has "SessionStart: still the epic digest" "$out" '^Goal: Test the task tool.'
out=$(jq -n --arg c "$T/projects" '{cwd: $c, source: "startup"}' | bash "$DOT/task/hooks/session-start.sh")
eq "SessionStart outside task folders: nothing" "$out" ""

echo "PostToolUse hook: automatic Log lines"
bash_hook() { # command stdout [cwd]
    jq -n --arg c "$1" --arg o "$2" --arg d "${3:-$A/repo}" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}, tool_response: {stdout: $o, stderr: ""}}' |
        bash "$DOT/task/hooks/post-tool.sh"
}
logn() { sed -n '/^## Log/,$p' "$A/TASK.md" | grep -c "$1"; }
sha=$(git -C "$A/repo" rev-parse --short HEAD)
bash_hook "git push -u origin feature/t1" "To x:o/r.git
   1..2  feature/t1 -> feature/t1"
eq "git push: logged with repo, branch and sha" "$(logn "pushed repo feature/t1 @$sha")" 1
bash_hook "git push" ""
eq "the same push twice: one line" "$(logn "pushed repo")" 1
bash_hook "git push --dry-run" ""
bash_hook "git push" "Everything up-to-date"
bash_hook "grep 'git push' notes.md" ""
eq "dry run, up to date and a mention: nothing" "$(logn "pushed repo")" 1
bash_hook "gh pr create --title t --body b" "https://github.com/o/r/pull/7"
eq "gh pr create: logged with the URL" "$(logn "PR opened: https://github.com/o/r/pull/7")" 1
bash_hook "go test ./... 2>&1 | tail -3" "ok  x 0.1s"
eq "green tests: logged with the command" "$(logn "tests green in repo @$sha: go test ./...")" 1
bash_hook "npm test | tail" "Tests: 2 failed, 3 passed"
bash_hook "pytest -q" "1 failed, 4 passed"
bash_hook "go test ./x" "--- FAIL: TestX"
eq "failing tests: nothing" "$(logn "tests green")" 1
bash_hook "echo npm test; ls" ""
bash_hook "ls -la" ""
eq "no test command: nothing" "$(logn "tests green")" 1
# a test command only mentioned inside quotes or a heredoc body is not a test run (the Fase 1 false positives)
bash_hook 'task accept . add "x works" --step "make check (go test ./internal/...)"' ""
bash_hook $'task accept . add "y" --step "run:\ngo test ./a/..."' ""
bash_hook 'echo "see; go test ./b"' ""
bash_hook $'cat > notes.md <<\'EOF\'\nit\'s green:\ngo test ./c\nEOF' ""
bash_hook "echo '; git push'" ""
bash_hook "echo \"x | gh pr create\"" "https://github.com/o/r/pull/9"
eq "only mentioned in quotes or a heredoc: nothing" "$(logn "tests green"):$(logn "pushed repo"):$(logn "pull/9")" "1:1:0"
bash_hook $'cat > f <<\'EOF\'\nx; y\nEOF\ngo test ./d/...' "ok"
eq "a real run after a heredoc: logged" "$(logn "tests green in repo @$sha: go test ./d/...")" 1
bash_hook "sed -i '' 's/a;b/' task/tests/unit.sh && bash task/tests/unit.sh | tail -1" "── 9 ok, 0 failed"
eq "the line shows the segment that runs the tests, not one that names the script" "$(logn "tests green in repo @$sha: bash task/tests/unit.sh")" 1
bash_hook "echo 'go test'; GOFLAGS=-count=1 go test ./e" "ok"
eq "the same with a mention first and a variable before the command" "$(logn "tests green in repo @$sha: GOFLAGS=-count=1 go test ./e")" 1
# a run inside $( … ): the line shows the command, not an empty one (review f1)
bash_hook 'x=$(go test ./z); echo "$x"' "ok"
eq "a run in \$( ): the line shows it" "$(logn "tests green in repo @$sha: go test ./z$")" 1
bash_hook 'out=$(CGO_ENABLED=0 make check 2>&1)' "0 issues."
eq "a run in \$( ) with a variable: the line shows it" "$(logn "tests green in repo @$sha: CGO_ENABLED=0 make check$")" 1
n=$(logn "tests green")
# the reviewer's own commands that logged a false green (the quotes quote quotes, \| inside a grep pattern)
bash_hook $'cd /x && task review-finding . add minor dotfiles/task/hooks/post-tool.sh:90 "tests-green Log line loses the command when the run is not at segment start: test_re still matches after \'(\' (e.g. \'x=\\$(go test ./z); echo\' or \'out=\\$(make check)\'), so the Log reads \'tests green in repo @sha: \' (main showed the segment)"' "f2 added"
bash_hook 'grep -rn "post-tool.sh\|unit.sh" baton/internal | grep -v _test | head; grep -n "TASK_DOTFILES\|export HOME\|HOME=" dotfiles/task/tests/unit.sh dotfiles/task/tests/e2e.sh | head' "x"
bash_hook "task log \"ran make check; go test ./... green\" && task accept . add 'x' --step 'bash task/tests/e2e.sh'" ""
eq "text in a task command's quoted arguments is no test run" "$(logn "tests green")" "$n"
n=$(logn "tests green")
bash_hook "go test ./..." "ok" "$T/projects"
eq "outside task folders: nothing" "$(logn "tests green")" "$n"
check "the hook never fails on junk input" bash -c "echo 'not json' | bash '$DOT/task/hooks/post-tool.sh'"

echo "PostToolUse hook: TASK.md edits"
for i in $(seq 12); do python3 -I "$DOT/task/memory.py" log "$A/TASK.md" "entry $i" --keep 99; done
edit_hook() { jq -n --arg f "$1" --arg d "$A/repo" '{tool_name: "Edit", cwd: $d, tool_input: {file_path: $f}}' | bash "$DOT/task/hooks/post-tool.sh"; }
out=$(edit_hook "$A/TASK.md")
check "an edit rotates the Log into LOG.md" grep -q "entry 1$" "$A/LOG.md"
check "the block comes back after an edit" grep -q '^<!-- auto:start' "$A/TASK.md"
eq "under the limit: no notice" "$out" ""
head -c 13000 /dev/zero | tr '\0' 'x' >>"$A/TASK.md"
out=$(edit_hook "$A/TASK.md")
has "over the limit: a short notice to the agent" "$(jq -r .hookSpecificOutput.additionalContext <<<"$out")" 'TASK.md is [0-9.]+ KB \(limit 12 KB'
out=$(edit_hook "$A/repo/README.md")
eq "another file: nothing" "$out" ""
perl -0pi -e 's/x{13000}//' "$A/TASK.md"

echo "Stop hook"
rm -f "$A"/.task/reminded-*
out=$(jq -n --arg c "$A/repo" '{cwd: $c}' | bash "$DOT/task/hooks/stop-reminder.sh")
has "it asks only for the first line of Next step" "$(jq -r .reason <<<"$out")" 'rewrite the first line of TASK.md.s Next step'
hasnt "no change map: no map chore" "$(jq -r .reason <<<"$out")" 'task map'

echo "task hooks"
out=$("$TASK" hooks 2>&1)
has "dry run lists the task's settings" "$out" 'hooks  .*tasks/t1/.claude/settings.json'
"$TASK" hooks --apply >/dev/null 2>&1
check "--apply writes valid JSON" jq -e . "$A/.claude/settings.json"
# the hook line runs $TASK_BATON_BIN (baton) hook when it is in PATH and TASK_BATON is not 0, else (or an older
# baton without hook) the .sh (Phase 5a)
hk() { printf '%s' "sh -c 'b=\${TASK_BATON_BIN:-baton}; [ \"\${TASK_BATON:-}\" != 0 ] && command -v \"\$b\" >/dev/null 2>&1 && \"\$b\" hook $1 || exec bash \"\$0\"' '$2'"; }
eq "--apply: the PostToolUse hook" "$(jq -r '.hooks.PostToolUse[0] | .matcher + " " + .hooks[0].command' "$A/.claude/settings.json")" \
    "Bash|Edit|Write|MultiEdit $(hk post-tool "$DOT/task/hooks/post-tool.sh")"
has "then nothing to update" "$("$TASK" hooks 2>&1)" 'every task and epic folder is current'
# from another checkout (a worktree) the hooks still point to the home one (TASK_DOTFILES), when it has them
# (an older one, without note.sh — the hooks that read the vault layout — is passed over: this checkout's instead)
mkdir -p "$T/home-dotfiles/task/hooks" && touch "$T/home-dotfiles/task/hooks/"{post-tool,session-start,stop-reminder,agent-state}.sh
TASK_DOTFILES="$T/home-dotfiles" "$TASK" hooks --apply >/dev/null 2>&1
eq "a home checkout without note.sh: this checkout's hooks" "$(jq -r '.hooks.PostToolUse[0].hooks[0].command' "$A/.claude/settings.json")" "$(hk post-tool "$DOT/task/hooks/post-tool.sh")"
touch "$T/home-dotfiles/task/hooks/note.sh"
TASK_DOTFILES="$T/home-dotfiles" "$TASK" hooks --apply >/dev/null 2>&1
eq "from a worktree: the hooks of the home checkout" "$(jq -r '[.hooks[][] | .hooks[0].command] | unique | join(",")' "$A/.claude/settings.json")" \
    "$(H=$(cd "$T/home-dotfiles/task/hooks" && pwd); echo "$(hk agent-state "$H/agent-state.sh"),$(hk post-tool "$H/post-tool.sh"),$(hk session-start "$H/session-start.sh"),$(hk stop "$H/stop-reminder.sh")")"
TASK_DOTFILES="$T/no-dotfiles" "$TASK" hooks --apply >/dev/null 2>&1
eq "no home checkout: this checkout's hooks" "$(jq -r '.hooks.PostToolUse[0].hooks[0].command' "$A/.claude/settings.json")" "$(hk post-tool "$DOT/task/hooks/post-tool.sh")"
eq "every agent event goes to the registry hook" "$(jq -r '[.hooks | to_entries[] | select(any(.value[]; .hooks[0].command | test("agent-state.sh"))) | .key] | join(",")' "$A/.claude/settings.json")" \
    "SessionStart,UserPromptSubmit,PreToolUse,PermissionRequest,PostToolUse,Notification,Stop,SessionEnd"
# the registry hook: baton keeps the agent's status; without baton it does nothing and never fails
ev='{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"/x"}'
eq "agent-state hook: no baton, exit 0" "$(echo "$ev" | TASK_BATON_BIN="$T/no-baton" bash "$DOT/task/hooks/agent-state.sh"; echo "rc $?")" "rc 0"
if [[ -n $UNIT_BATON ]]; then
    echo "$ev" | TASK_BATON_BIN="$UNIT_BATON" BATON_STATE_DIR="$T/state" TMUX_PANE=%3 bash "$DOT/task/hooks/agent-state.sh"
    eq "agent-state hook: the registry has the agent working" "$(jq -r '.status + " " + .pane' "$T/state/agents/s1.json" 2>&1)" "working %3"
fi

watch_suite() { # bash | <baton binary>: task watch through the bash (TASK_BATON=0) or through that baton (baton watch)
    local how=$1 out P interp prog
    W() { if [[ $how == bash ]]; then TASK_BATON=0 "$TASK" watch "$@"; else TASK_BATON=1 TASK_BATON_BIN="$how" "$TASK" watch "$@"; fi; }
    echo "task watch ($([[ $how == bash ]] && echo bash || echo baton))"
    rm -f "$HERDR_UP" "$HERDR_LOG" "$A/.task/pr.json" "$XDG_CACHE_HOME"/task/{sync,autopark}.stamp "$XDG_CACHE_HOME/task/watch-blocked.json"
    rm -f "$HERDR_AGENTS"
    "$TASK" stage t1 ship --yes >/dev/null 2>&1
    out=$(W --once 2>&1)
    eq "--once without herdr: exit 0" "$?" 0
    has "--once without herdr: says so" "$out" 'herdr is not running'
    has "--once: epic sync ran" "$out" 'epic sync: done'
    has "--once: the ship task's PR synced" "$out" 'ship: 1 task'
    eq "--once: pr.json written by pr_sync" "$(jq -r '.prs[0].url' "$A/.task/pr.json" 2>/dev/null)" "https://github.com/o/r/pull/7"
    has "--once: the PR in the front matter" "$(cat "$A/TASK.md")" '^prs: \["https://github.com/o/r/pull/7"\]$'
    has "--once: the block shows the PR" "$(sed -n '/auto:start/,/auto:end/p' "$A/TASK.md")" 'PR repo#7 open'
    check "--once: the PR sync lock is gone" test ! -e "$A/.task/pr.sync.lock"
    out=$(W --once 2>&1)
    hasnt "the sync waits for its interval" "$out" 'epic sync'
    : >"$HERDR_UP"
    jq -n --arg d "$A/repo" '{result: {agents: [{pane_id: "w1:p1", name: "t1-impl", agent_status: "blocked", cwd: $d}]}}' >"$HERDR_AGENTS"
    out=$(W --once 2>&1)
    has "--once with herdr: autopark ran" "$out" 'autopark:'
    eq "a blocked agent: one notification" "$(cat "$HERDR_LOG" 2>/dev/null)" "t1-impl blocked"
    has "and a log line" "$out" 'blocked: t1-impl \(.*t1/repo\)'
    W --once >/dev/null 2>&1
    eq "still blocked: no second one" "$(wc -l <"$HERDR_LOG" | tr -d ' ')" 1
    jq '.result.agents[0].agent_status = "idle"' "$HERDR_AGENTS" >"$T/a" && mv "$T/a" "$HERDR_AGENTS"
    W --once >/dev/null 2>&1
    jq '.result.agents[0].agent_status = "blocked"' "$HERDR_AGENTS" >"$T/a" && mv "$T/a" "$HERDR_AGENTS"
    W --once >/dev/null 2>&1
    eq "blocked again later: notified again" "$(wc -l <"$HERDR_LOG" | tr -d ' ')" 2
    jq -n '{result: {agents: [{pane_id: "w9:p1", agent_status: "blocked", cwd: "/elsewhere"}]}}' >"$HERDR_AGENTS"
    W --once >/dev/null 2>&1
    eq "an agent blocked outside task folders: not ours" "$(wc -l <"$HERDR_LOG" | tr -d ' ')" 2
    jq -n --arg d "$A/repo" '{result: {agents: [{pane_id: "w1:p2", name: "t1-rev", agent_status: "blocked", cwd: $d}]}}' >"$HERDR_AGENTS"
    : >"$HERDR_NOTIFY_FAIL"
    rm -f "$A/.task/pr.json"
    out=$(W --once 2>&1)
    eq "the notice fails (herdr restarting): the pass goes on, exit 0" "$?" 0
    has "and the ship tasks are still checked" "$out" 'ship: 1 task'
    rm -f "$HERDR_NOTIFY_FAIL" "$HERDR_UP"
    rm -f "$XDG_CACHE_HOME/task/sync.stamp"
    out=$(TASK_DOTFILES="$T/other-dotfiles" W --once 2>&1)
    has "from a checkout other than ~/dotfiles: no epic sync (it would re-point the hooks)" "$out" 'epic sync: skipped'
    check "and no install from there" bash -c "! TASK_DOTFILES='$T/other-dotfiles' TASK_BATON=$([[ $how == bash ]] && echo 0 || echo 1) TASK_BATON_BIN='$how' '$TASK' watch install >/dev/null 2>&1"
    check "nothing installed" test ! -e "$T/la/dev.task.watch.plist"
    W install >/dev/null 2>&1
    P="$T/la/dev.task.watch.plist"
    check "install: the plist in LaunchAgents" test -f "$P"
    check "install: it lints" plutil -lint "$P"
    rm -f "$A/.task/pr.json" "$XDG_CACHE_HOME/task/sync.stamp"
    if [[ $how == bash ]]; then
        eq "install: runs this checkout's task watch" "$(plutil -extract ProgramArguments.1 raw "$P")" "$TASK"
        interp=$(plutil -extract ProgramArguments.0 raw "$P")
        check "install: the interpreter is bash 4+, never /bin/bash 3.2" "$interp" -c '((BASH_VERSINFO[0] >= 4))'
        out=$(PATH="$(plutil -extract EnvironmentVariables.PATH raw "$P")" "$interp" "$(plutil -extract ProgramArguments.1 raw "$P")" watch --once 2>&1)
    else
        prog=$(plutil -extract ProgramArguments.0 raw "$P")
        eq "install: runs this baton's watch" "$prog $(plutil -extract ProgramArguments.1 raw "$P")" "$(cd "$(dirname "$how")" && pwd -P)/$(basename "$how") watch"
        eq "install: its bash steps run with this checkout's task" "$(plutil -extract EnvironmentVariables.TASK_BIN raw "$P")" "$TASK"
        eq "install: with the task roots" "$(plutil -extract EnvironmentVariables.BATON_ROOTS raw "$P")" "$T/tasks"
        out=$(env -i HOME="$HOME" PATH="$(plutil -extract EnvironmentVariables.PATH raw "$P")" \
            TASK_BIN="$TASK" BATON_ROOTS="$T/tasks" BATON_PROG=task TASK_CONFIG="$TASK_CONFIG" TASK_DOTFILES="$DOT" \
            XDG_CACHE_HOME="$XDG_CACHE_HOME" HERDR_BIN_PATH="$HERDR_BIN_PATH" TASK_GH="$TASK_GH" TASK_DIRENV=0 TASK_NOTIFY=1 \
            "$prog" watch --once 2>&1)
    fi
    eq "the rendered command runs a pass: exit 0" "$?" 0
    has "its epic sync works" "$out" 'epic sync: done'
    eq "and its pr_sync writes pr.json" "$(jq -r '.prs[0].url' "$A/.task/pr.json" 2>/dev/null)" "https://github.com/o/r/pull/7"
    has "status: installed" "$(W status 2>&1)" 'task watch: installed'
    W uninstall >/dev/null 2>&1
    check "uninstall: the plist is gone" test ! -e "$P"
    has "status: not installed" "$(W status 2>&1)" 'not installed'
    check "a bad interval is refused" bash -c "! TASK_BATON=$([[ $how == bash ]] && echo 0 || echo 1) TASK_BATON_BIN='$how' '$TASK' watch --interval 1 >/dev/null 2>&1"
}
watch_suite bash
if [[ -n $UNIT_BATON ]]; then watch_suite "$UNIT_BATON"; else echo "task watch (baton): skipped (task/tests/unit.sh <baton binary>)"; fi

echo "task stats: task calls per subcommand"
now=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
tu() { jq -cn --arg id "$1" --arg c "$2" --arg t "$now" --arg cwd "$A" '{type: "assistant", timestamp: $t, cwd: $cwd, sessionId: "s1",
    message: {id: $id, model: "claude-x", usage: {input_tokens: 1, output_tokens: 1}, content: [{type: "tool_use", id: $id, name: "Bash", input: {command: $c}}]}}'; }
{
    tu u1 "task log 'pushed'"
    tu u2 "cd x && task accept . list"
    tu u3 "grep task log notes.md"
    tu u4 "task stage . && task review-finding . list"
    tu u4 "task stage . && task review-finding . list"
} >"$T/claude/projects/p1/s1.jsonl"
out=$(TASK_ROOTS="$T/tasks" TASK_CLAUDE_DIRS="$T/claude" python3 -I "$DOT/task/stats.py" --days 1 --json 2>/dev/null)
eq "stats: the calls by subcommand (a mention is no call, a repeated message counts once)" \
    "$(jq -cS '.summary.task_calls.by_subcommand' <<<"$out" 2>/dev/null)" '{"accept list":1,"log":1,"review-finding list":1,"stage":1}'
has "stats: text output has the line" "$(TASK_ROOTS="$T/tasks" TASK_CLAUDE_DIRS="$T/claude" python3 -I "$DOT/task/stats.py" --days 1 2>/dev/null)" 'task calls by the agents'
nsj() { TASK_ROOTS="$T/tasks" TASK_CLAUDE_DIRS="$T/claude" python3 -I "$DOT/task/stats.py" --days 1 --json 2>/dev/null | jq -r '.summary.active_tasks_with_next_step'; }
eq "stats: a task with the agent's Next step line counts" "$(nsj)" "1/1"
cp "$A/TASK.md" "$T/TASK.md.keep"
grep -v '^Write the code, then the tests\.$' "$T/TASK.md.keep" >"$A/TASK.md"
check "(the generated block is still there)" grep -q 'auto:start' "$A/TASK.md"
eq "stats: only the generated block is no Next step" "$(nsj)" "0/1"
mv "$T/TASK.md.keep" "$A/TASK.md"

echo "the stage in the front matter (ADR 0008 in baton)"
# shellcheck source=../stage.sh
. "$DOT/task/stage.sh"
stage_suite() {
    local n="$T/fm.md"
    fm() { printf -- '---\ntitle: "x"\n%b---\n# x\n' "$1" >"$n"; }
    fm 'status: active\n';                eq "old active: status as written" "$(task_status "$n")" active
    eq "old active: the stage from state.json" "$(note_stage "$n" check)" check
    fm 'status: done\n';                  eq "old done: stage done" "$(note_stage "$n" ship)" done
    eq "old done, discarded in state.json: discarded" "$(note_stage "$n" discarded)" discarded
    fm 'status: closed\nclosed: 2026-12-01\n'; eq "old closed: status closed" "$(task_status "$n")" closed
    fm 'stage: ship\n';                   eq "new: the front matter's stage wins" "$(note_stage "$n" build)" ship
    eq "new ship: active" "$(task_status "$n")" active
    fm 'stage: ""\n';                     eq "new, no stage yet: empty" "$(note_stage "$n" build)" ""
    eq "new, no stage yet: active" "$(task_status "$n")" active
    fm 'stage: discarded\n';              eq "new discarded: done" "$(task_status "$n")" done
    fm 'stage: done\nclosed: 2026-12-01\n'; eq "new done + closed: closed" "$(task_status "$n")" closed
    fm 'stage: build\nparked: 2026-12-01\n'; check "parked stays a field: still open" task_open "$n"
    fm 'status: active\nepic: e1\n'
    fm_stage_write "$n" check
    eq "write: the status line becomes stage, in place" "$(sed -n 2,4p "$n" | paste -sd' ' -)" 'title: "x" stage: check epic: e1'
    fm_stage_write "$n" ""
    has "write: no stage is written empty" "$(cat "$n")" '^stage: ""$'
    hasnt "write: no status line left" "$(cat "$n")" '^status:'
    # kept (f3): the transition kept the stage, read without the note's lock; a stage set meanwhile stays
    fm 'stage: done\n'; fm_stage_write "$n" build kept
    has "kept: a stage set meanwhile is not overwritten" "$(cat "$n")" '^stage: done$'
    fm 'status: active\n'; fm_stage_write "$n" check kept
    eq "kept: an older note still gets its stage:" "$(sed -n 3p "$n")" "stage: check"
    fm 'stage:\nstatus: active\n'; fm_stage_write "$n" ship
    eq "a bare stage: (Obsidian) is replaced, status: dropped" "$(sed -n 2,3p "$n" | paste -sd'|' -)" 'title: "x"|stage: ship'
    printf '# no front matter\n' >"$n"; fm_stage_write "$n" build
    eq "write: a note without front matter is left alone" "$(cat "$n")" "# no front matter"
}
stage_suite
# properties Obsidian rewrote (f1): a bare "stage:", block lists; the CLI writes each key once and keeps the items
(
    eval "$(sed -n '/^fm_get()/,/^task_dir()/p' "$TASK" | sed '$d')" # bin/task's front matter helpers
    n="$T/obs.md"
    printf -- '---\ntitle: x\nstage:\nrepos:\n  - baton\n  - dotfiles\nprs:\n- "https://x/pull/1"\ntags: [task]\n---\n# x\n- not front matter\n' >"$n"
    eq "obsidian block list: fm_list reads its items" "$(fm_list "$n" repos | paste -sd, -)" "baton,dotfiles"
    eq "obsidian block list: quoted items too" "$(fm_list "$n" prs)" "https://x/pull/1"
    fm_stage_write "$n" build
    fm_list_add "$n" repos 0 api
    fm_list_add "$n" prs 1 https://x/pull/2
    eq "obsidian rewrite: each key once, items kept" "$(sed -n 2,6p "$n" | paste -sd'|' -)" \
        'title: x|stage: build|repos: [baton, dotfiles, api]|prs: ["https://x/pull/1", "https://x/pull/2"]|tags: [task]'
    has "obsidian rewrite: the body untouched" "$(cat "$n")" '^- not front matter$'
    printf -- '---\nk: 1\nk: 2\n---\n' >"$n"; fm_write set "$n" k 3
    eq "a key written twice is left once" "$(cat "$n" | paste -sd'|' -)" '---|k: 3|---'
    printf -- '---\nrepos:\n  - a\nx: 1\n---\n' >"$n"; fm_del "$n" repos
    eq "fm_del: a block list goes whole" "$(cat "$n" | paste -sd'|' -)" '---|x: 1|---'
    printf "PASS=%s FAIL=%s\n" "$PASS" "$FAIL" >"$T/obs.count"
)
. "$T/obs.count"
B="$T/tasks/t2"
mkdir -p "$B/.task"
printf -- '---\ntitle: "Old task"\nstatus: active\nepic: e1\ncreated: 2026-12-01\n---\n# t2\n\n## Next step\nold\n\n## Log\n' >"$B/TASK.md"
printf '{"stage": "check", "stage_log": [], "ready": null, "rounds": 1}\n' >"$B/.task/state.json"
eq "an old task: task stage reads state.json's" "$("$TASK" stage t2 --json 2>/dev/null | jq -r .stage)" check
eq "an old task: task status lists it, at its stage" "$("$TASK" status --json 2>/dev/null | jq -r '.. | objects | select(.id? == "t2") | .stage' | head -1)" check
eq "an old task: task list says active" "$("$TASK" list --json 2>/dev/null | jq -r '.[] | select(.id == "t2") | .status')" active
"$TASK" stage t2 ship --yes >/dev/null 2>&1
has "a stage move: stage in the note" "$(cat "$B/TASK.md")" '^stage: ship$'
hasnt "a stage move: the status line is gone" "$(cat "$B/TASK.md")" '^status:'
eq "a stage move: state.json has no stage" "$(jq 'has("stage")' "$B/.task/state.json")" false
eq "a stage move: the rest of the state stays" "$(jq -r .rounds "$B/.task/state.json")" 1
eq "task stage reads it back" "$("$TASK" stage t2 --json 2>/dev/null | jq -r .stage)" ship
eq "task status: the same stage" "$("$TASK" status --json 2>/dev/null | jq -r '.. | objects | select(.id? == "t2") | .stage' | head -1)" ship
"$TASK" stage t2 discarded --yes >/dev/null 2>&1
eq "an exit: the stage" "$(sed -n 's/^stage: //p' "$B/TASK.md")" discarded
eq "an exit: task list --all says done" "$("$TASK" list --all --json 2>/dev/null | jq -r '.[] | select(.id == "t2") | .status')" done
hasnt "an exit: not in task list" "$("$TASK" list --json 2>/dev/null | jq -r '.[].id')" '^t2$'
rm -rf "$B"

echo "config.sh settings reach baton"
# a fake baton that lists `log` and dumps its environment; config.sh sets the settings without export
cat >"$T/bin/baton-env" <<'EOF2'
#!/bin/bash
[[ $1 == help ]] && { echo "  log  a Log entry"; exit 0; }
env >"$BATON_ENV_OUT"
EOF2
chmod +x "$T/bin/baton-env"
{ cat "$T/config.sh"; printf '%s\n' 'TASK_BATON_EFFECTS=bash' 'TASK_VISUAL=0' 'TASK_MODEL_reviewer=opus' 'TASK_EFFORT_tester=low' 'TASK_1M_implementer=1'; } >"$T/config-pass.sh"
TASK_CONFIG="$T/config-pass.sh" TASK_BATON=1 TASK_BATON_BIN="$T/bin/baton-env" BATON_ENV_OUT="$T/baton.env" "$TASK" log "$A" "pass check" >/dev/null 2>&1
benv=$(cat "$T/baton.env" 2>/dev/null)
for kv in TASK_BATON_EFFECTS=bash TASK_VISUAL=0 TASK_MODEL_reviewer=opus TASK_EFFORT_tester=low TASK_1M_implementer=1 \
    "BATON_ROOTS=$T/tasks" BATON_PROG=task TASK_CYCLE_ROLES=0; do
    has "baton gets $kv" "$benv" "^${kv}\$"
done
hasnt "an unset setting is not passed empty" "$benv" '^TASK_BRIEF_SUFFIX='
hasnt "the roles are baton's own (embedded) unless TASK_ROLES_DIR is set" "$benv" '^TASK_ROLES_DIR='
TASK_ROLES_DIR=/r TASK_CONFIG="$T/config-pass.sh" TASK_BATON=1 TASK_BATON_BIN="$T/bin/baton-env" BATON_ENV_OUT="$T/baton.env" "$TASK" log "$A" "pass check" >/dev/null 2>&1
has "an explicit TASK_ROLES_DIR still wins" "$(cat "$T/baton.env")" '^TASK_ROLES_DIR=/r$'

echo "preflight through baton (fails closed)"
# a baton that lists preflight; BATON_PF says what it does: "fail" (an invalid config.toml), else the failing checks
cat >"$T/bin/baton-pf" <<'EOF2'
#!/bin/bash
[[ $1 == help ]] && { echo "  preflight  the checks"; exit 0; }
case $BATON_PF in
fail) echo "config.toml:3: [[preflight]] 1: no command" >&2; exit 1 ;;
*) [[ -n $BATON_PF ]] && echo "$BATON_PF" ;;
esac
exit 0
EOF2
chmod +x "$T/bin/baton-pf"
pf() { (cd "$A" && source "$TASK" help >/dev/null 2>&1; set +e; TASK_BATON=1 TASK_BATON_BIN="$T/bin/baton-pf" BATON_PF=$1 preflight "$A"); }
eq "all checks pass: no problem" "$(pf "")" ""
eq "a failing check is listed" "$(pf "VPN off")" "VPN off"
eq "a baton that fails is a problem (the tester waits)" "$(pf fail)"     "preflight did not run (baton preflight exit 1): config.toml:3: [[preflight]] 1: no command"

echo "fresh reviewer (cycle_fresh_reviewer, bash)"
# bin/task sourced in a subshell (help: no command runs), herdr through stubs: the old reviewer's pane makes way and
# every session that made way lands in previous_reviewer — after a /clear the cleared reviewer's own one too
# shellcheck disable=SC2329 # its stubs are called by cycle_roles
fresh_case() { # notes-session herdr-session status prev -> "rc previous_reviewer session_reviewer calls"
    cp "$A/TASK.md" "$T/fresh.bak"
    (
        cd "$A" || exit 1
        # shellcheck disable=SC1090
        source "$TASK" help >/dev/null 2>&1
        set +e
        export TASK_CYCLE_ROLES=1 FRESH_NOTES=$1 FRESH_LIVE=$2 FRESH_ST=$3
        fm_set "$A/TASK.md" session_reviewer "$1"
        if [[ -n $4 ]]; then fm_set "$A/TASK.md" previous_reviewer "$4"; else fm_del "$A/TASK.md" previous_reviewer; fi
        CALLS=""
        agent_of_session() { [[ $1 == "$FRESH_LIVE" ]] && echo "w1:p9 t1-rev"; }
        task_role_tab() { echo "w1 w1:t2"; }
        pane_split() { echo w1:p10; } # (in a $(): the label below shows it ran)
        pane_label() { CALLS+="label $1 $2;"; }
        cycle_brief_role() { CALLS+="brief $2;"; }
        task_log() { CALLS+="log;"; }
        hj() {
            case "$1 $2" in
            "agent get") jq -n --arg s "$FRESH_LIVE" '{result: {agent: {pane_id: "w1:p9", agent_session: {value: $s}}}}' ;;
            "pane get") jq -n --arg st "$FRESH_ST" '{result: {pane: {tab_id: "w1:t2", agent_status: $st}}}' ;;
            "pane close") CALLS+="close $3;" ;;
            esac
        }
        cycle_roles t1 build check
        echo "rc=$? prev=$(fm_get "$A/TASK.md" previous_reviewer) cur=$(fm_get "$A/TASK.md" session_reviewer) calls=$CALLS"
    )
    cp "$T/fresh.bak" "$A/TASK.md"
}
eq "its own session made way" "$(fresh_case rev-1 rev-1 idle rev-0)" "rc=0 prev=rev-1,rev-0 cur= calls=close w1:p9;label w1:p10 reviewer;brief reviewer;"
eq "after /clear: the cleared session goes in too" "$(fresh_case rev-1 rev-cleared idle "")" "rc=0 prev=rev-1,rev-cleared cur= calls=close w1:p9;label w1:p10 reviewer;brief reviewer;"
eq "after /clear, with older ones" "$(fresh_case rev-1 rev-cleared idle rev-0)" "rc=0 prev=rev-1,rev-cleared,rev-0 cur= calls=close w1:p9;label w1:p10 reviewer;brief reviewer;"
eq "busy after /clear: it waits, nothing moves" "$(fresh_case rev-1 rev-cleared working "" 2>/dev/null)" "rc=0 prev= cur=rev-1 calls=log;"

echo "instructions"
out=$(cat "$DOT"/task/roles/{implementer,tester,reviewer}.md "$DOT/task/templates/CLAUDE-task.md")
hasnt "roles: no manual task lint" "$out" 'task lint'
hasnt "roles: the log line is no chore" "$out" 'Log\*\*: milestones with `task log'
hasnt "reviewer: no 'review: N findings' log" "$(cat "$DOT/task/roles/reviewer.md")" 'review: N findings'
hasnt "controller: no missing section" "$(cat "$DOT/task/roles/controller.md")" 'Epics and tasks'
check "where-am-i is gone" test ! -e "$DOT/task/hooks/where-am-i.sh"
check "epic open: no controller unless --agent" grep -q 'local e ws name agent=0' "$DOT/task/epic.sh"
for f in "$DOT"/bin/task "$DOT"/task/*.sh "$DOT"/task/hooks/*.sh; do bash -n "$f" || bad "syntax: $f"; done
ok "bash -n on bin/task, task/*.sh and the hooks"

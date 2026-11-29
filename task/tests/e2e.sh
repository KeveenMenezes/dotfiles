#!/opt/homebrew/bin/bash
# End-to-end test of `task` epics and role agents against an isolated herdr session ("tk").
#
#   task/tests/e2e.sh            (from inside a herdr pane)
#
# Everything lives in a throwaway folder under ~/Documents/projects (a folder the personal Claude account
# already trusts, so the real `claude` starts without the trust prompt). Azure (`az`) and GitHub (`gh`) are
# fakes; git repositories are local. Claude is real: agents start without a prompt, except one "reply OK" on
# Haiku that proves a role resumes its own session. The tk session, the folder and the Claude transcripts the
# test created are removed at the end, even on error.
set -uo pipefail
DOT=$(cd "$(dirname "$0")/../.." && pwd)
H=/opt/homebrew/bin/herdr
SESSION=tk

[[ ${HERDR_ENV:-} == 1 ]] || { echo "run it inside a herdr pane"; exit 2; }
if "$H" session list --json | jq -e --arg s "$SESSION" '.sessions[] | select(.name == $s)' >/dev/null; then
    echo "a herdr '$SESSION' session already exists; delete it first (herdr session delete $SESSION)"; exit 2
fi

T="$HOME/Documents/projects/.task-e2e-$$"
CLAUDE_PROJ_PREFIX="$HOME/.claude/projects/$(sed 's#[/.]#-#g' <<<"$T")"
PASS=0 FAIL=0

cleanup() {
    if [[ -n ${E2E_KEEP:-} ]]; then echo "kept: $T (session $SESSION)"; return; fi
    "$H" session stop "$SESSION" --json >/dev/null 2>&1
    "$H" session delete "$SESSION" --json >/dev/null 2>&1
    rm -rf "$T" "$CLAUDE_PROJ_PREFIX"*
    local left=""
    "$H" session list --json | jq -e --arg s "$SESSION" '.sessions[] | select(.name == $s)' >/dev/null && left+=" session"
    [[ -e $T ]] && left+=" folder"
    [[ -n $left ]] && echo "WARNING: left over:$left"
    echo "── $PASS ok, $FAIL failed"
    [[ $FAIL -eq 0 && -z $left ]]
}
trap 'cleanup; exit $?' EXIT

ok() { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m %s%s\n' "$1" "${2:+ — $2}"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
eq() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }
fm() { awk -v k="$2" 'NR==1&&$0=="---"{f=1;next} f&&$0=="---"{exit} f&&index($0,k": ")==1{sub(k": *","");gsub(/^"|"$/,"");print;exit}' "$1"; }
tk() { "$H" --session "$SESSION" "$@"; }
sid_of() { # agent -> Claude session id herdr sees (reported by Claude's hook a moment after start)
    local v=""
    for _ in $(seq 40); do
        v=$(tk agent get "$1" 2>/dev/null | jq -r '.result.agent.agent_session.value // empty')
        [[ -n $v ]] && break
        sleep 0.25
    done
    echo "$v"
}

# ── fixtures ──────────────────────────────────────────────────────────────────
mkdir -p "$T"/{bin,origin,work/projects,work/tasks,personal/projects,personal/tasks,claude}
git_repo() { # name dest-parent
    git init -q --bare -b main "$T/origin/$1.git"
    git clone -q "$T/origin/$1.git" "$2/$1" 2>/dev/null
    git -C "$2/$1" commit -q --allow-empty -m init
    git -C "$2/$1" push -q origin main
    git -C "$2/$1" remote set-head origin main
}
git_repo repo-a "$T/work/projects"
git_repo tool-b "$T/personal/projects"

cat >"$T/config.sh" <<EOF
TASK_ROOT="$T/work/tasks"
TASK_REPOS_DIR="$T/work/projects"
TASK_PERSONAL_ROOT="$T/personal/tasks"
TASK_PERSONAL_REPOS_DIR="$T/personal/projects"
TASK_PROJECT_DIRS=()
TASK_BRANCH_PREFIX=feature
TASK_AGENT_KIND=claude
TASK_MODEL_controller=haiku
TASK_MODEL_implementer=${E2E_MODEL:-haiku}
TASK_MODEL_tester=haiku
TASK_EFFORT_tester=low
EOF

# Azure: Task 100 → Story 90 → Feature 80 → Epic 70
cat >"$T/bin/az" <<'EOF'
#!/bin/bash
id=""; while (($#)); do [[ $1 == --id ]] && id=$2; shift; done
item() { jq -n --arg t "$1" --arg ti "$2" --arg p "$3" '{fields: {"System.WorkItemType": $t, "System.Title": $ti, "System.State": "Active"},
  relations: (if $p == "" then [] else [{rel: "System.LinkTypes.Hierarchy-Reverse", url: ("https://x/_apis/wit/workItems/" + $p)}] end)}'; }
case $id in
100) item Task "[DEV] Alpha work" 90 ;; 101) item Task "[DEV] Old work" 90 | jq '.fields["System.State"] = "Closed"' ;; 90) item "User Story" "[RC9] S-01: Alpha" 80 ;;
80) item Feature "[RC9] Feature" 70 ;; 70) item Epic "[RC9] Test epic" "" ;; *) exit 1 ;;
esac
EOF
# GitHub: records every call; issue numbers 5, 6…
cat >"$T/bin/gh" <<EOF
#!/bin/bash
echo "\$*" >>"$T/gh.log"
n=\$(cat "$T/gh.n" 2>/dev/null || echo 4)
case "\$*" in
*"--jq .has_issues"*) echo true ;;
"issue create"*) n=\$((n + 1)); echo \$n >"$T/gh.n"; echo "https://github.com/me/tool-b/issues/\$n" ;;
"label create"*) ;;
*"sub_issues --paginate"*) printf 'me/tool-b#6\topen\n' ;;
*"-X POST"*sub_issues*) echo '{}' ;;
"api repos/me/tool-b/issues/"*" --jq .id") echo 999 ;;
"pr view"*"--json number"*) echo '{"number":7,"state":"OPEN","reviewDecision":"APPROVED","statusCheckRollup":[{"conclusion":"SUCCESS"}]}' ;;
"pr view"*) echo OPEN ;;
*) ;;
esac
EOF
printf '#!/bin/bash\nexec %s --session %s "$@"\n' "$H" "$SESSION" >"$T/bin/herdr-tk"
chmod +x "$T"/bin/*

export TASK_CONFIG="$T/config.sh" TASK_AZ="$T/bin/az" TASK_GH="$T/bin/gh" TASK_DIRENV=0
export HERDR_BIN_PATH="$T/bin/herdr-tk" TASK_CLAUDE_DIRS="$HOME/.claude" PATH="$T/bin:$PATH"
TASK="$DOT/bin/task"

# ── isolated herdr ────────────────────────────────────────────────────────────
env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID -u HERDR_SOCKET_PATH -u CLAUDE_CONFIG_DIR \
    TASK_CTX_LIMIT=5000 XDG_CACHE_HOME="$T/cache" "$H" --session "$SESSION" server >/dev/null 2>&1 &
for _ in $(seq 50); do tk workspace list >/dev/null 2>&1 && break; sleep 0.1; done
tk workspace list >/dev/null 2>&1 || { bad "tk server started"; exit 1; }

cd "$T/work/projects" || exit 1
unset HERDR_ENV HERDR_PANE_ID HERDR_TAB_ID HERDR_WORKSPACE_ID

echo "work space: Azure epic"
"$TASK" new 100 alpha --repo repo-a --no-open >/dev/null 2>&1
A="$T/work/tasks/100-alpha"
E="$T/work/tasks/_epics/70-test-epic"
check "task folder and worktree" test -d "$A/repo-a/.git" -o -f "$A/repo-a/.git"
eq "branch" "$(git -C "$A/repo-a" branch --show-current)" "feature/100/alpha"
eq "epic linked from Azure" "$(fm "$A/TASK.md" epic)" "70-test-epic"
eq "parent" "$(fm "$A/TASK.md" parent)" "90 User Story · [RC9] S-01: Alpha"
eq "epic short" "$(fm "$E/EPIC.md" short)" "RC9"
check "task CLAUDE.md imports TASK.md only (no external import prompt)" bash -c "grep -qx '@TASK.md' '$A/CLAUDE.md' && ! grep -q '@\\.\\.' '$A/CLAUDE.md'"
check "SessionStart hook settings" jq -e '.hooks.SessionStart[0].hooks[0].command | test("session-start.sh")' "$A/.claude/settings.json"
check "EPIC.md lists the task" grep -q '`100-alpha` active' "$E/EPIC.md"
"$TASK" new - beta --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
eq "explicit --epic" "$(fm "$T/work/tasks/beta/TASK.md" epic)" "70-test-epic"
"$TASK" new 101 delta --repo repo-a --no-open >/dev/null 2>&1
eq "closed upstream → status done" "$(fm "$T/work/tasks/101-delta/TASK.md" status)" "done"
out=$(printf '{"cwd":"%s/repo-a","source":"compact"}' "$A" | bash "$DOT/task/hooks/session-start.sh")
check "hook after compaction: TASK.md and EPIC.md" bash -c "grep -q '$A/TASK.md' <<<\"\$1\" && grep -q '$E/EPIC.md' <<<\"\$1\"" _ "$out"
out=$(printf '{"cwd":"%s","source":"startup"}' "$A" | bash "$DOT/task/hooks/session-start.sh")
check "hook on start: EPIC.md only" bash -c "grep -q '$E/EPIC.md' <<<\"\$1\" && ! grep -q '$A/TASK.md' <<<\"\$1\"" _ "$out"

echo "herdr: epic workspace, roles, sessions"
"$TASK" epic open 70-test-epic >/dev/null 2>"$T/epic-open.err" || cat "$T/epic-open.err"
WS=$(tk workspace list | jq -r '.result.workspaces[] | select(.label == "RC9 · Test epic") | .workspace_id')
check "workspace per epic" test -n "$WS"
eq "tabs: control + one per task, no repository tabs" \
    "$(tk tab list --workspace "$WS" | jq -r '[.result.tabs[].label] | join(",")')" "control,100 · alpha,beta"
ctl_sid=$(fm "$E/EPIC.md" session_controller)
eq "controller runs its own session" "$(sid_of e70-ctl)" "$ctl_sid"
eq "controller in the epic folder" "$(tk agent get e70-ctl | jq -r '.result.agent.cwd')" "$E"

perl -0pi -e 's/## Shared decisions\n/## Shared decisions\n- 2026-01-01 shared decisions marker: ZETA-42 — test\n/' "$E/EPIC.md"
name=$("$TASK" agent 100-alpha 2>/dev/null)
eq "implementer name" "$name" "t100-impl"
impl_sid=$(fm "$A/TASK.md" session_implementer)
eq "implementer session = TASK.md" "$(sid_of t100-impl)" "$impl_sid"
eq "implementer in the task folder" "$(tk agent get t100-impl | jq -r '.result.agent.cwd')" "$A"
TAB=$(tk tab list --workspace "$WS" | jq -r '.result.tabs[] | select(.label == "100 · alpha") | .tab_id')
"$TASK" agent 100-alpha >/dev/null 2>&1
eq "asking again reuses the agent" "$(tk pane list --workspace "$WS" | jq --arg t "$TAB" '[.result.panes[] | select(.tab_id == $t)] | length')" 1
eq "tester" "$("$TASK" agent 100-alpha tester 2>/dev/null)" "t100-test"
test_sid=$(fm "$A/TASK.md" session_tester)
check "tester runs with its model and effort" bash -c "ps -axo command | grep -v grep | grep -- '--session-id $test_sid' | grep -q -- '--effort low'"
eq "tester shares the task tab" "$(tk pane list --workspace "$WS" | jq --arg t "$TAB" '[.result.panes[] | select(.tab_id == $t)] | length')" 2

echo "resume: same session after the pane is gone"
tk agent wait t100-impl --until idle --timeout 30000 >/dev/null 2>&1
tk agent prompt t100-impl "Without using tools: reply with exactly OK-ALPHA followed by the value of the shared decisions marker from the epic." --wait --timeout 120000 >"$T/prompt.out" 2>&1 || cat "$T/prompt.out"
check "the epic's shared decisions reach the task agent (hook)" grep -q 'OK-ALPHA ZETA-42' <<<"$(tk agent read t100-impl --source recent-unwrapped --lines 40)"
check "the session was saved by Claude" test -n "$(find "$HOME/.claude/projects" -name "$impl_sid.jsonl" 2>/dev/null)"
pane=$(tk agent get t100-impl | jq -r .result.agent.pane_id)
tk pane close "$pane" >/dev/null
"$TASK" agent 100-alpha >/dev/null 2>"$T/restart.err" || cat "$T/restart.err"
eq "restarted with the same session id" "$(sid_of t100-impl)" "$impl_sid"
sleep 2
check "the old conversation is back" grep -q OK-ALPHA <<<"$(tk agent read t100-impl --source recent-unwrapped --lines 80)"
check "started with --resume" grep -q "resuming session $impl_sid" "$T/restart.err"

echo "compaction: TASK.md comes back"
perl -0pi -e 's/## Decisions\n/## Decisions\n- 2026-01-01 decision marker: KAPPA-7 — test\n/' "$A/TASK.md"
tk agent prompt t100-impl "/compact" --wait --timeout 180000 >/dev/null 2>&1
tk agent wait t100-impl --until idle --timeout 60000 >/dev/null 2>&1
tk agent prompt t100-impl "Without using tools: what is the decision marker value in TASK.md? Reply with just the value." --wait --timeout 120000 >/dev/null 2>&1
check "after /compact the agent sees the current TASK.md" grep -q '⏺ KAPPA-7' <<<"$(tk agent read t100-impl --source recent-unwrapped --lines 60)"

echo "context guard (limit lowered to 5k for the test)"
check "the guard fired for this session" test -n "$(ls "$T/cache/claude-context-guard/" 2>/dev/null)"
# fire it again on a neutral message (the marker question above forbids tools, which the guard needs)
rm -f "$T/cache/claude-context-guard/"*
before_guard=$(md5 -q "$A/TASK.md")
tk agent prompt t100-impl "Reply with: ready." --wait --timeout 180000 >/dev/null 2>&1
for _ in $(seq 120); do # the agent answers first, then does what the guard asked
    [[ $(md5 -q "$A/TASK.md") != "$before_guard" &&
        $(tk agent get t100-impl | jq -r .result.agent.agent_status) =~ ^(idle|done)$ ]] && grep -q '/clear' <<<"$(tk agent read t100-impl --source recent-unwrapped --lines 40)" && break
    sleep 1
done
# the agent's part depends on the model complying (Haiku here): reported, not counted as a failure
if [[ $(md5 -q "$A/TASK.md") != "$before_guard" ]]; then ok "the agent updated TASK.md after the guard"; else printf '  \033[33m~\033[0m %s\n' "the agent did not update TASK.md this run (advisory, model-dependent)"; fi
if grep -q '/clear' <<<"$(tk agent read t100-impl --source recent-unwrapped --lines 40)"; then ok "the agent suggested /clear"; else printf '  \033[33m~\033[0m %s\n' "the agent did not suggest /clear this run (advisory, model-dependent)"; fi

echo "/clear: the role adopts the new session"
tk agent prompt t100-impl "/clear" >/dev/null 2>&1
for _ in $(seq 40); do [[ $(tk agent get t100-impl 2>/dev/null | jq -r '.result.agent.agent_session.value // empty') != "$impl_sid" ]] && break; sleep 0.25; done
new_sid=$(sid_of t100-impl)
check "herdr sees a new session after /clear" test -n "$new_sid" -a "$new_sid" != "$impl_sid"
"$TASK" agent 100-alpha >/dev/null 2>&1
eq "TASK.md adopts it" "$(fm "$A/TASK.md" session_implementer)" "$new_sid"
eq "and keeps the earlier one" "$(fm "$A/TASK.md" previous_implementer)" "$impl_sid"
eq "no extra pane for it" "$(tk pane list --workspace "$WS" | jq --arg t "$TAB" '[.result.panes[] | select(.tab_id == $t)] | length')" 2
[[ ${E2E_STOP:-} == resume ]] && exit 0
echo "personal space: GitHub epic + sub-issue"
cd "$T/personal/projects" || exit 1
P=$("$TASK" epic new --github me/tool-b "Personal epic" 2>/dev/null)
eq "epic id" "$P" "gh-tool-b-5-personal-epic"
check "epic folder in the personal root" test -f "$T/personal/tasks/_epics/$P/EPIC.md"
"$TASK" new - gamma --repo tool-b --epic gh:me/tool-b#5 --no-open >/dev/null 2>&1
G="$T/personal/tasks/tool-b-6-gamma"
eq "ticket = sub-issue" "$(fm "$G/TASK.md" ticket)" "me/tool-b#6"
eq "personal branch prefix" "$(git -C "$G/tool-b" branch --show-current)" "feat/6/gamma"
check "linked as a sub-issue" grep -q 'POST repos/me/tool-b/issues/5/sub_issues' "$T/gh.log"
"$TASK" epic sync --all >/dev/null 2>&1
eq "sub-issue state synced" "$(fm "$G/TASK.md" upstream_state)" "open"
eq "agent name for a personal task" "$(cd "$T" && TASK_CONFIG="$T/config.sh" bash -c "source '$DOT/task/lib.sh'; DOT='$DOT'; source '$T/config.sh'; CONFIG='$T/config.sh'; fm_get() { awk -v k=\"\$2\" 'NR==1&&\$0==\"---\"{f=1;next} f&&\$0==\"---\"{exit} f&&index(\$0,k\": \")==1{sub(k\": *\",\"\");gsub(/^\"|\"\$/,\"\");print;exit}' \"\$1\"; }; task_dir() { echo \"\$TASK_ROOT/\$1\"; }; source '$DOT/task/epic.sh'; use_space personal; agent_name_for task tool-b-6-gamma implementer")" "ttool-b-6-impl"

echo "status board"
st=$("$TASK" status --pr --json 2>/dev/null)
eq "status lists active tasks only" "$(jq -r '[.[].id] | sort | join(",")' <<<"$st")" "100-alpha,beta,tool-b-6-gamma"
eq "status: PR, checks and review" "$(jq -r '.[] | select(.id == "100-alpha") | .prs[0]' <<<"$st")" "repo-a #7 open ✓ checks approved"

echo "list, stats, close"
list=$("$TASK" list --json 2>/dev/null)
eq "list spans both spaces" "$(jq -r '[.[].space] | unique | join(",")' <<<"$list")" "personal,work"
eq "list shows the live role" "$(jq -r '.[] | select(.id == "100-alpha") | .roles.implementer' <<<"$list")" "idle"
stats=$("$TASK" stats --days 1 --json 2>/dev/null)
check "stats places the implementer session in its task" jq -e --arg s "$impl_sid" \
    '.sessions[] | select(.session == $s and .where == "task" and .id == "100-alpha" and .role == "implementer")' <<<"$stats"
cd "$T/work/projects" || exit 1
printf 'beta\n' | "$TASK" close beta >/dev/null 2>&1
eq "close marks the task" "$(fm "$T/work/tasks/beta/TASK.md" status)" "closed"
check "close removes its tab" test -z "$(tk tab list --workspace "$WS" | jq -r '.result.tabs[] | select(.label == "beta") | .tab_id')"
check "EPIC.md shows it closed" grep -q '`beta` closed' "$E/EPIC.md"

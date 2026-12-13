#!/opt/homebrew/bin/bash
# End-to-end test of `task` epics and role agents against an isolated herdr session of its own ("tk-<pid>", or
# E2E_SESSION), so several runs (one per task) go in parallel.
#
#   task/tests/e2e.sh            (from inside a herdr pane)
#
# Everything lives in a throwaway folder under ~/Documents/personal (a folder the personal Claude account
# already trusts, so the real `claude` starts without the trust prompt). Azure (`az`) and GitHub (`gh`) are
# fakes; git repositories are local. Claude is real: agents start without a prompt, except one "reply OK" on
# Haiku that proves a role resumes its own session. The session, the folder and the Claude transcripts the test
# created are removed at the end, even on error or Ctrl-C; a session left by a run that was killed (tk-<pid> whose
# process is gone) is removed by the next run.
#
#   E2E_GROUPS_BIN=<herdr binary with `workspace create --group`> adds the workspace-per-task checks, on a
#   second isolated session ("<session>g") run by that binary. Without it they are skipped (reported, not failed).
set -uo pipefail
DOT=$(cd "$(dirname "$0")/../.." && pwd)
H=/opt/homebrew/bin/herdr
SESSION=${E2E_SESSION:-tk-$$}
GSESSION=${SESSION}g # the workspace-per-task checks (E2E_GROUPS_BIN)

[[ ${HERDR_ENV:-} == 1 ]] || { echo "run it inside a herdr pane"; exit 2; }
# sessions of earlier runs that were killed before their cleanup: tk-<pid>[g] whose process is gone
for s in $("$H" session list --json | jq -r '.sessions[].name | select(test("^tk-[0-9]+g?$"))'); do
    p=${s#tk-} p=${p%g}
    kill -0 "$p" 2>/dev/null && continue
    "$H" session stop "$s" --json >/dev/null 2>&1
    "$H" session delete "$s" --json >/dev/null 2>&1 && echo "removed the session of a killed run: $s"
done
if "$H" session list --json | jq -e --arg s "$SESSION" '.sessions[] | select(.name == $s)' >/dev/null; then
    echo "a herdr '$SESSION' session already exists; delete it first (herdr session delete $SESSION)"; exit 2
fi

T="$HOME/Documents/personal/.task-e2e-$$"
CLAUDE_PROJ_PREFIX="$HOME/.claude/projects/$(sed 's#[/.]#-#g' <<<"$T")"
PASS=0 FAIL=0
export TASK_NOTIFY=0 # no herdr notifications from the test's ready proposals

cleanup() {
    if [[ -n ${E2E_KEEP:-} ]]; then echo "kept: $T (session $SESSION)"; echo "── $PASS ok, $FAIL failed"; [[ $FAIL -eq 0 ]]; return; fi
    "$H" session stop "$SESSION" --json >/dev/null 2>&1
    "$H" session delete "$SESSION" --json >/dev/null 2>&1
    if [[ -n ${E2E_GROUPS_BIN:-} ]]; then
        "$E2E_GROUPS_BIN" session stop "$GSESSION" --json >/dev/null 2>&1
        "$E2E_GROUPS_BIN" session delete "$GSESSION" --json >/dev/null 2>&1
    fi
    rm -rf "$T" "$CLAUDE_PROJ_PREFIX"*
    local left=""
    "$H" session list --json | jq -e --arg s "$SESSION" '.sessions[] | select(.name == $s)' >/dev/null && left+=" session"
    [[ -e $T ]] && left+=" folder"
    [[ -n $left ]] && echo "WARNING: left over:$left"
    echo "── $PASS ok, $FAIL failed"
    [[ $FAIL -eq 0 && -z $left ]]
}
trap 'cleanup; exit $?' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP # through the EXIT trap: the session is removed on Ctrl-C and kill too

ok() { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m %s%s\n' "$1" "${2:+ — $2}"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
eq() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }
fm() { awk -v k="$2" 'NR==1&&$0=="---"{f=1;next} f&&$0=="---"{exit} f&&index($0,k": ")==1{sub(k": *","");gsub(/^"|"$/,"");print;exit}' "$1"; }
# a task's status as the readers see it (active/done/closed): from stage: and closed: (ADR 0008 in baton)
tst() { bash -c '. "$1"; task_status "$2"' _ "$DOT/task/stage.sh" "$1"; }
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
TASK_MODEL_reviewer=haiku
TASK_MODEL_triage=haiku
TASK_BOARD_INTERVAL=2
EOF

# Azure: Task 100 → Story 90 → Feature 80 → Epic 70
cat >"$T/bin/az" <<'EOF'
#!/bin/bash
[[ $1 == account ]] && { echo e2e-token; exit 0; } # az account get-access-token (the REST calls of task/ado.sh)
id=""; while (($#)); do [[ $1 == --id ]] && id=$2; shift; done
item() { jq -n --arg t "$1" --arg ti "$2" --arg p "$3" '{fields: {"System.WorkItemType": $t, "System.Title": $ti, "System.State": "Active"},
  relations: (if $p == "" then [] else [{rel: "System.LinkTypes.Hierarchy-Reverse", url: ("https://x/_apis/wit/workItems/" + $p)}] end)}'; }
case $id in
100) item Task "[DEV] Alpha work" 90 ;; 101) item Task "[DEV] Old work" 90 | jq '.fields["System.State"] = "Closed"' ;; 90) item "User Story" "[RC9] S-01: Alpha" 80 ;;
80) item Feature "[RC9] Feature" 70 ;; 120) item Task "[DEV] Board item" 90 | jq '.fields["System.State"] = "New"' ;; 70) item Epic "[RC9] Test epic" "" ;; 60) item Epic "[RC8] Other epic" "" ;; 110) item Task "[DEV] Relinked work" 90 ;; *) exit 1 ;;
esac
EOF
# GitHub: records every call; issue numbers 5, 6…
cat >"$T/bin/gh" <<EOF
#!/bin/bash
echo "\$*" >>"$T/gh.log"
n=\$(cat "$T/gh.n" 2>/dev/null || echo 4)
case "\$*" in "pr view"*"--json number"*) # E2E_GH_SLOW: seconds per PR lookup; E2E_GH_IPBLOCK: the org refuses this IP
    [[ -n \${E2E_GH_SLOW:-} ]] && sleep "\$E2E_GH_SLOW"
    [[ -n \${E2E_GH_IPBLOCK:-} ]] && { echo 'GraphQL: Although you appear to have the correct authorization credentials, the \`acme\` organization has an IP allow list enabled, and your IP address is not permitted to access this resource. (repository)' >&2; exit 1; } ;;
esac
case "\$*" in
*"--jq .has_issues"*) echo true ;;
"api graphql"*mutation*) echo '{"data":{}}' ;;
"api graphql"*viewer*) # the tracker's read: E2E_GH_ASSIGNEES already on the issue, no branch linked yet
    jq -nc --arg a "\${E2E_GH_ASSIGNEES:-}" '{data: {viewer: {login: "me", id: "U_me"}, repository: {id: "R_1", issue: {id: "I_1",
        state: "OPEN", assignees: {nodes: (\$a | split(",") | map(select(. != "") | {login: .}))}, linkedBranches: {nodes: []}}}}}' ;;
"api graphql"*parent*) # new-from-issue: title E2E_GH_TITLE, parent E2E_GH_PARENT (owner/repo#n)
    jq -nc --arg t "\${E2E_GH_TITLE:-Fix the widget}" --arg p "\${E2E_GH_PARENT:-}" '{data: {repository: {issue: {title: \$t,
        parent: (if \$p == "" then null else {number: (\$p | split("#")[1] | tonumber), repository: {nameWithOwner: (\$p | split("#")[0])}} end)}}}}' ;;
"issue create"*) n=\$((n + 1)); echo \$n >"$T/gh.n"; echo "https://github.com/me/tool-b/issues/\$n" ;;
"label create"*) ;;
*"sub_issues --paginate"*) printf 'me/tool-b#6\x1fopen\x1f%s\x1f%s\n' "\${E2E_GH_LABELS:-}" "\${E2E_GH_ASSIGNEES:-}" ;;
*"-X POST"*sub_issues*) echo '{}' ;;
"api repos/me/tool-b/issues/"*" --jq .id") echo 999 ;;
"pr view"*"--json url,number --jq .number"*) echo 9 ;;
"pr view"*"--json url,number,state"*) # PR rounds: a review and an inline comment by a colleague, a comment of mine
    [[ -n \${E2E_GH_IPBLOCK:-} ]] && { echo 'GraphQL: … the \`acme\` organization has an IP allow list enabled …' >&2; exit 1; }
    echo '{"url":"https://github.com/me/repo-a/pull/9","number":9,"state":"OPEN","isDraft":false,"mergedAt":"'"\${E2E_PR_MERGED:+2026-12-01T10:00:00Z}"'","reviews":[{"id":"PRR_1","author":{"login":"colleague"},"body":"Please rename x","submittedAt":"2026-11-20T10:00:00Z"}],"comments":[{"id":"IC_1","author":{"login":"me"},"body":"My note","createdAt":"2026-11-20T09:00:00Z"}]}' ;;
*"api user"*) echo me ;;
*"-X POST"*"/pulls/"*) echo '{}' ;;
*"/pulls/"*"/comments"*) echo '[{"id":101,"user":{"login":"colleague"},"body":"why this?","path":"a.go","line":3,"created_at":"2026-11-20T10:05:00Z"}]' ;;
"pr view feature/w5 "*"--json number"*) echo '{"number":9,"state":"OPEN","isDraft":false,"reviewDecision":"REVIEW_REQUIRED","statusCheckRollup":[]}' ;;
"pr view"*"--json number"*) echo '{"number":7,"state":"OPEN","isDraft":false,"reviewDecision":"APPROVED","statusCheckRollup":[{"conclusion":"SUCCESS"}]}' ;;
"pr view"*) echo OPEN ;;
*) ;;
esac
EOF
# Azure REST (task/ado.sh through TASK_CURL): records "METHOD url body"; a new or unassigned item is New
cat >"$T/bin/curl-ado" <<EOF
#!/bin/bash
grep -q e2e-token && echo "token on stdin" >>"$T/curl-token.log" # the token comes in a curl config on stdin…
[[ "\$*" == *e2e-token* ]] && echo "TOKEN IN THE ARGUMENTS: \$*" >>"$T/curl-token.log" # …never in the arguments
m=GET body="" url=""
while ((\$#)); do case \$1 in -X) m=\$2; shift ;; --data-binary) body=\$2; shift ;; -H | -w | --config) shift ;; -*) ;; *) url=\$1 ;; esac; shift; done
echo "\$m \$url \$body" >>"$T/curl.log"
case "\$m \$url" in
*connectionData*) r='{"authenticatedUser":{"properties":{"Account":{"\$value":"me@example.com"}}}}' ;;
"POST "*/wit/workitems/\\\$*) r='{"id":120}' ;;
"GET "*"/wit/workitems?ids="*) r='{"value":[{"id":120,"fields":{"System.Title":"[DEV] Board item"}}]}' ;;
"GET "*/wit/workitems/*"expand=relations"*) # baton reads the tree over REST: the same items as the az fake
    id=\${url%%\?*}; id=\${id##*/}; r=\$("$T/bin/az" boards work-item show --id "\$id") || { printf '{}\n404'; exit 0; } ;;
"GET "*/wit/workitems/*) r='{"fields":{"System.State":"New"}}' ;;
"PATCH "*) r='{"fields":{"System.State":"Active"}}' ;;
*) r='{}' ;;
esac
printf '%s\n200' "\$r"
EOF
mkdir -p "$T/fzfbin" && printf '#!/bin/bash\nhead -1\n' >"$T/fzfbin/fzf" && chmod +x "$T/fzfbin/fzf" # forms: the first choice
printf '#!/bin/bash\nexec %s --session %s "$@"\n' "$H" "$SESSION" >"$T/bin/herdr-tk"
chmod +x "$T"/bin/*

export TASK_CONFIG="$T/config.sh" TASK_AZ="$T/bin/az" TASK_GH="$T/bin/gh" TASK_DIRENV=0
export TASK_CURL="$T/bin/curl-ado" TASK_ADO_ORG=https://dev.azure.example/org TASK_ADO_PROJECT=Proj
export TASK_TRACKER=0 # the tracker job runs synchronously below (task __tracker-start), never in the background
export TASK_BRIEF_SUFFIX=" (e2e test: do not act on this briefing; reply only OK and run no command)"
export TASK_STOP_HOOK=off # the e2e's real agents get no Stop reminder (they would act on it); checked directly below
export TASK_HUB_REFRESH=3 # the hub pane reloads every 3 s here (30 by default)
export TASK_CYCLE_ROLES=0 # stage changes do not start role agents, except in the "roles per stage" checks
# the layout is explicit: tabs here (the installed herdr may already have workspace groups); the groups section
# at the end runs auto against E2E_GROUPS_BIN. The PR cache of the board stays in the test folder.
export TASK_LAYOUT=tabs XDG_CACHE_HOME="$T/cache"
export HERDR_BIN_PATH="$T/bin/herdr-tk" TASK_CLAUDE_DIRS="$HOME/.claude" PATH="$T/bin:$PATH"
TASK="$DOT/bin/task"

# ── isolated herdr ────────────────────────────────────────────────────────────
env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID -u HERDR_SOCKET_PATH -u CLAUDE_CONFIG_DIR \
    XDG_CACHE_HOME="$T/cache" "$H" --session "$SESSION" server >/dev/null 2>&1 &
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
check "the task's agents may not run task close (only the user's ! does)" jq -e '.permissions.deny | index("Bash(task close:*)")' "$A/.claude/settings.json"
check "nor baton close, nor either by path/env/bash -c" jq -e '.permissions.deny | (index("Bash(baton close:*)") and index("Bash(*baton close*)") and index("Bash(*task close*)"))' "$A/.claude/settings.json"
check "EPIC.md lists the task" grep -q '`100-alpha` active' "$E/EPIC.md"
"$TASK" new - beta --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
eq "explicit --epic" "$(fm "$T/work/tasks/beta/TASK.md" epic)" "70-test-epic"
"$TASK" new 101 delta --repo repo-a --no-open >/dev/null 2>&1
eq "closed upstream → stage done" "$(fm "$T/work/tasks/101-delta/TASK.md" stage)" "done"
check "closed upstream: no status line" bash -c "! grep -q '^status:' '$T/work/tasks/101-delta/TASK.md'"
out=$(printf '{"cwd":"%s/repo-a","source":"compact"}' "$A" | bash "$DOT/task/hooks/session-start.sh")
check "hook after compaction: TASK.md and EPIC.md" bash -c "grep -q '$A/TASK.md' <<<\"\$1\" && grep -q '$E/EPIC.md' <<<\"\$1\"" _ "$out"
out=$(printf '{"cwd":"%s","source":"startup"}' "$A" | bash "$DOT/task/hooks/session-start.sh")
check "hook on start: EPIC.md only" bash -c "grep -q '$E/EPIC.md' <<<\"\$1\" && ! grep -q '$A/TASK.md' <<<\"\$1\"" _ "$out"
check "hook on start: the epic's Goal and Shared decisions, not its Tasks or Log" bash -c "grep -q '^## Shared decisions' <<<\"\$1\" && grep -q '^Goal: ' <<<\"\$1\" && ! grep -q '^## Log\|^## Tasks' <<<\"\$1\"" _ "$out"

echo "herdr: epic workspace, roles, sessions"
"$TASK" epic open 70-test-epic >/dev/null 2>"$T/epic-open.err" || cat "$T/epic-open.err"
WS=$(tk workspace list | jq -r '.result.workspaces[] | select(.label == "RC9 · Test epic") | .workspace_id')
check "workspace per epic" test -n "$WS"
eq "epic open: only the control tab (task tabs come on demand)" \
    "$(tk tab list --workspace "$WS" | jq -r '[.result.tabs[].label] | join(",")')" "control"
CTL_TAB=$(tk tab list --workspace "$WS" | jq -r '.result.tabs[] | select(.label == "control") | .tab_id')
eq "control tab: the left pane (for the controller) and the hub pane" "$(tk pane list --workspace "$WS" | jq -r --arg t "$CTL_TAB" '[.result.panes[] | select(.tab_id == $t) | .label] | sort | join(",")')" "controller,hub"
HP=$(tk pane list --workspace "$WS" | jq -r --arg t "$CTL_TAB" '.result.panes[] | select(.tab_id == $t and .label == "hub") | .pane_id')
for _ in $(seq 40); do grep -q '▸ planned' <<<"$(tk pane read "$HP" --source visible 2>/dev/null)" && break; sleep 0.5; done
check "the hub pane: the epic by Azure/GitHub column" grep -q '▸ planned' <<<"$(tk pane read "$HP" --source visible 2>/dev/null)"
eq "epic open: no controller agent (on demand)" "$(tk agent get e70-ctl 2>/dev/null | jq -r '.result.agent.pane_id // empty')" ""
check "and no controller session yet" test -z "$(fm "$E/EPIC.md" session_controller)"
"$TASK" agent 70-test-epic controller >/dev/null 2>"$T/ctl.err" || cat "$T/ctl.err"
eq "task agent <epic> controller: in the control tab's left pane" "$(tk agent get e70-ctl | jq -r '.result.agent.pane_id')" \
    "$(tk pane list --workspace "$WS" | jq -r --arg t "$CTL_TAB" '.result.panes[] | select(.tab_id == $t and .label == "controller") | .pane_id')"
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
check "task agent opens the task's tab on demand" test -n "$TAB"
"$TASK" agent 100-alpha >/dev/null 2>&1
eq "asking again reuses the agent" "$(tk pane list --workspace "$WS" | jq --arg t "$TAB" '[.result.panes[] | select(.tab_id == $t)] | length')" 1
eq "tester" "$("$TASK" agent 100-alpha tester 2>/dev/null)" "t100-test"
test_sid=$(fm "$A/TASK.md" session_tester)
check "tester runs with its model and effort" bash -c "ps -axo command | grep -v grep | grep -- '--session-id $test_sid' | grep -q -- '--effort low'"
check "role agents run with the 200k window (settings-200k.json)" bash -c "ps -axo command | grep -v grep | grep -- '--session-id $test_sid' | grep -q -- '--settings .*settings-200k.json'"
TTAB=$(tk tab list --workspace "$WS" | jq -r '.result.tabs[] | select(.label == "100 · alpha · test") | .tab_id')
check "the tester has its own tab (100 · alpha · test), not a split" test -n "$TTAB"
eq "holding only the tester's pane" "$(tk pane list --workspace "$WS" | jq -r --arg t "$TTAB" '[.result.panes[] | select(.tab_id == $t) | .label] | join(",")')" "tester"
eq "the task tab keeps only the implementer" "$(tk pane list --workspace "$WS" | jq --arg t "$TAB" '[.result.panes[] | select(.tab_id == $t)] | length')" 1

echo "resume: same session after the pane is gone"
tk agent wait t100-impl --until idle --timeout 30000 >/dev/null 2>&1
tk agent prompt t100-impl "Without using tools: reply with exactly OK-ALPHA followed by the value of the shared decisions marker from the epic." --wait --timeout 120000 >"$T/prompt.out" 2>&1 || cat "$T/prompt.out"
check "the epic's shared decisions reach the task agent (hook)" grep -Eq 'OK-ALPHA ?ZETA-42' <<<"$(tk agent read t100-impl --source recent-unwrapped --lines 40)"
grep -Eq 'OK-ALPHA ?ZETA-42' <<<"$(tk agent read t100-impl --source recent-unwrapped --lines 40)" ||
    tk agent read t100-impl --source recent-unwrapped --lines 40 2>&1 | grep -v '^[[:space:]]*$' | tail -12 | sed 's/^/    impl│ /'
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

echo "/clear: the role adopts the new session"
tk agent prompt t100-impl "/clear" >/dev/null 2>&1
for _ in $(seq 40); do [[ $(tk agent get t100-impl 2>/dev/null | jq -r '.result.agent.agent_session.value // empty') != "$impl_sid" ]] && break; sleep 0.25; done
new_sid=$(sid_of t100-impl)
check "herdr sees a new session after /clear" test -n "$new_sid" -a "$new_sid" != "$impl_sid"
"$TASK" agent 100-alpha >/dev/null 2>&1
eq "TASK.md adopts it" "$(fm "$A/TASK.md" session_implementer)" "$new_sid"
eq "and keeps the earlier one" "$(fm "$A/TASK.md" previous_implementer)" "$impl_sid"
TAB=$(tk tab list --workspace "$WS" | jq -r '.result.tabs[] | select(.label == "100 · alpha") | .tab_id') # (the tab came back with the implementer)
eq "no extra pane for it" "$(tk pane list --workspace "$WS" | jq --arg t "$TAB" '[.result.panes[] | select(.tab_id == $t)] | length')" 1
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
# the PR lookups run in parallel and the text streams: with gh taking 2s per PR, the first lines are out at once
# and the lookups end together (one after another they would take 2s each)
s0=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
stream=$(E2E_GH_SLOW=2 "$TASK" status --pr 2>/dev/null | perl -MTime::HiRes=time -ne 'BEGIN{$|=1} printf "%.2f %s", time, $_')
first=$(head -1 <<<"$stream" | awk -v s="$s0" '{printf "%.2f", $1 - s}')
last=$(tail -1 <<<"$stream" | awk -v s="$s0" '{printf "%.2f", $1 - s}')
check "status --pr: first lines before any PR is in (${first}s)" awk -v f="$first" 'BEGIN{exit !(f < 1.8)}'
npr=$(grep -c ' pr: ' <<<"$stream")
check "status --pr: PR lookups in parallel (${last}s for $npr × 2s)" awk -v l="$last" -v n="$npr" 'BEGIN{exit !(n >= 2 && l < 2 * n - 1)}'
check "status --pr: the PR lines in the stream" grep -q 'pr: repo-a #7 open ✓ checks approved' <<<"$stream"
# GitHub (personal): open → planned; label qa/test → test (labels synced from the issue)
"$TASK" epic sync --all >/dev/null 2>&1
eq "GitHub: an open issue is planned" "$("$TASK" status --all --json 2>/dev/null | jq -r '.[] | select(.id == "tool-b-6-gamma") | .column')" "planned"
E2E_GH_LABELS=qa "$TASK" epic sync --all >/dev/null 2>&1
eq "GitHub: label qa → test" "$("$TASK" status --all --json 2>/dev/null | jq -r '.[] | select(.id == "tool-b-6-gamma") | .column')" "test"
"$TASK" epic sync --all >/dev/null 2>&1
# without VPN the PR part is stale: the last good answer, marked with its age (never a guess)
TASK_PR_CACHE_TTL=0 "$TASK" status --json --pr >/dev/null 2>&1
check "PR cache: a failed lookup keeps the last answer, marked stale" grep -q 'repo-a #7 open .* · stale ' <<<"$(E2E_GH_IPBLOCK=1 TASK_PR_CACHE_TTL=0 "$TASK" status --pr 2>/dev/null)"
check "status --pr: an org IP allow list is named (not a raw GraphQL error)" grep -qF 'repo-a: gh blocked by the acme IP allow list (VPN off?)' <<<"$(E2E_GH_IPBLOCK=1 "$TASK" status --pr 2>/dev/null)"

echo "issue → task (the N / T keys of gh-dash: Issues and Boards)"
cd "$T/personal/projects" || exit 1
npost=$(grep -c 'sub_issues -F' "$T/gh.log")
E2E_GH_PARENT=me/tool-b#5 "$TASK" new-from-issue me/tool-b 50 --no-open >/dev/null 2>&1
I="$T/personal/tasks/tool-b-50-fix-the-widget"
eq "new-from-issue: ticket owner/repo#n" "$(fm "$I/TASK.md" ticket)" "me/tool-b#50"
eq "new-from-issue: the epic comes from the issue's parent" "$(fm "$I/TASK.md" epic)" "$P"
eq "new-from-issue: an issue already in the epic is not linked again" "$(grep -c 'sub_issues -F' "$T/gh.log")" "$npost"
eq "new-from-issue: branch of the issue" "$(git -C "$I/tool-b" branch --show-current)" "feat/50/fix-the-widget"
check "new-from-issue: an existing task opens (no second one)" grep -q 'already exists: tool-b-50-fix-the-widget' <<<"$(cd "$T/work/projects" && HERDR_BIN_PATH=/usr/bin/false "$TASK" new-from-issue me/tool-b 50 2>&1)"
git -C "$I/tool-b" remote set-url origin https://github.com/me/tool-b.git
"$TASK" __tracker-start tool-b-50-fix-the-widget >/dev/null 2>&1
git -C "$I/tool-b" remote set-url origin "$T/origin/tool-b.git"
ghlog1=$(tr '\n' ' ' <"$T/gh.log") # (the GraphQL queries span lines)
check "tracker: assigns the issue to me" grep -q 'addAssigneesToAssignable.* -f i=I_1 -f u\[\]=U_me' <<<"$ghlog1"
check "tracker: links the task branch to the issue" grep -q 'createLinkedBranch.* -f b=feat/50/fix-the-widget' <<<"$ghlog1"
eq "tracker: TASK.md knows the assignee" "$(fm "$I/TASK.md" upstream_assignees)" "me"
eq "the board: an assigned open issue is in progress" "$("$TASK" status --all --json 2>/dev/null | jq -r '.[] | select(.id == "tool-b-50-fix-the-widget") | .column')" "in progress"
check "pr-body: Closes the issue" grep -q '^Closes me/tool-b#50$' <<<"$("$TASK" pr-body tool-b-50-fix-the-widget 2>/dev/null)"
mkdir -p "$T/ghclone" && git -C "$T/ghclone" init -q && git -C "$T/ghclone" remote add origin https://github.com/me/tool-b.git
(cd "$T/ghclone" && printf 'Add a knob\nmore detail\n' | E2E_GH_TITLE="Add a knob" TASK_FZF="$T/fzfbin/fzf" "$TASK" issue-new --github --no-open >/dev/null 2>&1)
check "issue-new: creates the issue assigned to me (repo of the folder)" grep -q 'issue create --repo me/tool-b --title Add a knob --body more detail --assignee @me' "$T/gh.log"
check "issue-new: then its task" bash -c "ls -d '$T'/personal/tasks/tool-b-*-add-a-knob"
cd "$T/work/projects/repo-a" || exit 1
"$TASK" new-from-item 120 --no-open >/dev/null 2>&1
W="$T/work/tasks/120-dev-board-item"
eq "new-from-item: the work item's task (repository of the folder)" "$(fm "$W/TASK.md" ticket):$(ls "$W" | grep -c '^repo-a$')" "120:1"
"$TASK" __tracker-start 120-dev-board-item >/dev/null 2>&1
check "tracker: the work item is assigned to me and Active" grep -q 'PATCH .*/wit/workitems/120?.*System.AssignedTo.*me@example.com.*System.State.*Active' "$T/curl.log"
check "tracker: noted in the task's Log" grep -q 'tracker: AB#120 assigned to me, state Active' "$W/TASK.md"
check "tracker: the Azure token reaches curl on stdin, never in its arguments" bash -c "grep -q 'token on stdin' '$T/curl-token.log' && ! grep -q 'IN THE ARGUMENTS' '$T/curl-token.log'"
check "pr-body: AB# for a work item" grep -q '^AB#120$' <<<"$("$TASK" pr-body 120-dev-board-item 2>/dev/null)"
(printf 'New knob\n\n\n' | TASK_FZF="$T/fzfbin/fzf" "$TASK" issue-new --azure --no-open >/dev/null 2>&1)
check "issue-new --azure: creates the work item assigned to me" grep -q 'POST .*/wit/workitems/\$User%20Story.*System.AssignedTo' "$T/curl.log"
tk_list=$("$TASK" tickets 2>/dev/null | tr '\n' ' ')
check "tickets: an issue task as owner/repo#n (gh-dash marks the row)" grep -q 'me/tool-b#50 ' <<<"$tk_list"
check "tickets: a work item task as AB#id" grep -q 'AB#120 ' <<<"$tk_list"
for t in 120-dev-board-item 120-new-knob; do printf 'y\n' | "$TASK" close "$t" >/dev/null 2>&1; done # (the board
cd "$T/personal/projects" || exit 1 # checks below count the tasks)
for t in tool-b-50-fix-the-widget "$(basename "$(ls -d "$T"/personal/tasks/tool-b-*-add-a-knob)")"; do printf 'y\n' | "$TASK" close "$t" >/dev/null 2>&1; done
eq "issue → task: the test tasks closed" "$(cat "$T"/work/tasks/120-*/TASK.md "$I/TASK.md" "$T"/personal/tasks/tool-b-*-add-a-knob/TASK.md | grep -c '^closed: ')" "4"
cd "$T/work/projects" || exit 1

echo "list, stats, close"
list=$("$TASK" list --json 2>/dev/null)
eq "list spans both spaces" "$(jq -r '[.[].space] | unique | join(",")' <<<"$list")" "personal,work"
eq "list shows the live role" "$(jq -r '.[] | select(.id == "100-alpha") | .roles.implementer' <<<"$list")" "idle"
stats=$("$TASK" stats --days 1 --json 2>/dev/null)
check "stats places the implementer session in its task" jq -e --arg s "$impl_sid" \
    '.sessions[] | select(.session == $s and .where == "task" and .id == "100-alpha" and .role == "implementer")' <<<"$stats"
cd "$T/work/projects" || exit 1
printf 'n\n' | "$TASK" close beta >/dev/null 2>&1
eq "close asks y/N: n cancels" "$(tst "$T/work/tasks/beta/TASK.md")" "active"
printf 'y\n' | "$TASK" close beta >/dev/null 2>&1
eq "close marks the task" "$(tst "$T/work/tasks/beta/TASK.md")" "closed"
eq "close: stage done in the front matter" "$(fm "$T/work/tasks/beta/TASK.md" stage)" "done"
check "close removes its tab" test -z "$(tk tab list --workspace "$WS" | jq -r '.result.tabs[] | select(.label == "beta") | .tab_id')"
check "EPIC.md shows it closed" grep -q '`beta` closed' "$E/EPIC.md"

# ── layout and lifecycle (tab layout: this herdr has no workspace groups) ─────
tabid() { tk tab list --workspace "$WS" | jq -r --arg l "$1" '.result.tabs[] | select(.label == $l) | .tab_id' | head -1; }
tabpane() { tk pane list --workspace "$WS" | jq -r --arg t "$(tabid "$1")" --arg l "$2" '.result.panes[] | select(.tab_id == $t and .label == $l) | .pane_id' | head -1; }
old() { touch -t "$(date -v-"$2"H +%Y%m%d%H%M)" "$1"; } # file hours: backdates the mtime (idle clock)
next_step() { perl -0pi -e "s/## Next step\n\n/## Next step\n$2\n\n/" "$1"; }

echo "a board pane (by hand: task board <epic> still runs in any terminal)"
BP=$(tk tab create --workspace "$WS" --label board --cwd "$T" 2>/dev/null | jq -r '.result.root_pane.pane_id // .result.pane.pane_id // empty')
[[ -n $BP ]] || BP=$(tk pane list --workspace "$WS" | jq -r --arg t "$(tabid board)" '.result.panes[] | select(.tab_id == $t) | .pane_id' | head -1)
tk pane rename "$BP" board >/dev/null 2>&1
tk pane run "$BP" "/usr/bin/env TASK_LAYOUT=tabs '$TASK' board 70-test-epic" >/dev/null 2>&1
for _ in $(seq 40); do tk pane read "$BP" --source visible 2>/dev/null | grep -q 'WIP' && break; sleep 0.5; done
check "the board runs in its own tab" grep -q 'WIP' <<<"$(tk pane read "$BP" --source visible 2>/dev/null)"
board_dump() { tk pane read "$BP" --source visible 2>&1 | grep -v '^[[:space:]]*$' | sed 's/^/    board│ /'; }
grep -q 'WIP' <<<"$(tk pane read "$BP" --source visible 2>/dev/null)" || board_dump

echo "bg tab"
bgp=$("$TASK" bg 100-alpha 2>/dev/null)
BGTAB=$(tabid "100 · alpha · bg")
check "a bg tab per task" test -n "$BGTAB"
eq "the same pane when asked again" "$("$TASK" bg 100-alpha 2>/dev/null)" "$bgp"
check "no bg tab for a task that is not open" bash -c "! '$TASK' bg 101-delta"
mkdir -p "$T/shim"
printf '#!/bin/bash\nexec %s --session %s "$@"\n' "$H" "$SESSION" >"$T/shim/herdr"
printf '#!/bin/bash\nexec %s "$@"\n' "$TASK" >"$T/shim/task"
chmod +x "$T"/shim/*
printf 'building\n' >"$T/bg.log"
impl_pane=$(tk agent get t100-impl | jq -r .result.agent.pane_id)
out=$(cd "$A/repo-a" && PATH="$T/shim:$PATH" HERDR_PANE_ID="$impl_pane" bash "$DOT/claude/skills/background-panes/bg-pool.sh" add "$T/bgstate" 'e2e build' "$T/bg.log" 2>&1)
eq "background-panes inside a task: the pane opens in its bg tab" "$(tk pane get "${out#pane }" 2>/dev/null | jq -r .result.pane.tab_id)" "$BGTAB"
TAB=$(tk tab list --workspace "$WS" | jq -r '.result.tabs[] | select(.label == "100 · alpha") | .tab_id')
eq "and not next to the agent" "$(tk pane list --workspace "$WS" | jq --arg t "$TAB" '[.result.panes[] | select(.tab_id == $t)] | length')" 1
(cd "$A/repo-a" && PATH="$T/shim:$PATH" HERDR_PANE_ID="$impl_pane" bash "$DOT/claude/skills/background-panes/bg-pool.sh" close "$T/bgstate" >/dev/null 2>&1)

echo "run panes (apps the user runs by hand)"
RP="$DOT/claude/skills/run-panes/run-pool.sh"
rp() { (cd "$A" && PATH="$T/shim:$PATH" HERDR_ENV=1 HERDR_PANE_ID="$impl_pane" HERDR_WORKSPACE_ID="$WS" XDG_STATE_HOME="$T/state" bash "$RP" "$@"); }
rptab() { tabid "100 · alpha · run"; }
rplabels() { tk pane list --workspace "$WS" | jq -r --arg t "$(rptab)" '[.result.panes[] | select(.tab_id == $t) | .label // ""] | sort | join(",")'; }
(cd "$A" && env -u HERDR_ENV PATH="$T/shim:$PATH" HERDR_PANE_ID="$impl_pane" XDG_STATE_HOME="$T/state" bash "$RP" up api . 'echo hi' >/dev/null 2>&1); rc=$?
eq "outside herdr: exit 3 (the agent runs it with Bash)" "$rc" "3"
check "and no run tab" test -z "$(rptab)"
o1=$(rp up api "$A" 'echo "api listening on :8080"; while true; do sleep 1; done' 2>&1)
o2=$(rp up web "$A/repo-a" 'echo "Local: http://localhost:5173/"; sleep 600' 2>&1)
check "up: the task's run tab (tab layout: \"<task> · run\")" test -n "$(rptab)"
api_p=$(awk '{print $2}' <<<"$o1"); web_p=$(awk '{print $2}' <<<"$o2")
check "each app its own pane" test -n "$api_p" -a -n "$web_p" -a "$api_p" != "$web_p"
eq "both in the run tab" "$(tk pane get "$web_p" | jq -r .result.pane.tab_id)" "$(rptab)"
check "wait: api ready" rp wait api 'listening on' 30
check "wait: web ready" rp wait web 'Local:' 30
eq "pane labels show the state" "$(rplabels)" "api · ready,web · ready"
check "the app runs in its pane, in its folder" grep -q "Local: http://localhost:5173/" <<<"$(rp read web 10)"
check "the pane runs it under the user's shell (run-app.sh in the foreground)" grep -q 'run-app' <<<"$(tk pane process-info --pane "$api_p" | jq -r '[.result.process_info.foreground_processes[]? | (.cmdline // "")] | join(" ")')"
check "status lists both" bash -c "out=\$(cd '$A' && PATH='$T/shim:'\$PATH HERDR_ENV=1 HERDR_PANE_ID='$impl_pane' XDG_STATE_HOME='$T/state' bash '$RP' status); grep -q '^api  *ready' <<<\"\$out\" && grep -q '^web  *ready' <<<\"\$out\""
eq "restart: the same pane" "$(rp restart api 2>&1)" "restarted api ($api_p)"
sleep 1
eq "and it runs again (label back to the app name)" "$(tk pane get "$api_p" | jq -r .result.pane.label)" "api"
check "it comes up again" rp wait api 'listening on' 30
o3=$(rp up web "$A/repo-a" 'echo "Local: again"; sleep 600' 2>&1)
eq "up of a running label: same pane, same tab (reuse)" "$o3" "pane $web_p tab $(rptab)"
check "with the new command" rp wait web 'Local: again' 30
rp up bad "$A" 'echo booting; exit 3' >/dev/null 2>&1
wb=$(rp wait bad never 20 2>&1); rcb=$?
eq "an app that ends: wait fails" "$rcb" "1"
check "fast, with its tail" grep -q 'ended before it was ready' <<<"$wb" || printf '%s\n' "$wb" | head -5
eq "and its pane says exited 3" "$(tk pane list --workspace "$WS" | jq -r '[.result.panes[] | .label // "" | select(startswith("bad"))] | join(",")')" "bad · exited 3"
eq "three apps, even split" "$(tk pane list --workspace "$WS" | jq --arg t "$(rptab)" '[.result.panes[] | select(.tab_id == $t)] | length')" "3"
check "park refuses while an app runs (it is not a plain shell)" bash -c "! '$TASK' park 100-alpha 2>/dev/null"
rp stop --all >/dev/null 2>&1
check "stop --all: the run tab is gone" test -z "$(rptab)"
check "and the apps with it" bash -c "! tk pane get '$api_p' >/dev/null 2>&1"
o4=$(rp up api "$A" 'echo "api listening"; sleep 600' 2>&1)
check "a new up brings the tab back" test -n "$(rptab)"
rp stop api >/dev/null 2>&1
check "stop <label> of the last app closes it" test -z "$(rptab)"

echo "WIP limit"
for w in w1 w2 w3 w4 w5; do "$TASK" new - "$w" --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1; done
W="$T/work/tasks"
"$TASK" open w1 --no-agent --no-focus >/dev/null 2>&1
"$TASK" open w2 --no-agent --no-focus >/dev/null 2>"$T/wip2.err"
check "3 open tasks: no warning" bash -c "! grep -q 'WIP limit' '$T/wip2.err'"
"$TASK" open w3 --no-agent --no-focus >/dev/null 2>"$T/wip.err"
check "the 4th open task warns" grep -q 'WIP limit 3' "$T/wip.err"
check "and suggests what to park" grep -q 'park one? task park' "$T/wip.err"
check "but never refuses" test -n "$(tabid w3)"

echo "park"
w1p=$(tabpane w1 implementer)
tk pane report-agent "$w1p" --source e2e --agent claude --state working >/dev/null 2>&1
check "refuses while an agent is working" bash -c "! '$TASK' park w1"
tk pane report-agent "$w1p" --source e2e --agent claude --state blocked >/dev/null 2>&1
check "refuses while an agent is blocked" bash -c "! '$TASK' park w1"
check "the refused task keeps its tab" test -n "$(tabid w1)"
check "close refuses it too" bash -c "! (printf 'y\n' | '$TASK' close w1)"
tk pane report-agent "$w1p" --source e2e --agent claude --state idle >/dev/null 2>&1
w2p=$(tabpane w2 implementer)
tk pane run "$w2p" "/bin/sleep 600" >/dev/null 2>&1 # external: nushell has a builtin sleep
sleep 1
check "refuses a pane running a process" bash -c "! '$TASK' park w2"
"$TASK" park w2 --force >/dev/null 2>&1
check "--force parks it" test -z "$(tabid w2)"
"$TASK" park w3 >/dev/null 2>&1
check "park closes the tab" test -z "$(tabid w3)"
check "keeps the worktree" test -e "$W/w3/repo-a/.git"
check "marks TASK.md" test -n "$(fm "$W/w3/TASK.md" parked)"
check "logs it" grep -q 'parked: manual' "$W/w3/TASK.md"
check "EPIC.md shows it parked" grep -q '`w3` active, parked' "$E/EPIC.md"
"$TASK" open w3 --no-agent --no-focus >/dev/null 2>&1
check "open brings it back" test -n "$(tabid w3)"
eq "and unparks it" "$(fm "$W/w3/TASK.md" parked)" ""
check "logged" grep -q 'brought back up' "$W/w3/TASK.md"

echo "close from inside the task (! task close . in its own agent)"
"$TASK" new - wy --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
"$TASK" close wy </dev/null >/dev/null 2>&1
eq "an explicit id without a terminal asks and cancels" "$(tst "$W/wy/TASK.md")" "active"
check "and keeps the worktree" test -e "$W/wy/repo-a/.git"
"$TASK" close wy --yes </dev/null >/dev/null 2>&1
eq "--yes closes without asking" "$(tst "$W/wy/TASK.md")" "closed"
# an older note (status: active, no stage:) whose state.json says discarded: the close writes stage: discarded (f4)
"$TASK" new - wq --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
perl -0pi -e 's/^stage: .*\n/status: active\n/m' "$W/wq/TASK.md"
mkdir -p "$W/wq/.task" && printf '{"stage": "discarded", "stage_log": [], "ready": null, "rounds": 0}\n' >"$W/wq/.task/state.json"
"$TASK" close wq --yes </dev/null >/dev/null 2>&1
eq "close of an older discarded note: stage discarded" "$(fm "$W/wq/TASK.md" stage)" "discarded"
check "close of an older discarded note: no status: left" bash -c "! grep -q '^status:' '$W/wq/TASK.md'"
eq "close of an older discarded note: closed" "$(tst "$W/wq/TASK.md")" "closed"
"$TASK" new - wc --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
"$TASK" open wc --no-agent --no-focus >/dev/null 2>&1
wcp=$(tabpane wc implementer)
tk pane report-agent "$wcp" --source e2e --agent claude --state working >/dev/null 2>&1
wco=$(tk pane split --pane "$wcp" --direction down --no-focus 2>/dev/null | jq -r '.result.pane.pane_id')
tk pane report-agent "$wco" --source e2e --agent claude --state working >/dev/null 2>&1
out=$(cd "$W/wc/repo-a" && HERDR_PANE_ID="$wcp" "$TASK" close . </dev/null 2>&1); rc=$?
check "another working agent of the task still refuses" test "$rc" -ne 0
check "naming the other pane, not the caller" bash -c "grep -q 'pane $wco' <<<\"\$1\" && ! grep -q 'pane $wcp' <<<\"\$1\"" _ "$out"
eq "and nothing closed" "$(tst "$W/wc/TASK.md")" "active"
tk pane report-agent "$wco" --source e2e --agent claude --state idle >/dev/null 2>&1
# run inside the working agent's own pane (its HERDR_PANE_ID): closing the tab ends that pane, the close still finishes
tk pane run "$wcp" "/usr/bin/env bash -c 'cd $W/wc/repo-a && $TASK close . >$T/close-self.log 2>&1'" >/dev/null 2>&1
for _ in $(seq 100); do [[ -z $(tabid wc) ]] && break; sleep 0.1; done
eq "close . from the caller's own pane: TASK.md closed" "$(tst "$W/wc/TASK.md")" "closed"
check "the worktree removed" test ! -e "$W/wc/repo-a"
check "the run reached its end" grep -q 'task closed: wc' "$T/close-self.log"
check "and the tab closed last" test -z "$(tabid wc)"

echo "park keeps the sessions"
tk agent wait t100-impl --until idle --timeout 60000 >/dev/null 2>&1
impl_sid=$(fm "$A/TASK.md" session_implementer)
"$TASK" park 100-alpha >/dev/null 2>"$T/park.err" || cat "$T/park.err"
check "the task tab and its bg tab are gone" test -z "$(tabid "100 · alpha")$(tabid "100 · alpha · bg")"
"$TASK" agent 100-alpha >/dev/null 2>"$T/unpark.err" || cat "$T/unpark.err"
eq "task agent resumes the same session" "$(sid_of t100-impl)" "$impl_sid"
check "with --resume" grep -q "resuming session $impl_sid" "$T/unpark.err"

echo "auto-park"
next_step "$W/w1/TASK.md" "Waiting for the API contract."
old "$W/w1/TASK.md" 9
old "$W/w3/TASK.md" 9 # no Next step: kept
"$TASK" open w4 --no-agent --no-focus >/dev/null 2>&1
fm_set_e2e() { perl -0pi -e "s/^$2: .*\$/$2: $3/m" "$1"; }
fm_set_e2e "$W/w4/TASK.md" stage done
"$TASK" open w5 --no-agent --no-focus >/dev/null 2>&1
next_step "$W/w5/TASK.md" "Long run."
tk pane report-agent "$(tabpane w5 implementer)" --source e2e --agent claude --state working >/dev/null 2>&1
old "$W/w5/TASK.md" 9
dry=$("$TASK" autopark 70-test-epic --dry-run 2>&1)
check "dry run: idle 9h with a Next step" grep -q 'would park w1 (idle 9h)' <<<"$dry"
check "dry run: done upstream" grep -q 'would park w4 (done upstream)' <<<"$dry"
check "dry run: no Next step, not parked" grep -q 'w3: idle 9h but TASK.md has no Next step' <<<"$dry"
check "dry run: a working agent is kept" grep -q 'w5 kept (idle 9h)' <<<"$dry"
check "dry run changes nothing" test -n "$(tabid w1)"
"$TASK" epic sync w1 >/dev/null 2>&1 # the trigger: epic sync (also epic open and the board)
check "epic sync parks the idle task" test -z "$(tabid w1)"
check "and the done one" test -z "$(tabid w4)"
check "with the reason in the log" grep -q 'parked: auto, idle 9h' "$W/w1/TASK.md"
check "keeps the one without a Next step" test -n "$(tabid w3)"
check "never the working agent" test -n "$(tabid w5)"
check "keeps the fresh task" test -n "$(tabid "100 · alpha")"

echo "board"
fm_set_e2e "$W/w3/TASK.md" upstream_state "Code Review" 2>/dev/null
grep -q '^upstream_state:' "$W/w3/TASK.md" || perl -0pi -e 's/^(stage: .*)$/$1\nupstream_state: Code Review/m' "$W/w3/TASK.md"
b=$("$TASK" board 70-test-epic --json 2>/dev/null)
eq "columns" "$(jq -r 'keys_unsorted | join(",")' <<<"$b")" "planned,in progress,review,test,done"
eq "in progress: Azure Active (100-alpha)" "$(jq -r '."in progress" | sort | join(",")' <<<"$b")" "100-alpha"
eq "review: upstream state (w3) and an open PR awaiting review (w5)" "$(jq -r '.review | sort | join(",")' <<<"$b")" "w3,w5"
check "status --pr: the PR awaiting review" grep -q 'repo-a #9 open awaiting review' <<<"$("$TASK" status 70-test-epic --pr 2>/dev/null)"
fm_set_e2e "$W/w5/TASK.md" upstream_state "Ready for QA" 2>/dev/null
grep -q '^upstream_state:' "$W/w5/TASK.md" || perl -0pi -e 's/^(stage: .*)$/$1\nupstream_state: Ready for QA/m' "$W/w5/TASK.md"
eq "test wins over review (QA upstream, PR still awaiting)" "$("$TASK" status 70-test-epic --all --json 2>/dev/null | jq -r '.[] | select(.id == "w5") | .column')" "test"
# role states by color: w5's implementer reports working (with its session) → green bold token
w5sid=$(uuidgen | tr '[:upper:]' '[:lower:]')
perl -0pi -e "s/^(stage: .*)\$/\$1\nsession_implementer: $w5sid/m" "$W/w5/TASK.md"
tk pane report-agent "$(tabpane w5 implementer)" --source herdr:claude --agent claude --state working --agent-session-id "$w5sid" >/dev/null 2>&1
GREEN=$'\033[1;38;2;152;195;121m'
check "board: a working role renders green bold" grep -qF "${GREEN}impl:working" <<<"$(BOARD_COLS=150 BOARD_LINES=30 "$TASK" board 70-test-epic --once 2>/dev/null)"
check "board (narrow): the same state as a green glyph" grep -qF "${GREEN}i●" <<<"$(BOARD_COLS=60 BOARD_LINES=30 "$TASK" board 70-test-epic --once 2>/dev/null)"
check "status: a working role renders green bold" grep -qF "${GREEN}impl:working" <<<"$("$TASK" status 70-test-epic 2>/dev/null)"
check "status: idle roles stay grey" grep -qF $'\033[38;2;107;107;107mimpl:idle' <<<"$("$TASK" status 70-test-epic 2>/dev/null)"
eq "done: closed upstream only (101-delta Closed, w4 done)" "$(jq -r '.done | sort | join(",")' <<<"$b")" "101-delta,w4"
eq "planned: no upstream state; parked does not move a card (w1, w2)" "$(jq -r '.planned | sort | join(",")' <<<"$b")" "w1,w2"
eq "a working agent does not move a card (w5 stays in test)" "$("$TASK" status 70-test-epic --all --json 2>/dev/null | jq -r '.[] | select(.id == "w5") | "\(.roles.implementer) \(.column)"')" "working test"
wide=$(BOARD_COLS=320 BOARD_LINES=30 "$TASK" board 70-test-epic --once 2>/dev/null)
check "parked is a dim tag on the card" grep -q 'parked' <<<"$wide"
check "the cycle tag is off by default" bash -c "! grep -q 'cycle not set' <<<\"\$1\"" _ "$wide"
check "c (BOARD_CYCLE_TAG=1): the cycle stage as a tag" grep -q 'cycle not set' <<<"$(BOARD_CYCLE_TAG=1 BOARD_COLS=320 BOARD_LINES=30 "$TASK" board 70-test-epic --once 2>/dev/null)"
frame=$(BOARD_COLS=150 BOARD_LINES=30 "$TASK" board 70-test-epic --once 2>/dev/null)
check "board frame: headers and WIP" bash -c "grep -q 'review (1)' <<<\"\$1\" && grep -q 'test (1)' <<<\"\$1\" && grep -q 'WIP 3/3' <<<\"\$1\"" _ "$frame"
# no flicker: a recorded live run (refresh every second for ~7s, one key) clears the screen once (on entering
# the alternate screen), writes a frame only when it changed, and gives the terminal back on q
(sleep 9; printf 'l'; sleep 2; printf q) | BOARD_TRACE="$T/board.trace" BOARD_COLS=120 BOARD_LINES=30 script -q "$T/board.tty" "$TASK" board 70-test-epic --interval 1 >/dev/null 2>&1
eq "live board: no clear-screen per refresh" "$(grep -ao $'\x1b\[2J' "$T/board.tty" | wc -l | tr -d ' ')" 1
reloads=$(grep -c reload "$T/board.trace") writes=$(grep -c write "$T/board.trace") # writes: first frame, the key, a minute turning
check "live board: frames written only when they change ($writes writes, $reloads refreshes)" test "$writes" -ge 2 -a "$writes" -lt "$reloads"
check "live board: every frame ends with clear-to-end-of-screen" bash -c "[[ \$(grep -ao $'\x1b\[J' '$T/board.tty' | wc -l) -ge 2 ]]"
# restored: after the last switch to the alternate screen / hidden cursor comes a switch back / a shown cursor (the bash
# board writes them last; baton's, through Bubble Tea, in its own order)
restored() { perl -0777 -ne 'exit !(rindex($_, "\e[?1049l") > rindex($_, "\e[?1049h") && rindex($_, "\e[?25h") > rindex($_, "\e[?25l"))' "$1"; }
check "live board: cursor and main screen restored on quit" restored "$T/board.tty"
# (SIGINT back to default first: a run started with & has it ignored, and bash cannot trap an ignored signal)
(sleep 3; printf '\003'; sleep 1) | BOARD_COLS=120 BOARD_LINES=30 perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' script -q "$T/board-int.tty" "$TASK" board 70-test-epic --interval 1 >/dev/null 2>&1
check "live board: restored on ctrl-c too" restored "$T/board-int.tty"
# resize: the board in the control tab redraws at the new width
# (herdr resizes a pane's terminal only while a client shows it: attach one, sized, to the control tab)
tk workspace focus "$WS" >/dev/null 2>&1; tk tab focus "$(tabid board)" >/dev/null 2>&1
(sleep 30) | env -u HERDR_ENV -u HERDR_SOCKET_PATH -u HERDR_PANE_ID script -q /dev/null bash -c "stty cols 180 rows 45; exec $H --session $SESSION" >/dev/null 2>&1 &
client=$!
sepw() { tk pane read "$BP" --source visible 2>/dev/null | grep -o '─' | wc -l | tr -d ' '; }
tk pane split --pane "$BP" --direction right --no-focus >/dev/null 2>&1 # (a neighbour: a pane alone in its tab cannot be resized)
sleep 3
w0=$(sepw)
tk pane resize --pane "$BP" --direction left --amount 0.15 >/dev/null 2>&1
for _ in $(seq 20); do w1=$(sepw); [[ $w1 != "$w0" ]] && break; sleep 0.5; done
check "live board: redraws at the new size on resize (separator $w0 → $w1)" test "$w1" != "$w0"
kill "$client" 2>/dev/null
check "live board: still a whole frame after the resize" grep -q 'WIP' <<<"$(tk pane read "$BP" --source visible 2>/dev/null)"
# restart with the current code: the board quits on q and comes back in the same pane, first auto-park deferred
"$TASK" board 70-test-epic --restart >/dev/null 2>"$T/restart-board.err" || cat "$T/restart-board.err"
check "board --restart: back in the same pane" grep -q "board restarted in $BP" "$T/restart-board.err"
for _ in $(seq 40); do tk pane process-info --pane "$BP" 2>/dev/null | grep -q -- '--defer-autopark' && break; sleep 0.25; done
check "board --restart: the new board runs (first auto-park deferred)" bash -c "'$H' --session '$SESSION' pane process-info --pane '$BP' | grep -q -- '--defer-autopark'"
for _ in $(seq 40); do tk pane read "$BP" --source visible 2>/dev/null | grep -q 'WIP' && break; sleep 0.5; done
check "board --restart: drawing again" grep -q 'WIP' <<<"$(tk pane read "$BP" --source visible 2>/dev/null)"
# keys in the live board: the selection follows its task across columns, so go back to the first column, then
# to column 3 (review), which holds only w3 now; p parks it
for k in h h h h h l l p; do tk pane send-keys "$BP" "$k" >/dev/null 2>&1; sleep 0.3; done
for _ in $(seq 60); do [[ -n $(fm "$W/w3/TASK.md" parked) ]] && break; sleep 0.5; done
check "board key p parks the selected task" test -n "$(fm "$W/w3/TASK.md" parked)"
[[ -n $(fm "$W/w3/TASK.md" parked) ]] || board_dump
tk pane send-keys "$BP" u >/dev/null 2>&1
for _ in $(seq 60); do [[ -n $(tabid w3) ]] && break; sleep 0.5; done
check "board key u brings it back up" test -n "$(tabid w3)"

echo "layout without workspace groups"
"$TASK" park w3 >/dev/null 2>&1
HERDR_GROUPS=0 TASK_LAYOUT=workspaces "$TASK" open w3 --no-agent --no-focus >/dev/null 2>&1 # a herdr without --group
check "TASK_LAYOUT=workspaces falls back to a tab" test -n "$(tabid w3)"
check "and creates no workspace" test -z "$(tk workspace list | jq -r '.result.workspaces[] | select(.label == "w3") | .workspace_id')"
rl=$("$TASK" epic relayout 70-test-epic 2>&1)
check "relayout: dry run by default" grep -q 'Dry run' <<<"$rl"
check "relayout: plans to keep the working agent" grep -q '^keep  *w5' <<<"$rl"
check "relayout: open tasks stay in the tab layout" grep -q '^stay  *100-alpha' <<<"$rl"

for s in e2e herdr:claude; do tk pane report-agent "$(tabpane w5 implementer)" --source "$s" --agent claude --state idle >/dev/null 2>&1; done

echo "task cycle: stage, ready, map"
"$TASK" new - cyc --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
C="$W/cyc"
eq "no stage before the first one" "$("$TASK" stage cyc --json 2>/dev/null | jq -r '.stage')" "null"
"$TASK" stage cyc build >/dev/null 2>&1
pl() { sed 's/\x1b\[[0-9;]*m//g'; }
r=$(cd "$C/repo-a" && "$TASK" ready . build --note "plan: x" --json 2>/dev/null)
eq "gate 1: ready . build from inside the task asks for the plan approval" "$(jq -r '"\(.stage) \(.ready.kind) \(.plan_approved)"' <<<"$r")" "build plan false"
check "the panel asks to approve the plan" grep -q 'approve plan: plan: x' <<<"$(BOARD_COLS=100 "$TASK" cycle cyc 2>/dev/null | pl)"
"$TASK" cycle cyc --key y >/dev/null 2>&1
eq "y approves it" "$("$TASK" stage cyc --json 2>/dev/null | jq -r '"\(.plan_approved) \(.ready)"')" "true null"
check "the approval goes to the TASK.md Log" grep -q 'plan approved by the user' "$C/TASK.md"
r=$("$TASK" ready cyc check --json 2>/dev/null)
eq "after it, ready . check starts the check by itself (by: agent)" "$(jq -r '"\(.stage) \(.check_phase) \(.stage_log[-1].by)"' <<<"$r")" "check review agent"
"$TASK" review-finding cyc add blocking a.go:3 "nil deref" >/dev/null 2>&1
eq "review-finding add: recorded open, with file and line" "$("$TASK" review-finding cyc list --json 2>/dev/null | jq -r '.[0] | "\(.id) \(.severity) \(.status) \(.file) \(.line)"')" "f1 blocking open a.go 3"
"$TASK" review-finding cyc add minor repo-a/x.go:1 "sha of its repo" >/dev/null 2>&1
eq "a finding records the sha of its own repository (f3)" "$("$TASK" review-finding cyc list --json 2>/dev/null | jq -r '.[-1].sha')" "$(git -C "$C/repo-a" rev-parse --short HEAD)"
"$TASK" review-finding cyc set f2 accepted >/dev/null 2>&1
r=$("$TASK" ready cyc check --note "review done" --json 2>/dev/null)
eq "an open blocking finding: back to build by itself, round 1, the plan still approved" "$(jq -r '"\(.stage) \(.rounds) \(.plan_approved)"' <<<"$r")" "build 1 true"
check "stage changes go to the TASK.md Log" grep -q 'stage: check → build' "$C/TASK.md"
"$TASK" review-finding cyc set f1 fixed >/dev/null 2>&1
eq "the fixed round: ready . check starts the check by itself (no new approval)" "$("$TASK" ready cyc check --json 2>/dev/null | jq -r '"\(.stage) \(.check_phase)"')" "check review"
TASK_PREFLIGHT_FAIL="VPN off (FortiClient)" "$TASK" ready cyc check --note "review done" >/dev/null 2>&1
eq "no blocking finding: the tester's turn, after the preflight (blocked: env)" "$("$TASK" stage cyc --json 2>/dev/null | jq -r '"\(.check_phase) \(.env_blocked | join(","))"')" "test VPN off (FortiClient)"
check "the panel shows blocked: env" grep -q 'blocked: env VPN off' <<<"$(BOARD_COLS=120 "$TASK" cycle cyc 2>/dev/null | pl)"
TASK_PREFLIGHT=off "$TASK" preflight cyc >/dev/null 2>&1
eq "task preflight clears it (the tester starts)" "$("$TASK" stage cyc --json 2>/dev/null | jq -r '.env_blocked | length')" "0"
# acceptance criteria (.task/acceptance.json): the implementer adds them, the tester flips them
"$TASK" accept cyc add "login works" --step "open /login" --step "sign in" >/dev/null 2>&1
(cd "$C/repo-a" && "$TASK" accept . add "logout works" >/dev/null 2>&1)
eq "accept add: ids a1 a2, passes false, steps kept (also from inside the task)" "$(jq -c '[.[] | [.id, .passes, (.steps | length)]]' "$C/.task/acceptance.json")" '[["a1",false,2],["a2",false,0]]'
"$TASK" accept cyc pass a1 --note "ok on dev" >/dev/null 2>&1
eq "accept pass: passes true, with the note" "$(jq -r '.[0] | "\(.passes) \(.note)"' "$C/.task/acceptance.json")" "true ok on dev"
"$TASK" accept cyc fail a2 --note "500 on logout" >/dev/null 2>&1
check "accept list: each criterion and N/M passing" bash -c "grep -q '^a2  ✗ fail  logout works' <<<\"\$1\" && grep -q '^1/2 passing' <<<\"\$1\"" _ "$("$TASK" accept cyc list 2>/dev/null)"
check "an unknown criterion is refused" bash -c "! '$TASK' accept cyc pass a9 2>/dev/null"
eq "status --json: accept N/M" "$("$TASK" status 70-test-epic --json 2>/dev/null | jq -r '.[] | select(.id == "cyc") | .accept')" "1/2"
check "status text: acceptance 1/2 passing" grep -q 'cyc .*acceptance 1/2 passing' <<<"$("$TASK" status 70-test-epic 2>/dev/null | pl)"
check "the cycle panel: acceptance 1/2 passing" grep -q 'acceptance: 1/2 passing' <<<"$(BOARD_COLS=120 "$TASK" cycle cyc 2>/dev/null | pl)"
check "the hub row: 1/2 passing" grep -q 'cyc .*1/2 passing' <<<"$("$TASK" hub --lines 2>/dev/null | pl)"
r=$("$TASK" ready cyc ship --note "all pass" --json 2>/dev/null)
eq "gate 2: ship waits for the user" "$(jq -r '"\(.stage) \(.ready.next)"' <<<"$r")" "check ship"
check "the panel asks: ship?" grep -q 'ship? check all clear: all pass' <<<"$(BOARD_COLS=120 "$TASK" cycle cyc 2>/dev/null | pl)"
check "the ship gate warns: not every criterion passes" grep -q 'acceptance only 1/2 passing' <<<"$(BOARD_COLS=120 "$TASK" cycle cyc 2>/dev/null | pl)"
eq "the hub's needs-you tag says so too" "$("$TASK" status 70-test-epic --json 2>/dev/null | jq -r '.[] | select(.id == "cyc") | .needs')" "ship? (acceptance 1/2)"
"$TASK" accept cyc pass a2 --note "fixed" >/dev/null 2>&1
check "all pass: no warning" bash -c "! grep -q 'acceptance only' <<<\"\$1\"" _ "$(BOARD_COLS=120 "$TASK" cycle cyc 2>/dev/null | pl)"
"$TASK" cycle cyc --key y >/dev/null 2>&1
eq "y ships" "$("$TASK" stage cyc --json 2>/dev/null | jq -r .stage)" "ship"
r=$("$TASK" ready cyc build --note "PR round: rename" --json 2>/dev/null)
eq "a colleague's PR round: back to build by itself, round 2, the plan to approve again" "$(jq -r '"\(.stage) \(.rounds) \(.plan_approved)"' <<<"$r")" "build 2 false"
check "an unknown stage is refused" bash -c "! '$TASK' stage cyc shipping 2>/dev/null"
check "an unusual step (build → ship) warns but is not refused" bash -c "'$TASK' stage cyc ship 2>&1 </dev/null | grep -q 'not a usual step'"
eq "and it moved" "$("$TASK" stage cyc --json 2>/dev/null | jq -r .stage)" "ship"
check "the panel's g then b jumps to build directly (no second press)" bash -c "'$TASK' cycle cyc --key gb >/dev/null 2>&1; [[ \$('$TASK' stage cyc --json | jq -r .stage) == build ]]"
eq "old stage names still read (plan → build)" "$("$TASK" stage cyc plan --json 2>/dev/null | jq -r .stage)" "build"
eq "cycle --json: the label shows stage and round" "$("$TASK" cycle cyc --json 2>/dev/null | jq -r .label)" "cyc · build r3"
check "status shows the stage (text)" grep -q 'cyc  .*cycle build r3' <<<"$("$TASK" status 70-test-epic 2>/dev/null | pl)"
eq "status shows the stage (--json)" "$("$TASK" status 70-test-epic --json 2>/dev/null | jq -r '.[] | select(.id == "cyc") | "\(.stage) \(.rounds)"')" "build 3"
"$TASK" ready cyc ship --note "same proposal" >/dev/null 2>&1; "$TASK" ready cyc ship --note "same proposal" >/dev/null 2>&1
eq "ready: one Log line per proposal" "$(grep -c 'ready: same proposal' "$C/TASK.md")" "1"
# the lock: 12 writers at once lose nothing (macOS has no flock(1): perl's flock(2) on bash's fd)
pids=() # (a bare wait would also wait for the tk server this script started)
for i in $(seq 12); do "$TASK" map cyc add-node p$i service "par $i" >/dev/null 2>&1 & pids+=($!); done
for i in $(seq 12); do "$TASK" ready cyc ship --note "n$i" >/dev/null 2>&1 & pids+=($!); done
for i in $(seq 12); do "$TASK" accept cyc add "par $i" >/dev/null 2>&1 & pids+=($!); done
wait "${pids[@]}"
eq "12 parallel accept add: 14 criteria, 14 distinct ids" "$(jq -r '[length, (map(.id) | unique | length)] | join(" ")' "$C/.task/acceptance.json")" "14 14"
eq "12 parallel add-node: 12 nodes" "$(jq '.nodes | length' "$C/.task/map.json")" "12"
check "parallel ready: state.json still valid" jq -e '.ready.next == "ship"' "$C/.task/state.json"
rm -f "$C/.task/map.json"
add() { "$TASK" map cyc add-node "$@" >/dev/null 2>&1; }
add db data "ultima mov" --summary "última movimentação"; add job service "job inativas"; add calc service "calculo tarifa"
add cob service cobranca; add swap external "Swap BaaS" --link https://example.invalid; add notif service notificacao
add t2e test "teste e2e"
for e in "job db" "calc job" "cob calc" "cob swap" "notif cob" "t2e notif"; do "$TASK" map cyc add-edge $e >/dev/null 2>&1; done
check "an edge that closes a cycle is refused" bash -c "! '$TASK' map cyc add-edge db t2e 2>/dev/null"
check "a node that does not exist is refused" bash -c "! '$TASK' map cyc set nope done 2>/dev/null"
"$TASK" map cyc set db done >/dev/null 2>&1; "$TASK" map cyc set swap failed >/dev/null 2>&1
eq "order: dependencies first (nodes without dependencies, then the next layer)" "$("$TASK" map cyc order 2>/dev/null | head -3 | awk '{print $2}' | paste -sd, -)" "db,swap,job"
eq "a failed node blocks what depends on it (and so on)" "$("$TASK" map cyc show 2>/dev/null | jq -r '[.nodes[] | select(.shown == "blocked") | .id] | join(",")')" "cob,notif,t2e"
rend=$("$TASK" map cyc render --cols 120 --no-color 2>/dev/null)
check "render: a left-to-right chart (graph-easy)" bash -c "grep -q '┌' <<<\"\$1\" && grep -q '⊘ cobranca' <<<\"\$1\" && grep -q '✗ Swap BaaS' <<<\"\$1\"" _ "$rend"
check "render: failed in red bold" grep -qF $'\033[1;38;2;244;71;71m✗ Swap BaaS' <<<"$("$TASK" map cyc render --cols 120 2>/dev/null)"
check "render: a pane too small for the chart → the work order" grep -q 'small pane: work order' <<<"$("$TASK" map cyc render --cols 30 --no-color 2>/dev/null)"
check "render: a short pane → the work order too" grep -q 'small pane: work order' <<<"$("$TASK" map cyc render --cols 200 --lines 8 --no-color 2>/dev/null)"
mm=$("$TASK" map cyc mermaid 2>/dev/null)
check "mermaid for the PR" bash -c "grep -q '^flowchart LR' <<<\"\$1\" && grep -q 'swap\[\"✗ Swap BaaS\"\]:::failed' <<<\"\$1\" && grep -q 'click swap' <<<\"\$1\"" _ "$mm"
check "map set goes to the TASK.md Log" grep -q 'map: swap → failed' "$C/TASK.md"
# panels are English: Portuguese values written before still read, and --lang-en rewrites them
jq '.nodes[0].status = "feito"' "$C/.task/map.json" >"$T/m.json" && mv "$T/m.json" "$C/.task/map.json"
# (an older note: no stage: in its front matter, so the stage is state.json's, as written before ADR 0008)
perl -0pi -e 's/^stage: .*\n/status: active\n/m' "$C/TASK.md"
jq '.stage = "pausada"' "$C/.task/state.json" >"$T/s.json" && mv "$T/s.json" "$C/.task/state.json"
eq "an old map status reads in English" "$("$TASK" map cyc show 2>/dev/null | jq -r '.nodes[0].status')" "done"
eq "an old exit reads in English" "$("$TASK" stage cyc --json 2>/dev/null | jq -r .stage)" "paused"
le=$("$TASK" migrate-stage --lang-en 2>&1)
check "lang-en dry run lists both files" bash -c "grep -q 'state  cyc' <<<\"\$1\" && grep -q 'map    cyc' <<<\"\$1\"" _ "$le"
check "and writes nothing" grep -q '"feito"' "$C/.task/map.json"
"$TASK" migrate-stage --lang-en --apply >/dev/null 2>&1
check "lang-en --apply rewrites them in English" bash -c "! grep -qE 'feito|pausada' '$C/.task/map.json' '$C/.task/state.json'"
eq "lang-en --apply: the stage goes to the front matter" "$(fm "$C/TASK.md" stage)" "paused"
check "and the status: line goes" bash -c "! grep -q '^status:' '$C/TASK.md'"
le=$("$TASK" migrate-stage --lang-en 2>&1)
check "lang-en again: no state left to rewrite (a state.json without stage is not a change)" bash -c "! grep -q '^state ' <<<\"\$1\"" _ "$le"
check "a Portuguese status is still accepted on input" "$TASK" map cyc set db feito
"$TASK" stage cyc build --yes >/dev/null 2>&1 # back to build for the panel checks
# the stage is never derived from upstream: w5 has "Ready for QA" upstream and an open PR, and still no stage
mg=$("$TASK" migrate-stage 70-test-epic 2>/dev/null)
check "migrate-stage: no inference from upstream (w5 Ready for QA, PR open → stage not set)" grep -Eq 'w5 +stage not set' <<<"$mg"
check "migrate-stage: the dry run writes nothing" test ! -e "$W/w5/.task/state.json"
check "migrate-stage: tasks with a stage are left alone" bash -c "! grep -q ' cyc ' <<<\"\$1\"" _ "$mg"
"$TASK" migrate-stage 70-test-epic --apply >/dev/null 2>&1
eq "migrate-stage --apply: an empty state, stage not set" "$(jq -r '.stage' "$W/w5/.task/state.json" 2>/dev/null)" "null"
eq "a task without a stage: label says so" "$("$TASK" cycle w5 --json 2>/dev/null | jq -r .label)" "w5 · stage not set"
check "cycle panel: stage not set + the hint" bash -c "BOARD_COLS=80 '$TASK' cycle w5 2>/dev/null | grep -q 'stage not set.*task stage w5 <stage>'"
# stages an older migrate-stage inferred from upstream (log only by: migrate) are unset, with a Log line
perl -0pi -e 's/^stage: .*\n/status: active\n/m' "$W/w5/TASK.md" # an older note: its stage is state.json's
jq -n '{stage: "test", stage_log: [{stage: "test", from: null, at: "x", ts: 1, by: "migrate"}], ready: null, rounds: 0}' >"$W/w5/.task/state.json" # (an old 6-stage value: reads as check)
ui=$("$TASK" migrate-stage --unset-inferred 2>&1)
check "unset-inferred: dry run lists it" grep -Eq 'w5 +check → stage not set' <<<"$ui"
check "and leaves stages the user set" bash -c "! grep -q 'cyc' <<<\"\$1\"" _ "$ui"
eq "unset-inferred: the dry run writes nothing" "$(jq -r .stage "$W/w5/.task/state.json")" "test"
eq "migrate-stage --to-3 dry run lists the old value" "$("$TASK" migrate-stage --to-3 2>&1 | grep -c 'state  w5')" "1"
"$TASK" migrate-stage --unset-inferred --apply >/dev/null 2>&1
eq "unset-inferred --apply: stage unset, file kept" "$(jq -r '"\(.stage) \(.stage_log[-1].by)"' "$W/w5/.task/state.json")" "null controller"
check "with the reason in the TASK.md Log" grep -q 'stage unset by controller: inferred from upstream (was check)' "$W/w5/TASK.md"
eq "unset-inferred: the note now says stage: (empty)" "$(grep -c '^stage: ""$' "$W/w5/TASK.md")" "1"
echo "proportional check: the plan says check yes|no"
"$TASK" new - chk --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
K="$W/chk"
"$TASK" stage chk build >/dev/null 2>&1
r=$("$TASK" ready chk build --note "plan: rename a flag" --check "no: one local rename" --json 2>/dev/null)
eq "ready . build --check: the proposal carries the decision and why" "$(jq -r '"\(.ready.check) \(.ready.check_why)"' <<<"$r")" "no one local rename"
check "the panel shows it at the gate (k flips it)" grep -q 'check: no — one local rename  (k flips it)' <<<"$(BOARD_COLS=120 "$TASK" cycle chk 2>/dev/null | pl)"
eq "the hub's tag: approve plan (check no)" "$("$TASK" status 70-test-epic --json 2>/dev/null | jq -r '.[] | select(.id == "chk") | .needs')" "approve plan (check no)"
check "--check takes only yes or no" bash -c "! '$TASK' ready chk build --check maybe 2>/dev/null"
"$TASK" cycle chk --key k >/dev/null 2>&1
eq "k flips it at the gate" "$(jq -r .ready.check "$K/.task/state.json")" "yes"
"$TASK" cycle chk --key k >/dev/null 2>&1
"$TASK" cycle chk --key y >/dev/null 2>&1
eq "y stores it with the approval" "$(jq -r '"\(.plan_approved) \(.check) \(.check_why)"' "$K/.task/state.json")" "true no set by the user"
check "the panel shows check: no in build" grep -q 'plan approved · check: no' <<<"$(BOARD_COLS=120 "$TASK" cycle chk 2>/dev/null | pl)"
pids=() # the file does not exist yet: the first write happens under the lock too
for i in $(seq 8); do "$TASK" accept chk add "race $i" >/dev/null 2>&1 & pids+=($!); done
wait "${pids[@]}"
eq "8 parallel accept add on a task with no file yet: none lost" "$(jq -r '[length, (map(.id) | unique | length)] | join(" ")' "$K/.task/acceptance.json")" "8 8"
"$TASK" accept chk add "flag renamed" >/dev/null 2>&1
r=$("$TASK" ready chk check --json 2>/dev/null)
eq "check no: ready . check goes straight to ship (by: agent)" "$(jq -r '"\(.stage) \(.stage_log[-1].from) \(.stage_log[-1].by)"' <<<"$r")" "ship build agent"
check "logged as a skipped check" grep -q 'check skipped (plan: check no) → straight to ship' "$K/TASK.md"
check "entering ship with acceptance not all passing: a Log warning" grep -q 'ship with acceptance 0/9 passing' "$K/TASK.md"
"$TASK" stage chk --check yes >/dev/null 2>&1
eq "task stage --check overrides it later" "$(jq -r .check "$K/.task/state.json")" "yes"
"$TASK" ready chk build --note "PR round: x" >/dev/null 2>&1
"$TASK" approve chk --check no >/dev/null 2>&1
eq "task approve --check sets it at the gate" "$(jq -r '"\(.check) \(.check_why)"' "$K/.task/state.json")" "no set by the user"
check "build → ship with check no is a usual step (no warning)" bash -c "! '$TASK' stage chk ship 2>&1 </dev/null | grep -q 'not a usual step'"
echo "task control tab (TASK_CYCLE=1): implementer + cycle + map panels"
TASK_CYCLE=1 "$TASK" open cyc --no-agent --no-focus >/dev/null 2>&1
ct=$(tabid cyc)
eq "panes: implementer, cycle, map" "$(tk pane list --workspace "$WS" | jq -r --arg t "$ct" '[.result.panes[] | select(.tab_id == $t) | .label] | sort | join(",")')" "cycle,implementer,map"
cp=$(tabpane cyc cycle) mp=$(tabpane cyc map)
sleep 3
check "cycle panel: the stage strip" grep -q '▶ build' <<<"$(tk pane read "$cp" --source visible 2>/dev/null)"
check "cycle panel: what waits on the user (failed node)" grep -q 'failed: Swap BaaS' <<<"$(tk pane read "$cp" --source visible 2>/dev/null)"
check "map panel: the chart" grep -q 'Swap BaaS' <<<"$(tk pane read "$mp" --source visible 2>/dev/null)"
"$TASK" map cyc set swap done >/dev/null 2>&1
"$TASK" ready cyc build --note "plan: map ready" >/dev/null 2>&1
sleep 3
check "map panel redraws when the map changes" grep -q '● Swap BaaS' <<<"$(tk pane read "$mp" --source visible 2>/dev/null)"
check "cycle panel shows the ready signal" grep -q 'approve plan: plan: map ready' <<<"$(tk pane read "$cp" --source visible 2>/dev/null)"
"$TASK" stage cyc paused --yes >/dev/null 2>&1 # exit paused → park (its own panels do not count as running processes)
check "paused parks the task: the tab and its panels close" test -z "$(tabid cyc)"
eq "and the label says paused" "$("$TASK" cycle cyc --json 2>/dev/null | jq -r .label)" "cyc · paused"
check "done only from pr: plan → done warns" bash -c "'$TASK' stage w2 plan >/dev/null 2>&1; '$TASK' stage w2 done 2>&1 </dev/null | grep -q 'not a usual step'"
check "done offers task close" bash -c "'$TASK' stage w2 pr >/dev/null 2>&1; '$TASK' stage w2 done 2>&1 </dev/null | grep -q 'task close w2'"
echo "task panels: a live task gets them without closing anything"
"$TASK" open w2 --no-agent --no-focus >/dev/null 2>&1
"$TASK" map w2 add-node a service "a piece" >/dev/null 2>&1 # (the map is optional: w2 has one, so it gets its pane)
"$TASK" panels w2 >/dev/null 2>&1
eq "task panels: implementer + cycle + map in the same tab" "$(tk pane list --workspace "$WS" | jq -r --arg t "$(tabid w2)" '[.result.panes[] | select(.tab_id == $t) | .label] | sort | join(",")')" "cycle,implementer,map"
check "a second call adds nothing" grep -q 'already has its panels' <<<"$("$TASK" panels w2 2>&1)"
# the layout: the implementer at full height on the left, the cycle panel over the map on the right (rows only:
# herdr reports a pane's height, so "stacked" = implementer ≈ cycle + map, and both shorter than the implementer)
prows() { tk pane get "$1" 2>/dev/null | jq -r '.result.pane.scroll.viewport_rows // 0'; }
stacked() {
    local i c m
    i=$(prows "$(tabpane "$1" implementer)") c=$(prows "$(tabpane "$1" cycle)") m=$(prows "$(tabpane "$1" map)")
    ((c > 0 && m > 0 && c < i && m < i && i - c - m <= 2 && i - c - m >= -2)) && ((c <= m))
}
# (herdr sizes a pane's terminal only while a client shows it: focus w2's tab and attach one)
tk tab focus "$(tabid w2)" >/dev/null 2>&1
(sleep 40) | env -u HERDR_ENV -u HERDR_SOCKET_PATH -u HERDR_PANE_ID script -q /dev/null bash -c "stty cols 180 rows 45; exec $H --session $SESSION" >/dev/null 2>&1 &
lclient=$!
sleep 4
geo() { printf 'implementer %s, cycle %s, map %s rows' "$(prows "$(tabpane w2 implementer)")" "$(prows "$(tabpane w2 cycle)")" "$(prows "$(tabpane w2 map)")"; }
if stacked w2; then ok "the map under the cycle panel, the implementer at full height ($(geo))"; else bad "the map under the cycle panel, the implementer at full height" "$(geo)"; fi
# an older tab (the map full width under the implementer) is rearranged without touching the implementer or the cycle panel
cp0=$(tabpane w2 cycle) ip0=$(tabpane w2 implementer)
tk pane close "$(tabpane w2 map)" >/dev/null 2>&1
op=$(tk pane split --pane "$ip0" --direction down --no-focus 2>/dev/null | jq -r '.result.pane.pane_id')
tk pane rename "$op" map >/dev/null 2>&1
if stacked w2; then bad "(an old-layout tab is not stacked)"; else ok "(an old-layout tab is not stacked)"; fi
sleep 2
"$TASK" panels w2 --rearrange >/dev/null 2>&1
sleep 3
if stacked w2; then ok "panels --rearrange: the map under the cycle panel ($(geo))"; else bad "panels --rearrange: the map under the cycle panel" "$(geo)"; fi
check "and the cycle panel and the implementer are the same panes" test "$(tabpane w2 cycle)" == "$cp0" -a "$(tabpane w2 implementer)" == "$ip0"
kill "$lclient" 2>/dev/null; pkill -f "script -q /dev/null bash -c stty cols 180 rows 45" 2>/dev/null || true
tk pane report-agent "$(tabpane w5 implementer)" --source e2e --agent claude --state working >/dev/null 2>&1
check "task panels refuses a working implementer" bash -c "! '$TASK' panels w5 2>/dev/null"
check "and touches nothing there" test -z "$(tabpane w5 cycle)"
tk pane report-agent "$(tabpane w5 implementer)" --source e2e --agent claude --state idle >/dev/null 2>&1

echo "P2: Stop hook, hooks, roles per stage, panel keys"
"$TASK" new - gat --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
"$TASK" stage gat build >/dev/null 2>&1
check "the map is optional: leaving build without one does not warn" bash -c "! '$TASK' stage gat check 2>&1 </dev/null | grep -q 'map'"
"$TASK" stage gat build --yes >/dev/null 2>&1
G="$W/gat"
check "new task folders get the Stop hook" jq -e '.hooks.Stop[0].hooks[0].command | test("stop-reminder.sh")' "$G/.claude/settings.json"
sh() { jq -nc --arg c "$1" --argjson a "${2:-false}" '{cwd: $c, stop_hook_active: $a}' | env -u TASK_STOP_HOOK bash "$DOT/task/hooks/stop-reminder.sh"; }
eq "Stop hook: the first stop in a stage gets the reminder" "$(sh "$G/repo-a" | jq -r .decision)" "block"
check "Stop hook: once per stage (no second reminder)" test -z "$(sh "$G/repo-a")"
"$TASK" stage gat check >/dev/null 2>&1
check "Stop hook: a new stage reminds again" grep -q 'stage check' <<<"$(sh "$G")"
"$TASK" stage gat build >/dev/null 2>&1
check "Stop hook: never while a Stop hook is active (no loop)" test -z "$(sh "$G" true)"
check "Stop hook: nothing outside task folders" test -z "$(sh "$T")"
echo '{}' >"$G/.claude/settings.json"
check "task hooks: dry run lists a folder with old hooks" grep -q 'gat' <<<"$("$TASK" hooks 2>&1)"
"$TASK" hooks --apply >/dev/null 2>&1
check "task hooks --apply writes the Stop hook back" jq -e '.hooks.Stop' "$G/.claude/settings.json"
echo "old text" >"$G/CLAUDE.md"
check "task hooks: dry run lists an old CLAUDE.md" grep -q 'claude .*gat/CLAUDE.md' <<<"$("$TASK" hooks 2>&1)"
"$TASK" hooks --apply >/dev/null 2>&1
check "task hooks --apply rewrites it from the template (the language rule lives in the global CLAUDE.md only)" bash -c "grep -qx '@TASK.md' '$G/CLAUDE.md' && ! grep -qi 'language' '$G/CLAUDE.md'"
check "the Stop hook says: Next step in English, the user in their language" grep -q 'talk to the user in their own language' <<<"$(sh "$G/repo-a")"
# roles per stage (real agents, Haiku): check → a fresh reviewer in its own tab, then the tester (reviewer parked);
# a failed test → back to build (both parked), the implementer briefed
"$TASK" new - rol --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
RL="$W/rol/TASK.md"
TASK_CYCLE_ROLES=1 "$TASK" stage rol build >/dev/null 2>&1
check "stage build: the implementer is born and briefed (the plan first)" grep -q 'cycle: build → implementer (trol-impl) briefed' "$RL"
tk agent wait trol-impl --until idle --timeout 120000 >/dev/null 2>&1
TASK_CYCLE_ROLES=1 "$TASK" stage rol check >/dev/null 2>&1
check "stage check: a fresh reviewer is born and briefed" grep -q 'cycle: check → reviewer (trol-rev) briefed' "$RL"
rev1=$(fm "$RL" session_reviewer)
for _ in $(seq 30); do grep -qs 'code-review-and-quality' $(find "$HOME"/.claude*/projects -name "$rev1.jsonl" 2>/dev/null) && break; sleep 1; done
check "the reviewer's briefing names its skill" bash -c "grep -qs 'code-review-and-quality' \$(find \"\$HOME\"/.claude*/projects -name '$rev1.jsonl' 2>/dev/null)"
check "the implementer's pane stays (it anchors the tab)" test -n "$(tabpane rol implementer)"
rtab=$(tabid "rol · review")
check "the reviewer has its own tab (rol · review), not a split" test -n "$rtab"
eq "holding only the reviewer's pane" "$(tk pane list --workspace "$WS" | jq -r --arg t "$rtab" '[.result.panes[] | select(.tab_id == $t) | .label] | join(",")')" "reviewer"
check "the task tab has no reviewer pane" test -z "$(tabpane rol reviewer)"
check "a user-confirmed stage brings the reviewer's tab to the front" bash -c "tk() { '$H' --session '$SESSION' \"\$@\"; }; tk tab get '$rtab' | jq -e '.result.tab.focused' >/dev/null"
tk agent wait trol-rev --until idle --timeout 120000 >/dev/null 2>&1
TASK_CYCLE_ROLES=1 TASK_PREFLIGHT=off "$TASK" ready rol check --note "review done" >/dev/null 2>&1
check "review done, no blocking finding: the tester is born" grep -q 'cycle: test → tester (trol-test) briefed' "$RL"
check "and the idle reviewer is parked (pane closed, session kept)" bash -c "grep -q 'cycle: reviewer parked' '$RL' && [[ -n \$(awk -F': ' '/^session_reviewer:/{print \$2}' '$RL') ]]"
check "the tester has its own tab (rol · test)" test -n "$(tabid "rol · test")"
for _ in 1 2; do tk agent wait trol-test --until idle --timeout 120000 >/dev/null 2>&1; sleep 4; done # (the Stop hook wakes it once)
TASK_CYCLE_ROLES=1 "$TASK" ready rol build --note "repro: x" >/dev/null 2>&1
eq "a failed test: back to build by itself, round 1" "$("$TASK" stage rol --json 2>/dev/null | jq -r '"\(.stage) \(.rounds)"')" "build 1"
check "the tester's tab (rol · test) closed with the tester parked" test -z "$(tabid "rol · test")"
TASK_CYCLE_ROLES=1 "$TASK" stage rol check >/dev/null 2>&1
check "a new check gets a fresh reviewer (old session kept as previous)" bash -c "[[ '$rev1' != \"\$(awk -F': ' '/^session_reviewer:/{print \$2}' '$RL')\" ]] && grep -q '^previous_reviewer: $rev1' '$RL'"
# a later round while the review tab is still there: the same tab, a fresh session inside it, still one pane
tk agent wait trol-rev --until idle --timeout 120000 >/dev/null 2>&1
rev2=$(fm "$RL" session_reviewer)
TASK_CYCLE_ROLES=1 "$TASK" stage rol build --yes >/dev/null 2>&1
"$TASK" agent rol reviewer >/dev/null 2>&1 # the review tab back (its last session), as `task agent` does
rtab3=$(tabid "rol · review")
tk agent wait trol-rev --until idle --timeout 120000 >/dev/null 2>&1
TASK_CYCLE_ROLES=1 "$TASK" stage rol check >/dev/null 2>&1
eq "next round: the review tab is reused" "$(tabid "rol · review")" "$rtab3"
check "with a fresh reviewer session inside it" bash -c "[[ \"\$(awk -F': ' '/^session_reviewer:/{print \$2}' '$RL')\" != '$rev2' ]]"
eq "and still only the reviewer's pane" "$(tk pane list --workspace "$WS" | jq -r --arg t "$rtab3" '[.result.panes[] | select(.tab_id == $t) | .label] | join(",")')" "reviewer"
# a reviewer that ran /clear (a session the notes do not know) still makes way for a fresh one at the next check
tk agent wait trol-rev --until idle --timeout 120000 >/dev/null 2>&1
rev3=$(fm "$RL" session_reviewer)
tk agent prompt trol-rev "/clear" >/dev/null 2>&1
for _ in $(seq 40); do [[ $(tk agent get trol-rev 2>/dev/null | jq -r '.result.agent.agent_session.value // empty') != "$rev3" ]] && break; sleep 0.25; done
cleared=$(sid_of trol-rev)
TASK_CYCLE_ROLES=1 "$TASK" stage rol build --yes >/dev/null 2>&1
TASK_CYCLE_ROLES=1 "$TASK" stage rol check >/dev/null 2>&1
check "after /clear: a fresh reviewer, not the cleared one" bash -c "s=\$(awk -F': ' '/^session_reviewer:/{print \$2}' '$RL'); [[ -n \$s && \$s != '$rev3' && \$s != '$cleared' ]] && grep -q '^previous_reviewer: $rev3,$cleared' '$RL'"
eq "and the review tab holds only the fresh reviewer" "$(tk pane list --workspace "$WS" | jq -r --arg t "$(tabid "rol · review")" '[.result.panes[] | select(.tab_id == $t) | .label] | join(",")')" "reviewer"
# panel keys (the panel runs with TASK_CYCLE_ROLES=0 from the server): y confirms ship, ? the keys, g picks a stage
for a in trol-impl trol-rev trol-test; do tk agent wait "$a" --until idle --timeout 60000 >/dev/null 2>&1; done
po=$("$TASK" panels rol 2>&1)
rp=$(tabpane rol cycle)
check "task panels on the roles task" test -n "$rp" || printf '    %s\n' "$po"
check "no map (it is optional): no map pane" test -z "$(tabpane rol map)"
"$TASK" map rol add-node a service "a piece" >/dev/null 2>&1
check "the first map node brings the map pane under the cycle panel" test -n "$(tabpane rol map)"
TASK_PREFLIGHT=off "$TASK" ready rol check --note "review done" >/dev/null 2>&1
"$TASK" ready rol ship --note "all pass" >/dev/null 2>&1
for _ in $(seq 30); do grep -q 'ship?' <<<"$(tk pane read "$rp" --source visible 2>/dev/null)" && break; sleep 1; done
tk pane send-keys "$rp" y >/dev/null 2>&1
sleep 3
eq "cycle panel key y: ship confirmed" "$("$TASK" stage rol --json 2>/dev/null | jq -r .stage)" "ship"
[[ $("$TASK" stage rol --json 2>/dev/null | jq -r .stage) == ship ]] || {
    printf '    pane %s (%s):\n' "$rp" "$(tk pane process-info --pane "$rp" 2>/dev/null | jq -c '[.result.process_info.foreground_processes[]?.argv[2:4]]')"
    tk pane read "$rp" --source visible 2>/dev/null | grep -v '^[[:space:]]*$' | tail -12 | sed 's/^/    cyc│ /'
}
tk pane send-keys "$rp" "?" >/dev/null 2>&1
sleep 2
check "cycle panel key ?: the keys" grep -q 'y approve' <<<"$(tk pane read "$rp" --source visible 2>/dev/null)"
tk pane send-keys "$rp" g >/dev/null 2>&1
sleep 2
check "cycle panel key g: the stage picker" grep -q 'go to: b' <<<"$(tk pane read "$rp" --source visible 2>/dev/null)"
tk pane send-keys "$rp" b >/dev/null 2>&1
sleep 3
eq "g then b jumps to build" "$("$TASK" stage rol --json 2>/dev/null | jq -r .stage)" "build"

echo "P3: PR rounds (fake gh: nothing reaches a real PR; the clipboard is a file)"
"$TASK" new - prt --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
"$TASK" stage prt pr --yes >/dev/null 2>&1
P="$W/prt"
plain() { sed 's/\x1b\[[0-9;]*m//g'; }
"$TASK" pr prt sync >/dev/null 2>&1
eq "pr sync: review, issue and inline comments" "$(jq -r '[.prs[0].comments[].kind] | sort | join(",")' "$P/.task/pr.json" 2>/dev/null)" "comment,inline,review"
eq "my own comments are not input" "$("$TASK" pr prt comments 2>/dev/null | grep -c '^- \[')" "2"
check "comments: triage instructions for the implementer" grep -q 'Triage each one' <<<"$("$TASK" pr prt comments 2>/dev/null)"
check "cycle panel: new comments as input" grep -q '2 new comments (c sends them' <<<"$(BOARD_COLS=140 BOARD_LINES=40 "$TASK" cycle prt 2>/dev/null | plain)"
check "c without an implementer says so" grep -q 'no implementer running' <<<"$("$TASK" cycle prt --key c 2>/dev/null)"
check "and nothing is marked sent" test ! -e "$P/.task/pr-seen.json"
mkdir -p "$P/.task/drafts"
echo "Renamed, thanks." >"$P/.task/drafts/reply-i101.md"
echo "Good point, done." >"$P/.task/drafts/reply-rPRR_1.md"
check "cycle panel: drafts wait for a" grep -q '2 replies (a posts them)' <<<"$(BOARD_COLS=140 BOARD_LINES=40 "$TASK" cycle prt 2>/dev/null | plain)"
before=$(grep -c 'POST\|pr comment' "$T/gh.log")
check "drafts --post without --yes or a terminal posts nothing" bash -c "! '$TASK' pr prt drafts --post </dev/null >/dev/null 2>&1"
check "a (first press) only says what would go out" grep -q 'press a again to post' <<<"$("$TASK" cycle prt --key a 2>/dev/null)"
eq "nothing reached GitHub before the confirmation" "$(grep -c 'POST\|pr comment' "$T/gh.log")" "$before"
"$TASK" pr prt drafts --post --yes >/dev/null 2>&1
check "replies posted: the inline reply and a PR comment" bash -c "grep -q 'pulls/9/comments/101/replies' '$T/gh.log' && grep -q 'pr comment 9' '$T/gh.log'"
check "review re-requested from the colleague" grep -q 'requested_reviewers -f reviewers\[\]=colleague' "$T/gh.log"
check "posted drafts move to sent" test -z "$(ls "$P/.task/drafts"/reply-*.md 2>/dev/null)"
jq '.at = (now - 7 * 86400 | floor)' "$P/.task/pr-posted.json" >"$T/pp.json" && mv "$T/pp.json" "$P/.task/pr-posted.json"
"$TASK" cycle prt --tick >/dev/null 2>&1
check "a nudge is drafted after 24 working hours without an answer" test -s "$P/.task/drafts/nudge.md"
TASK_CLIP="tee $T/clip.txt" "$TASK" pr prt drafts --post --yes >/dev/null 2>&1
check "the nudge is copied, never posted" bash -c "grep -q 'gentle reminder' '$T/clip.txt' && ! grep -q 'gentle reminder' '$T/gh.log'"
E2E_PR_MERGED=1 "$TASK" pr prt sync >/dev/null 2>&1
check "cycle panel: the merged PR as information" grep -q 'PR merged: y exits to done' <<<"$(BOARD_COLS=140 BOARD_LINES=40 "$TASK" cycle prt 2>/dev/null | plain)"
"$TASK" cycle prt --key y >/dev/null 2>&1
eq "y on a merged PR exits to done" "$("$TASK" stage prt --json 2>/dev/null | jq -r .stage)" "done"
E2E_GH_IPBLOCK=1 "$TASK" pr prt sync >/dev/null 2>&1
eq "gh failing keeps the last PR data, marked stale" "$(jq -r '"\(.stale) \([.prs[].comments[]] | length)"' "$P/.task/pr.json")" "true 3"
"$TASK" map prt add-node api api "the API" >/dev/null 2>&1
pb=$("$TASK" pr-body prt 2>/dev/null)
check "pr-body: summary and the change map as Mermaid" bash -c "grep -q '^## Change map' <<<\"\$1\" && grep -q '^flowchart LR' <<<\"\$1\"" _ "$pb"
check "pr-body --post without confirmation posts nothing" bash -c "! '$TASK' pr-body prt --post </dev/null >/dev/null 2>&1 && ! grep -q 'pr edit' '$T/gh.log'"
"$TASK" pr-body prt --post --yes >/dev/null 2>&1
check "pr-body --post --yes edits the PR" grep -q 'pr edit 9' "$T/gh.log"

echo "P4: epics, moving tasks, account cue"
eq "epic new --azure: an existing epic is found by its work item" "$("$TASK" epic new --azure 70 2>/dev/null)" "70-test-epic"
ne=$("$TASK" epic new --azure 60 2>/dev/null)
EP="$T/work/tasks/_epics"
check "epic new --azure: a new epic from its work item ($ne)" bash -c "[[ '$ne' == 60-* ]] && grep -q '^source: azure' '$EP/$ne/EPIC.md'"
le=$("$TASK" epic new --local "Side quest" 2>/dev/null)
check "epic new --local" test -f "$EP/$le/EPIC.md"
"$TASK" move gat "$le" >/dev/null 2>&1
eq "move: the task's epic" "$(fm "$W/gat/TASK.md" epic)" "$le"
check "move: the new EPIC.md lists it" grep -q '`gat`' "$EP/$le/EPIC.md"
check "move: the old EPIC.md no longer does" bash -c "! grep -q '\`gat\`' '$EP/70-test-epic/EPIC.md'"
check "move: logged in TASK.md" grep -q "moved from epic 70-test-epic to $le" "$W/gat/TASK.md"
check "epic close refuses while a task is open" bash -c "! '$TASK' epic close '$le' 2>/dev/null"
fm_set_e2e "$W/gat/TASK.md" stage done
"$TASK" epic close "$le" >/dev/null 2>&1
check "epic close: archived" test -f "$EP/_archive/$le/EPIC.md"
check "and gone from the epic list" bash -c "! '$TASK' epic list --json 2>/dev/null | jq -e '.[] | select(.id == \"$le\")' >/dev/null"
ge=$("$TASK" epic new --github me/tool-b "Temp epic" 2>/dev/null)
gref=$(fm "$T/personal/tasks/_epics/$ge/EPIC.md" ref)
"$TASK" move tool-b-6-gamma "$ge" </dev/null >/dev/null 2>&1
check "move without --relink leaves GitHub alone" bash -c "! grep -q -- '-X DELETE' '$T/gh.log'"
"$TASK" move tool-b-6-gamma gh-tool-b-5-personal-epic >/dev/null 2>&1
"$TASK" move tool-b-6-gamma "$ge" --relink --yes >/dev/null 2>&1
check "move --relink --yes: the sub-issue moves on GitHub" bash -c "grep -q -- '-X DELETE repos/me/tool-b/issues/.*/sub_issue' '$T/gh.log' && grep -q -- '-X POST repos/me/tool-b/issues/${gref##*#}/sub_issues' '$T/gh.log'"
"$TASK" move tool-b-6-gamma gh-tool-b-5-personal-epic >/dev/null 2>&1
"$TASK" epic close "$ge" --close-issue </dev/null >/dev/null 2>&1
check "the GitHub issue closes only with confirmation (no terminal, no --yes: stays open)" bash -c "! grep -q 'issue close' '$T/gh.log'"
ge2=$("$TASK" epic new --github me/tool-b "Temp epic 2" 2>/dev/null)
"$TASK" epic close "$ge2" --close-issue --yes >/dev/null 2>&1
check "with --yes it closes" grep -q 'issue close' "$T/gh.log"
check "account cue: work in the cycle panel" grep -q 'cyc  cycle  work' <<<"$("$TASK" cycle cyc 2>/dev/null | plain)"
check "account cue: personal for a personal task" grep -q 'personal' <<<"$("$TASK" cycle tool-b-6-gamma 2>/dev/null | plain | head -1)"
check "account cue: the board header" grep -q 'work · ' <<<"$(BOARD_COLS=200 BOARD_LINES=30 "$TASK" board 70-test-epic --once 2>/dev/null | head -1 | plain)"

echo "hub (task pick): one screen"
"$TASK" stage w2 build >/dev/null 2>&1
"$TASK" ready w2 build --note "plan: hub" >/dev/null 2>&1
hl=$("$TASK" hub --lines 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')
eq "the task that needs the user comes first" "$(awk -F'\t' '$1 == "task" {print $2; exit}' <<<"$hl")" "w2"
check "with its stage bar and the needs-you tag" grep -q 'w2  ▮build  ⚑ approve plan' <<<"$hl"
check "its epic says how many need the user" grep -Eq '^epic.*need you' <<<"$hl"
check "no PR cache yet: a ? badge, the list still opens" grep -q '?]' <<<"$(XDG_CACHE_HOME="$T/empty-cache" "$TASK" hub --lines 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')"
check "done tasks are hidden until ctrl-a (--closed)" bash -c "! grep -q \$'^task\tw4\t' <<<\"\$1\" && '$TASK' hub --lines --closed 2>/dev/null | grep -q \$'^task\tw4\t'" _ "$hl"
hc=$("$TASK" hub --lines --mode column 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')
check "ctrl-g: grouped by the Azure/GitHub columns" bash -c "grep -q \$'^col\tplanned\t' <<<\"\$1\" && grep -q \$'^col\treview\t' <<<\"\$1\" && ! grep -q \$'^epic\t' <<<\"\$1\"" _ "$hc"
check "the preview: cycle, PRs, worktrees" bash -c "o=\$('$TASK' hub --preview task w2 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g'); grep -q 'approve plan' <<<\"\$o\" && grep -q '^PRs' <<<\"\$o\" && grep -q '^worktrees' <<<\"\$o\""
check "S on an epic row syncs that epic's tasks" bash -c "o=\$('$TASK' hub --act S epic 70-test-epic 2>&1); ! grep -qi 'not found' <<<\"\$o\""
check "an epic with no task listed still has its row (f6)" grep -q $'^epic\t'"$ne"$'\t' <<<"$("$TASK" hub --lines 2>/dev/null)"
check "wsql refuses a GO line (one batch, f7)" bash -c "! '$DOT/bin/wsql' \$'SELECT 1\nGO\nSELECT 2' >/dev/null 2>&1 && '$DOT/bin/wsql' \$'SELECT 1\nGO' 2>&1 | grep -q 'refused (GO)'"
echo n | "$TASK" hub --act p task w2 >/dev/null 2>&1
check "p asks first: n keeps the task on screen" test -n "$(tabid w2)"
echo n | "$TASK" hub --act x task w2 >/dev/null 2>&1
eq "x asks first: n closes nothing" "$(tst "$W/w2/TASK.md")" "active"
# the real hub (fzf) in a pane: the gated task first, y approves it, ctrl-g shows the columns
hp=$(tk tab create --workspace "$WS" --label hub --cwd "$T" 2>/dev/null | jq -r '.result.root_pane.pane_id // .result.pane.pane_id // empty')
[[ -n $hp ]] || hp=$(tk pane list --workspace "$WS" | jq -r --arg t "$(tabid hub)" '.result.panes[] | select(.tab_id == $t) | .pane_id' | head -1)
tk workspace focus "$WS" >/dev/null 2>&1; tk tab focus "$(tabid hub)" >/dev/null 2>&1
(sleep 60) | env -u HERDR_ENV -u HERDR_SOCKET_PATH -u HERDR_PANE_ID script -q /dev/null bash -c "stty cols 200 rows 50; exec $H --session $SESSION" >/dev/null 2>&1 &
hclient=$!
sleep 3
tk pane run "$hp" "/usr/bin/env '$TASK' pick" >/dev/null 2>&1 # (/usr/bin/env: the pane's shell may be nushell)
for _ in $(seq 20); do grep -q 'approve plan' <<<"$(tk pane read "$hp" --source visible 2>/dev/null)" && break; sleep 0.5; done
check "the hub opens with the gated task listed" grep -q 'w2  ▮build  ⚑ approve plan' <<<"$(tk pane read "$hp" --source visible 2>/dev/null)"
tk pane send-keys "$hp" down >/dev/null 2>&1; sleep 0.5
tk pane send-keys "$hp" y >/dev/null 2>&1; sleep 2
tk pane send-keys "$hp" enter >/dev/null 2>&1; sleep 2
eq "y in the hub approves the plan" "$("$TASK" stage w2 --json 2>/dev/null | jq -r .plan_approved)" "true"
tk pane send-keys "$hp" ctrl+g >/dev/null 2>&1; sleep 2
check "the popup stays grouped by epic (no ctrl-g)" bash -c "! grep -q '▸ planned' <<<\"\$1\"" _ "$(tk pane read "$hp" --source visible 2>/dev/null)"
# the hub pane refreshes by itself (TASK_HUB_REFRESH=3 here): a new task of the epic shows up
"$TASK" new - hubnew --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
for _ in $(seq 30); do grep -q 'hubnew' <<<"$(tk pane read "$HP" --source visible 2>/dev/null)" && break; sleep 0.5; done
check "the hub pane refreshes by itself (a new task appears)" grep -q 'hubnew' <<<"$(tk pane read "$HP" --source visible 2>/dev/null)"
tk pane send-keys "$hp" q >/dev/null 2>&1
kill "$hclient" 2>/dev/null; pkill -f "script -q /dev/null bash -c stty cols 200 rows 50" 2>/dev/null || true
echo "relink: an existing task linked to a ticket, the standard name"
"$TASK" new - rlk --repo repo-a --epic 70-test-epic --no-open >/dev/null 2>&1
"$TASK" add-repo rlk repo-a --variant two >/dev/null 2>&1
RK="$W/rlk"
mapfile -t rwt < <(for d in "$RK"/*/; do [[ -e $d/.git ]] && basename "$d"; done)
eq "a task with two worktrees" "${#rwt[@]}" "2"
rb="$(git -C "$RK/${rwt[0]}" branch --show-current) $(git -C "$RK/${rwt[1]}" branch --show-current)"
CL1="$T/cl1" CL2="$T/cl2"
renc() { printf '%s' "$1" | sed 's#[/.]#-#g'; }
mkdir -p "$CL1/projects/$(renc "$RK")" "$CL2/projects/$(renc "$RK")-$(renc "${rwt[0]}")"
echo '{}' >"$CL1/projects/$(renc "$RK")/s1.jsonl"; echo '{}' >"$CL2/projects/$(renc "$RK")-$(renc "${rwt[0]}")/s2.jsonl"
rl() { TASK_CLAUDE_DIRS="$CL1 $CL2" "$TASK" relink "$@"; }
"$TASK" open rlk --no-agent --no-focus >/dev/null 2>&1
tk pane report-agent "$(tabpane rlk implementer)" --source e2e --agent claude --state working >/dev/null 2>&1
check "relink refuses while an agent works, changing nothing" bash -c "! TASK_CLAUDE_DIRS='$CL1 $CL2' '$TASK' relink rlk 110 --rename --yes >/dev/null 2>&1 && test -d '$RK' -a ! -L '$RK' && [[ \$(awk -F': ' '/^ticket:/{print \$2}' '$RK/TASK.md') != 110 ]]"
tk pane report-agent "$(tabpane rlk implementer)" --source e2e --agent claude --state idle >/dev/null 2>&1
rdry=$(rl rlk 110 --rename 2>&1)
check "dry run: every step listed, nothing changed" bash -c "grep -q 'git worktree move' <<<\"\$1\" && grep -q 'transcripts:' <<<\"\$1\" && grep -q 'branches\|unchanged' <<<\"\$1\" && test ! -e '$W/110-rlk'" _ "$rdry"
rl rlk 110 --rename --yes >/dev/null 2>&1
NK="$W/110-rlk"
check "the folder is renamed to <ticket>-<slug>" test -f "$NK/TASK.md"
check "the old name is a symlink to it" bash -c "test -L '$RK' && [[ \$(readlink '$RK') == 110-rlk ]]"
eq "git knows both moved worktrees" "$(git -C "$T/work/projects/repo-a" worktree list | grep -c '/110-rlk/')" "2"
eq "branches unchanged" "$(git -C "$NK/${rwt[0]}" branch --show-current) $(git -C "$NK/${rwt[1]}" branch --show-current)" "$rb"
eq "front matter: ticket and title from Azure" "$(fm "$NK/TASK.md" ticket) $(fm "$NK/TASK.md" title)" "110 [DEV] Relinked work"
check "transcripts of both accounts moved (the old names link to them)" bash -c "test -f '$CL1/projects/$(renc "$NK")/s1.jsonl' -a -L '$CL1/projects/$(renc "$RK")' -a -f '$CL2/projects/$(renc "$NK")-$(renc "${rwt[0]}")/s2.jsonl'"
"$TASK" open rlk --no-agent --no-focus >/dev/null 2>&1
check "task open <old name> opens the renamed task" test -n "$(tabid "110 · rlk")"
eq "listed once, under the new name" "$("$TASK" status --all --json 2>/dev/null | jq -r '[.[] | select(.id | test("rlk"))] | map(.id) | join(",")')" "110-rlk"
check "EPIC.md lists the new name" grep -q '110-rlk' "$T/work/tasks/_epics/70-test-epic/EPIC.md"
echo "desks removed (roles, templates, command)"
check "no desk command, roles or templates" bash -c "! '$TASK' desk >/dev/null 2>&1 && ! ls '$DOT'/task/roles/{triage,docs,infra}.md '$DOT'/task/templates/{DESK.md,CLAUDE-desk.md} >/dev/null 2>&1"
echo "memory: task log, LOG.md, lint, compact-memory"
M="$T/mem-fixture"
mkdir -p "$M/sub"
{
    printf -- '---\nstatus: active\n---\n# mem\n\n## Context\nctx\n\n## Log\n'
    for i in $(seq 1 12); do printf -- '- 2026-12-01 10:%02d entry %d\n' "$i" "$i"; done
    printf -- '  continuation of 12\n\n## Repositories\n<!-- repos:start -->\n- `r` — b\n<!-- repos:end -->\n'
    printf -- '- 2026-12-01 11:00 stray A\n- 2026-12-01 11:01 stray B\n'
} >"$M/TASK.md"
cp "$M/TASK.md" "$M/TASK.orig"
"$TASK" compact-memory --dry-run "$M" >/dev/null 2>&1
check "compact-memory --dry-run changes nothing" cmp -s "$M/TASK.md" "$M/TASK.orig"
"$TASK" log "$M" "entry thirteen" >/dev/null 2>&1
logn() { awk '/^## Log/{f=1;next} /^## /{f=0} f && /^- /' "$M/TASK.md" | wc -l | tr -d ' '; }
eq "TASK.md keeps the newest 8 Log entries" "$(logn)" "8"
check "the newest entry is last in the Log" bash -c "awk '/^## Log/{f=1;next} /^## /{f=0} f && /^- /' '$M/TASK.md' | tail -1 | grep -q 'entry thirteen'"
check "stray dated lines under the repos block moved into the Log" bash -c "! awk '/repos:end/{f=1;next} f' '$M/TASK.md' | grep -q stray"
eq "nothing lost: 15 entries across TASK.md and LOG.md" "$(cat "$M/TASK.md" "$M/LOG.md" | grep -c '^- 2026-\|^- [0-9]\{4\}-')" "15"
check "a continuation line moves with its entry" grep -q '^  continuation of 12' "$M/TASK.md" "$M/LOG.md"
check "the Log points to LOG.md" grep -q '^Older entries: LOG.md' "$M/TASK.md"
(cd "$M/sub" && "$TASK" log "from a subfolder") >/dev/null 2>&1
check "task log from a subfolder finds the TASK.md above" grep -q 'from a subfolder' "$M/TASK.md"
lpids=()
for i in $(seq 1 10); do "$TASK" log "$M" "parallel $i" >/dev/null 2>&1 & lpids+=($!); done
wait "${lpids[@]}" # never a bare wait: it would also wait for the tk server this script started
eq "10 parallel task log calls lose nothing" "$(cat "$M/TASK.md" "$M/LOG.md" | grep -c ' parallel [0-9]*$')" "10"
check "LOG.md is never imported" bash -c "! grep -rq '@LOG.md' '$DOT/task/templates'"
check "task lint: a small TASK.md passes" "$TASK" lint "$M"
{ printf '\n## Review notes\n'; head -c 14000 /dev/zero | tr '\0' 'x'; printf '\n'; } >>"$M/TASK.md"
lint=$("$TASK" lint "$M" 2>&1) && bad "task lint fails over 12 KB" || ok "task lint fails over 12 KB"
check "task lint names the biggest section" grep -q 'biggest: Review notes' <<<"$lint"
mkdir -p "$M/.task" && echo '{"stage":"build","rounds":0}' >"$M/.task/state.json"
hook=$(echo "{\"cwd\":\"$M\"}" | TASK_STOP_HOOK=on bash "$DOT/task/hooks/stop-reminder.sh" | jq -r .reason)
check "the Stop hook adds the size warning once per stage" bash -c "grep -q 'TASK.md is 1[0-9.]* KB (limit 12 KB; biggest: Review notes' <<<\"\$1\" && [[ -z \$(echo '{\"cwd\":\"$M\"}' | TASK_STOP_HOOK=on bash '$DOT/task/hooks/stop-reminder.sh') ]]" _ "$hook"
echo "S2: the short help"
check "task help: the everyday commands only" bash -c "o=\$('$TASK' help); grep -q 'task approve' <<<\"\$o\" && ! grep -q 'migrate-stage' <<<\"\$o\""
check "task help --all: everything" grep -q 'migrate-stage' <<<"$("$TASK" help --all)"
echo "P5: history, stats (the cycle panel draws no ∞)"
big=$(BOARD_COLS=60 BOARD_LINES=40 "$TASK" cycle cyc 2>/dev/null | plain)
check "cycle panel: no braille drawing, even with room" bash -c "! grep -q '[⠁-⣿]' <<<\"\$1\"" _ "$big"
check "the strip right under the title (no gap)" bash -c "sed -n 3p <<<\"\$1\" | grep -q 'build ─'" _ "$big"
check "the round in the stage line" grep -q 'since .* · round 3' <<<"$big"
hist=$("$TASK" cycle cyc --history 2>/dev/null)
check "cycle --history: every change and the time per stage" bash -c "grep -q '→ build' <<<\"\$1\" && grep -q '^time per stage: .*build' <<<\"\$1\" && grep -q 'rounds: 3' <<<\"\$1\"" _ "$hist"
eq "cycle --history --json: totals per stage" "$("$TASK" cycle cyc --history --json 2>/dev/null | jq -r '.totals | has("build") and has("check")')" "true"
check "task stats: tasks with a stage, hours per stage, rounds" bash -c "'$TASK' stats --json --days 1 2>/dev/null | jq -e '.summary.cycle.tasks_with_a_stage >= 1 and (.summary.cycle.hours_per_stage | has(\"build\"))'"
stj=$("$TASK" stats --json --days 1 2>/dev/null)
check "task stats: per task — lead time, gates, interventions, tokens, findings, rounds, checks skipped" jq -e '.summary.tasks | map(select(.task == "cyc")) | .[0] | has("lead_time_h") and .user_gates >= 2 and has("tokens") and .findings == 2 and .rounds == 3 and has("checks_skipped")' <<<"$stj"
check "task stats: exits are not hours" jq -e '.summary.cycle.hours_per_stage | (has("done") or has("paused") or has("discarded")) | not' <<<"$stj"
check "task stats: tooling hours" jq -e '.summary.tooling_hours | type == "number"' <<<"$stj"

echo "notes vault (ADR 0007): the note outside the code folder, a real agent"
VC="$T/config-vault.sh"
{ cat "$TASK_CONFIG"; echo "TASK_NOTES=\"$T/work/notes\""; } >"$VC"
VE=$(cd "$T/work/projects" && TASK_CONFIG=$VC "$TASK" epic new --local "Vault epic" 2>/dev/null)
check "epic new: its note in the vault" test -f "$T/work/notes/epics/$VE/$VE.md"
(cd "$T/work/projects" && TASK_CONFIG=$VC "$TASK" new - vlt --repo repo-a --epic "$VE" --no-open) >/dev/null 2>&1
VN="$T/work/notes/tasks/vlt/vlt.md"
check "task new: the note in the vault, the worktree in the code folder" test -f "$VN" -a -e "$T/work/tasks/vlt/repo-a/.git" -a ! -e "$T/work/tasks/vlt/TASK.md"
eq "the epic as a wikilink" "$(fm "$VN" epic)" "[[$VE]]"
perl -0pi -e 's/## Decisions\n/## Decisions\n- 2026-01-01 vault marker: OMEGA-9 — test\n/' "$VN"
perl -0pi -e 's/## Shared decisions\n/## Shared decisions\n- 2026-01-01 vault epic marker: SIGMA-5 — test\n/' "$T/work/notes/epics/$VE/$VE.md"
vname=$(TASK_CONFIG=$VC "$TASK" agent vlt 2>/dev/null)
check "the implementer starts in the code folder" test "$(tk agent get "$vname" | jq -r '.result.agent.cwd')" = "$T/work/tasks/vlt"
tk agent wait "$vname" --until idle --timeout 60000 >/dev/null 2>&1
tk agent prompt "$vname" "Without using tools: reply with exactly OK-V followed by the vault marker from your task note and the vault epic marker." --wait --timeout 120000 >/dev/null 2>&1
check "SessionStart brings the vault note and its epic's in" grep -Eq 'OK-V ?OMEGA-9.*SIGMA-5' <<<"$(tk agent read "$vname" --source recent-unwrapped --lines 40)"
tk agent prompt "$vname" "Use the Read tool on $VN (no other tool) and reply with exactly READ- followed by the first entry of its repos front matter list." --wait --timeout 120000 >/dev/null 2>&1
out=$(tk agent read "$vname" --source recent-unwrapped --lines 40)
check "the note's folder is a working directory: Read without a permission prompt" grep -q 'READ-repo-a' <<<"$out"
grep -q 'READ-repo-a' <<<"$out" || grep -v '^[[:space:]]*$' <<<"$out" | tail -12 | sed 's/^/    vlt│ /'
tk pane close "$(tk agent get "$vname" | jq -r .result.agent.pane_id)" >/dev/null 2>&1

# ── workspace per task: herdr with workspace groups (E2E_GROUPS_BIN) ──────────
if [[ -z ${E2E_GROUPS_BIN:-} ]]; then
    printf '  \033[33m~\033[0m %s\n' "workspace-per-task checks skipped (set E2E_GROUPS_BIN to a herdr with workspace create --group)"
    exit 0
fi
echo "workspace per task (herdr with groups: $E2E_GROUPS_BIN)"
mkdir -p "$T/xdg/herdr" && cp "$DOT/herdr/config.toml" "$T/xdg/herdr/config.toml"
eq "this binary takes the dotfiles herdr config (sidebar glyphs, header, gap)" "$(XDG_CONFIG_HOME="$T/xdg" "$E2E_GROUPS_BIN" config check 2>&1 | head -1)" "config: ok"
GB=$E2E_GROUPS_BIN
tg() { "$GB" --session "$GSESSION" "$@"; }
if "$GB" session list --json | jq -e --arg s "$GSESSION" '.sessions[] | select(.name == $s)' >/dev/null; then bad "$GSESSION session is free"; exit 1; fi
# the wrapper logs every metadata report with its exit code (herdr has no CLI to read metadata back)
cat >"$T/bin/herdr-tkg" <<EOF
#!/bin/bash
if [[ \${2:-} == report-metadata ]]; then "$GB" --session $GSESSION "\$@"; rc=\$?; echo "rc=\$rc \$*" >>"$T/meta.log"; exit \$rc; fi
exec "$GB" --session $GSESSION "\$@"
EOF
chmod +x "$T/bin/herdr-tkg"
export HERDR_BIN_PATH="$T/bin/herdr-tkg" # before the server: its panes (the board) inherit it
env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID -u HERDR_SOCKET_PATH -u CLAUDE_CONFIG_DIR \
    XDG_CACHE_HOME="$T/cache-g" "$GB" --session "$GSESSION" server >/dev/null 2>&1 &
for _ in $(seq 50); do tg workspace list >/dev/null 2>&1 && break; sleep 0.1; done
unset HERDR_GROUPS TASK_LAYOUT
EG="RC9" # the group is the epic's short name; its control workspace is "controller"
wsg() { tg workspace list | jq -r --arg l "$1" '.result.workspaces[] | select(.label == $l) | .group // empty'; }
wsid() { tg workspace list | jq -r --arg l "$1" '.result.workspaces[] | select(.label == $l) | .workspace_id'; }
tabs_of() { tg tab list --workspace "$(wsid "$1")" | jq -r '[.result.tabs[].label] | join(",")'; }
"$TASK" epic open 70-test-epic --no-agent --no-focus >/dev/null 2>&1
eq "control workspace \"controller\" in the epic's short group" "$(wsg controller)" "$EG"
check "and it reports role=epic (the ◆ in the sidebar)" grep -q "^rc=0 workspace report-metadata $(wsid controller) --source task --token role=epic" "$T/meta.log"
"$TASK" open w3 --no-agent --no-focus >/dev/null 2>&1
eq "the task is its own workspace, in the group" "$(wsg w3)" "$EG"
eq "its first tab is dev" "$(tabs_of w3)" "dev"
"$TASK" bg w3 >/dev/null 2>&1
"$TASK" agent w3 reviewer >/dev/null 2>"$T/rev.err" || cat "$T/rev.err"
eq "tabs dev, bg, review" "$(tabs_of w3)" "dev,bg,review"
eq "the reviewer lives in review" "$(tg tab get "$(tg agent get tw3-rev | jq -r .result.agent.tab_id)" | jq -r .result.tab.label)" "review"
tg agent wait tw3-rev --until idle --timeout 60000 >/dev/null 2>&1
"$TASK" park w3 >/dev/null 2>&1
check "park closes the task workspace" test -z "$(wsid w3)"
"$TASK" open w3 --no-agent --no-focus >/dev/null 2>&1
check "open brings the workspace back" test -n "$(wsid w3)"
eq "board sees it open (review: its upstream state)" "$("$TASK" status 70-test-epic --all --json 2>/dev/null | jq -r '.[] | select(.id == "w3") | "\(.open) \(.column)"')" "true review"
TASK_LAYOUT=tabs "$TASK" open w2 --no-agent --no-focus >/dev/null 2>&1
TASK_LAYOUT=tabs "$TASK" open w5 --no-agent --no-focus >/dev/null 2>&1
CW=$(wsid controller)
w5p=$(tg pane list --workspace "$CW" | jq -r --arg t "$(tg tab list --workspace "$CW" | jq -r '.result.tabs[] | select(.label == "w5") | .tab_id')" '.result.panes[] | select(.tab_id == $t) | .pane_id' | head -1)
tg pane report-agent "$w5p" --source e2e --agent claude --state working >/dev/null 2>&1
rl=$("$TASK" epic relayout 70-test-epic 2>&1)
check "relayout plans the move" grep -q '^move  *w2' <<<"$rl"
"$TASK" epic relayout 70-test-epic --apply >/dev/null 2>&1
eq "relayout: w2 in its own workspace, in the group" "$(wsg w2)" "$EG"
eq "with its pane moved into dev" "$(tg pane list --workspace "$(wsid w2)" | jq -r '[.result.panes[] | .label] | join(",")')" "implementer"
check "the old tab is gone" test -z "$(tg tab list --workspace "$CW" | jq -r '.result.tabs[] | select(.label == "w2") | .tab_id')"
check "the working agent's tab stays" test -n "$(tg tab list --workspace "$CW" | jq -r '.result.tabs[] | select(.label == "w5") | .tab_id')"
# the stage is sidebar metadata ($stage, $needs_you), never part of the name; the group gets its WIP
W3=$(wsid w3)
: >"$T/meta.log"
# TASK_CYCLE=0 (the default): stage, ready and approve report the tokens without the cycle panels
TASK_CYCLE=0 "$TASK" stage w3 build >/dev/null 2>&1
check "stage reports \$stage=build on the task workspace" grep -q "^rc=0 workspace report-metadata $W3 --source task --token stage=build --clear-token needs_you" "$T/meta.log"
check "the name stays plain" test -n "$(wsid w3)"
TASK_CYCLE=0 TASK_NOTIFY=0 "$TASK" ready w3 build --note "plan: e2e" >/dev/null 2>&1
check "a ready proposal reports needs_you=ready" grep -q "^rc=0 workspace report-metadata $W3 --source task --token stage=build --token needs_you=ready" "$T/meta.log"
TASK_CYCLE=0 TASK_CYCLE_ROLES=0 "$TASK" approve w3 >/dev/null 2>&1
eq "approval clears needs_you" "$(grep "report-metadata $W3" "$T/meta.log" | tail -1 | grep -o 'needs_you.*')" "needs_you"
: >"$T/meta.log"
TASK_CYCLE=1 "$TASK" open w3 --no-agent --no-focus >/dev/null 2>&1
eq "open finds it (no second workspace)" "$(tg workspace list | jq '[.result.workspaces[] | select(.label | startswith("w3"))] | length')" "1"
eq "status sees it open" "$("$TASK" status 70-test-epic --json 2>/dev/null | jq -r '.[] | select(.id == "w3") | .open')" "true"
vs=$("$TASK" visual sync --dry-run 2>/dev/null)
check "visual sync --dry-run lists the control workspace unchanged, role=epic" grep -Eq 'epic +[^ ]+ +"controller" \[RC9\] unchanged  role=epic' <<<"$vs"
check "and the task with its tokens" grep -Eq 'task +'"$(wsid w3)"' +"w3" \[RC9\] unchanged  stage=[a-z]+ needs_you=' <<<"$vs"
"$TASK" park w2 >/dev/null 2>&1 || true
check "park reports the group's wip=N/3 (accepted by herdr)" grep -Eq "^rc=0 group report-metadata $EG --source task --token wip=[0-9]/3 --clear-token wip_over" "$T/meta.log"
oldw=$(tg workspace create --cwd "$T" --label "w2 · build r1" --group "RC9 · Test epic" --no-focus | jq -r .result.workspace.workspace_id)
check "an old-style workspace is still the task's (old label, old group)" grep -q "$oldw" <<<"$("$TASK" visual sync --dry-run 2>/dev/null)"
"$TASK" visual sync --names >/dev/null 2>&1
eq "sync --names: plain label, short group" "$(tg workspace get "$oldw" | jq -r '.result.workspace | "\(.label)|\(.group)"')" "w2|RC9"
"$TASK" park w3 >/dev/null 2>&1
check "park finds and closes it" test -z "$(wsid w3)"


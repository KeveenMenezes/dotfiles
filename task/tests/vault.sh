#!/opt/homebrew/bin/bash
# The notes vault (task v2 storage, ADR 0007 in baton): the notes leave the code folders. Needs neither herdr nor
# Claude; az, gh and herdr are fakes. With a vault configured (TASK_NOTES), a task's note is
# <vault>/tasks/<id>/<id>.md (+ <id>.log.md, .task/, analises/) and its code stays in <root>/<id>; an old task
# (TASK.md in its folder) keeps working beside it until `task doctor migrate` moves it.
#
#   task/tests/vault.sh [baton binary]   (anywhere; ~20 s). Without a baton the bash path only, and no migrate.
set -uo pipefail
BATON=${1:+$(cd "$(dirname "$1")" && pwd)/$(basename "$1")}
DOT=$(cd "$(dirname "$0")/../.." && pwd)
TASK="$DOT/bin/task"
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/task-vault.XXXXXX")" && pwd -P)
PASS=0 FAIL=0
trap 'if [[ $FAIL -eq 0 && -z ${VAULT_KEEP:-} ]]; then rm -rf "$T"; else echo "kept: $T"; fi; echo "── $PASS ok, $FAIL failed"; [[ $FAIL -eq 0 ]]' EXIT

ok() { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m %s%s\n' "$1" "${2:+ — $2}"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
eq() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }
has() { if grep -qE -- "$3" <<<"$2"; then ok "$1"; else bad "$1" "no /$3/ in: $(head -c 400 <<<"$2")"; fi; }
hasnt() { if grep -qE -- "$3" <<<"$2"; then bad "$1" "unexpected /$3/ in: $(grep -E -- "$3" <<<"$2" | head -2)"; else ok "$1"; fi; }
fm() { awk -v k="$2" 'NR==1&&$0=="---"{f=1;next} f&&$0=="---"{exit} f&&index($0,k": ")==1{sub(k": *","");print;exit}' "$1"; }

# ── fixtures: a work space with a vault, a git repo to branch from; Azure Task 100 → … → Epic 70 ──────────────────
mkdir -p "$T"/{bin,cache,tasks,notes,projects,claude}
git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/projects/repo-a" 2>/dev/null
git -C "$T/projects/repo-a" commit -q --allow-empty -m init && git -C "$T/projects/repo-a" push -q origin main
git -C "$T/projects/repo-a" remote set-head origin main
cat >"$T/config.sh" <<EOF
TASK_ROOT="$T/tasks"
TASK_NOTES="$T/notes"
TASK_REPOS_DIR="$T/projects"
TASK_PROJECT_DIRS=()
TASK_BRANCH_PREFIX=feature
EOF
sed '/^TASK_NOTES=/d' "$T/config.sh" >"$T/config-old.sh" # the same space without a vault
cat >"$T/bin/az" <<'EOF'
#!/bin/bash
[[ $1 == account ]] && { echo token; exit 0; }
id=""; while (($#)); do [[ $1 == --id ]] && id=$2; shift; done
item() { jq -n --arg t "$1" --arg ti "$2" --arg p "$3" '{fields: {"System.WorkItemType": $t, "System.Title": $ti, "System.State": "Active"},
  relations: (if $p == "" then [] else [{rel: "System.LinkTypes.Hierarchy-Reverse", url: ("https://x/_apis/wit/workItems/" + $p)}] end)}'; }
case $id in
100) item Task "[DEV] Alpha work" 90 ;; 120) item Task "[DEV] Beta work" 90 ;; 110) item Task "[DEV] Old work" 90 ;; 90) item "User Story" "[RC9] S-01: Alpha" 80 ;;
80) item Feature "[RC9] Feature" 70 ;; 70) item Epic "[RC9] Test epic" "" ;; *) exit 1 ;;
esac
EOF
# baton reads Azure over REST (TASK_CURL): the same items as the az fake
cat >"$T/bin/curl-ado" <<CURL
#!/bin/bash
cat >/dev/null # the token, in a curl config on stdin
m=GET url=""
while ((\$#)); do case \$1 in -X) m=\$2; shift ;; --data-binary | -H | -w | --config) shift ;; -*) ;; *) url=\$1 ;; esac; shift; done
case "\$m \$url" in
"GET "*/wit/workitems/*"expand=relations"*) id=\${url%%\?*}; id=\${id##*/}; r=\$("$T/bin/az" boards work-item show --id "\$id") || { printf '{}\n404'; exit 0; } ;;
*) r='{}' ;;
esac
printf '%s\n200' "\$r"
CURL
printf '#!/bin/bash\nexit 1\n' >"$T/bin/gh"
cat >"$T/bin/herdr" <<'EOF'
#!/bin/bash
# fake herdr: up only when $HERDR_UP exists; the agents come from $HERDR_AGENTS
[[ -e ${HERDR_UP:-/nonexistent} ]] || exit 1
case "$1 $2" in
"agent list") cat "$HERDR_AGENTS" 2>/dev/null || echo '{"result":{"agents":[]}}' ;;
"workspace list") echo '{"result":{"workspaces":[]}}' ;;
"pane list") echo '{"result":{"panes":[]}}' ;;
*) echo '{"result":{}}' ;;
esac
EOF
chmod +x "$T"/bin/*
export TASK_CONFIG="$T/config.sh" XDG_CACHE_HOME="$T/cache" HERDR_BIN_PATH="$T/bin/herdr" HERDR_UP="$T/herdr.up" \
    HERDR_AGENTS="$T/agents.json" TASK_DOTFILES="$DOT" TASK_AZ="$T/bin/az" TASK_CURL="$T/bin/curl-ado" TASK_ADO_ORG=https://dev.azure.example/org TASK_ADO_PROJECT=Proj TASK_GH="$T/bin/gh" TASK_DIRENV=0 \
    TASK_NOTIFY=0 TASK_CYCLE_ROLES=0 TASK_VISUAL=0 TASK_TRACKER=0 TASK_STOP_HOOK=on TASK_PREFLIGHT=off \
    TASK_CLAUDE_DIRS="$T/claude" BATON_CONFIG="$T/no-config.toml" PATH="$T/bin:$PATH"
unset TASK_PERSONAL_ROOT TASK_PERSONAL_NOTES HERDR_ENV BATON_ROOTS BATON_NOTES
if [[ -n $BATON ]]; then export TASK_BATON=1 TASK_BATON_BIN="$BATON"; else export TASK_BATON=0; fi
echo "path: $([[ -n $BATON ]] && echo "baton ($BATON)" || echo bash)"

V="$T/notes"
echo "an old task first: no vault configured (a6)"
(cd "$T/projects" && TASK_CONFIG="$T/config-old.sh" "$TASK" new 110 old --repo repo-a --no-open) >"$T/new-old.out" 2>&1
O="$T/tasks/110-old"
check "without a vault: the old layout" test -f "$O/TASK.md"
E=$(fm "$O/TASK.md" epic)
eq "the old task's epic: a plain id" "$E" 70-test-epic
check "without a vault: the epic in the old layout too" test -f "$T/tasks/_epics/$E/EPIC.md"
has "without a vault: CLAUDE.md imports TASK.md" "$(cat "$O/CLAUDE.md")" '^@TASK.md$'
check "without a vault: no additional directory" bash -c "! jq -e '.permissions.additionalDirectories' '$O/.claude/settings.json'"
check "without a vault: nothing in the vault" test ! -e "$V/tasks"
eq "a new task: repos in the front matter" "$(fm "$O/TASK.md" repos)" "[repo-a]"
eq "a new task: no stage yet, written empty" "$(grep '^stage:' "$O/TASK.md")" 'stage: ""'
hasnt "a new task: no status line" "$(cat "$O/TASK.md")" '^status:'

echo "then task new and epic new with a vault (a6)"
(cd "$T/projects" && "$TASK" new 100 alpha --repo repo-a --no-open) >"$T/new.out" 2>&1
A="$T/tasks/100-alpha" AN="$V/tasks/100-alpha/100-alpha.md"
check "the note is in the vault" test -f "$AN"
check "the code folder has no TASK.md" test ! -e "$A/TASK.md"
check "the worktree stays in the code folder" test -e "$A/repo-a/.git"
eq "the vault note: repos in the front matter" "$(fm "$AN" repos)" "[repo-a]"
eq "the epic: the same one, as a wikilink" "$(fm "$AN" epic)" "\"[[$E]]\""
check "no second copy of the old epic in the vault" test ! -e "$V/epics/$E"
has "the old epic lists the vault task" "$(cat "$T/tasks/_epics/$E/EPIC.md")" '`100-alpha`'
c=$(cat "$A/CLAUDE.md")
hasnt "CLAUDE.md does not import the note" "$c" '^@'
has "CLAUDE.md says where the note is" "$c" "The note is \`$AN\`"
check "settings: the same file as an old task's (no additionalDirectories: Claude's trust prompt; the agent gets --add-dir)" cmp -s "$A/.claude/settings.json" "$O/.claude/settings.json"
check "settings: still no task close" jq -e '.permissions.deny | index("Bash(task close:*)")' "$A/.claude/settings.json"
check "settings: nor baton close, however named" jq -e '.permissions.deny | (index("Bash(baton close:*)") and index("Bash(*baton close*)") and index("Bash(*task close*)"))' "$A/.claude/settings.json"
eq "task path: the code folder" "$("$TASK" path 100-alpha 2>/dev/null)" "$A"
out=$(jq -n --arg c "$A/repo-a" '{cwd: $c, source: "startup"}' | bash "$DOT/task/hooks/session-start.sh")
has "a vault task, its epic still in the old layout: the epic's Shared decisions" "$out" "<file path=\"$T/tasks/_epics/$E/EPIC.md\" part="
(cd "$T/projects" && "$TASK" epic new --local "Second epic") >"$T/epic2.out" 2>&1
E2=$(ls "$V/epics" 2>/dev/null | head -1)
EN="$V/epics/$E2/$E2.md" ED="$T/tasks/_epics/$E2"
check "epic new: its note in the vault" test -n "$E2" -a -f "$EN"
check "epic new: its code folder has CLAUDE.md and settings, no EPIC.md" bash -c "test -f '$ED/CLAUDE.md' -a -f '$ED/.claude/settings.json' -a ! -e '$ED/EPIC.md'"
check "epic new: settings with the hooks, no additional directory" bash -c "jq -e '.hooks.SessionStart' '$ED/.claude/settings.json' >/dev/null && ! jq -e '.permissions.additionalDirectories' '$ED/.claude/settings.json'"
hasnt "epic new: CLAUDE.md does not import the note" "$(cat "$ED/CLAUDE.md")" '^@'

cycle() { # code folder, note folder, label: the cycle commands from the code folder, files checked in the note's
    local d=$1 nd=$2 l=$3 out
    (cd "$d" && "$TASK" stage . build && "$TASK" accept . add "it works" --step "run it" &&
        "$TASK" ready . build --note "plan: x" --check "no: small" && "$TASK" approve . &&
        "$TASK" map . add-node api service "The API" && "$TASK" review-finding . add minor x.go "naming" &&
        "$TASK" log "a line from $l") >"$T/cycle-$l.out" 2>&1
    has "$l: the stage in the note's front matter" "$(cat "$nd"/*.md)" '^stage: build$'
    eq "$l: state.json has no stage" "$(jq 'has("stage")' "$nd/.task/state.json" 2>/dev/null)" false
    eq "$l: plan approved" "$(jq -r .plan_approved "$nd/.task/state.json" 2>/dev/null)" true
    eq "$l: a criterion" "$(jq -r '.[0].id' "$nd/.task/acceptance.json" 2>/dev/null)" a1
    eq "$l: a finding" "$(jq -r '.[0].id' "$nd/.task/review.json" 2>/dev/null)" f1
    eq "$l: the map" "$(jq -r '.nodes[0].id' "$nd/.task/map.json" 2>/dev/null)" api
    has "$l: the Log line" "$(cat "$nd"/*.md)" "a line from $l"
    has "$l: the Next step block" "$(cat "$nd"/*.md)" '^- stage build · plan approved'
    out=$(cd "$d" && "$TASK" lint 2>&1)
    hasnt "$l: lint finds the note" "$out" 'no task|not inside'
}
cycle "$A/repo-a" "$V/tasks/100-alpha" vault
check "vault: no .task in the code folder" test ! -e "$A/.task"
cycle "$O/repo-a" "$O" old
out=$("$TASK" status --json 2>/dev/null)
has "status lists the vault task" "$out" '"100-alpha"'
has "status lists the old task" "$out" '"110-old"'
out=$("$TASK" list "$E" --json 2>/dev/null)
has "list by epic: both (wikilink and plain id)" "$out" '100-alpha'
has "list by epic: the old one too" "$out" '110-old'
has "stats sees both" "$("$TASK" stats --json 2>/dev/null)" '"tasks_with_a_stage": 2'

echo "the epic (a5)"
"$TASK" move 100-alpha "$E2" --yes >"$T/move.out" 2>&1
eq "task move: the vault note's epic, a wikilink" "$(fm "$AN" epic)" "\"[[$E2]]\""
hasnt "task move: the old epic's note no longer lists it" "$(sed -n '/^## Tasks/,/^## [^T]/p' "$T/tasks/_epics/$E/EPIC.md")" '`100-alpha`'
view=$(sed -n '/^## Tasks/,/^## [^T]/p' "$EN")
has "the vault epic's Tasks: a Bases view (a6)" "$view" '^```base$'
has "the view: the tasks that link to this epic" "$view" '^    - epic == this$'
hasnt "the view: no generated list, no markers" "$view" '`100-alpha`|tasks:start'
check "the view: the same text as baton's (memory.EpicTasksView)" bash -c "sed -n '/^\`\`\`base\$/,/^\`\`\`\$/p' '$EN' | cmp -s - '$DOT/task/templates/epic-tasks.base.md'"
cp "$EN" "$T/epic-before"
perl -pi -e 's/^ticket: .*/ticket: "-"/' "$AN" # no Azure link to follow: sync keeps the epic it has
"$TASK" epic sync 100-alpha >/dev/null 2>&1
check "epic sync leaves the vault epic's view as it is" cmp -s "$EN" "$T/epic-before"
out=$(jq -n --arg c "$ED" '{cwd: $c, source: "startup"}' | bash "$DOT/task/hooks/session-start.sh")
has "controller in _epics/<id>: the epic's note" "$out" "<file path=\"$EN\">"
out=$(jq -n --arg c "$ED" '{cwd: $c, source: "compact"}' | bash "$DOT/task/hooks/session-start.sh")
has "controller after compact: the epic's note" "$out" "Current epic memory \\($EN"

echo "the agent in a vault task's code folder (a4)"
for src in startup resume clear compact; do
    out=$(jq -n --arg c "$A/repo-a" --arg s "$src" '{cwd: $c, source: $s}' | bash "$DOT/task/hooks/session-start.sh")
    has "SessionStart $src: the whole note" "$out" "<file path=\"$AN\">"
    has "SessionStart $src: the epic's Shared decisions" "$out" "<file path=\"$EN\" part=\"title, Goal, Shared decisions\">"
    has "SessionStart $src: the cycle line" "$out" '^Task cycle now: stage build'
done
# a bare <X>/<X>.md is not a note (f1): a repo's docs/docs.md, the code folder's own <id>.md
mkdir -p "$A/repo-a/docs" && echo "# docs" >"$A/repo-a/docs/docs.md" && echo "# stray" >"$A/100-alpha.md"
out=$(jq -n --arg c "$A/repo-a/docs" '{cwd: $c, source: "startup"}' | bash "$DOT/task/hooks/session-start.sh")
has "from a repo's docs/ (docs/docs.md there): still the vault note" "$out" "<file path=\"$AN\">"
hasnt "docs/docs.md is not taken for the note" "$out" "docs/docs.md"
out=$(jq -n --arg c "$V/tasks/100-alpha" '{cwd: $c, source: "startup"}' | CLAUDE_PROJECT_DIR="$A" bash "$DOT/task/hooks/session-start.sh")
has "cwd in the vault note's folder: the project folder (CLAUDE_PROJECT_DIR) names the note" "$out" "<file path=\"$AN\">"
out=$(jq -n --arg c "$V/tasks/100-alpha" '{cwd: $c, source: "startup"}' | CLAUDE_PROJECT_DIR= bash "$DOT/task/hooks/session-start.sh")
eq "cwd in the vault, no project folder: no note guessed" "$out" ""
echo "# stray" >"$O/110-old.md" # an old task's folder under the code root …/tasks/: its TASK.md, not <id>.md
out=$(jq -n --arg c "$O/repo-a" '{cwd: $c, source: "compact"}' | bash "$DOT/task/hooks/session-start.sh")
has "old task with a stray <id>.md beside TASK.md: TASK.md" "$out" "<file path=\"$O/TASK.md\">"
rm -rf "$A/repo-a/docs" "$A/100-alpha.md" "$O/110-old.md"
out=$(jq -n --arg c "$O/repo-a" '{cwd: $c, source: "startup"}' | bash "$DOT/task/hooks/session-start.sh")
hasnt "old task, startup: not the whole TASK.md (CLAUDE.md imports it)" "$out" "<file path=\"$O/TASK.md\">"
has "old task: its old epic's Shared decisions" "$out" "<file path=\"$T/tasks/_epics/$E/EPIC.md\" part="
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do printf -- '- 2026-01-01 00:%02d filler %s\n' "$i" "$i" >>"$AN"; done
jq -n --arg c "$A/repo-a" --arg f "$AN" '{tool_name: "Edit", cwd: $c, tool_input: {file_path: $f}}' | bash "$DOT/task/hooks/post-tool.sh" >/dev/null
check "PostToolUse on <id>.md: the Log rotates into <id>.log.md" grep -q 'filler 1$' "$V/tasks/100-alpha/100-alpha.log.md"
has "PostToolUse on <id>.md: the pointer is a wikilink" "$(cat "$AN")" '^Older entries: \[\[100-alpha\.log\]\]'
jq -n --arg c "$A/repo-a" '{tool_name: "Bash", cwd: $c, tool_input: {command: "go test ./..."}, tool_response: {stdout: "ok", stderr: ""}}' |
    bash "$DOT/task/hooks/post-tool.sh" >/dev/null
has "PostToolUse: a green test run lands in the note" "$(cat "$AN")" 'tests green in repo-a'
out=$(jq -n --arg c "$A/repo-a" '{cwd: $c}' | bash "$DOT/task/hooks/stop-reminder.sh")
has "Stop: the reminder" "$out" '"decision": "block"'
check "Stop: its marker in the note's .task" bash -c "ls '$V/tasks/100-alpha/.task/' | grep -q '^reminded-build'"

echo "task relink --rename on a vault task: the note's folder takes the new id"
(cd "$T/projects" && "$TASK" new - beta --repo repo-a --no-open) >"$T/beta.out" 2>&1
check "a task with no ticket in the vault" test -f "$V/tasks/beta/beta.md"
"$TASK" relink beta 120 --rename --yes >"$T/relink.out" 2>&1
B="$T/tasks/120-beta" BN="$V/tasks/120-beta/120-beta.md"
check "relink: the note moved with the new id" test -f "$BN" -a ! -e "$V/tasks/beta"
check "relink: the worktree moved" test -e "$B/repo-a/.git"
check "relink: no note in the code folder" test ! -e "$B/TASK.md"
eq "relink: the ticket" "$(fm "$BN" ticket)" "120"
has "relink: the heading" "$(cat "$BN")" '^# 120-beta$'
has "relink: the hook finds the renamed note" "$(jq -n --arg c "$B/repo-a" '{cwd: $c, source: "startup"}' | bash "$DOT/task/hooks/session-start.sh")" "<file path=\"$BN\">"
has "relink: CLAUDE.md names the new note" "$(cat "$B/CLAUDE.md")" "$BN"
eq "relink: the epic from Azure" "$(fm "$BN" epic)" "\"[[$E]]\""
has "relink: CLAUDE.md names that epic" "$(head -1 "$B/CLAUDE.md")" 'RC9 · Test epic'

echo "a writer waiting on a cycle file's lock while its .task/ moves (f3): nothing written to the old place"
S="$T/tasks/130-stale"
cp -R "$O" "$S" && rm -f "$S/repo-a/.git"
perl -MFcntl=:flock -e 'open(my $f, ">>", "$ARGV[0]/.task/acceptance.json.lock") or die; flock($f, LOCK_EX) or die;
    open(my $r, ">", $ARGV[1]); close $r; sleep 1; rename("$ARGV[0]/.task", $ARGV[2]) or die; sleep 1' "$S" "$T/stale.locked" "$T/stale-moved" &
holder=$!
for _ in $(seq 50); do [[ -e $T/stale.locked ]] && break; sleep 0.1; done
out=$(TASK_BATON=0 "$TASK" accept 130-stale add "late" --step "x" 2>&1)
wait "$holder"
has "the waiting writer stops: the notes moved" "$out" 'moved to the vault while this waited'
check "and recreates no .task/ in the old place" test ! -e "$S/.task"
hasnt "nor writes the criterion anywhere" "$(cat "$T/stale-moved/acceptance.json" 2>/dev/null)" '"late"'
rm -rf "$S" "$T/stale-moved" "$T/stale.locked"

echo "task hooks keeps both layouts as they are"
out=$("$TASK" hooks 2>&1)
hasnt "task hooks: nothing to change" "$out" 'would|update'

if [[ -z $BATON ]]; then echo "migrate: skipped (task/tests/vault.sh <baton binary>)"; exit 0; fi
echo "task doctor migrate (a2, a3)"
# 110-old in the older front matter (ADR 0008 in baton): status: in place of stage:, no repos:, the stage in state.json
perl -pi -e 's/^stage: .*/status: active/; $_ = "" if /^repos: /' "$O/TASK.md"
jq '. + {stage: "check"}' "$O/.task/state.json" >"$T/st" && cat "$T/st" >"$O/.task/state.json"
cp -R "$O" "$T/before-old"
out=$("$TASK" doctor migrate 110-old 2>&1)
has "dry run: the steps" "$out" 'move +note'
has "dry run: says so" "$out" 'dry run: nothing changed'
check "dry run: nothing moved" diff -r "$O" "$T/before-old"
printf '{"result":{"agents":[{"name":"t110-impl","agent_status":"working","cwd":"%s"}]}}' "$O/repo-a" >"$HERDR_AGENTS"
touch "$HERDR_UP"
out=$("$TASK" doctor migrate 110-old --apply 2>&1)
has "busy: refused, naming the agent" "$out" 't110-impl'
check "busy: nothing moved" diff -r "$O" "$T/before-old"
printf '{"result":{"agents":[{"name":"t110-impl","agent_status":"idle","cwd":"%s"}]}}' "$O/repo-a" >"$HERDR_AGENTS"
out=$("$TASK" doctor migrate 110-old --apply 2>&1)
has "idle but live: refused too (its session holds the old note) (f2)" "$out" 't110-impl is idle.*--include-idle'
check "idle: nothing moved" diff -r "$O" "$T/before-old"
out=$("$TASK" doctor migrate --all --apply --include-idle 2>&1)
has "--include-idle: migrated, the session listed to restart" "$out" 'restart these sessions now.*t110-impl'
echo '{"result":{"agents":[]}}' >"$HERDR_AGENTS"
ON="$V/tasks/110-old/110-old.md"
check "--apply: the note moved" test -f "$ON" -a ! -e "$O/TASK.md"
check "--apply: .task moved" test -s "$V/tasks/110-old/.task/state.json" -a ! -e "$O/.task"
check "--apply: the worktree stayed" test -e "$O/repo-a/.git"
eq "--apply: epic as a wikilink" "$(fm "$ON" epic)" "\"[[$E]]\""
hasnt "--apply: CLAUDE.md no longer imports" "$(cat "$O/CLAUDE.md")" '^@TASK.md$'
check "--apply: settings.json left as it was" cmp -s "$O/.claude/settings.json" "$T/before-old/.claude/settings.json"
has "--apply: logged" "$(cat "$ON")" 'notes moved to the vault'
check "--apply: the old epic moved too" test -f "$V/epics/$E/$E.md" -a ! -e "$T/tasks/_epics/$E/EPIC.md"
check "--apply: the epic's code folder stays" test -f "$T/tasks/_epics/$E/CLAUDE.md"
has "--apply: the moved epic's Tasks block became the view (a7)" "$(cat "$V/epics/$E/$E.md")" '^    - epic == this$'
hasnt "--apply: no generated block left" "$(cat "$V/epics/$E/$E.md")" 'tasks:start'
eq "--apply: the task's stage in the front matter, from state.json" "$(fm "$ON" stage)" check
hasnt "--apply: no status line" "$(sed -n '2,/^---$/p' "$ON")" '^status: '
eq "--apply: repos in the front matter" "$(fm "$ON" repos)" '[repo-a]'
eq "--apply: state.json without a stage" "$(jq 'has("stage")' "$V/tasks/110-old/.task/state.json")" false
check "--apply: the vault's Bases file" test -s "$V/bases/tasks.base"
out=$(jq -n --arg c "$O/repo-a" '{cwd: $c, source: "startup"}' | bash "$DOT/task/hooks/session-start.sh")
has "the migrated task's agent: the whole note" "$out" "<file path=\"$ON\">"
has "the migrated task's agent: its epic's note in the vault" "$out" "<file path=\"$V/epics/$E/$E.md\" part="
out=$("$TASK" doctor migrate --all 2>&1)
hasnt "again: nothing to do" "$out" 'step\(s\)|move  '
out=$("$TASK" hooks 2>&1)
hasnt "after migrate, task hooks has nothing to change (bash and baton write the same)" "$out" 'would|update'
out=$(cd "$O/repo-a" && "$TASK" stage . 2>&1)
has "the migrated task works from its code folder (its stage from the front matter)" "$out" 'check'

echo "the vault as an Obsidian graph (a7)"
dangling=""
while IFS= read -r f; do
    e=$(fm "$f" epic | tr -d '"[]')
    [[ -z $e || $e == - ]] && continue
    [[ -f $V/epics/$e/$e.md ]] || dangling+=" $f→$e"
done < <(find "$V/tasks" -name '*.md' ! -name '*.log.md' -path '*/tasks/*/*')
eq "every epic link resolves to a note in the vault" "$dangling" ""
eq "no code in the vault" "$(find "$V" -name .git | wc -l | tr -d ' ')" 0

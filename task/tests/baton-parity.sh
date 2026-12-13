#!/opt/homebrew/bin/bash
# Parity of task v2's Fase 2: the same commands through the bash path (TASK_BATON=0, root a) and through baton (root
# b, a copy of a), compared after each one: stdout, stderr, exit code and the task's files (TASK.md, LOG.md, .task/),
# with the roots and the times masked; stderr as a set of lines (an effect's message, run by the bash after baton
# exits, comes after baton's last line instead of before it). On a difference it shows the diff and carries on from
# the bash side's files.
#
#   task/tests/baton-parity.sh <baton binary> [task|direct]
#     task    (default) b is `task` with TASK_BATON=1: baton plus the effects the bash runs (the real path)
#     direct  b is the baton binary itself (no effects run: the exits, park and close, differ)
set -uo pipefail
DOT=$(cd "$(dirname "$0")/../.." && pwd)
BATON=$(cd "$(dirname "$1")" && pwd)/$(basename "$1") MODE=${2:-task}
TASK="$DOT/bin/task"
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/parity.XXXXXX")" && pwd -P)
PASS=0 FAIL=0
trap 'if [[ $FAIL -eq 0 ]]; then rm -rf "$T"; echo "── $PASS ok"; else echo "── $PASS ok, $FAIL failed (kept: $T)"; false; fi' EXIT
mkdir -p "$T"/{a,b,bin,cache}
for x in a b; do
    printf 'TASK_ROOT="%s"\nTASK_REPOS_DIR="%s"\nTASK_PROJECT_DIRS=()\n' "$T/$x" "$T/projects" >"$T/config-$x.sh"
done
printf '#!/bin/bash\nexit 1\n' >"$T/bin/herdr"
chmod +x "$T/bin/herdr"
export XDG_CACHE_HOME="$T/cache" HERDR_BIN_PATH="$T/bin/herdr" TASK_DOTFILES="$DOT" \
    TASK_DIRENV=0 TASK_NOTIFY=0 TASK_CYCLE_ROLES=0 TASK_VISUAL=0 PATH="$T/bin:$PATH" TASK_LOG_KEEP=4 \
    BATON_ROOTS="$T/b" BATON_PROG=task TASK_PREFLIGHT=off COLUMNS=1000 TASK_CLAUDE_DIRS="$T/claude" \
    BATON_CONFIG="$T/no-config.toml" # never this machine's ~/.config/baton/config.toml
unset TASK_PERSONAL_ROOT HERDR_ENV
mkdir -p "$T/a/t1"
sed -e 's/{{TICKET}}/-/' -e 's/{{TITLE}}/Parity task/' -e 's/{{EPIC}}/-/' -e 's/{{DATE}}/2026-12-12/' -e 's/{{LABEL}}/t1/' \
    -e 's/{{NOW}}/2026-12-12 10:00/' "$DOT/task/templates/TASK.md" >"$T/a/t1/TASK.md"
perl -0pi -e 's/## Next step\n\n/## Next step\nWrite the code.\n/' "$T/a/t1/TASK.md"
git init -q -b feature/t1 "$T/a/t1/repo" && git -C "$T/a/t1/repo" commit -q --allow-empty -m init
cp -R "$T/a/t1" "$T/b/t1"

mask() { # root -> stdin with the root and the times masked
    sed -E -e "s#$T/[ab]#ROOT#g" -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{4}/AT/g' \
        -e 's/"ts": ?[0-9]+/"ts":TS/g' -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}/STAMP/g' \
        -e 's/"idle_s": [0-9]+/"idle_s": N/g' # seconds since the last write: they move between the two runs
}
n=0
same() { # description, command args… : run both, compare stdout, stderr, exit code and the task folder
    local d=$1 oa ob ea eb ca cb fa fb
    shift
    n=$((n + 1))
    oa=$(cd "$T/a/t1" && TASK_CONFIG="$T/config-a.sh" TASK_BATON=0 "$TASK" "$@" 2>"$T/ea") ca=$?
    if [[ $MODE == direct ]]; then ob=$(cd "$T/b/t1" && "$BATON" "$@" 2>"$T/eb") cb=$?
    else ob=$(cd "$T/b/t1" && TASK_CONFIG="$T/config-b.sh" TASK_BATON=1 TASK_BATON_BIN="$BATON" "$TASK" "$@" 2>"$T/eb") cb=$?; fi
    ea=$(mask <"$T/ea" | sort) eb=$(mask <"$T/eb" | sort)
    oa=$(mask <<<"$oa") ob=$(mask <<<"$ob")
    fa=$(cd "$T/a/t1" && for f in TASK.md LOG.md .task/*.json; do [[ -f $f ]] && { echo "== $f"; mask <"$f"; }; done)
    fb=$(cd "$T/b/t1" && for f in TASK.md LOG.md .task/*.json; do [[ -f $f ]] && { echo "== $f"; mask <"$f"; }; done)
    if [[ $oa == "$ob" && $ea == "$eb" && $ca == "$cb" && $fa == "$fb" ]]; then
        PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$d"
    else
        FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m %s\n' "$d"
        [[ $ca == "$cb" ]] || echo "    exit: bash $ca, baton $cb"
        [[ $oa == "$ob" ]] || diff <(echo "$oa") <(echo "$ob") | sed 's/^/    out /' | head -20
        [[ $ea == "$eb" ]] || diff <(echo "$ea") <(echo "$eb") | sed 's/^/    err /' | head -20
        [[ $fa == "$fb" ]] || diff <(echo "$fa") <(echo "$fb") | sed 's/^/    file /' | head -30
        # carry on from the bash side's files so one difference does not repeat
        rm -rf "$T/b/t1" && cp -R "$T/a/t1" "$T/b/t1"
    fi
}

brief() { # description, what: the briefing a role gets (cycle_briefing, run by the bash) and baton's on the same files
    local d=$1 a b
    n=$((n + 1))
    a=$(cd "$T/a/t1" && TASK_CONFIG="$T/config-a.sh" TASK_BATON=0 "$TASK" __briefing t1 "$2" 2>&1 | mask)
    b=$(cd "$T/a/t1" && BATON_ROOTS="$T/a" "$BATON" __briefing t1 "$2" 2>&1 | mask)
    if [[ $a == "$b" ]]; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m briefing: %s\n' "$d"
    else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m briefing: %s\n' "$d"; diff <(echo "$a") <(echo "$b") | sed 's/^/    /' | head -20; fi
}

same "stage shown before any" stage t1
same "stage --json before any" stage t1 --json
same "first stage" stage . build
brief "build, the plan" build
same "accept add" accept t1 add "the thing works" --step "run it" --step "see it"
same "accept add 2" accept . add "the docs say how"
same "accept list" accept t1 list
same "accept list --json" accept t1 list --json
same "ready build (plan)" ready . build --note "plan: x" --check "no: small"
same "ready build again (same proposal)" ready . build --note "plan: x" --check "no: small"
same "stage --json with a proposal" stage t1 --json
same "stage --check at the plan gate" stage t1 --check "yes: risky"
same "approve" approve .
brief "plan approved" plan-approved
same "approve outside build fails later; now --check" stage t1 --check no
same "map add-node" map t1 add-node api service "The API" --summary "routes" --link "http://x"
same "map add-node 2" map t1 add-node db data "DB" --status doing
same "map add-node bad kind" map t1 add-node x nope "X"
same "map add-edge" map t1 add-edge api db
same "map add-edge again" map t1 add-edge api db
same "map add-edge cycle" map t1 add-edge db api
same "map set" map t1 set db failed
same "map order" map t1 order
same "map order --json" map t1 order --json
same "map show" map t1 show
same "map mermaid" map t1 mermaid
same "stage --check yes" stage t1 --check yes
same "ready check (build done)" ready . check --note "built"
brief "check" check
same "finding add blocking" review-finding t1 add blocking repo/x.go:12 "nil deref"
same "finding add minor" review-finding . add minor y.go "naming"
same "finding list" review-finding t1 list
same "finding list --json" review-finding t1 list --json
same "finding bad severity" review-finding t1 add major y.go "x"
same "ready check: blocking → build" ready . check --note "review done"
brief "back from check, with findings" build
same "finding set" review-finding t1 set f1 fixed
same "finding set missing" review-finding t1 set f9 fixed
same "ready check again" ready . check
same "ready check: review done" ready . check --note "all good" --json
brief "test" test
same "accept pass" accept t1 pass a1 --note "ran it"
same "accept fail" accept t1 fail a2 --note "missing"
same "accept pass missing" accept t1 pass a9
same "ready ship with a failure" ready . ship --note "evidence"
same "stage ship" stage t1 ship
brief "ship" ship
same "ship → build: a PR round" ready t1 build --note "PR round: rename"
same "unusual step, no terminal" stage t1 "done"
same "stage paused" stage t1 paused
same "stage back to build" stage t1 build
same "accept rm" accept t1 rm a2
same "log" log "free text"
same "log with id" log t1 "more text"
for i in 1 2 3 4 5; do same "log $i (rotation)" log t1 "entry $i"; done
same "lint" lint t1
same "lint here" lint
same "approve outside build" stage t1 check --yes
same "approve: not in build" approve t1
same "bad stage" stage t1 bogus
same "ready without next" ready t1
same "unknown task" stage nope
same "compact-memory dry run" compact-memory --dry-run t1
same "compact-memory" compact-memory t1

# Fase 2b: the reads (no herdr here: the snapshot is empty; idle_s from the files' mtimes, masked)
same "status" status
same "status --json" status --json
same "status --all --json" status --all --json
same "status of an epic that does not exist" status nope
TASK_PR_CACHE_ONLY=1 same "status --pr --json (cache only)" status --pr --json
TASK_PR_CACHE_ONLY=1 same "status --pr (cache only)" status --pr
same "list" list
same "list --json" list --json
same "list --all --json" list --all --json
same "stats --json" stats --json
same "stats" stats
same "map render, too small: the work order only" map t1 render --no-color --cols 30 --lines 4

# the cycle summary (hooks, briefings): cycle-summary.sh in both modes, after a cycle with criteria and findings
for m in line block brief; do
    a=$(TASK_BATON=0 bash "$DOT/task/cycle-summary.sh" --$m "$T/a/t1" 2>&1 | mask)
    b=$(TASK_BATON=1 TASK_BATON_BIN="$BATON" bash "$DOT/task/cycle-summary.sh" --$m "$T/b/t1" 2>&1 | mask)
    if [[ $a == "$b" ]]; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m summary --%s\n' "$m"
    else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m summary --%s\n' "$m"; diff <(echo "$a") <(echo "$b") | sed 's/^/    /' | head -20; fi
done

# a task of the other space named by id from the work root, with the role effects on (f1 of the check): the effects
# run in the task's space, as cycle_id does on the bash path, and the effects file is gone even when one fails
if [[ $MODE == task ]]; then
    for x in sa sb; do
        mkdir -p "$T/$x"/{w,p,tmp}
        printf 'TASK_ROOT="%s"\nTASK_PERSONAL_ROOT="%s"\nTASK_REPOS_DIR="%s"\nTASK_PROJECT_DIRS=()\n' \
            "$T/$x/w" "$T/$x/p" "$T/projects" >"$T/config-$x.sh"
        mkdir -p "$T/$x/p/pt1"
        sed -e 's/{{TICKET}}/-/' -e 's/{{TITLE}}/Personal/' -e 's/{{EPIC}}/-/' -e 's/{{DATE}}/2026-12-12/' \
            -e 's/{{LABEL}}/pt1/' -e 's/{{NOW}}/2026-12-12 10:00/' \
            -e 's/^tags:/session_reviewer: 00000000-0000-0000-0000-000000000001\ntags:/' \
            "$DOT/task/templates/TASK.md" >"$T/$x/p/pt1/TASK.md"
        (cd "$T/$x/p/pt1" && TASK_CONFIG="$T/config-$x.sh" TASK_BATON=0 "$TASK" stage . build && \
            TASK_CONFIG="$T/config-$x.sh" TASK_BATON=0 "$TASK" stage . check) >/dev/null 2>&1
    done
    run_s() { # sa|sb TASK_BATON
        (cd "$T/$1/w" && TASK_CONFIG="$T/config-$1.sh" TASK_BATON=$2 TASK_BATON_BIN="$BATON" TASK_CYCLE_ROLES=1 \
            TMPDIR="$T/$1/tmp" "$TASK" ready pt1 check --note reviewed 2>"$T/$1.err" >/dev/null)
        echo "rc $?"
        cat "$T/$1/p/pt1/.task/state.json" "$T/$1/p/pt1/TASK.md" | sed "s#$T/s[ab]#$T/a#g" | mask
        sort "$T/$1.err"
        echo "temp files left: $(find "$T/$1/tmp" -type f | wc -l)"
    }
    a=$(run_s sa 0) b=$(run_s sb 1)
    if [[ $a == "$b" ]]; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m ready <id> of the other space, roles on\n'
    else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m ready <id> of the other space, roles on\n'; diff <(echo "$a") <(echo "$b") | sed 's/^/    /' | head -20; fi
fi

# config.toml (ADR 0006 in baton): its [[spaces]] in place of BATON_ROOTS give the same reads; with BATON_ROOTS set the
# environment wins and a file naming other roots changes nothing (the bash task's case).
if [[ $("$BATON" help 2>/dev/null) == *$'\n  config '* ]]; then # not grep -q: with pipefail its early exit fails the pipe
    printf '[[spaces]]\nname = "work"\nroot = "%s"\n' "$T/b" >"$T/config.toml"
    printf '[[spaces]]\nname = "work"\nroot = "%s"\n' "$T/elsewhere" >"$T/config-other.toml" # no t1 there: it would fail if the file won
    cfg() { # description, command args…: BATON_ROOTS and no file, against the file alone and against env + another file
        local d=$1 a b c
        shift
        a=$(cd "$T/b/t1" && "$BATON" "$@" 2>&1 | mask; echo "rc ${PIPESTATUS[0]}")
        b=$(cd "$T/b/t1" && env -u BATON_ROOTS BATON_CONFIG="$T/config.toml" "$BATON" "$@" 2>&1 | mask; echo "rc ${PIPESTATUS[0]}")
        c=$(cd "$T/b/t1" && BATON_CONFIG="$T/config-other.toml" "$BATON" "$@" 2>&1 | mask; echo "rc ${PIPESTATUS[0]}")
        if [[ $a == "$b" && $a == "$c" ]]; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m config.toml: %s\n' "$d"
        else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m config.toml: %s\n' "$d"
            diff <(echo "$a") <(echo "$b") | sed 's/^/    file /' | head -10
            diff <(echo "$a") <(echo "$c") | sed 's/^/    env+file /' | head -10; fi
    }
    cfg "list --all --json" list --all --json
    cfg "status --all --json" status --all --json
    cfg "stage by id" stage t1 --json
    cfg "accept list by id" accept t1 list --json
    printf 'mux = "screen"\n' >"$T/config-bad.toml"
    e=$(cd "$T/b/t1" && BATON_CONFIG="$T/config-bad.toml" "$BATON" stage t1 2>&1; echo "rc $?")
    if [[ $e == *"$T/config-bad.toml"*'mux = "screen"'* && $e == *"rc 1" ]]; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m config.toml: an invalid file stops a command, naming it\n'
    else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m config.toml: an invalid file stops a command, naming it — %s\n' "$e"; fi
    # the hooks discard baton's stderr, so the Stop hook is where a broken file surfaces: once, then the usual reminder
    stop() { jq -nc --arg c "$T/b/t1" '{cwd: $c}' | TASK_STOP_HOOK=on TASK_BATON_BIN="$BATON" BATON_CONFIG="$T/config-bad.toml" bash "$DOT/task/hooks/stop-reminder.sh" | jq -r '.reason // ""'; }
    r1=$(stop) r2=$(stop)
    if [[ $r1 == *"baton's config is invalid"*'mux = "screen"'* && $r2 != *"config is invalid"* ]]; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m config.toml: the Stop hook says once that the file is invalid\n'
    else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m config.toml: the Stop hook says once that the file is invalid — %s | %s\n' "$r1" "$r2"; fi
fi

# An older baton in PATH (a 2a one: no status, list, stats or tracker): those stay on the bash path instead of failing,
# unless TASK_BATON=1 (an error naming the missing command).
cat >"$T/bin/baton-old" <<'OLD'
#!/bin/bash
[[ $1 == help ]] && { printf 'baton\n\nCommands:\n  log [<dir|id>] "<text>"\n  map <id|.> add-node …\n  stage <id|.>\n'; exit 0; }
echo "baton: unknown command \"$1\" (baton help)" >&2
exit 1
OLD
chmod +x "$T/bin/baton-old"
old() { # description, command args…: an unset TASK_BATON with the old baton gives what TASK_BATON=0 gives
    local d=$1 a b
    shift
    a=$(cd "$T/a/t1" && TASK_CONFIG="$T/config-a.sh" TASK_BATON=0 "$TASK" "$@" 2>&1 | mask; echo "rc ${PIPESTATUS[0]}")
    b=$(cd "$T/a/t1" && env -u TASK_BATON TASK_CONFIG="$T/config-a.sh" TASK_BATON_BIN="$T/bin/baton-old" "$TASK" "$@" 2>&1 | mask
        echo "rc ${PIPESTATUS[0]}")
    if [[ $a == "$b" ]]; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m old baton: %s\n' "$d"
    else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m old baton: %s\n' "$d"; diff <(echo "$a") <(echo "$b") | sed 's/^/    /' | head -10; fi
}
old "status --json on the bash path" status --json
old "status on the bash path" status
old "list --json on the bash path" list --json
old "map render on the bash path" map t1 render --no-color --cols 30 --lines 4
e=$(cd "$T/a/t1" && TASK_CONFIG="$T/config-a.sh" TASK_BATON=1 TASK_BATON_BIN="$T/bin/baton-old" "$TASK" status 2>&1; echo "rc $?")
if [[ $e == *"has no 'status' (an older baton"* && $e == *"rc 1" ]]; then PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m old baton: TASK_BATON=1 status fails, naming it\n'
else FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m old baton: TASK_BATON=1 status fails, naming it — %s\n' "$e"; fi

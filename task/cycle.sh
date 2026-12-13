# shellcheck shell=bash
# Task cycle: build → check → ship (a colleague PR round goes back to build), exits done / discarded / paused. The machine state lives in <task>/.task/state.json and only `task` writes it, under an exclusive lock
# (flock); TASK.md stays the agents' memory. The change map (<task>/.task/map.json, task/map.py) shows what the change
# touches and what depends on what. Panels: `task cycle <id> --watch` and `task map <id> render --watch`, opened next
# to the implementer by the task's control tab (TASK_CYCLE=1).
#
#   state.json  {stage, stage_log: [{stage, from, at, ts, by}], ready: {next, from, at, ts, note, kind} | null, rounds,
#                plan_approved, check: yes|no, check_why, check_phase: review|test, env_blocked: [..]}
#   check (proportional check, 2026-12-04): the implementer's plan says whether the change needs the check (reviewer +
#   tester) — `task ready . build --note "plan: …" --check "no: <why>"` —, the user's approval stores it (y, or task
#   approve --check yes|no; k in the panel flips it at the gate; task stage --check overrides it any time). With
#   check no, `task ready . check` goes straight to ship (logged).
# The cycle (simplification 2026-12-02): build → check → ship; exits done / discarded / paused. Two user gates: the
# plan (task ready . build --note "plan: …" → y) and ship (after a clean check). build → check and every way back to
# build (a blocking finding, a failed test, a colleague's PR round) happen by themselves.
#   map.json    {nodes: [{id, kind, label, summary, status, link}], edges: [{from, to}]}   (from depends on to)

CYCLE_STAGES=(build check ship)
CYCLE_EXITS=(done discarded paused)
# Portuguese exits written before the panels went English (2026-11-30) still read: normalized on read and on the next
# write (task migrate-stage --lang-en rewrites them all at once)
# Older values still read: Portuguese exits and the 6-stage cycle (plan/dev/docs → build, review/test → check, pr → ship)
CYCLE_EN_JQ='def en: ({"descartada": "discarded", "pausada": "paused", "plan": "build", "dev": "build", "docs": "build",
        "review": "check", "test": "check", "pr": "ship"}[.] // .);
    def opt_en: if . == null then . else en end;
    (if has("stage") then .stage |= opt_en else . end) | .stage_log |= ((. // []) | map(.stage |= opt_en | .from |= opt_en)) |
    .ready |= (if . == null then . else (.next |= opt_en | .from |= opt_en) end)'
cycle_norm() {
    case $1 in descartada) echo discarded ;; pausada) echo paused ;; plan | dev | docs) echo build ;; review | test) echo check ;;
    pr) echo ship ;; *) echo "$1" ;; esac
}
CYCLE_STAGE_COLOR=( # one color per stage, everywhere (strip, labels)
    [0]=$'\033[38;2;41;184;219m' [1]=$'\033[38;2;255;192;102m' [2]=$'\033[38;2;152;195;121m'
)

cycle_valid() { local s; for s in "${CYCLE_STAGES[@]}" "${CYCLE_EXITS[@]}"; do [[ $1 == "$s" ]] && return 0; done; return 1; }
cycle_index() { local i; for i in "${!CYCLE_STAGES[@]}"; do [[ ${CYCLE_STAGES[$i]} == "$1" ]] && { echo "$i"; return 0; }; done; echo -1; }

cycle_id() { # id or "." (the task of the current folder) -> task id (and the space switched to it)
    local id=$1
    if [[ $id == . || -z $id ]]; then
        id=$(task_of_path "$PWD")
        [[ -n $id ]] || die "not inside a task folder: give the task id"
    fi
    require_task "$id"
    CYCLE_ID=$id
}

state_file() { printf '%s/.task/state.json' "$(task_note_dir "$1")"; }
map_file() { printf '%s/.task/map.json' "$(task_note_dir "$1")"; }

with_lock() { # file cmd… : runs cmd holding an exclusive lock on file.lock (flock(2), 10 s timeout)
    local lock="$1.lock" fd rc=0
    shift
    mkdir -p "${lock%/*}"
    exec {fd}>>"$lock"
    if command -v flock >/dev/null; then
        flock -w 10 "$fd" || die "busy: $lock"
    else # macOS has no flock(1): perl takes flock(2) on the fd bash holds; the lock lives until bash closes it
        perl -MFcntl=:flock -e 'open(my $f, ">>&=", $ARGV[0]) or die "fd: $!\n"; $SIG{ALRM} = sub { die "timeout\n" };
            alarm 10; flock($f, LOCK_EX) or die "flock: $!\n"' "$fd" || die "busy: $lock"
    fi
    # the lock file moved while we waited (baton doctor migrate moves .task/ into the vault under this lock): the
    # path is stale, and writing there would recreate an old .task/ that the vault's then shadows (nothing written)
    perl -e 'open(my $f, ">>&=", $ARGV[0]) or exit 1; my @a = stat($f); my @b = stat($ARGV[1]) or exit 1;
        exit(($a[0] == $b[0] && $a[1] == $b[1]) ? 0 : 1)' "$fd" "$lock" ||
        { exec {fd}>&-; die "the task's notes moved to the vault while this waited ($lock): run it again"; }
    "$@" || rc=$?
    exec {fd}>&-
    return "$rc"
}

state_read() { # id -> state JSON (a fresh one when the task has none yet); its stage is the note's front matter one
    # (task/stage.sh: an older note's comes from state.json, done when its status says so; a note without front
    # matter keeps state.json's)
    local f md st s
    f=$(state_file "$1")
    if [[ -s $f ]]; then st=$(jq "$CYCLE_EN_JQ" "$f"); else st='{"stage": null, "stage_log": [], "ready": null, "rounds": 0}'; fi
    md=$(task_md "$1")
    note_scan "$md"
    if ((!NOTE_FM)); then printf '%s\n' "$st"; return; fi
    s=$(note_stage "$md" "$(jq -r '.stage // ""' <<<"$st")" scanned)
    jq --arg s "$s" '{stage: (if $s == "" then null else $s end)} + del(.stage)' <<<"$st" # first, as baton's
}

state_apply() { # id [jq args…] filter: read-modify-write; call it under with_lock. The stage goes to the note's
    # front matter (one writer, as baton's store.UpdateState; an older note's status: line becomes stage:) and
    # leaves state.json; a note without front matter keeps it in state.json
    local id=$1 f tmp md old new s
    shift
    f=$(state_file "$id")
    mkdir -p "${f%/*}"
    tmp=$(mktemp "${f%/*}/.state.XXXXXX")
    old=$(state_read "$id")
    if ! new=$(jq --arg now "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$@" <<<"$old"); then rm -f "$tmp"; return 1; fi
    md=$(task_md "$id")
    note_scan "$md"
    if ((NOTE_FM)); then
        # a transition that kept the stage leaves the note's as it is now (it was read without the note's lock)
        s=$(jq -r '.stage // ""' <<<"$new")
        fm_stage_write "$md" "$s" "$([[ $s == "$(jq -r '.stage // ""' <<<"$old")" ]] && echo kept)" ||
            { rm -f "$tmp"; return 1; }
        new=$(jq 'del(.stage)' <<<"$new")
    fi
    printf '%s\n' "$new" >"$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

cycle_label() { # id -> "<task label> · <stage>[ rN]", "<task label> · stage not set", or the plain label on an exit
    local id=$1 st s r
    st=$(state_read "$id")
    s=$(jq -r '.stage // ""' <<<"$st")
    r=$(jq -r '.rounds // 0' <<<"$st")
    if [[ -z $s ]]; then printf '%s · stage not set' "$(task_label "$id")"; return; fi
    [[ $s == paused ]] && { printf '%s · paused' "$(task_label "$id")"; return; }
    if [[ $(cycle_index "$s") -lt 0 ]]; then task_label "$id"; return; fi
    printf '%s · %s' "$(task_label "$id")" "$s"
    ((r > 0)) && printf ' r%s' "$r"
    return 0
}

cycle_relabel() { # id: the task's own workspace reports its stage / needs_you as sidebar metadata on every stage
    # change, approval and open (whatever TASK_CYCLE says: visual_report has its own TASK_VISUAL switch); the label
    # stays the plain name: the sidebar draws the stage as a colored bar (task/visual.sh)
    visual_report "$1"
}

task_log() { mem_log "$(task_md "$1")" "$2"; next_refresh "$1"; }

TASK_CYCLE_SUMMARY="${TASK_MEMORY_PY%/*}/cycle-summary.sh"
next_refresh() { # id: rewrites the generated block under TASK.md's "## Next step" (stage, pending criteria, open
    # findings, PR) from .task/; the agent's own lines above it stay. Every task_log calls it, so stage, ready,
    # approve, accept, review-finding and the PR round keep it current.
    local d md
    md=$(task_md "$1"); d=${md%/*}
    [[ -f $md && -s $d/.task/state.json ]] || return 0
    bash "$TASK_CYCLE_SUMMARY" --block "$d" 2>/dev/null | mem next "$md" 2>/dev/null || true
}

cycle_step_ok() { # prev next [check] -> 0 for a usual transition: build → check → ship (build → ship with check no),
    # back to build from check or ship (a new round), any → paused / discarded, done only from ship; from no stage or
    # from paused anything goes
    local p=$1 n=$2
    [[ ${3:-} == no && $p:$n == build:ship ]] && return 0
    [[ -z $p || $p == paused || $p == "$n" || $n == paused || $n == discarded ]] && return 0
    [[ $n == done ]] && { [[ $p == ship ]]; return; }
    case "$p:$n" in build:check | check:ship | check:build | ship:build) return 0 ;; esac
    return 1
}

cycle_ask() { # question -> 0 on y (only with a terminal; without one the answer is "yes, with the warning shown")
    local a
    [[ -t 0 && -r /dev/tty ]] || return 0
    read -rp "$1 [y/N] " a </dev/tty || return 1
    [[ $a == y || $a == Y ]]
}

outward_ask() { # question -> 0 only on a terminal y: for anything that writes to GitHub/Azure (never yes by default)
    [[ -t 0 && -r /dev/tty ]] || return 1
    cycle_ask "$1"
}

check_parse() { # "yes" | "no" | "no: why" -> sets CHECK_V (yes|no) and CHECK_WHY; dies on anything else
    CHECK_V=$(tr '[:upper:]' '[:lower:]' <<<"${1%%:*}" | tr -d ' ') CHECK_WHY=""
    [[ $1 == *:* ]] && CHECK_WHY=$(sed 's/^ *//' <<<"${1#*:}")
    [[ $CHECK_V == yes || $CHECK_V == no ]] || die "--check: yes or no (optionally \"no: <why>\")"
}

cycle_set_check() { # id yes|no why by: the check decision (at the plan gate it also changes the proposal)
    local id=$1 v=$2 why=$3 by=$4
    [[ -n $why ]] || why="set by the $by" # (the implementer's reason no longer applies)
    with_lock "$(state_file "$id")" state_apply "$id" --arg v "$v" --arg w "$why" '.check = $v | .check_why = $w |
        (if (.ready.kind // "") == "plan" then .ready.check = $v | .ready.check_why = $w else . end)'
    task_log "$id" "check: $v — $why"
}

cmd_stage() { # <id|.> [stage] [--check yes|no[: why]] [--yes] [--json]: show or set the stage (the user's confirmation;
    # clears `ready`); --check overrides the plan's check decision
    if baton_on; then baton_cmd stage "$@"; return 0; fi
    local id="" s="" json=0 yes=0 chk="" prev
    while (($#)); do
        case $1 in --json) json=1 ;; --yes | -y) yes=1 ;; --check) chk=${2:-}; shift ;; *) if [[ -z $id ]]; then id=$1; else s=$1; fi ;; esac
        shift
    done
    cycle_id "$id"
    id=$CYCLE_ID
    if [[ -n $chk ]]; then check_parse "$chk"; cycle_set_check "$id" "$CHECK_V" "$CHECK_WHY" "${TASK_STAGE_BY:-user}"; fi
    if [[ -n $s ]]; then
        s=$(cycle_norm "$s")
        cycle_valid "$s" || die "stage '$s': one of ${CYCLE_STAGES[*]} or an exit: ${CYCLE_EXITS[*]}"
        prev=$(state_read "$id" | jq -r '.stage // ""')
        if ! cycle_step_ok "$prev" "$s" "$(state_read "$id" | jq -r '.check // "yes"')"; then # unusual: warn and ask, never refuse
            warn "$(task_label "$id"): $prev → $s is not a usual step (build → check → ship, back to build, done only from ship)"
            ((yes)) || cycle_ask "move anyway?" || { info "stage unchanged ($prev)"; return 0; }
        fi
        with_lock "$(state_file "$id")" state_apply "$id" --arg s "$s" --arg by "${TASK_STAGE_BY:-user}" '
            ((.stage == "check" or .stage == "ship") and $s == "build") as $back |
            .rounds = ((.rounds // 0) + (if $back then 1 else 0 end)) |
            # a round back from check keeps the approved plan (findings, a failed test); a colleague PR round (from
            # ship) or a first stage needs a plan approval again
            .plan_approved = (if .stage == null or (.stage == "ship" and $s == "build") then false else (.plan_approved // false) end) |
            .check_phase = (if $s == "check" then "review" else null end) | .env_blocked = [] |
            .stage_log = ((.stage_log // []) + [{stage: $s, from: .stage, at: $now, ts: (now | floor), by: $by}]) |
            .stage = $s | .ready = null'
        [[ $prev != "$s" ]] && task_log "$id" "stage: ${prev:-none} → $s"
        if [[ $s == ship && $prev != ship ]] && ! accept_all_pass "$id"; then # the ship gate warns, never refuses
            warn "$(task_label "$id"): acceptance $(accept_count "$id") passing (task accept $id list)"
            task_log "$id" "ship with acceptance $(accept_count "$id") passing"
        fi
        cycle_relabel "$id"
        [[ $prev != "$s" ]] && cycle_roles "$id" "$prev" "$s"
        cycle_exit "$id" "$s" "$yes"
    fi
    if ((json)); then state_read "$id" | jq -c --arg id "$id" '{id: $id} + .'
    else info "$(task_label "$id"): $(state_read "$id" | jq -r '(.stage // "stage not set (task stage '"$id"' <stage>)") + (if .ready then " · ready for \(.ready.next) (task stage '"$id"' \(.ready.next))" else "" end)')"; fi
}

cycle_role_of() { case $1 in check) echo reviewer ;; build | ship) echo implementer ;; esac; } # check: the tester follows the reviewer

cycle_briefing() { # id stage|plan-approved|test -> the message a role gets when its part starts. A baton that runs the
    # preflight writes it (with the role's brief from ~/.config/baton/config.toml); the bash adds TASK_BRIEF_<role>
    local id=$1 s=$2 r what f extra
    if baton_on preflight; then baton_run __briefing "$id" "$s"; return; fi
    r=$(state_read "$id" | jq -r '.rounds // 0')
    case $s in
    build)
        f=$(cycle_findings_text "$id")
        if [[ $(state_read "$id" | jq -r '.plan_approved // false') == true ]]; then
            what="this round comes back from the check; the plan stays approved. Fix what came back${f:+ — these findings first: $f} (a failed test: its reproduction is in TASK.md's Log or LOG.md), then task ready . check: the check starts by itself."
        else
            what="write the plan in TASK.md (a \"## Plan\" section, in the user's language, usually Brazilian Portuguese) and the acceptance criteria with task accept . add \"<criterion>\" --step \"<how to verify>\"… (from the QA card when there is one; the \"## Acceptance\" section of TASK.md is just the line: task accept . list — an older Markdown list there is converted now). The plan also says whether the change needs the check (a fresh reviewer, then the tester): yes when it is large or risky, touches money, data or infra, or several systems; no for a small, local, low-risk change — with one line why. Then run task ready . build --note \"plan: <one line>\" --check \"yes|no: <why>\" and wait: the user approves the plan and the check decision (gate 1). After the approval you code, test and document without asking again."
        fi ;;
    plan-approved)
        if [[ $(state_read "$id" | jq -r '.check // "yes"') == no ]]; then
            what="the user approved the plan, with check: no. Now write the code, the automated tests and the docs, without asking again. When it is done: task ready . check (no reviewer or tester this time: it goes straight to ship)."
        else
            what="the user approved the plan. Now write the code, the automated tests and the docs, without asking again. When it is done: task ready . check (the check starts by itself: a fresh reviewer, then the tester)."
        fi ;;
    check) what="fresh review, read-only. Skip style; report only correctness, security, data and behaviour problems. Use the skill agent-skills:code-review-and-quality, and agent-skills:security-and-hardening when the change touches money, auth or personal data. Scope: every repository and branch of the task (production ports too, checked against develop). In a new round first verify every open finding (listed below), then review the diff since its recorded sha. Record each finding: task review-finding . add <blocking|minor> <file[:line]> \"<summary>\"; mark fixed ones: task review-finding . set <id> fixed. When done: task ready . check --note \"review done\" (an open blocking finding sends the task back to build by itself; otherwise the tester starts)." ;;
    test) what="run every acceptance criterion (listed below; an older task without criteria: the ## Acceptance section of TASK.md) for real and record each one: task accept . pass|fail <id> --note \"<evidence>\" (only you flip them). Skills: agent-skills:test-driven-development (a bug = a failing test first), agent-skills:browser-testing-with-devtools (front ends), postman:api-testing (HTTP). Write no feature code. All pass: task ready . ship --note \"<evidence>\" (the user decides to ship). A failure: task ready . build --note \"repro: <steps>\" (back to build by itself)." ;;
    ship) what="prepare the pull request: task pr-body . gives the description (posting needs the user's approval). Colleague comments come to you as input; a change they ask for: task ready . build --note \"PR round: <summary>\" (back to build by itself)." ;;
    esac
    case $s in test) extra=TASK_BRIEF_tester ;; check) extra=TASK_BRIEF_reviewer ;; *) extra=TASK_BRIEF_implementer ;; esac
    [[ -z ${!extra:-} ]] || what+=" ${!extra}"
    printf 'Task %s, %s%s. Your part: %s Keep the first line of TASK.md Next step current (one sentence, in English; the block under it is written by task); talk to the user in their own language (usually Brazilian Portuguese).' "$id" "$s" "$( ((r > 0)) && echo " (round $r)" || true)" "$what"
    # where the cycle stands, the criteria and the open findings: the role starts without querying task
    f=$(bash "$TASK_CYCLE_SUMMARY" --brief "$(task_note_dir "$id")" 2>/dev/null || true)
    [[ -z $f ]] || printf ' %s' "$f"
}

cycle_roles() { # id prev next: the role of the new stage gets its briefing (born if needed; the reviewer fresh), the
    # previous role is parked (its pane closed, session kept) unless working or blocked; the implementer's pane stays
    # (it anchors the task's tab). TASK_CYCLE_ROLES=0 turns this off.
    [[ ${TASK_CYCLE_ROLES:-1} == 1 ]] || return 0
    local id=$1 prev=$2 s=$3 nr pr md old prevs name pane st _
    nr=$(cycle_role_of "$s") pr=$(cycle_role_of "$prev")
    md="$(task_md "$id")"
    if [[ $prev == check && $s != check ]]; then cycle_park_role "$id" reviewer; cycle_park_role "$id" tester; fi
    [[ -n $nr ]] || return 0
    if [[ $nr == reviewer && $prev != check ]]; then # a fresh reviewer for each check, in the same review tab
        old=$(fm_get "$md" session_reviewer)
        if [[ -n $old ]]; then
            if ! cycle_fresh_reviewer "$id" "$old"; then
                task_log "$id" "check: the previous reviewer is still busy; the fresh review waits (task stage $id check again when it is idle)"
                return 0
            fi
            # the cleared reviewer's own session (after a /clear) goes in too: task stats attributes it
            prevs=$(fm_get "$md" previous_reviewer)
            [[ -n $CYCLE_FRESH_CLOSED && $CYCLE_FRESH_CLOSED != "$old" ]] && old="$old,$CYCLE_FRESH_CLOSED"
            fm_set "$md" previous_reviewer "$old${prevs:+,$prevs}"
            fm_del "$md" session_reviewer
        fi
    fi
    # the reviewer's / tester's tab comes to the front when the user made the change
    cycle_brief_role "$id" "$nr" "$s"
}

cycle_brief_role() { # id role what: starts (or finds) the role and sends it its briefing; the reviewer runs with effort
    # high; the reviewer's / tester's tab comes to the front when the user made the change
    [[ ${TASK_CYCLE_ROLES:-1} == 1 ]] || return 0
    local id=$1 role=$2 what=$3 fo="" name
    [[ ${TASK_STAGE_BY:-user} == user && ($role == reviewer || $role == tester) ]] && fo=--focus
    name=$( (TASK_EFFORT_reviewer=${TASK_EFFORT_reviewer:-high} "$SELF" agent "$id" "$role" $fo) 2>/dev/null | tail -1) || true
    [[ -n $name ]] || { warn "could not start the $role of $id"; return 0; }
    # (TASK_BRIEF_SUFFIX: tests append "reply only OK" so real agents do not move the state under them)
    hj agent prompt "$name" "$(cycle_briefing "$id" "$what")${TASK_BRIEF_SUFFIX:-}" >/dev/null 2>&1 || warn "could not brief $name"
    task_log "$id" "cycle: $what → $role ($name) briefed"
}

cycle_fresh_reviewer() { # id old-session: the old reviewer's pane makes way for a fresh one in the same review tab (a
    # new pane is opened there, then the old one closes); a working or blocked reviewer is left alone (returns 1).
    # CYCLE_FRESH_CLOSED: the session of the agent that made way (after a /clear it is not old-session; "" when none)
    local id=$1 old=$2 ws rt opane _ st np
    CYCLE_FRESH_CLOSED=""
    read -r opane _ < <(agent_of_session "$old") || true
    if [[ -n $opane ]]; then
        CYCLE_FRESH_CLOSED=$old
    else # after a /clear the old reviewer runs a new session under the same name: it makes way too
        read -r opane CYCLE_FRESH_CLOSED < <(hj agent get "$(agent_name_for task "$id" reviewer)" 2>/dev/null |
            jq -r '.result.agent | select(.pane_id != null) | "\(.pane_id) \(.agent_session.value // "")"' 2>/dev/null) || true
    fi
    [[ -n $opane ]] || { CYCLE_FRESH_CLOSED=""; return 0; }
    st=$(hj pane get "$opane" 2>/dev/null | jq -r '.result.pane.agent_status // ""') || st=""
    if [[ $st == working || $st == blocked ]]; then warn "the reviewer of $id is $st: the fresh review waits"; CYCLE_FRESH_CLOSED=""; return 1; fi
    read -r ws rt < <(task_role_tab "$id" reviewer) || true
    if [[ $(hj pane get "$opane" | jq -r '.result.pane.tab_id // ""') == "$rt" ]]; then
        np=$(pane_split "$opane" down "$(task_dir "$id")")
        hj pane close "$opane" >/dev/null 2>&1 || true
        [[ -n $np && $np != null ]] && pane_label "$np" reviewer
    else
        hj pane close "$opane" >/dev/null 2>&1 || true # an older split elsewhere: the review tab takes over
    fi
    return 0
}

cycle_park_role() { # id role: closes the role's pane when its agent is idle (the session stays, resumable)
    local id=$1 role=$2 u pane _ st
    u=$(fm_get "$(task_md "$id")" "session_$role")
    [[ -n $u ]] || return 0
    read -r pane _ < <(agent_of_session "$u") || true
    [[ -n $pane ]] || return 0
    st=$(hj pane get "$pane" 2>/dev/null | jq -r '.result.pane.agent_status // ""') || st=""
    if [[ $st == working || $st == blocked ]]; then warn "the $role of $id is $st: left as it is"; return 0; fi
    hj pane close "$pane" >/dev/null 2>&1 && task_log "$id" "cycle: $role parked (session kept)"
}

cycle_exit() { # id stage yes: what an exit does (spec §2) — done → offer task close; discarded → offer task close (the
    # branches stay, as always); paused → park (the label says paused when it comes back)
    local id=$1 s=$2 yes=${3:-0}
    case $s in
    done | discarded)
        if ((yes == 0)) && [[ -t 0 ]] && cycle_ask "close $(task_label "$id") now (task close: checks, worktrees go, branches stay)?"; then
            cmd_close "$id"
        else info "to close it: task close $id (the branches stay)"; fi ;;
    paused) (cmd_park "$id") || warn "not parked: task park $id when its agents are idle" ;;
    esac
    return 0
}

cmd_ready() { # <id|.> <next> [--note text] [--check yes|no[: why]] [--json]: the agent says its part is done. In build,
    # `ready . build` asks for the plan approval (gate 1, with the plan's check decision) and `ready . check` starts the
    # check by itself once the plan is approved (with check no: straight to ship); in check,
    # `ready . check` ends the review (open blocking findings → back to build, else the tester), `ready . build` sends
    # the task back to build (a failed test), `ready . ship` proposes ship (gate 2); in ship, `ready . build` starts a
    # new round by itself. Anything else waits for the user (task stage / y in the panel).
    if baton_on; then baton_cmd ready "$@"; return 0; fi
    local id="" next="" note="" json=0 st s phase approved chk=""
    while (($#)); do
        case $1 in
        --json) json=1; shift ;;
        --note) note=${2:-}; shift 2 ;;
        --check) chk=${2:-}; shift 2 ;;
        *) if [[ -z $id ]]; then id=$1; else next=$1; fi; shift ;;
        esac
    done
    cycle_id "$id"
    id=$CYCLE_ID
    [[ -n $next ]] || die "usage: task ready <id> <next stage> [--note text]"
    next=$(cycle_norm "$next")
    cycle_valid "$next" || die "stage '$next': one of ${CYCLE_STAGES[*]} or an exit: ${CYCLE_EXITS[*]}"
    CHECK_V="" CHECK_WHY=""
    [[ -n $chk ]] && check_parse "$chk" # (stored only with a plan: ready . build)
    st=$(state_read "$id")
    s=$(jq -r '.stage // ""' <<<"$st") phase=$(jq -r '.check_phase // ""' <<<"$st") approved=$(jq -r '.plan_approved // false' <<<"$st")
    case "$s:$next" in
    build:build)
        cycle_set_ready "$id" build "$note" plan "$CHECK_V" "$CHECK_WHY"
        cycle_ready_out "$id" "$json" "plan ready${CHECK_V:+ (check: $CHECK_V)} — the user approves it (y in the cycle panel, or task approve $id)"; return ;;
    build:check)
        if [[ $approved == true && $(jq -r '.check // "yes"' <<<"$st") == no ]]; then
            task_log "$id" "ready: build done${note:+ — $note}; check skipped (plan: check no) → straight to ship"
            TASK_STAGE_BY=agent cmd_stage "$id" ship --yes >/dev/null
            cycle_ready_out "$id" "$json" "build done: check skipped (check: no) — now in ship"; return
        fi
        if [[ $approved == true ]]; then
            task_log "$id" "ready: build done${note:+ — $note}; the check starts"
            TASK_STAGE_BY=agent cmd_stage "$id" check --yes >/dev/null
            cycle_ready_out "$id" "$json" "build done: the check started (reviewer, then tester)"; return
        fi ;;
    check:check)
        if [[ $phase == review ]]; then cycle_review_done "$id" "$note"; cycle_ready_out "$id" "$json" "review done"; return; fi ;;
    check:build | ship:build)
        task_log "$id" "ready: back to build${note:+ — $note}"
        TASK_STAGE_BY=agent cmd_stage "$id" build --yes >/dev/null
        [[ -n $note ]] && cycle_say_implementer "$id" "Back to build from $s: $note"
        cycle_ready_out "$id" "$json" "back to build (round $(state_read "$id" | jq -r '.rounds // 0'))"; return ;;
    esac
    cycle_set_ready "$id" "$next" "$note" ""
    local acc=""
    [[ $next == ship ]] && ! accept_all_pass "$id" && acc=" (warning: acceptance $(accept_count "$id") passing)"
    cycle_ready_out "$id" "$json" "ready for $next$acc — the user confirms with: task stage $id $next"
}

cycle_set_ready() { # id next note kind [check why]: records the proposal (one Log line per proposal)
    local id=$1 next=$2 note=$3 kind=$4 chk=${5:-} why=${6:-} same
    same=$(state_read "$id" | jq -r --arg n "$next" --arg note "$note" '.ready != null and .ready.next == $n and (.ready.note // "") == $note')
    with_lock "$(state_file "$id")" state_apply "$id" --arg n "$next" --arg note "$note" --arg k "$kind" --arg c "$chk" --arg w "$why" \
        '.ready = {next: $n, from: .stage, at: $now, ts: (now | floor), note: $note, kind: $k} |
         if $c != "" then .ready.check = $c | .ready.check_why = $w else . end'
    [[ $same == true ]] || task_log "$id" "ready: ${note:+$note — }${kind:+$kind, }${chk:+check $chk${why:+ ($why)}, }next $next (waiting for the user)"
    visual_report "$id"
    [[ $same == true ]] || visual_notify_ready "$id" "$next" "$kind"
}

cycle_ready_out() { # id json message
    if [[ $2 == 1 ]]; then state_read "$1" | jq -c --arg id "$1" '{id: $id} + .'; else info "$(task_label "$1"): $3"; fi
}

cycle_say_implementer() { # id message: a prompt to the implementer, when it runs
    [[ ${TASK_CYCLE_ROLES:-1} == 1 ]] || return 0
    local name
    name=$(agent_name_for task "$1" implementer)
    hj agent get "$name" >/dev/null 2>&1 && hj agent prompt "$name" "$2" >/dev/null 2>&1 || true
}

cmd_approve() { # <id|.> [--check yes|no]: gate 1 — the user approves the plan and its check decision (the plan's, or
    # --check); the implementer codes, tests and documents without asking
    if baton_on; then baton_cmd approve "$@"; return 0; fi
    local id="" st chk="" c
    while (($#)); do case $1 in --check) chk=${2:-}; shift ;; *) id=$1 ;; esac; shift; done
    cycle_id "$id"
    id=$CYCLE_ID
    st=$(state_read "$id")
    [[ $(jq -r '.stage // ""' <<<"$st") == build ]] || die "$(task_label "$id") is not in build"
    CHECK_V="" CHECK_WHY=""
    [[ -n $chk ]] && check_parse "$chk"
    with_lock "$(state_file "$id")" state_apply "$id" --arg v "$CHECK_V" --arg w "$CHECK_WHY" '
        .check = (if $v != "" then $v else (.ready.check // "yes") end) |
        .check_why = (if $v != "" then (if $w != "" then $w else "set by the user" end) else (.ready.check_why // null) end) |
        .plan_approved = true | .ready = null'
    c=$(state_read "$id" | jq -r '.check')
    task_log "$id" "plan approved by the user (check: $c)"
    visual_report "$id"
    cycle_brief_role "$id" implementer plan-approved
    info "$(task_label "$id"): plan approved (check: $c)"
}

# ── review findings (.task/review.json) ──────────────────────────────────────
review_file() { printf '%s/.task/review.json' "$(task_note_dir "$1")"; }

cycle_findings_text() { # id -> the open blocking findings in one line (empty when none)
    local f
    f=$(review_file "$1")
    [[ -s $f ]] || return 0
    jq -r '[.[] | select(.status == "open" and .severity == "blocking") | "[\(.id)] \(.file)\(if .line then ":\(.line)" else "" end) \(.summary)"] | join("; ")' "$f"
}

cmd_review_finding() { # <id|.> add <blocking|minor> <file[:line]> "summary" | set <fid> open|fixed|accepted | list [--json]
    if baton_on; then baton_cmd review-finding "$@"; return 0; fi
    local id=${1:-} sub=${2:-} f sha wt
    [[ -n $sub ]] || die 'usage: task review-finding <id> add <blocking|minor> <file[:line]> "summary" | set <fid> open|fixed|accepted | list [--json]'
    shift 2
    cycle_id "$id"
    id=$CYCLE_ID
    f=$(review_file "$id")
    mkdir -p "${f%/*}"
    [[ -s $f ]] || echo '[]' >"$f"
    case $sub in
    add)
        local sev=${1:-} loc=${2:-} sum=${3:-}
        [[ $sev == blocking || $sev == minor ]] || die "severity: blocking or minor"
        [[ -n $loc && -n $sum ]] || die 'usage: task review-finding <id> add <blocking|minor> <file[:line]> "summary"'
        # the sha of the repository the file is in (its first path part names a worktree), else the first worktree
        local repo=${loc%%/*}
        if [[ $loc == */* && -e $(task_dir "$id")/$repo/.git ]]; then sha=$(git -C "$(task_dir "$id")/$repo" rev-parse --short HEAD 2>/dev/null)
        else for wt in "$(task_dir "$id")"/*/; do [[ -e $wt/.git ]] && { sha=$(git -C "$wt" rev-parse --short HEAD 2>/dev/null); break; }; done; fi
        with_lock "$f" bash -c 'jq --arg sev "$1" --arg file "${2%%:*}" --arg line "$([[ $2 == *:* ]] && echo "${2##*:}")" --arg sum "$3" --arg sha "$4" \
            '"'"'. + [{id: ("f\(length + 1)"), severity: $sev, file: $file, line: ($line | tonumber? // null), summary: $sum, status: "open", sha: $sha}]'"'"' "$5" >"$5.tmp" && mv -f "$5.tmp" "$5"' _ "$sev" "$loc" "$sum" "${sha:-}" "$f"
        task_log "$id" "review: $sev finding on $loc — $sum"
        jq -r '.[-1].id' "$f" ;;
    set)
        local fid=${1:-} status=${2:-}
        [[ $status =~ ^(open|fixed|accepted)$ ]] || die "status: open, fixed or accepted"
        jq -e --arg i "$fid" 'any(.[]; .id == $i)' "$f" >/dev/null || die "no finding $fid"
        with_lock "$f" bash -c 'jq --arg i "$1" --arg s "$2" '"'"'map(if .id == $i then .status = $s else . end)'"'"' "$3" >"$3.tmp" && mv -f "$3.tmp" "$3"' _ "$fid" "$status" "$f"
        task_log "$id" "review: finding $fid $status" ;;
    list)
        if [[ ${1:-} == --json ]]; then cat "$f"; else jq -r '.[] | "\(.id)  \(.severity)  \(.status)  \(.file)\(if .line then ":\(.line)" else "" end)  \(.summary)"' "$f"; fi ;;
    *) die "task review-finding: unknown command '$sub'" ;;
    esac
}

# ── acceptance criteria (.task/acceptance.json) ──────────────────────────────
# Anthropic's feature_list format: [{id, description, steps: [..], passes}] (+ note, at once tested). JSON because a
# model is less likely to rewrite it by accident than a Markdown section. The implementer adds them at plan time; only
# the tester flips passes (its role says so); only `task` writes the file, under the same lock as state.json.
accept_file() { printf '%s/.task/acceptance.json' "$(task_note_dir "$1")"; }

accept_count() { # id -> "N/M" passing (empty when the task has no criteria)
    local f
    f=$(accept_file "$1")
    [[ -s $f ]] || return 0
    jq -r 'if length == 0 then empty else "\(map(select(.passes == true)) | length)/\(length)" end' "$f" 2>/dev/null || true
}

accept_all_pass() { # id -> 0 when every criterion passes (or there are none)
    local c
    c=$(accept_count "$1")
    [[ -z $c || ${c%/*} == "${c#*/}" ]]
}

accept_write() { # file jq-args… filter: read-modify-write; call it under with_lock (it creates the file: a first
    # write outside the lock could wipe a parallel writer's criterion)
    local f=$1 tmp
    shift
    [[ -s $f ]] || echo '[]' >"$f"
    tmp=$(mktemp "${f%/*}/.acceptance.XXXXXX")
    jq --arg now "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$@" "$f" >"$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

cmd_accept() { # <id|.> add "<description>" [--step "…"]… | pass|fail <aid> [--note "…"] | rm <aid> | list [--json]
    if baton_on; then baton_cmd accept "$@"; return 0; fi
    local id=${1:-} sub=${2:-} f
    [[ -n $sub ]] || die 'usage: task accept <id|.> add "<description>" [--step "…"]… | pass|fail <aid> [--note "…"] | rm <aid> | list [--json]'
    shift 2
    cycle_id "$id"
    id=$CYCLE_ID
    f=$(accept_file "$id")
    mkdir -p "${f%/*}"
    case $sub in
    add)
        local desc="" steps=()
        while (($#)); do
            case $1 in
            --step) [[ -n ${2:-} ]] || die "--step needs a text"; steps+=("$2"); shift 2 ;;
            *) [[ -z $desc ]] || die "one description per criterion (quote it); steps go in --step"; desc=$1; shift ;;
            esac
        done
        [[ -n $desc ]] || die 'usage: task accept <id|.> add "<description>" [--step "…"]…'
        with_lock "$f" accept_write "$f" --arg d "$desc" --argjson s "$(jq -n '$ARGS.positional' --args "${steps[@]}")" \
            '. + [{id: ("a\((map(.id | ltrimstr("a") | tonumber? // 0) | max // 0) + 1)"), description: $d, steps: $s, passes: false}]'
        next_refresh "$id"
        jq -r '.[-1].id' "$f" ;;
    pass | fail)
        local aid=${1:-} note=""
        [[ -n $aid ]] || die "usage: task accept <id|.> $sub <aid> [--note \"…\"]"
        [[ ${2:-} == --note ]] && note=${3:-}
        [[ -s $f ]] && jq -e --arg i "$aid" 'any(.[]; .id == $i)' "$f" >/dev/null || die "no criterion $aid (task accept $id list)"
        with_lock "$f" accept_write "$f" --arg i "$aid" --argjson p "$([[ $sub == pass ]] && echo true || echo false)" --arg n "$note" \
            'map(if .id == $i then .passes = $p | .at = $now | (if $n != "" then .note = $n else del(.note) end) else . end)'
        task_log "$id" "acceptance: $aid $([[ $sub == pass ]] && echo passes || echo fails) ($(accept_count "$id"))${note:+ — $note}"
        info "$(task_label "$id"): $aid $([[ $sub == pass ]] && echo passes || echo fails) · $(accept_count "$id") passing" ;;
    rm)
        local aid=${1:-}
        [[ -s $f ]] && jq -e --arg i "$aid" 'any(.[]; .id == $i)' "$f" >/dev/null || die "no criterion $aid (task accept $id list)"
        with_lock "$f" accept_write "$f" --arg i "$aid" 'map(select(.id != $i))'
        next_refresh "$id" ;;
    list)
        if [[ ${1:-} == --json ]]; then if [[ -s $f ]]; then cat "$f"; else echo '[]'; fi; return; fi
        if [[ ! -s $f || $(jq length "$f") == 0 ]]; then info "$(task_label "$id"): no acceptance criteria yet (task accept $id add \"…\")"; return 0; fi
        jq -r '.[] | "\(.id)  \(if .passes then "✓ pass" elif .at then "✗ fail" else "· todo" end)  \(.description)",
            (.steps[] | "      - \(.)"), (if .note then "      note: \(.note)" else empty end)' "$f"
        printf '%s passing\n' "$(accept_count "$id")" ;;
    *) die "task accept: unknown command '$sub'" ;;
    esac
}

cycle_review_done() { # id note: the review ended — open blocking findings send the task back to build (round + 1, the
    # findings to the implementer); otherwise the check moves to the tester (after the preflight)
    local id=$1 note=$2 f
    f=$(cycle_findings_text "$id")
    if [[ -n $f ]]; then
        task_log "$id" "check: blocking findings open → back to build"
        TASK_STAGE_BY=agent cmd_stage "$id" build --yes >/dev/null
        return 0
    fi
    with_lock "$(state_file "$id")" state_apply "$id" '.check_phase = "test"'
    task_log "$id" "check: review done${note:+ — $note}; the tester starts"
    cycle_park_role "$id" reviewer
    cycle_start_tester "$id"
}

cycle_start_tester() { # id: the preflight first; anything only the user can fix is listed (blocked: env) and the tester waits
    local id=$1 out
    out=$(preflight "$id")
    with_lock "$(state_file "$id")" state_apply "$id" --argjson b "$(jq -R . <<<"$out" | jq -s 'map(select(. != ""))')" '.env_blocked = $b'
    if [[ -n $out ]]; then
        task_log "$id" "check: blocked: env — $(paste -sd';' - <<<"$out") (task preflight $id when fixed)"
        return 0
    fi
    cycle_brief_role "$id" tester test
}

preflight() { # id -> one line per problem only the user can fix (empty: all good): baton runs the checks of
    # ~/.config/baton/config.toml ([[preflight]]) and GitHub; without it only GitHub. TASK_PREFLIGHT=off skips (tests);
    # TASK_PREFLIGHT_FAIL="text" fakes a problem (tests). A baton that fails (config.toml invalid, task unknown) is a
    # problem too: the tester waits rather than start on checks that never ran
    local id=$1 wt out err rc=0
    [[ ${TASK_PREFLIGHT:-on} == off ]] && return 0
    [[ -n ${TASK_PREFLIGHT_FAIL:-} ]] && { echo "$TASK_PREFLIGHT_FAIL"; return 0; }
    if baton_on preflight; then
        err=$(mktemp)
        out=$(baton_run preflight "$id" --list 2>"$err") || rc=$?
        if [[ -n $out ]]; then printf '%s\n' "$out"; fi
        ((rc == 0)) || echo "preflight did not run (baton preflight exit $rc): $(grep -m1 . "$err" || echo 'no message')"
        rm -f "$err"
        return 0
    fi
    for wt in "$(task_dir "$id")"/*/; do
        wt=${wt%/}
        [[ -e $wt/.git ]] || continue
        gh_in "$wt" repo view --json name >/dev/null 2>&1 || echo "GitHub not reachable from $(basename "$wt") (account or VPN)"
        break
    done
    return 0
}

cmd_preflight() { # <id|.>: runs the preflight; when the check waits on it and all is good, the tester starts
    local id=${1:-} out st
    cycle_id "$id"
    id=$CYCLE_ID
    if baton_on preflight; then baton_cmd preflight "$id"; return; fi
    out=$(preflight "$id")
    if [[ -n $out ]]; then printf 'blocked: %s\n' "$out"; else echo "preflight: all good"; fi
    st=$(state_read "$id")
    if [[ $(jq -r '.stage' <<<"$st") == check && $(jq -r '.check_phase // ""' <<<"$st") == test && $(jq '(.env_blocked // []) | length' <<<"$st") -gt 0 ]]; then
        cycle_start_tester "$id"
    fi
}

lang_en() { # [--apply]: rewrite Portuguese stages/exits (state.json) and map statuses (map.json) in English
    local apply=$1 s md id f n total=0
    for s in $(all_spaces); do
        use_space "$s"
        while read -r -u 3 id; do md=$(task_md "$id")
            f=$(state_file "$id")
            # what CYCLE_EN_JQ fills in when missing is not a change (else every converted task is listed forever)
            if [[ -s $f ]] && ! cmp -s <(jq -S '{stage_log: [], ready: null} + .' "$f") <(jq -S "$CYCLE_EN_JQ" "$f"); then
                printf 'state  %s\n' "$id"
                total=$((total + 1))
                ((apply)) && with_lock "$f" state_apply "$id" '.'
            fi
            f=$(map_file "$id")
            if [[ -s $f ]]; then
                n=$(python3 -I "$DOT/task/map.py" "$f" lang-en)
                if ((n > 0)); then
                    printf 'map    %s  (%s nodes)\n' "$id" "$n"
                    total=$((total + 1))
                    ((apply)) && with_lock "$f" python3 -I "$DOT/task/map.py" "$f" lang-en --apply >/dev/null
                fi
            fi
        done 3< <(task_ids)
    done
    if ((total == 0)); then info "nothing left to rewrite"
    elif ((apply)); then info "$total files rewritten (build / check / ship, English)"
    else info "dry run: $total files to rewrite (task migrate-stage --to-3 --apply)"; fi
}

unset_inferred() { # [--apply]: stages the old migrate-stage inferred from upstream (log only by: migrate) are unset
    local apply=$1 s md id f st total=0
    for s in $(all_spaces); do
        use_space "$s"
        while read -r -u 3 id; do md=$(task_md "$id")
            f=$(state_file "$id")
            [[ -s $f ]] || continue
            st=$(state_read "$id")
            jq -e '.stage != null and (.stage_log | length > 0) and all(.stage_log[]; .by == "migrate")' <<<"$st" >/dev/null || continue
            printf '%s  %s  %s → stage not set\n' "$(fm_get "$md" epic)" "$id" "$(jq -r .stage <<<"$st")"
            total=$((total + 1))
            ((apply)) || continue
            with_lock "$f" state_apply "$id" '.stage_log += [{stage: null, from: .stage, at: $now, ts: (now | floor),
                by: "controller", note: "unset: inferred from upstream"}] | .stage = null | .ready = null'
            task_log "$id" "stage unset by controller: inferred from upstream (was $(jq -r .stage <<<"$st"))"
            cycle_relabel "$id"
        done 3< <(task_ids)
    done
    if ((total == 0)); then info "no inferred stage left"
    elif ((apply)); then info "$total stages unset"
    else info "dry run: $total inferred stages to unset (task migrate-stage --unset-inferred --apply)"; fi
}

cmd_migrate_stage() { # [epic] [--apply] | --unset-inferred [--apply] | --lang-en [--apply]   (dry run by default)
    if [[ " $* " != *" --unset-inferred "* && " $* " != *" --lang-en "* && " $* " != *" --to-3 "* ]] && baton_on doctor; then
        baton_run doctor migrate-stage "$@"; return
    fi # the empty states in baton (Phase 5a); --unset-inferred and --to-3 stay here
    # The stage is never derived from Azure/GitHub (no PR, branch, commit or upstream state): it changes only through
    # `task stage` (the user) or `task ready` + the user's confirmation. This only gives tasks an empty state.
    local want="" apply=0 json=0 mode=empty a s md id e out=()
    for a in "$@"; do
        case $a in --apply) apply=1 ;; --dry-run) apply=0 ;; --json) json=1 ;; --lang-en | --to-3) mode=en ;;
        --unset-inferred) mode=unset ;; *) want=$a ;; esac
    done
    case $mode in en) lang_en "$apply"; return ;; unset) unset_inferred "$apply"; return ;; esac
    if [[ -n $want ]]; then require_epic "$want"; want=$EPIC; fi
    for s in $(all_spaces); do
        [[ -n $want && $s != "$TASK_SPACE" ]] && continue
        use_space "$s"
        while read -r -u 3 id; do md=$(task_md "$id")
            [[ $(task_status "$md") =~ ^(active|ativa)$ ]] || continue
            e=$(fm_get "$md" epic)
            [[ -n $want && $e != "$want" ]] && continue
            [[ -s $(state_file "$id") ]] && continue
            out+=("$(jq -nc --arg id "$id" --arg epic "$e" '{id: $id, epic: $epic, stage: null}')")
            if ((apply)); then with_lock "$(state_file "$id")" state_apply "$id" '.'; fi
        done 3< <(task_ids)
    done
    if ((json)); then printf '%s\n' "${out[@]}" | jq -s .; return; fi
    ((${#out[@]})) || { info "every active task already has a state"; return 0; }
    printf '%s\n' "${out[@]}" | jq -r '"\(.epic)\t\(.id)\tstage not set"' | column -t -s $'\t'
    ((apply)) && info "empty states written (.task/state.json): set each stage with task stage <id> <stage>" ||
        info "dry run: nothing written (task migrate-stage --apply)"
}

cmd_map() { # <id|.> add-node|add-edge|set|render [--watch]|mermaid|order|show …
    local id=${1:-} sub=${2:-} f
    [[ -n $sub && $sub != render ]] && baton_on && { baton_cmd map "$@"; return 0; }
    [[ -n $sub ]] || die "usage: task map <id> add-node|add-edge|set|render [--watch]|mermaid|order|show"
    shift 2
    cycle_id "$id"
    id=$CYCLE_ID
    f=$(map_file "$id")
    case $sub in
    add-node | add-edge | set)
        with_lock "$f" python3 -I "$DOT/task/map.py" "$f" "$sub" "$@"
        [[ $sub == set ]] && task_log "$id" "map: $1 → $2"
        [[ $sub == add-node ]] && { cycle_map_pane_if_needed "$id" 2>/dev/null || true; }
        return 0 ;;
    render)
        if [[ " $* " == *" --watch "* ]]; then
            # the map panel in baton came with its board (Fase 5b): an older baton has map render but no --watch
            if baton_on board; then baton_tui map "$id" render --watch; return; fi
            panel_watch "map_sig $id" "map_frame $id" "map_key $id"
            return
        fi
        # render came in the baton that has status (2b)
        if baton_on status; then baton_run map "$id" render "$@"; else python3 -I "$DOT/task/map.py" "$f" render "$@"; fi ;;
    mermaid | order | show) python3 -I "$DOT/task/map.py" "$f" "$sub" "$@" ;;
    *) die "task map: unknown command '$sub'" ;;
    esac
}

map_sig() { printf '%s' "$(mtime "$(map_file "$1")" 2>/dev/null)"; }
map_frame() { # id cols lines
    local a=(render --cols "$2" --lines "$((${3:-40} - 1))" --title "$(cycle_title "$1" map)")
    if baton_on status; then baton_run map "$1" "${a[@]}"; else python3 -I "$DOT/task/map.py" "$(map_file "$1")" "${a[@]}"; fi
}

cycle_title() { # id panel -> header line, with the account cue (spec §7)
    printf '\033[1m%s\033[0m\033[38;2;107;107;107m  %s\033[0m  %s' "$(task_label "$1")" "$2" "$(space_tag "${TASK_SPACE:-work}")"
}

space_tag() { # space -> the account cue: the work account in amber, personal in cyan
    case $1 in
    personal) printf '\033[38;2;86;182;194mpersonal\033[0m' ;;
    *) printf '\033[38;2;255;192;102m%s\033[0m' "${TASK_WORK_NAME:-work}" ;;
    esac
}

cycle_sig() { # id -> changes when the panel can change (its files; no clock: the panel shows "since HH:MM"). It runs
    # every second while the panel is open: one stat for every file (a missing one prints its error line, just as
    # stable) and the drafts by glob, instead of a stat per file plus ls | paste
    local md d s
    md=$(task_md "$1"); d=${md%/*}
    s=$(stat "${STAT_MTIME[@]}" "$d/.task/state.json" "$md" "$d/.task/acceptance.json" "$d/.task/map.json" \
        "$d/.task/pr.json" "$d/.task/pr-seen.json" 2>&1)
    printf '%s ' "${s//$'\n'/ }"
    printf '%s,' "$d/.task/drafts"/*
}

cycle_frame() { # id cols lines -> the cycle panel: stage strip, round, time in stage, Next step, what waits on you
    local id=$1 cols=$2 st s i c k line next m D=$'\033[38;2;107;107;107m' R=$'\033[0m' B=$'\033[1m' Y=$'\033[38;2;255;192;102m'
    st=$(state_read "$id")
    s=$(jq -r '.stage // ""' <<<"$st")
    i=$(cycle_index "$s")
    cycle_title "$id" "cycle"
    printf '\n\n'
    # strip: done stages ✓ in their color, the current one bold and marked, the rest grey
    line=""
    for k in "${!CYCLE_STAGES[@]}"; do
        c=${CYCLE_STAGE_COLOR[$k]}
        if ((i >= 0 && k < i)); then line+="$c✓ ${CYCLE_STAGES[$k]}$R"
        elif ((k == i)); then line+="$B$c▶ ${CYCLE_STAGES[$k]}$R"
        else line+="$D· ${CYCLE_STAGES[$k]}$R"; fi
        ((k < ${#CYCLE_STAGES[@]} - 1)) && line+="$D ─ $R"
    done
    printf '%s\n' "$line"
    jq -r --arg D "$D" --arg R "$R" --arg Y "$Y" --arg id "$id" '
        def ago: (now - (.ts // now)) as $x |
            if $x < 3600 then "\($x / 60 | floor)m" elif $x < 86400 then "\($x / 3600 | floor)h\(($x % 3600) / 60 | floor)m"
            else "\($x / 86400 | floor)d" end;
        if .stage == null then $Y + "stage not set" + $R + $D + ": task stage " + $id + " <stage>" + $R
        else $D + (if (.stage_log | length) > 0 then "in \(.stage) since \(.stage_log[-1].ts // now | localtime | strftime("%a %d %b %H:%M"))" else .stage end) +
            (if .stage == "check" then " · " + (if .check_phase == "test" then "review ✓ → test" else "review → test" end) else "" end) +
            (if .stage == "build" then (if .plan_approved then " · plan approved" + (if .check == "no" then " · check: no" else "" end)
                else " · plan to approve" end) else "" end) +
            (if (.rounds // 0) > 0 then " · round \(.rounds)" else "" end) + $R end' <<<"$st" 2>/dev/null || true
    printf '\n'
    # what waits on you: a stage the agent says is done, failed nodes of the map, an empty map past plan
    local waits=()
    # the two gates (plan, ship), a proposal, the environment, the review findings
    next=$(jq -r 'if .ready == null then "" elif .ready.kind == "plan" then "plan" elif .ready.next == "ship" then "ship" else "other" end' <<<"$st")
    case $next in
    plan) waits+=("${Y}approve plan:$R $(jq -r '.ready.note // ""' <<<"$st")  ${D}(y)$R")
        waits+=("${Y}check:$R $(jq -r '(.ready.check // "yes (not stated)") + (if (.ready.check_why // "") != "" then " — " + .ready.check_why else "" end)' <<<"$st")  ${D}(k flips it)$R") ;;
    ship) waits+=("${Y}ship?$R check all clear$(jq -r 'if (.ready.note // "") != "" then ": " + .ready.note else "" end' <<<"$st")  ${D}(y)$R")
        accept_all_pass "$id" || waits+=("${Y}acceptance only $(accept_count "$id") passing$R ${D}(task accept $id list)$R") ;;
    other) waits+=("${Y}confirm:$R $(jq -r '"\(.ready.from // "?") → \(.ready.next)\(if (.ready.note // "") != "" then ": " + .ready.note else "" end)"' <<<"$st")  ${D}(y)$R") ;;
    esac
    if [[ $(jq '(.env_blocked // []) | length' <<<"$st") -gt 0 ]]; then
        waits+=("${Y}blocked: env$R $(jq -r '.env_blocked | join("; ")' <<<"$st")  ${D}(task preflight $id when fixed)$R")
    fi
    local acc
    acc=$(accept_count "$id")
    if [[ -n $acc ]]; then
        if accept_all_pass "$id"; then printf '%sacceptance: %s passing%s\n' "$D" "$acc" "$R"
        else printf '%sacceptance: %s%s passing%s\n' "$D" "$([[ $s == ship ]] && printf '%s' "$Y")" "$acc" "$R"; fi
    fi
    if [[ -s $(review_file "$id") ]]; then
        local fb fm
        fb=$(jq '[.[] | select(.status == "open" and .severity == "blocking")] | length' "$(review_file "$id")")
        fm=$(jq '[.[] | select(.status == "open" and .severity == "minor")] | length' "$(review_file "$id")")
        ((fb + fm > 0)) && printf '%sfindings: %s blocking, %s minor open%s\n' "$D" "$fb" "$fm" "$R"
    fi
    if [[ -s $(map_file "$id") ]]; then
        local mj
        mj=$(python3 -I "$DOT/task/map.py" "$(map_file "$id")" show) # statuses normalized to English
        while IFS= read -r m; do [[ -n $m ]] && waits+=("${Y}failed:$R $m"); done < <(jq -r '.nodes[] | select(.status == "failed") | "\(.label) (\(.id))"' <<<"$mj")
        m=$(jq -r '[.nodes[].status] | "\(map(select(. == "done")) | length)/\(length) done" +
            (if any(. == "doing") then " · \(map(select(. == "doing")) | length) doing" else "" end) +
            (if any(. == "failed") then " · \(map(select(. == "failed")) | length) failed" else "" end)' <<<"$mj")
        printf '%smap: %s%s\n' "$D" "$m" "$R"
    fi
    # PR rounds: new colleague comments are input, drafts wait for a, a merged PR is information (y: done)
    local pj="$(task_note_dir "$id")/.task/pr.json" nc nd
    if [[ -s $pj ]]; then
        nc=$(pr_new_comments "$id" | jq length)
        ((nc > 0)) && waits+=("${Y}PR:$R $nc new comment$( ((nc > 1)) && echo s || true) (c sends them to the implementer)")
        jq -e 'any(.prs[]; .merged)' "$pj" >/dev/null 2>&1 && waits+=("${Y}PR merged:$R y exits to done")
        jq -e '.stale' "$pj" >/dev/null 2>&1 && waits+=("${D}PR data stale since $(date -r "$(mtime "$pj")" '+%H:%M') (gh failed: VPN?)$R")
    fi
    local dr=("$(task_note_dir "$id")/.task/drafts"/reply-*.md) # (no ls | wc: under pipefail a missing file ends the panel)
    nd=0
    [[ -e ${dr[0]} ]] && nd=${#dr[@]}
    ((nd > 0)) && waits+=("${Y}drafts:$R $nd repl$( ((nd > 1)) && echo ies || echo y) (a posts them)")
    [[ -f $(task_note_dir "$id")/.task/drafts/nudge.md ]] && waits+=("${Y}nudge:$R no answer for 24 working hours (a copies it)")
    if ((${#waits[@]})); then
        printf '\n%swaiting on you%s\n' "$B" "$R"
        printf '  %s\n' "${waits[@]}"
    fi
    next=$(awk '/^## Next step/{f=1; next} /^## /{f=0} /^<!-- auto:/{next} f && NF' "$(task_md "$id")" 2>/dev/null | head -c 1200)
    if [[ -n $next ]]; then
        printf '\n%snext step%s\n' "$B" "$R"
        fold -s -w "$((cols > 10 ? cols - 2 : 40))" <<<"$next" | head -8 | sed 's/^/  /'
    fi
    printf '\n%s%s%s\n' "$D" "$(jq -r '[.stage_log[-3:][] | "\(.at[11:16]) \(.from // "·") → \(.stage)"] | join("  ")' <<<"$st" 2>/dev/null)" "$R"
}

cmd_cycle() { # <id|.> [--watch] [--json] | --history [--json] | --key K (one panel key, for scripts) | --tick
    local id="" watch=0 json=0 tick=0 hist=0 key="" a
    while (($#)); do
        case $1 in --watch) watch=1 ;; --json) json=1 ;; --tick) tick=1 ;; --history) hist=1 ;; --key) key=${2:-}; shift ;; *) id=$1 ;; esac
        shift
    done
    # the panel and the history in baton (Fase 5b); --json, --key and --tick stay here (the panel's keys run them)
    if ((hist)) && baton_on cycle; then baton_run cycle "${id:-.}" --history $( ((json)) && echo --json); return; fi
    if ((watch && !json)) && baton_on cycle; then baton_tui cycle "${id:-.}" --watch; return; fi
    if ((hist)); then
        cycle_id "$id"
        state_read "$CYCLE_ID" | python3 -I "$DOT/task/loop.py" history /dev/stdin $( ((json)) && echo --json)
        return
    fi
    cycle_id "$id"
    id=$CYCLE_ID
    if ((json)); then
        jq -c --arg id "$id" --arg label "$(cycle_label "$id")" --argjson map "$(python3 -I "$DOT/task/map.py" "$(map_file "$id")" show)" \
            '{id: $id, label: $label} + . + {map: $map}' <<<"$(state_read "$id")"
        return
    fi
    if ((watch)); then panel_watch "cycle_sig $id" "cycle_frame $id" "cycle_key $id" "cycle_tick $id"; return; fi
    if [[ -n $key ]]; then # one or more keys in a row, as the panel gets them (e.g. gb: go to build)
        PANEL_MSG="" PANEL_PENDING=""
        local n
        for ((n = 0; n < ${#key}; n++)); do cycle_key "$id" "${key:n:1}"; done
        printf '%s\n' "$PANEL_MSG"
        return
    fi
    if ((tick)); then cycle_tick "$id"; wait; return; fi
    board_size
    cycle_frame "$id" "$B_COLS" "$B_LINES"
}

panel_watch() { # "sig-fn args" "frame-fn args" ["key-fn args"]: full-pane panel, redrawn only when the inputs, the size
    # or the message line change; keys other than q (quit) and r (redraw) go to key-fn, which may set PANEL_MSG
    local sigcmd=$1 framecmd=$2 keycmd=${3:-} tickcmd=${4:-} sig="" last="" frame shown="" key
    PANEL_MSG="" PANEL_PENDING=""
    [[ -n ${PANEL_LOG:-} ]] && exec 2>>"$PANEL_LOG" # debugging: the alternate screen hides errors
    # keys come from /dev/tty: without one every read fails at once and the loop would spin without its 1s pause
    { : </dev/tty; } 2>/dev/null || die "this panel needs a terminal"
    export LC_ALL=${LC_ALL:-en_US.UTF-8}
    BOARD_STTY=$(stty -g </dev/tty 2>/dev/null || true)
    stty -echo </dev/tty 2>/dev/null || true
    printf '\033[?1049h\033[?25l\033[H\033[2J'
    trap 'printf "\033[?25h\033[?1049l"; [[ -n ${BOARD_STTY:-} ]] && stty "$BOARD_STTY" </dev/tty 2>/dev/null; true' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    # resize: as on the board, SIGWINCH raises a flag and the next tick reads the size (no stty every second)
    local rc=0
    B_RESIZED=0
    trap 'B_RESIZED=1' WINCH
    board_size
    while :; do
        if ((B_RESIZED)); then B_RESIZED=0; board_size; fi
        [[ -n $tickcmd ]] && { $tickcmd || true; }
        sig="$($sigcmd) ${B_COLS}x$B_LINES $PANEL_MSG"
        if [[ $sig != "$last" ]]; then
            if [[ -n $PANEL_MSG ]]; then
                # (|| true: a frame taller than the pane makes head close the pipe; pipefail must not end the panel)
                frame=$($framecmd "$B_COLS" "$((B_LINES - 1))" 2>&1 | head -n "$((B_LINES - 2))") || true
                frame+=$'\n\033[38;2;255;192;102m'"${PANEL_MSG:0:$((B_COLS - 1))}"$'\033[0m'
            else
                frame=$($framecmd "$B_COLS" "$B_LINES" 2>&1 | head -n "$((B_LINES - 1))") || true
            fi
            frame=${frame//$'\n'/$'\033[K\n'}$'\033[K'
            last=$sig
            if [[ $frame != "$shown" ]]; then
                printf '\033[H%s\033[J' "$frame"
                shown=$frame
                [[ -n ${PANEL_TRACE:-} ]] && echo write >>"$PANEL_TRACE"
            fi
        fi
        key=""
        # a timeout (>128) is a tick; any other failure (the terminal went away, EOF) ends the panel
        rc=0
        IFS= read -rsn1 -t 1 key </dev/tty 2>/dev/null || rc=$?
        if ((rc > 128)); then continue; elif ((rc)); then exit 1; fi
        [[ $key == q ]] && exit 0
        if [[ $key == r ]]; then last=""; PANEL_MSG=""; continue; fi
        if [[ -n $keycmd ]]; then $keycmd "$key"; last=""; fi
    done
}

map_key() { # id key: the map panel's keys (spec §5)
    case $2 in '?') PANEL_MSG="map: A ──> B = A depends on B · r redraw · q quit · statuses change with task map <id> set" ;; esac
}

cycle_key() { # id key: the cycle panel's keys. y approves the plan / confirms a proposal / exits a merged PR; g then a
    # letter jumps to a stage directly (b build, c check, s ship, d done, x discarded, p paused); an unusual step needs
    # the key twice
    local id=$1 k=$2 st s target="" why=""
    # a pending confirmation is only for the same key, pressed again within a minute
    if [[ -n $PANEL_PENDING && $PANEL_PENDING != g ]] && { [[ ${PANEL_PENDING:0:1} != "$k" ]] || (($(date +%s) - ${PANEL_PENDING_AT:-0} > 60)); }; then
        PANEL_PENDING=""
    fi
    PANEL_PENDING_AT=$(date +%s)
    st=$(state_read "$id")
    s=$(jq -r '.stage // ""' <<<"$st")
    if [[ $PANEL_PENDING == g ]]; then # the stage picker's second key
        PANEL_PENDING=""
        case $k in b) target=build ;; c) target=check ;; s) target=ship ;; d) target=done ;; x) target=discarded ;; p) target=paused ;;
        *) PANEL_MSG="no stage picked"; return 0 ;; esac
        k=g
    else
    case $k in
    y) if [[ $(jq -r '.ready.kind // ""' <<<"$st") == plan ]]; then
            PANEL_MSG=$( (cmd_approve "$id") 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -v '^$' | tail -1) || true
            return 0
        fi
        target=$(jq -r '.ready.next // ""' <<<"$st")
        # in ship, a merged PR is information: y exits to done
        if [[ -z $target && $s == ship ]] && jq -e 'any(.prs[]; .merged)' "$(task_note_dir "$id")/.task/pr.json" >/dev/null 2>&1; then target=done; fi
        [[ -n $target ]] || { PANEL_MSG="nothing to confirm (no plan or stage proposed)"; return 0; } ;;
    g) PANEL_PENDING=g; PANEL_MSG="go to: b build · c check · s ship · d done · x discarded · p paused"; return 0 ;;
    p) target=paused ;;
    k) # the check decision: at the plan gate it changes the proposal; later it overrides the approved one
        local cur
        cur=$(jq -r 'if (.ready.kind // "") == "plan" then (.ready.check // "yes") else (.check // "yes") end' <<<"$st")
        [[ $cur == yes ]] && cur=no || cur=yes
        if (TASK_STAGE_BY=user cmd_stage "$id" --check "$cur" >/dev/null 2>&1); then PANEL_MSG="check: $cur"
        else PANEL_MSG="could not set the check (task stage $id --check $cur)"; fi
        return 0 ;;
    s) cycle_ask_stage "$id"; return 0 ;;
    c) PANEL_MSG=$(cycle_comments_key "$id") || true; return 0 ;;
    a) cycle_drafts_key_run "$id"; return 0 ;;
    '?') PANEL_MSG="y approve plan / confirm · k check yes/no · g go to a stage · p pause · s ask for a stage · c PR comments · a approve drafts · r redraw · q quit"; return 0 ;;
    *) return 0 ;;
    esac
    fi
    # (the picker is the user's explicit choice: no second press)
    [[ $k == g ]] || cycle_step_ok "$s" "$target" "$(jq -r '.check // "yes"' <<<"$st")" || why="${s:-no stage} → $target is not a usual step"
    if [[ -n $why && $PANEL_PENDING != "$k$target" ]]; then
        PANEL_PENDING="$k$target"
        PANEL_MSG="press $k again for $target: $why" # the key first: narrow panes cut the line
        return 0
    fi
    PANEL_PENDING=""
    PANEL_MSG=$( (TASK_STAGE_BY=user cmd_stage "$id" "$target" --yes) 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -v '^$' | tail -1) || true
}

cycle_ask_stage() { # id: asks the implementer to propose a stage from the development work only (key s)
    local id=$1 name
    name=$(agent_name_for task "$id" implementer)
    if ! hj agent get "$name" >/dev/null 2>&1; then PANEL_MSG="no implementer running (task agent $id implementer)"; return 0; fi
    hj agent prompt "$name" "The user asks you to propose the stage of this task. Judge only the development work (plan written? map built? code done? automated tests passing? QA running?), never the PR, the branch or the Azure/GitHub state. Then run: task ready . <stage> --note \"<why>\"." >/dev/null 2>&1 &&
        PANEL_MSG="asked $name to propose a stage" || PANEL_MSG="could not reach $name"
}

cycle_drafts_key_run() { # a, in the panel's own shell (PANEL_PENDING must survive between presses)
    local id=$1 summary
    summary=$(pr_drafts "$id" | paste -sd';' - | cut -c1-200)
    if [[ $summary == "no drafts" ]]; then PANEL_MSG="no drafts"; return 0; fi
    # the second press posts only the drafts the first press showed
    if [[ $PANEL_PENDING != "a:$summary" ]]; then PANEL_PENDING="a:$summary"; PANEL_MSG="press a again to post: $summary"; return 0; fi
    PANEL_PENDING=""
    PANEL_MSG=$(pr_drafts "$id" --post --yes 2>&1 | tail -1) || true
}

cycle_comments_key() { pr_comments "$1" --send 2>&1 | tail -1; } # c: the new PR comments to the implementer

cmd_hooks() { # [--apply]: brings every task and epic folder to the current templates — .claude/settings.json
    # (SessionStart, Stop, PostToolUse hooks) and CLAUDE.md; running agents are not touched (they read them on their next session)
    local apply=0 s md d e id n=0
    [[ ${1:-} == --apply ]] && apply=1
    hooks_sync() { # file rendered-tmp label
        if ! cmp -s "$2" "$1"; then
            n=$((n + 1))
            printf '%s  %s\n' "$3" "${1#"$HOME"/}"
            ((apply)) && { mkdir -p "$(dirname "$1")"; cp "$2" "$1"; }
        fi
        rm -f "$2"
    }
    for s in $(all_spaces); do
        use_space "$s"
        while read -r -u 3 id; do md=$(task_md "$id")
            d=$(task_dir "$id")
            local tmp
            tmp=$(mktemp); render_settings >"$tmp"
            hooks_sync "$d/.claude/settings.json" "$tmp" hooks
            tmp=$(mktemp); render_task_claude "$id" >"$tmp"
            hooks_sync "$d/CLAUDE.md" "$tmp" claude
        done 3< <(task_ids)
        while read -r -u 3 e; do
            md=$(epic_md "$e") d=$(epic_dir "$e")
            if note_migrated "$md"; then # a vault epic's code folder (task epic new / doctor migrate wrote its settings)
                tmp=$(mktemp); render_settings >"$tmp"
                hooks_sync "$d/.claude/settings.json" "$tmp" hooks
            fi
            tmp=$(mktemp); render "$TEMPLATES/CLAUDE-epic.md" "LABEL=$(epic_label "$e")" | vault_claude "$md" >"$tmp"
            hooks_sync "$d/CLAUDE.md" "$tmp" claude
        done 3< <(epic_ids)
    done
    if ((n == 0)); then info "every task and epic folder is current"
    elif ((apply)); then info "$n files updated (agents read them on their next session)"
    else info "dry run: $n files to update (task hooks --apply)"; fi
}

# The task's control tab: the implementer on the left at full height; on the right the cycle panel on top (about as
# tall as it needs) and the map panel under it (the rest). herdr's --ratio is the share the original pane keeps.
CYCLE_SPLIT_RIGHT=0.45 # the implementer keeps 45% of the width: the map's chart needs ~86 columns
CYCLE_SPLIT_DOWN=0.38  # the cycle panel keeps 38% of the right column, the map gets the rest

cycle_panels_up() { # id implementer-pane [force]: the cycle and map panels in the right column — with TASK_CYCLE=1,
    # or forced by `task panels`
    [[ ${TASK_CYCLE:-0} == 1 || -n ${3:-} ]] || return 0
    local id=$1 pane=$2 dir cp
    dir=$(task_dir "$id")
    cp=$(pane_split "$pane" right "$dir" "$CYCLE_SPLIT_RIGHT")
    [[ -n $cp && $cp != null ]] || { warn "could not open the cycle panel"; return 0; }
    pane_label "$cp" cycle
    hj pane run "$cp" "$(task_cmd cycle "$id" --watch)" >/dev/null || warn "could not start the cycle panel"
    cycle_has_map "$id" && cycle_map_under "$id" "$cp" # the map is optional: a pane only when the task has one
    hj pane focus "$pane" >/dev/null 2>&1 || true
}

cycle_has_map() { [[ -s $(map_file "$1") ]] && [[ $(jq '.nodes | length' "$(map_file "$1")" 2>/dev/null || echo 0) -gt 0 ]]; }

cycle_map_pane_if_needed() { # id: the task's first map node on a tab with panels: the map pane appears under the cycle
    local id=$1 ws tab cp
    read -r ws tab < <(task_live "$id") || true
    [[ -n $tab ]] || return 0
    cp=$(tab_pane_labeled "$tab" cycle)
    [[ -n $cp && -z $(tab_pane_labeled "$tab" map) ]] || return 0
    cycle_map_under "$id" "$cp"
}

cycle_map_under() { # id cycle-pane: a map panel split from the bottom of the cycle panel
    local id=$1 cp=$2 mp
    mp=$(pane_split "$cp" down "$(task_dir "$id")" "$CYCLE_SPLIT_DOWN")
    [[ -n $mp && $mp != null ]] || { warn "could not open the map panel"; return 0; }
    pane_label "$mp" map
    hj pane run "$mp" "$(task_cmd map "$id" render --watch)" >/dev/null || warn "could not start the map panel"
}

cmd_panels() { # <id|.> [--rearrange]: adds the cycle and map panels beside a live task's implementer without closing
    # anything (spec §9; only when the implementer is idle: never touches a working or blocked agent).
    # --rearrange: an older tab (map full width at the bottom) gets the map under the cycle panel: only the map pane
    # is closed and opened again; the cycle pane keeps running and no agent pane is closed or recreated.
    if baton_on panels; then baton_run panels "$@"; return; fi # ported to baton (Phase 5a); TASK_BATON=0 runs the rest
    local id=${1:-} ws tab pane st p cp mp
    cycle_id "$id"
    id=$CYCLE_ID
    read -r ws tab < <(task_live "$id") || true
    [[ -n $tab ]] || die "$(task_label "$id") is not on screen (task open $id brings it up, with the panels)"
    if [[ ${2:-} == --rearrange ]]; then
        cp=$(tab_pane_labeled "$tab" cycle) mp=$(tab_pane_labeled "$tab" map)
        [[ -n $cp ]] || die "$(task_label "$id") has no cycle panel (task panels $id adds both)"
        [[ -z $mp ]] || hj pane close "$mp" >/dev/null 2>&1 || die "could not close the map panel $mp"
        cycle_has_map "$id" || { info "$(task_label "$id"): no map (it is optional): the cycle panel takes the column"; return 0; }
        cycle_map_under "$id" "$cp"
        info "$(task_label "$id"): the map is now under the cycle panel"
        return 0
    fi
    for p in cycle map; do
        [[ -n $(tab_pane_labeled "$tab" "$p") ]] && { info "$(task_label "$id") already has its panels"; return 0; }
    done
    pane=$(tab_pane_labeled "$tab" implementer)
    [[ -n $pane ]] || pane=$(tab_root_pane "$tab")
    st=$(hj pane get "$pane" 2>/dev/null | jq -r '.result.pane.agent_status // ""') || st=""
    [[ $st == working || $st == blocked ]] && die "$(task_label "$id"): the implementer is $st; try again when it is idle"
    cycle_panels_up "$id" "$pane" force
    cycle_relabel "$id"
    info "$(task_label "$id"): cycle and map panels added"
}

# ── PR rounds (spec §6) ──────────────────────────────────────────────────────
# .task/pr.json       {prs: [{repo, number, url, state, draft, merged, me, comments: [{id, kind, author, body, path,
#                     line, at}]}], fetched, stale}  — refreshed by `task pr <id> sync` (the cycle panel does it in pr)
# .task/pr-seen.json  ids of comments already sent to the implementer
# .task/pr-posted.json {at, reviewers, repo, number} — the last time replies were posted / review re-requested
# .task/drafts/       reply-<comment id>.md (posted with `a`), nudge.md (copied, never posted)
# Nothing reaches GitHub without the user's key press (a, or --post --yes on the CLI).

pr_sync() { # id: refreshes .task/pr.json; when gh fails (no VPN…) the last good file stays, marked stale
    local id=$1 dir nd f tmp wt b j n inline me ok=1 out=()
    dir=$(task_dir "$id") nd=$(task_note_dir "$id") # code (worktrees) · note (.task/)
    f="$nd/.task/pr.json"
    mkdir -p "$nd/.task"
    for wt in "$dir"/*/; do
        wt=${wt%/}
        [[ -e $wt/.git ]] || continue
        b=$(git -C "$wt" branch --show-current 2>/dev/null) || continue
        [[ -n $b ]] || continue
        if ! j=$(gh_in "$wt" pr view "$b" --json url,number,state,isDraft,mergedAt,reviews,comments 2>&1); then
            grep -qi 'no pull requests found' <<<"$j" || ok=0
            continue
        fi
        j=$(sed -n '/^{/,$p' <<<"$j")
        n=$(jq -r .number <<<"$j")
        inline=$(gh_in "$wt" api "repos/{owner}/{repo}/pulls/$n/comments" 2>/dev/null | sed -n '/^\[/,$p') || true
        me=$(gh_in "$wt" api user --jq .login 2>/dev/null | tail -1) || true
        out+=("$(jq -c --arg repo "$(basename "$wt")" --arg me "$me" --argjson inline "${inline:-[]}" '
            {repo: $repo, number, url, state, draft: (.isDraft // false), merged: ((.mergedAt // "") != ""), me: $me,
             comments: ([.reviews[]? | select((.body // "") != "") |
                          {id: ("r" + (.id | tostring)), kind: "review", author: .author.login, body, at: .submittedAt}] +
                        [.comments[]? | {id: ("c" + (.id | tostring)), kind: "comment", author: .author.login, body, at: .createdAt}] +
                        [$inline[]? | {id: ("i" + (.id | tostring)), kind: "inline", author: .user.login, body, path,
                          line: (.line // .original_line), at: .created_at}])}' <<<"$j")")
    done
    tmp=$(mktemp "$nd/.task/.pr.XXXXXX")
    if ((ok == 0)) && [[ -s $f ]]; then
        jq '.stale = true' "$f" >"$tmp" && mv -f "$tmp" "$f"
        return 0
    fi
    printf '%s\n' "${out[@]}" | jq -s --argjson stale "$((1 - ok))" '{prs: ., fetched: (now | floor), stale: ($stale == 1)}' >"$tmp" && mv -f "$tmp" "$f"
    local urls # the front matter lists every PR the task had (written when the set grows; pr.json stays the cache)
    mapfile -t urls < <(jq -r '.prs[].url // empty' "$f" 2>/dev/null)
    ((${#urls[@]})) && fm_list_add "$(task_md "$id")" prs 1 "${urls[@]}"
    next_refresh "$id"
}

pr_new_comments() { # id -> JSON array of comments from others not sent to the implementer yet
    local dir nd
    dir=$(task_dir "$1") nd=$(task_note_dir "$1") # code (worktrees) · note (.task/)
    [[ -s $nd/.task/pr.json ]] || { echo '[]'; return 0; }
    jq -c --argjson seen "$(cat "$nd/.task/pr-seen.json" 2>/dev/null || echo '[]')" '
        [.prs[] | .repo as $r | .number as $n | .me as $me | .comments[] |
         select(.author != $me and (.id as $i | $seen | index($i) | not)) | . + {repo: $r, number: $n}]' "$nd/.task/pr.json"
}

pr_comments() { # id [--send]: the new comments as the implementer's input (triage); --send prompts it and marks them sent
    local id=$1 send=${2:-} new msg name dir nd
    dir=$(task_dir "$id") nd=$(task_note_dir "$id") # code (worktrees) · note (.task/)
    new=$(pr_new_comments "$id")
    [[ $(jq length <<<"$new") -gt 0 ]] || { echo "no new PR comments"; return 0; }
    msg="New review comments on the pull request of task $id (round input). Triage each one: a question → write the answer as a draft in .task/drafts/reply-<id>.md (the user posts it with a); a change request → note it in TASK.md and run task ready . build --note \"PR round: <summary>\"; a disagreement → write it in TASK.md Next step for the user. Do not post anything yourself.
$(jq -r '.[] | "- [\(.id)] \(.author) on \(.repo)#\(.number)\(if .path then " \(.path):\(.line // "")" else "" end): \(.body | gsub("\n"; " ") | .[0:400])"' <<<"$new")"
    if [[ $send != --send ]]; then printf '%s\n' "$msg"; return 0; fi
    name=$(agent_name_for task "$id" implementer)
    hj agent get "$name" >/dev/null 2>&1 || { echo "no implementer running (task agent $id implementer)"; return 1; }
    hj agent prompt "$name" "$msg" >/dev/null 2>&1 || { echo "could not reach $name"; return 1; }
    jq -c --argjson new "$new" '. + [$new[].id] | unique' <(cat "$nd/.task/pr-seen.json" 2>/dev/null || echo '[]') >"$nd/.task/pr-seen.json.tmp" &&
        mv -f "$nd/.task/pr-seen.json.tmp" "$nd/.task/pr-seen.json"
    task_log "$id" "PR round: $(jq length <<<"$new") new comments sent to $name"
    echo "sent $(jq length <<<"$new") comments to $name"
}

pr_drafts() { # id [--post [--yes]]: lists the drafts; --post posts the replies and re-requests review (only with --yes
    # or a terminal confirmation: this writes to GitHub), the nudge is copied (TASK_CLIP, default pbcopy), never posted
    local id=$1 post=${2:-} yes=${3:-} dir nd d f cid c wt n reviewers=() r posted=0
    dir=$(task_dir "$id") nd=$(task_note_dir "$id") # code (worktrees) · note (.task/)
    d="$nd/.task/drafts"
    shopt -s nullglob
    local replies=("$d"/reply-*.md) nudge="$d/nudge.md"
    shopt -u nullglob
    if [[ $post != --post ]]; then
        ((${#replies[@]})) || [[ -f $nudge ]] || { echo "no drafts"; return 0; }
        for f in "${replies[@]}"; do printf 'reply %s: %s\n' "$(basename "$f" .md | sed 's/^reply-//')" "$(head -c 120 "$f" | tr '\n' ' ')"; done
        [[ -f $nudge ]] && printf 'nudge (copied, not posted): %s\n' "$(head -c 120 "$nudge" | tr '\n' ' ')"
        return 0
    fi
    if [[ $yes != --yes ]]; then
        [[ -t 0 ]] || { echo "posting to GitHub needs the user's confirmation (--yes or the a key)"; return 1; }
        cycle_ask "post ${#replies[@]} replies and re-request review?" || { echo "nothing posted"; return 0; }
    fi
    mkdir -p "$d/sent"
    for f in "${replies[@]}"; do
        cid=$(basename "$f" .md | sed 's/^reply-//')
        c=$(jq -c --arg i "$cid" '[.prs[] | .repo as $r | .number as $n | .comments[] | select(.id == $i) | . + {repo: $r, number: $n}][0] // empty' "$nd/.task/pr.json" 2>/dev/null)
        [[ -n $c ]] || { echo "skipped $cid: not in the PR comments"; continue; }
        wt="$dir/$(jq -r .repo <<<"$c")"
        n=$(jq -r .number <<<"$c")
        if [[ $(jq -r .kind <<<"$c") == inline ]]; then
            gh_in "$wt" api -X POST "repos/{owner}/{repo}/pulls/$n/comments/${cid#i}/replies" -F "body=@$f" >/dev/null || { echo "failed: $cid"; continue; }
        else
            gh_in "$wt" pr comment "$n" --body-file "$f" >/dev/null || { echo "failed: $cid"; continue; }
        fi
        reviewers+=("$(jq -r '"\(.repo)#\(.number) \(.author)"' <<<"$c")") # per PR: repo#n reviewer
        mv -f "$f" "$d/sent/$(date +%s)-$(basename "$f")"
        posted=$((posted + 1))
    done
    if ((posted)); then # review re-requested on each PR from the people who commented on it
        local pr_ rv_
        while read -r pr_ rv_; do
            gh_in "$dir/${pr_%#*}" api -X POST "repos/{owner}/{repo}/pulls/${pr_##*#}/requested_reviewers" -f "reviewers[]=$rv_" >/dev/null 2>&1 || true
        done < <(printf '%s\n' "${reviewers[@]}" | sort -u)
        printf '%s\n' "${reviewers[@]}" | sort -u | jq -R 'split(" ") | {pr: .[0], reviewer: .[1]}' | jq -s \
            '{at: (now | floor), prs: (group_by(.pr) | map({pr: .[0].pr, reviewers: map(.reviewer)})),
              reviewers: (map(.reviewer) | unique), repo: (.[0].pr | split("#")[0]), number: (.[0].pr | split("#")[1] | tonumber)}' \
            >"$nd/.task/pr-posted.json"
        task_log "$id" "PR round: $posted replies posted, review re-requested ($(printf '%s\n' "${reviewers[@]}" | sort -u | paste -sd';' -))"
    fi
    if [[ -f $nudge ]]; then
        ${TASK_CLIP:-pbcopy} <"$nudge" && mv -f "$nudge" "$d/sent/$(date +%s)-nudge.md" && echo "nudge copied to the clipboard (send it yourself)"
    fi
    echo "posted $posted replies"
}

work_hours_since() { # epoch -> working hours (Mon–Fri) elapsed since then
    python3 -I -c 'import sys, datetime as d
t = d.datetime.fromtimestamp(int(sys.argv[1])); now = d.datetime.now(); h = 0
while t < now:
    if t.weekday() < 5: h += 1
    t += d.timedelta(hours=1)
print(h)' "$1"
}

pr_nudge_check() { # id: 24 working hours after the last post with no new comment → a nudge draft (copied with a)
    local id=$1 dir nd p at
    dir=$(task_dir "$id") nd=$(task_note_dir "$id") # code (worktrees) · note (.task/)
    p="$nd/.task/pr-posted.json"
    [[ -s $p && ! -f $nd/.task/drafts/nudge.md ]] || return 0
    at=$(jq -r .at "$p")
    (($(work_hours_since "$at") >= ${TASK_NUDGE_HOURS:-24})) || return 0
    [[ $(jq --argjson at "$at" '[.[] | select((.at // "") | fromdateiso8601? // 0 | . > $at)] | length' <<<"$(pr_new_comments "$id")") == 0 ]] || return 0
    mkdir -p "$nd/.task/drafts"
    jq -r '"Hi \(.reviewers | map("@" + .) | join(" ")), a gentle reminder: I answered your comments on \(if .prs then (.prs | map(.pr) | join(", ")) else "\(.repo)#\(.number)" end). Could you take another look when you have a moment? Thanks!"' "$p" >"$nd/.task/drafts/nudge.md"
    task_log "$id" "PR round: no answer for ${TASK_NUDGE_HOURS:-24} working hours; nudge drafted (a copies it)"
}

cycle_tick_step() { # id [--sync]: the ship tick of `baton watch`, which checked the TTL and took .task/pr.sync.lock
    # (it removes the lock): the PR sync when asked, then the nudge
    local id=${1:?usage: task __cycle-tick <id> [--sync]} s
    s=$(space_of_id "$id")
    [[ -n $s ]] && use_space "$s"
    [[ -f $(task_md "$id") ]] || die "no task $id"
    [[ ${2:-} == --sync ]] && { pr_sync "$id" >/dev/null 2>&1 || true; }
    pr_nudge_check "$id" 2>/dev/null || true
}
cycle_tick() { # id: what the cycle panel does on its own each second: in pr, refresh the PR every TASK_PR_CACHE_TTL
    # seconds (in the background) and draft a nudge when one is due
    local id=$1 dir f lock
    [[ $(state_read "$id" | jq -r '.stage // ""') == ship ]] || return 0
    dir=$(task_note_dir "$id")
    f="$dir/.task/pr.json"
    if [[ ! -s $f ]] || (($(date +%s) - $(mtime "$f") >= ${TASK_PR_CACHE_TTL:-300})); then
        lock="$dir/.task/pr.sync.lock"
        if mkdir "$lock" 2>/dev/null; then
            (pr_sync "$id" >/dev/null 2>&1; rmdir "$lock") &
        elif (($(date +%s) - $(mtime "$lock") > 120)); then rmdir "$lock" 2>/dev/null || true; fi
    fi
    pr_nudge_check "$id" 2>/dev/null || true
}

cmd_pr() { # <id|.> sync | comments [--send] | drafts [--post [--yes]] | body [--post [--yes]]
    if baton_on pr; then baton_run pr "$@"; return; fi # ported to baton (Phase 5a); TASK_BATON=0 runs the rest
    local id=${1:-} sub=${2:-}
    [[ -n $sub ]] || die "usage: task pr <id> sync|comments [--send]|drafts [--post [--yes]]|body [--post [--yes]]"
    shift 2
    cycle_id "$id"
    id=$CYCLE_ID
    case $sub in
    sync) pr_sync "$id" && info "$(task_label "$id"): PR state refreshed ($(jq -r '[.prs[].comments[]] | length' "$(task_note_dir "$id")/.task/pr.json") comments$(jq -r 'if .stale then ", stale: gh failed" else "" end' "$(task_note_dir "$id")/.task/pr.json"))" ;;
    comments) pr_comments "$id" "${1:-}" ;;
    drafts) pr_drafts "$id" "${1:-}" "${2:-}" ;;
    body) cmd_pr_body "$id" "$@" ;;
    *) die "task pr: unknown command '$sub'" ;;
    esac
}

cmd_pr_body() { # <id|.> [--post [--yes]]: the PR description: summary + the change map as Mermaid (posted only with --post
    if baton_on pr-body; then baton_run pr-body "$@"; return; fi # ported to baton (Phase 5a); TASK_BATON=0 runs the rest
    # and the user's confirmation)
    local id=${1:-} post=${2:-} yes=${3:-} dir md body wt b n ticket closes=""
    cycle_id "$id"
    id=$CYCLE_ID
    dir=$(task_dir "$id")
    md=$(task_md "$id")
    ticket=$(fm_get "$md" ticket)
    if [[ $ticket == */*#* ]]; then closes="Closes $ticket" # GitHub closes the issue when the PR merges
    elif [[ $TASK_SPACE == work && $ticket =~ ^[0-9]+$ ]]; then closes="AB#$ticket"; fi # Azure Boards links the PR
    body=$(printf '## %s\n\n%s%s\n\n## Change map\n\n`A --> B`: A depends on B.\n\n```mermaid\n%s\n```\n' \
        "$(t_title "$md")" "${closes:+$closes$'\n\n'}" "$(awk '/^## Context/{f=1; next} /^## /{f=0} f' "$md" | sed '/^[[:space:]]*$/N;/^\n$/D')" \
        "$(python3 -I "$DOT/task/map.py" "$(map_file "$id")" mermaid)")
    if [[ $post != --post ]]; then printf '%s\n' "$body"; return 0; fi
    if [[ $yes != --yes ]]; then
        [[ -t 0 ]] || die "posting to GitHub needs the user's confirmation (--yes)"
        printf '%s\n' "$body"
        cycle_ask "replace the PR description with this?" || { info "nothing posted"; return 0; }
    fi
    for wt in "$dir"/*/; do
        wt=${wt%/}
        [[ -e $wt/.git ]] || continue
        b=$(git -C "$wt" branch --show-current 2>/dev/null) || continue
        n=$(gh_in "$wt" pr view "$b" --json url,number --jq .number 2>/dev/null | tail -1) || continue
        [[ -n $n ]] || continue
        gh_in "$wt" pr edit "$n" --body "$body" >/dev/null && info "PR description updated: $(basename "$wt")#$n"
    done
}

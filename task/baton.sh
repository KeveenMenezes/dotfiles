# shellcheck shell=bash
# baton (task v2, the Go core: github.com/KeveenMenezes/baton) takes over the data and cycle commands of `task` one
# by one (strangler, Fase 2): log, lint, compact-memory's rotation, the Next step block, the cycle summary, stage,
# ready, approve, accept, review-finding and map (2a); status, list, map render (not --watch), stats, the PR line and
# the tracker (GitHub: start; Azure Boards: items, wiql, create, start) (2b). baton writes the files and the Log; what
# only this script can do in herdr (the label, the role agents, notifications, the exits) comes back as effects that
# run here. The functions keep their names and delegate inside (the board and the hub call cmd_status and pr_line).
#   TASK_BATON=1  always baton (an error when it is missing)   TASK_BATON=0  the bash path (memory.py, jq, map.py,
#                 stats.py, graph-easy, ado.sh)
#   unset         baton when it is in PATH (TASK_BATON_BIN names another binary)
# `baton_on <command>` also wants that command in `baton help`: an older baton (a 2a one has no status, list, stats or
# tracker) leaves the newer commands on the bash path until it is reinstalled, instead of failing.
# The hooks and cycle-summary.sh decide the same way on their own (they do not source this file).

baton_on() { # [command] -> 0 when the commands (that one: the baton in use has it) go to baton
    [[ ${TASK_BATON:-} == 0 ]] && return 1
    if command -v "${TASK_BATON_BIN:-baton}" >/dev/null 2>&1; then
        [[ -z ${1:-} ]] || baton_has "$1" && return 0
        [[ ${TASK_BATON:-} == 1 ]] && die "TASK_BATON=1 but ${TASK_BATON_BIN:-baton} has no '$1' (an older baton: go install github.com/KeveenMenezes/baton/cmd/baton@latest, or TASK_BATON=0)"
        return 1
    fi
    [[ ${TASK_BATON:-} == 1 ]] && die "TASK_BATON=1 but ${TASK_BATON_BIN:-baton} is not in PATH (go install github.com/KeveenMenezes/baton/cmd/baton@latest, or TASK_BATON=0)"
    return 1
}

baton_has() { # command -> 0 when `baton help` lists it; read once per process (the board and the hub loop)
    [[ -n ${BATON_COMMANDS:-} ]] || BATON_COMMANDS=" $(command "${TASK_BATON_BIN:-baton}" help 2>/dev/null | awk '/^  [a-z]/ { printf "%s ", $1 }')"
    [[ $BATON_COMMANDS == *" $1 "* ]]
}

# the config.sh settings baton reads (config.sh sets them without export), plus each role's TASK_MODEL_/EFFORT_/1M_/BRIEF_
BATON_PASS=(TASK_WORK_GH_ORGS TASK_PERSONAL_REPOS_DIR TASK_BATON_EFFECTS TASK_CYCLE_ROLES TASK_NOTIFY TASK_VISUAL
    TASK_AGENT_KIND TASK_BRIEF_SUFFIX TASK_CLAUDE_DIRS TASK_STAGE_BY TASK_LOG_KEEP TASK_MD_MAX_KB EPIC_MD_MAX_KB
    TASK_PR_CACHE_TTL TASK_WATCH_INTERVAL TASK_WATCH_SYNC_EVERY TASK_AUTOPARK_EVERY TASK_WATCH_LABEL TASK_DOTFILES
    TASK_WIP_LIMIT TASK_WORK_NAME TASK_BOARD_INTERVAL TASK_HUB_REFRESH TASK_BRANCH_PREFIX)

baton_run() { # baton args…: baton with the roots of both spaces, its messages saying `task`, and the config.sh
    # settings it reads (BATON_PASS; TASK_ROLES_DIR only when set: baton has the roles embedded, with overrides in
    # ~/.config/baton/roles/, Phase 5a). They win over baton's
    # own ~/.config/baton/config.toml, whose [[spaces]] BATON_ROOTS leaves out whole (`baton config show` tells the source)
    local v pass=()
    for v in "${BATON_PASS[@]}" $(compgen -v TASK_MODEL_) $(compgen -v TASK_EFFORT_) $(compgen -v TASK_1M_) $(compgen -v TASK_BRIEF_); do
        [[ -n ${!v+x} ]] && pass+=("$v=${!v}")
    done
    local notes="${WORK_NOTES-${TASK_NOTES:-}}${TASK_PERSONAL_ROOT:+:${TASK_PERSONAL_NOTES:-}}" # by position, as the roots
    [[ $notes == *[!:]* ]] && pass+=("BATON_NOTES=$notes")
    [[ -n ${TASK_ROLES_DIR:-} ]] && pass+=("TASK_ROLES_DIR=$TASK_ROLES_DIR")
    # each space's clones, branch prefix and Inbox, by position as the roots (the life-cycle commands, Phase 5a)
    local p=${TASK_PERSONAL_ROOT:+1} pinbox=${TASK_PERSONAL_INBOX:-$HOME/Inbox.md}
    pass+=("BATON_REPOS=${WORK_REPOS-${TASK_REPOS_DIR:-}}${p:+:${TASK_PERSONAL_REPOS_DIR:-$HOME}}"
        "BATON_BRANCH_PREFIXES=${WORK_BRANCH_PREFIX-${TASK_BRANCH_PREFIX:-}}${p:+:${TASK_PERSONAL_BRANCH_PREFIX:-feat}}"
        "BATON_INBOXES=${TASK_INBOX:-$pinbox}${p:+:$pinbox}")
    env "${pass[@]}" \
        BATON_ROOTS="${WORK_ROOT:-${TASK_ROOT:-}}${TASK_PERSONAL_ROOT:+:$TASK_PERSONAL_ROOT}" BATON_PROG=task \
        "${TASK_BATON_BIN:-baton}" "$@"
}

baton_tui() { # command args…: one of baton's screens (Fase 5b: board, hub/pick, the cycle and map panels, visual trail).
    # Their actions (open, park, close, agent, new, stage, approve…) run baton itself (Fase 5a, ADR 0011); what it does
    # not run yet (cycle --key/--tick) comes back here through TASK_BIN. The hub's folders are this script's
    # repositories roots (TASK_HUB_DIRS)
    local d hub=""
    for d in "${WORK_REPOS:-${TASK_REPOS_DIR:-}}" "${TASK_PERSONAL_REPOS_DIR:-}" "${TASK_PROJECT_DIRS[@]}"; do
        [[ -n $d ]] && hub+="${hub:+:}$d"
    done
    TASK_BIN="$DOT/bin/task" TASK_HUB_DIRS="${TASK_HUB_DIRS:-$hub}" baton_run "$@"
}

baton_cmd() { # command args…: baton, then the effects it wrote, in order; baton's exit code (the bash die: exit 1)
    local f rc=0 effects=()
    f=$(mktemp "${TMPDIR:-/tmp}/task-effects.XXXXXX")
    BATON_EFFECTS=$f baton_run "$@" || rc=$?
    mapfile -t effects <"$f"
    rm -f "$f" # before the effects: one that dies (set -e) leaves nothing behind
    baton_effects "${effects[@]}"
    ((rc == 0)) || exit "$rc"
}

baton_effects() { # line…: each is ["id", "kind", args…] (baton internal/cycle Effect); the bash function does it
    local line id kind
    for line in "$@"; do
        [[ -n $line ]] || continue
        eval "set -- $(jq -r '@sh' <<<"$line")"
        id=$1 kind=$2
        shift 2
        # the task's space first, as cycle_id does on the bash path: task_dir, the label and the roles read TASK_ROOT
        # (a task of the other space named by id, e.g. the hub's s key or `task ready <id>` from another folder)
        require_task "$id"
        case $kind in
        relabel) cycle_relabel "$id" ;;
        roles) cycle_roles "$id" "$@" ;;
        exit) cycle_exit "$id" "$@" ;;
        notify-ready) visual_notify_ready "$id" "$@" ;;
        say-implementer) cycle_say_implementer "$id" "$@" ;;
        brief) cycle_brief_role "$id" "$@" ;;
        park-role) cycle_park_role "$id" "$@" ;;
        start-tester) cycle_start_tester "$id" ;;
        map-pane) cycle_map_pane_if_needed "$id" 2>/dev/null || true ;;
        *) warn "baton: unknown effect '$kind' (a newer baton than this task?)" ;;
        esac
    done
    return 0
}

mem() { # memory.py's commands (log, lint, rotate, next) through baton or memory.py
    if baton_on "$1"; then baton_run "$@"; else python3 -I "$TASK_MEMORY_PY" "$@"; fi
}

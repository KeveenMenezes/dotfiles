# shellcheck shell=bash
# Layout and lifecycle for bin/task (sourced after task/epic.sh): where a task lives in herdr, parking,
# auto-park, the WIP limit, the per-task "bg" tab, the account desks and the relayout of an existing epic.
#
# Only work in progress is on screen. A task is "open" while it has a place in herdr and "parked" when it has
# none: its worktrees, TASK.md and role sessions stay (front matter `parked: <date time>`), and the next
# `task open` / `task agent` brings it back with the same Claude sessions (resumed by id).
#
# Two layouts, chosen by what the running herdr can do (TASK_LAYOUT=auto|tabs|workspaces):
#   workspaces (herdr with `workspace create --group`): the epic is a herdr group named after its control
#     workspace label; the control workspace has the controller and the board, and every open task is its own
#     workspace in that group with the tabs dev (implementer | tester), review (reviewer) and bg.
#   tabs (fallback): one workspace per epic: the control tab plus, per open task, a tab "<label>" with its
#     roles and a tab "<label> · bg".
# Lookups accept both, so an epic can be half moved (task epic relayout).

TASK_WIP_LIMIT=${TASK_WIP_LIMIT:-3}
TASK_PARK_HOURS=${TASK_PARK_HOURS:-8}
DESK_ROLES=(triage docs infra)

herdr_groups() { # 0 when the running herdr has workspace groups (cached per process tree)
    if [[ -z ${HERDR_GROUPS:-} ]]; then
        if "$TASK_HERDR" workspace create --help 2>&1 | grep -q -- '--group'; then HERDR_GROUPS=1; else HERDR_GROUPS=0; fi
        export HERDR_GROUPS
    fi
    [[ $HERDR_GROUPS == 1 ]]
}

layout_mode() { # -> workspaces | tabs
    case ${TASK_LAYOUT:-auto} in
    tabs) echo tabs ;;
    *) if herdr_groups; then echo workspaces; else echo tabs; fi ;;
    esac
}

mtime() { stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null || echo 0; }

dur() { # seconds -> 3d / 5h / 12m
    local s=$1
    if ((s >= 172800)); then echo "$((s / 86400))d"; elif ((s >= 3600)); then echo "$((s / 3600))h"; else echo "$((s / 60))m"; fi
}

session_file() { # uuid -> path of its Claude transcript (empty when none)
    local d f
    for d in ${TASK_CLAUDE_DIRS:-$HOME/.claude $HOME/.claude-wiipo}; do
        for f in "$d"/projects/*/"$1".jsonl; do [[ -f $f ]] && { echo "$f"; return 0; }; done
    done
    return 0
}

task_idle_s() { # id -> seconds since the last activity (TASK.md or any of its role transcripts)
    local md newest m r u f
    md="$(task_dir "$1")/TASK.md"
    newest=$(mtime "$md")
    for r in "${TASK_ROLES[@]}"; do
        u=$(fm_get "$md" "session_$r")
        [[ -n $u ]] || continue
        f=$(session_file "$u")
        [[ -n $f ]] || continue
        m=$(mtime "$f")
        ((m > newest)) && newest=$m
    done
    echo $(($(date +%s) - newest))
}

task_epic_of() { # id -> its epic (empty when the epic folder is missing)
    local e
    e=$(fm_get "$(task_dir "$1")/TASK.md" epic)
    [[ -n $e && -f $(epic_dir "$e")/EPIC.md ]] && echo "$e"
    return 0
}

# ── where a task is on screen ────────────────────────────────────────────────
is_task_ws() { # ws id -> 0 when ws is the task's own workspace
    [[ $(hj workspace get "$1" | jq -r --arg l "$(task_label "$2")" --arg n "$(task_wslabel "$2")" "$LABEL_JQ$TASK_WS_JQ"' .result.workspace // {label: ""} | task_ws($l; $n)') == true ]]
}

task_ws() { # id -> workspace id of the task's own workspace (new or old label), empty when none
    hj workspace list | jq -r --arg l "$(task_label "$1")" --arg n "$(task_wslabel "$1")" "$LABEL_JQ$TASK_WS_JQ"' .result.workspaces[] | select(task_ws($l; $n)) | .workspace_id' | head -1
}

task_live() { # id -> "ws tab" of the task's main tab when it is open (either layout), else nothing
    local label ws tab e
    label=$(task_label "$1")
    ws=$(task_ws "$1")
    if [[ -n $ws ]]; then
        tab=$(tab_find "$ws" dev)
        [[ -n $tab ]] || tab=$(hj tab list --workspace "$ws" | jq -r '.result.tabs[0].tab_id // empty')
        echo "$ws $tab"
        return 0
    fi
    e=$(task_epic_of "$1")
    [[ -n $e ]] || return 0
    ws=$(epic_ws "$e")
    [[ -n $ws ]] || return 0
    tab=$(tab_find "$ws" "$label")
    [[ -n $tab ]] && echo "$ws $tab"
    return 0
}

task_places() { # id -> "workspace <ws>" / "tab <tab>" lines: everything on screen that belongs to the task
    local label ws e t
    label=$(task_label "$1")
    ws=$(task_ws "$1")
    [[ -n $ws ]] && echo "workspace $ws"
    e=$(task_epic_of "$1")
    [[ -n $e ]] || return 0
    ws=$(epic_ws "$e")
    [[ -n $ws ]] || return 0
    for t in "$label" "$label · bg" "$label · review" "$label · test" "$label · run"; do
        t=$(tab_find "$ws" "$t")
        [[ -n $t ]] && echo "tab $t"
    done
    return 0
}

task_panes() { # id -> pane JSON objects (one per line) of everything the task has on screen
    local kind ref
    while read -r kind ref; do
        case $kind in
        workspace) hj pane list --workspace "$ref" | jq -c '.result.panes[]' ;;
        tab) hj pane list --workspace "${ref%%:*}" | jq -c --arg t "$ref" '.result.panes[] | select(.tab_id == $t)' ;;
        esac
    done < <(task_places "$1")
}

shell_only() { # pane -> 0 when its foreground is a plain shell (or a monitor script), nothing that would be lost
    hj pane process-info --pane "$1" | jq -e '
        [.result.process_info.foreground_processes[]? |
         ((.argv0 // .name // "") | split("/") | last | ltrimstr("-"))] |
        all(. as $n | ["nu", "zsh", "bash", "sh", "fish", "login", "dash"] | index($n))' >/dev/null
}

task_busy() { # id [agents] -> reasons not to close it, one per line: "agent: …" (never closed) or "proc: …"
    local id=$1 only_agents=${2:-} md r u st p pane agent
    md="$(task_dir "$id")/TASK.md"
    local agents
    agents=$(hj agent list || echo '{}')
    for r in "${TASK_ROLES[@]}"; do
        u=$(fm_get "$md" "session_$r")
        [[ -n $u ]] || continue
        st=$(jq -r --arg s "$u" '[.result.agents[]? | select(.agent_session.value == $s)][0].agent_status // empty' <<<"$agents")
        [[ $st == working || $st == blocked ]] && echo "agent: $r is $st"
    done
    while read -r p; do
        [[ -n $p ]] || continue
        pane=$(jq -r .pane_id <<<"$p")
        agent=$(jq -r '.agent // empty' <<<"$p")
        st=$(jq -r '.agent_status // empty' <<<"$p")
        case $(jq -r '.label // ""' <<<"$p") in cycle | map) continue ;; esac # the task's own panels: safe to close
        if [[ -n $agent ]]; then
            [[ $st == working || $st == blocked ]] && echo "agent: pane $pane ($(jq -r '.label // .agent' <<<"$p")) is $st"
        elif [[ -z $only_agents ]] && ! shell_only "$pane"; then
            echo "proc: pane $pane ($(jq -r '.label // "no label"' <<<"$p")) runs $(hj pane process-info --pane "$pane" |
                jq -r '[.result.process_info.foreground_processes[]? | (.argv0 // .name) | split("/") | last] | unique | join(", ")')"
        fi
    done < <(task_panes "$id")
    return 0
}

# ── bringing a task up ───────────────────────────────────────────────────────
epic_open_tasks() { # epic -> ids of its tasks that are on screen (current space)
    local md id
    for md in "$TASK_ROOT"/*/TASK.md; do [[ -L ${md%/TASK.md} ]] && continue;
        [[ -f $md && $(fm_get "$md" epic) == "$1" ]] || continue
        case $(fm_get "$md" status) in active | ativa | done) ;; *) continue ;; esac
        id=$(basename "$(dirname "$md")")
        [[ -n $(task_live "$id") ]] && echo "$id"
    done
    return 0
}

wip_check() { # epic new-id: warns (never refuses) when the epic already has TASK_WIP_LIMIT tasks open
    local e=$1 id=$2 open n t i best="" besti=-1
    open=$(epic_open_tasks "$e" | grep -vxF "$id" || true)
    n=$(grep -c . <<<"$open" || true)
    ((n >= TASK_WIP_LIMIT)) || return 0
    for t in $open; do
        [[ -z $(task_busy "$t" agents) ]] || continue
        i=$(task_idle_s "$t")
        ((i > besti)) && { best=$t; besti=$i; }
    done
    warn "$(epic_label "$e"): $n tasks already open (WIP limit $TASK_WIP_LIMIT: $(paste -sd' ' - <<<"$open")); opening $id anyway"
    if [[ -n $best ]]; then warn "  park one? task park $best (idle $(dur "$besti"))"; else warn "  all of them have an agent working or blocked"; fi
}

unpark() { # id: clears the parked mark once the task is back on screen
    local md
    md="$(task_dir "$1")/TASK.md"
    [[ -n $(fm_get "$md" parked) ]] || return 0
    fm_del "$md" parked
    printf -- '- %s brought back up (unparked)\n' "$(date '+%F %H:%M')" >>"$md"
}

task_up() { # id -> "ws tab": the task's main tab, created when missing (unparks it; WIP warning)
    local id=$1 md dir e ws tab pane label
    read -r ws tab < <(task_live "$id") || true
    if [[ -n $tab ]]; then echo "$ws $tab"; return 0; fi
    dir=$(task_dir "$id")
    md="$dir/TASK.md"
    label=$(task_label "$id")
    e=$(task_epic_of "$id")
    [[ -n $e ]] || { e=$(loose_epic); fm_set "$md" epic "$e"; }
    wip_check "$e" "$id"
    if [[ $(layout_mode) == workspaces ]]; then
        read -r ws tab pane < <(ws_create "$dir" "$(task_wslabel "$id")" "$(epic_group_now "$e")") || true
        [[ -n $ws && $ws != null ]] || die "herdr did not create the task workspace (is the server running?)"
        hj tab rename "$tab" dev >/dev/null
    else
        ws=$(epic_workspace "$e")
        read -r tab pane < <(tab_create "$ws" "$dir" "$label") || true
    fi
    [[ -n $tab && $tab != null ]] || die "herdr did not create the task tab (is the server running?)"
    pane_label "$pane" implementer
    cycle_panels_up "$id" "$pane" # TASK_CYCLE=1: cycle + map panels on the right
    cycle_relabel "$id"
    visual_wip "$e"
    unpark "$id"
    echo "$ws $tab"
}

task_role_tab() { # id role -> "ws tab" where the role lives: the implementer in the task's tab; the reviewer and the
    # tester ALWAYS in their own stage tab ("review" / "test" in a task workspace, "<task> · review|test" in the tab
    # layout), holding only that agent's pane — never a split in the control tab or the bg tab. An existing stage tab
    # is reused.
    local id=$1 role=$2 ws tab rt pane name
    read -r ws tab < <(task_up "$id") || true
    case $role in reviewer) name=review ;; tester) name=test ;; *) echo "$ws $tab"; return 0 ;; esac
    is_task_ws "$ws" "$id" || name="$(task_label "$id") · $name"
    rt=$(tab_find "$ws" "$name")
    if [[ -z $rt ]]; then
        read -r rt pane < <(tab_create "$ws" "$(task_dir "$id")" "$name") || true
        [[ -n $pane && $pane != null ]] && pane_label "$pane" "$role"
    fi
    echo "$ws $rt"
}

task_bg() { # id -> root pane of the task's bg tab (created when missing; only while the task is open)
    local id=$1 ws tab bl bt pane
    read -r ws tab < <(task_live "$id") || true
    [[ -n $tab ]] || return 1
    if is_task_ws "$ws" "$id"; then bl=bg; else bl="$(task_label "$id") · bg"; fi
    bt=$(tab_find "$ws" "$bl")
    if [[ -z $bt ]]; then
        read -r bt pane < <(tab_create "$ws" "$(task_dir "$id")" "$bl") || true
        pane_label "$pane" bg
    else
        pane=$(tab_pane_labeled "$bt" bg)
        [[ -n $pane ]] || pane=$(tab_root_pane "$bt")
    fi
    echo "$pane"
}

task_of_path() { # path -> task id whose folder holds it (empty when none)
    local d=$1
    while [[ $d != / && -n $d ]]; do
        if [[ -f $d/TASK.md ]]; then basename "$d"; return 0; fi
        d=$(dirname "$d")
    done
    return 0
}

cmd_bg() { # [id]: prints the root pane of the task's bg tab (the background-panes skill splits from it)
    local id=${1:-}
    [[ -n $id ]] || id=$(task_of_path "${HERDR_ACTIVE_PANE_CWD:-$PWD}")
    [[ -n $id ]] || die "not inside a task folder (task bg <id>)"
    require_task "$id"
    task_bg "$id" || die "$id is not open (task open $id)"
}

cmd_run_tab() { # [id]: "<ws>\t<tab label>" of the task's run tab, for the run-panes skill (the apps the user asked to
    # run, one pane each): "run" in the task's own workspace, "<task label> · run" in the epic workspace (tab layout).
    # The skill creates the tab; fails outside a task folder or when the task is not on screen.
    local id=${1:-} ws tab
    [[ -n $id ]] || id=$(task_of_path "$PWD")
    [[ -n $id ]] || die "not inside a task folder (task run-tab <id>)"
    require_task "$id"
    read -r ws tab < <(task_live "$id") || true
    [[ -n $ws ]] || die "$id is not open (task open $id)"
    if is_task_ws "$ws" "$id"; then printf '%s\trun\n' "$ws"; else printf '%s\t%s · run\n' "$ws" "$(task_label "$id")"; fi
}

# ── park / auto-park ─────────────────────────────────────────────────────────
park_task() { # id reason force(0|1) -> 0 parked, 1 refused (why on stderr)
    local id=$1 reason=$2 force=$3 md busy kind ref closed=0
    md="$(task_dir "$id")/TASK.md"
    busy=$(task_busy "$id")
    if grep -q '^agent:' <<<"$busy"; then
        warn "$id not parked: $(grep '^agent:' <<<"$busy" | sed 's/^agent: //' | paste -sd';' -) (a working or blocked agent is never closed)"
        return 1
    fi
    if grep -q '^proc:' <<<"$busy" && [[ $force != 1 ]]; then
        warn "$id not parked: $(grep '^proc:' <<<"$busy" | sed 's/^proc: //' | paste -sd';' -) (task park --force closes them)"
        return 1
    fi
    [[ -n $(section_first_line "$md" "Next step") ]] ||
        warn "$id has no Next step in TASK.md; write one so the next session knows where to start"
    while read -r kind ref; do
        case $kind in
        workspace) hj workspace close "$ref" >/dev/null && closed=1 ;;
        tab) hj tab close "$ref" >/dev/null && closed=1 ;;
        esac
    done < <(task_places "$id")
    if [[ -z $(fm_get "$md" parked) || $closed == 1 ]]; then
        fm_set "$md" parked "$(date '+%F %H:%M')"
        printf -- '- %s parked: %s\n' "$(date '+%F %H:%M')" "$reason" >>"$md"
    fi
    refresh_epic_block "$(fm_get "$md" epic)"
    visual_wip "$(fm_get "$md" epic)"
    info "parked $id ($reason); task open $id brings it back with the same sessions"
}

cmd_park() { # id [--force] [--reason TEXT]
    local id="" force=0 reason=manual
    while (($#)); do
        case $1 in
        --force) force=1; shift ;;
        --reason) reason=$2; shift 2 ;;
        *) id=$1; shift ;;
        esac
    done
    [[ -n $id ]] || die "usage: task park <id> [--force] [--reason TEXT]"
    require_task "$id"
    park_task "$id" "$reason" "$force" || exit 1
}

autopark_epic() { # epic dry(0|1): parks its open tasks that are done upstream or idle >= TASK_PARK_HOURS
    local e=$1 dry=$2 md id st reason idle busy n=0
    for md in "$TASK_ROOT"/*/TASK.md; do [[ -L ${md%/TASK.md} ]] && continue;
        [[ -f $md && $(fm_get "$md" epic) == "$e" ]] || continue
        st=$(fm_get "$md" status)
        case $st in active | ativa | done) ;; *) continue ;; esac
        id=$(basename "$(dirname "$md")")
        [[ -n $(task_live "$id") ]] || continue
        reason=""
        if [[ $st == done ]]; then
            reason="done upstream"
        else
            idle=$(task_idle_s "$id")
            ((idle >= TASK_PARK_HOURS * 3600)) || continue
            if [[ -z $(section_first_line "$md" "Next step") ]]; then
                warn "$id: idle $(dur "$idle") but TASK.md has no Next step; not parked"
                continue
            fi
            reason="idle $(dur "$idle")"
        fi
        busy=$(task_busy "$id")
        if [[ -n $busy ]]; then
            info "$id kept ($reason): $(sed -E 's/^(agent|proc): //' <<<"$busy" | paste -sd';' -)"
            continue
        fi
        if ((dry)); then
            echo "would park $id ($reason)"
        else
            park_task "$id" "auto, $reason" 0 && n=$((n + 1))
        fi
    done
    ((n == 0)) || info "$(epic_label "$e"): $n task(s) parked"
    return 0
}

cmd_autopark() { # [epic…] [--dry-run]: runs from epic open, epic sync and the board (every 15 min); no daemon
    local dry=0 a epics=() s md e
    for a in "$@"; do case $a in --dry-run | -n) dry=1 ;; *) epics+=("$a") ;; esac; done
    if ((${#epics[@]})); then
        for e in "${epics[@]}"; do require_epic "$e"; autopark_epic "$EPIC" "$dry"; done
        return 0
    fi
    for s in $(all_spaces); do
        use_space "$s"
        for md in "$(epics_dir)"/*/EPIC.md; do
            [[ -f $md ]] && autopark_epic "$(basename "$(dirname "$md")")" "$dry"
        done
    done
    return 0
}

# ── the hub pane in the control tab ────────────────────────────────────────
task_cmd() { # args… -> a command line that runs this `task` in a pane, valid in sh/zsh/nu (whole tokens quoted)
    local line="/usr/bin/env" v a
    for v in TASK_CONFIG TASK_LAYOUT TASK_CYCLE TASK_CLAUDE_DIRS TASK_AZ TASK_GH TASK_DIRENV; do
        [[ -n ${!v:-} ]] && line+=" '$v=${!v}'"
    done
    line+=" '$SELF'"
    for a in "$@"; do line+=" '$a'"; done
    echo "$line"
}

# ── account desks: standing triage / docs / infra agents ─────────────────────
desk_space_of() { # name -> work|personal
    case $1 in
    personal) echo personal ;;
    work | "${TASK_WORK_NAME:-work}") echo work ;;
    *) die "unknown desk: $1 (personal or ${TASK_WORK_NAME:-work})" ;;
    esac
}

desk_name() { if [[ $TASK_SPACE == personal ]]; then echo personal; else echo "${TASK_WORK_NAME:-work}"; fi; }
desk_dir() { echo "$TASK_ROOT/_desk"; }
desk_label() { local n; n=$(desk_name); printf 'Desk · %s' "${n^}"; }

desk_create() { # -> desk folder (DESK.md, CLAUDE.md, hook settings) in the current space
    local d
    d=$(desk_dir)
    mkdir -p "$d"
    [[ -f $d/DESK.md ]] || render "$TEMPLATES/DESK.md" "LABEL=$(desk_label)" "NOW=$(date '+%F %H:%M')" >"$d/DESK.md"
    render "$TEMPLATES/CLAUDE-desk.md" "LABEL=$(desk_label)" >"$d/CLAUDE.md"
    write_claude_settings "$d"
}

desk_workspace() { # -> "ws tab" of the desk (created with its tab "desk")
    local label ws tab pane
    label=$(desk_label)
    ws=$(ws_find "$label")
    if [[ -z $ws ]]; then
        if herdr_groups && [[ ${TASK_LAYOUT:-auto} != tabs ]]; then
            read -r ws tab pane < <(ws_create "$(desk_dir)" "$label" Desk) || true
        else
            read -r ws tab pane < <(ws_create "$(desk_dir)" "$label") || true
        fi
        [[ -n $ws && $ws != null ]] || die "herdr did not create the desk workspace (is the server running?)"
        hj tab rename "$tab" desk >/dev/null
        pane_label "$pane" triage
        info "workspace: $label"
    fi
    tab=$(tab_find "$ws" desk)
    [[ -n $tab ]] || tab=$(hj tab list --workspace "$ws" | jq -r '.result.tabs[0].tab_id // empty')
    echo "$ws $tab"
}

cmd_desk() { # [personal|<work name>] [--no-agent] [--no-focus]
    local which="" agent=1 focus=1 a r ws tab name
    for a in "$@"; do case $a in --no-agent) agent=0 ;; --no-focus) focus=0 ;; *) which=$a ;; esac; done
    if [[ -n $which ]]; then use_space "$(desk_space_of "$which")"; fi
    desk_create
    read -r ws tab < <(desk_workspace) || true
    if ((focus)); then hj workspace focus "$ws" >/dev/null || true; fi
    ((agent)) || return 0
    for r in "${DESK_ROLES[@]}"; do
        name=$(role_up desk "$TASK_SPACE" "$r") && info "$r: $name"
    done
}

# ── relayout of an existing epic ─────────────────────────────────────────────
# Plan per open task: park (done upstream / idle with a Next step, nothing working), move to its own workspace
# (workspaces layout; live panes are moved with `herdr pane move`, so the agents keep running), or keep (an agent
# is working or blocked: run it again later). Dry run unless --apply. Never closes a working or blocked agent.
relayout_plan() { # epic -> TSV: action id detail
    local e=$1 mode md id st idle busy live ws tab
    mode=$(layout_mode)
    ws=$(epic_ws "$e")
    printf 'control\t-\t%s\n' "${ws:-(no workspace yet: created on epic open)}$([[ $mode == workspaces ]] && echo " · group \"$(epic_group_now "$e")\"") · controller + hub"
    for md in "$TASK_ROOT"/*/TASK.md; do [[ -L ${md%/TASK.md} ]] && continue;
        [[ -f $md && $(fm_get "$md" epic) == "$e" ]] || continue
        st=$(fm_get "$md" status)
        case $st in active | ativa | done) ;; *) continue ;; esac
        id=$(basename "$(dirname "$md")")
        live=$(task_live "$id")
        [[ -n $live ]] || { printf 'off\t%s\t%s\n' "$id" "not on screen (nothing to do)"; continue; }
        read -r ws tab <<<"$live"
        busy=$(task_busy "$id")
        if [[ $st == done || $(task_idle_s "$id") -ge $((TASK_PARK_HOURS * 3600)) ]] &&
            [[ -z $busy && ($st == done || -n $(section_first_line "$md" "Next step")) ]]; then
            idle=$(task_idle_s "$id")
            printf 'park\t%s\t%s\n' "$id" "$([[ $st == done ]] && echo "done upstream" || echo "idle $(dur "$idle")")"
        elif grep -q '^agent:' <<<"$busy"; then
            printf 'keep\t%s\t%s\n' "$id" "$(grep '^agent:' <<<"$busy" | sed 's/^agent: //' | paste -sd';' -); run relayout again later"
        elif [[ $mode == workspaces ]] && ! is_task_ws "$ws" "$id"; then
            printf 'move\t%s\t%s\n' "$id" "tab \"$(task_label "$id")\" → workspace \"$(task_wslabel "$id")\" (dev / review / bg)"
        else
            printf 'stay\t%s\t%s\n' "$id" "open, already in the $mode layout"
        fi
    done
}

relayout_move() { # epic id: moves the task's live panes from its tab in the epic workspace into its own workspace
    local e=$1 id=$2 label old new ntab root p role dir rtab anchor
    label=$(task_label "$id")
    dir=$(task_dir "$id")
    old=$(tab_find "$(epic_ws "$e")" "$label")
    [[ -n $old ]] || return 0
    read -r new ntab root < <(ws_create "$dir" "$(task_wslabel "$id")" "$(epic_group_now "$e")") || true
    [[ -n $new && $new != null ]] || { warn "$id: herdr did not create the workspace"; return 1; }
    hj tab rename "$ntab" dev >/dev/null
    # implementer and tester go to dev (side by side), the reviewer to review, anything else to bg
    while IFS=$'\t' read -r p role; do
        case $role in
        implementer | tester) # pane ids carry the workspace, so the anchor is found by label after each move
            anchor=$(tab_pane_labeled "$ntab" implementer)
            hj pane move "$p" --tab "$ntab" --target-pane "${anchor:-$root}" --split right --no-focus >/dev/null
            ;;
        reviewer)
            rtab=$(tab_find "$new" review)
            if [[ -z $rtab ]]; then hj pane move "$p" --workspace "$new" --new-tab --tab-label review --no-focus >/dev/null
            else hj pane move "$p" --tab "$rtab" --split down --no-focus >/dev/null; fi
            ;;
        *)
            rtab=$(tab_find "$new" bg)
            if [[ -z $rtab ]]; then hj pane move "$p" --workspace "$new" --new-tab --tab-label bg --no-focus >/dev/null
            else hj pane move "$p" --tab "$rtab" --split down --no-focus >/dev/null; fi
            ;;
        esac || warn "$id: could not move pane $p ($role)"
    done < <(hj pane list --workspace "${old%%:*}" | jq -r --arg t "$old" '
        .result.panes | map(select(.tab_id == $t)) |
        sort_by({implementer: 0, tester: 1, reviewer: 2}[.label // ""] // 3)[] | [.pane_id, (.label // "")] | @tsv')
    # the placeholder pane of the new dev tab goes once the implementer is there
    [[ -n $(tab_pane_labeled "$ntab" implementer)$(tab_pane_labeled "$ntab" tester) ]] && hj pane close "$root" >/dev/null
    # the old bg tab follows
    old=$(tab_find "$(epic_ws "$e")" "$label · bg")
    if [[ -n $old ]]; then
        while read -r p; do
            [[ -n $p ]] || continue
            rtab=$(tab_find "$new" bg)
            if [[ -z $rtab ]]; then hj pane move "$p" --workspace "$new" --new-tab --tab-label bg --no-focus >/dev/null
            else hj pane move "$p" --tab "$rtab" --split down --no-focus >/dev/null; fi
        done < <(hj pane list --workspace "${old%%:*}" | jq -r --arg t "$old" '.result.panes[] | select(.tab_id == $t) | .pane_id')
    fi
    info "$id → its own workspace"
}

epic_relayout() { # epic [--apply]
    local e apply=0 a action id detail ws plan
    for a in "$@"; do case $a in --apply) apply=1 ;; *) e=$a ;; esac; done
    [[ -n ${e:-} ]] || die "usage: task epic relayout <epic> [--apply]"
    require_epic "$e"
    e=$EPIC
    plan=$(relayout_plan "$e")
    printf 'layout: %s%s\n' "$(layout_mode)" "$(herdr_groups || echo " (this herdr has no workspace groups: tab layout)")"
    column -t -s $'\t' <<<"$plan"
    if ((!apply)); then
        printf '\nDry run. Apply with: task epic relayout %s --apply (never closes a working or blocked agent)\n' "$e" >&2
        return 0
    fi
    ws=$(epic_workspace "$e")
    if [[ $(layout_mode) == workspaces ]]; then
        [[ -n $(hj workspace get "$ws" | jq -r '.result.workspace.group // empty') ]] ||
            hj workspace set-group "$ws" "$(epic_short "$e")" >/dev/null || warn "could not set the group of the control workspace"
    fi
    hub_pane_up "$e" # the control tab: controller + the hub pane
    while IFS=$'\t' read -r action id detail; do
        case $action in
        park) park_task "$id" "relayout, $detail" 0 || true ;;
        move) relayout_move "$e" "$id" || true ;;
        keep) warn "$id kept where it is: $detail" ;;
        esac
    done <<<"$plan"
    printf -- '- %s relayout to the %s layout\n' "$(date '+%F %H:%M')" "$(layout_mode)" >>"$(epic_dir "$e")/EPIC.md"
    visual_sync >/dev/null 2>&1 || true # the moved workspaces get their stage / needs_you, the group its WIP
}

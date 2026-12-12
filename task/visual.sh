# shellcheck shell=bash
# The visual layer for bin/task (sourced last): display-only metadata reported to herdr, the tab bar trail and the
# ready notification. Nothing here is ever read back to decide a stage (the stage is only `task stage` / `task ready`).
#
# Vocabulary (sidebar, hub, cycle panel, tab bar, window title):
#   build #29b8db · check #ffc066 · ship #98c379 · paused #6b6b6b · task without a stage #333333;
#   #f44747 only for blocked / over the limit. A workspace that is not a task (controller) has no stage token.
# Workspace tokens (--source task, no TTL: herdr keeps them in its snapshot): stage=build|check|ship|paused|none,
#   needs_you=ready while a `task ready` proposal waits for the user (cleared otherwise); an epic's control
#   workspace gets role=epic instead (◆ in the epic color #a579c3).
# Group tokens (herdr with `group report-metadata`): wip=N/L inside the limit, wip_over=N/L past it (the other cleared).
# Names: a task workspace is "<id split after its number>" ("8880 migracao-plataforma"), the epic's is "controller",
#   the group is the epic's short name ("RC16"). `task visual sync --names` moves live workspaces to these names.

VISUAL_STAGE_HEX=([0]=29b8db [1]=ffc066 [2]=98c379)

visual_on() { [[ ${TASK_VISUAL:-1} == 1 ]]; }

herdr_group_meta() { # 0 when the running herdr takes group metadata (cached per process tree)
    if [[ -z ${HERDR_GROUP_META:-} ]]; then
        if "$TASK_HERDR" group report-metadata --help >/dev/null 2>&1; then HERDR_GROUP_META=1; else HERDR_GROUP_META=0; fi
        export HERDR_GROUP_META
    fi
    [[ $HERDR_GROUP_META == 1 ]]
}

visual_stage() { # id -> build|check|ship|paused|none
    local s
    s=$(state_read "$1" | jq -r '.stage // ""')
    s=$(cycle_norm "$s")
    case $s in build | check | ship | paused) echo "$s" ;; *) echo none ;; esac
}

visual_needs() { # id -> "ready" while a proposal waits for the user, else empty
    state_read "$1" | jq -r 'if .ready != null then "ready" else "" end'
}

visual_report() { # id [ws]: the task's own workspace gets its stage / needs_you tokens (nothing when it has none)
    visual_on || return 0
    local id=$1 ws=${2:-} n args
    [[ -n $ws ]] || ws=$(task_ws "$id")
    [[ -n $ws ]] || return 0
    n=$(visual_needs "$id")
    args=(workspace report-metadata "$ws" --source task --token "stage=$(visual_stage "$id")")
    if [[ -n $n ]]; then args+=(--token "needs_you=$n"); else args+=(--clear-token needs_you); fi
    hj "${args[@]}" >/dev/null || true
    return 0
}

visual_report_epic() { # ws: an epic's control workspace gets role=epic (the sidebar draws ◆ instead of a stage bar)
    visual_on && [[ -n ${1:-} ]] || return 0
    hj workspace report-metadata "$1" --source task --token role=epic >/dev/null || true
    return 0
}

visual_wip_tokens() { # n -> the group tokens as report-metadata arguments
    if (($1 > TASK_WIP_LIMIT)); then echo "--token wip_over=$1/$TASK_WIP_LIMIT --clear-token wip"
    else echo "--token wip=$1/$TASK_WIP_LIMIT --clear-token wip_over"; fi
}

visual_wip() { # epic: its herdr group gets the WIP count (tasks with a workspace or tab open)
    visual_on && [[ -n ${1:-} ]] || return 0
    herdr_groups && herdr_group_meta || return 0
    local e=$1 n
    [[ -f $(epic_dir "$e")/EPIC.md ]] || return 0
    n=$(epic_open_tasks "$e" | grep -c . || true)
    # shellcheck disable=SC2046 # the tokens are word-split on purpose (no spaces in them)
    hj group report-metadata "$(epic_group_now "$e")" --source task $(visual_wip_tokens "$n") >/dev/null || true
    return 0
}

visual_notify_ready() { # id next kind: a herdr notification when a task proposes `task ready` ("8880 ready: check")
    [[ ${TASK_NOTIFY:-1} == 1 ]] || return 0
    local short what
    short=$(task_wslabel "$1")
    short=${short%% *}
    what=$2
    [[ $3 == plan ]] && what=plan
    hj notification show "$short ready: $what" --body "$(task_wslabel "$1") — y in its cycle panel" --sound request >/dev/null || true
    return 0
}

# ── task visual sync ─────────────────────────────────────────────────────────
visual_plan() { # -> one \x1f-separated line per live workspace: kind ws group label new_group new_label tokens busy
    # kind: epic | task; busy: the working/blocked agents in it (they are never touched; a rename is label only)
    local sp md e d id ws wss ags ng nl
    wss=$(hj workspace list || echo '{}')
    ags=$(hj agent list || echo '{}')
    for sp in $(all_spaces); do
        use_space "$sp"
        for md in "$(epics_dir)"/*/EPIC.md; do
            [[ -f $md ]] || continue
            d=$(dirname "$md")
            e=$(basename "$d")
            ws=$(jq -r --arg o "$(epic_label "$e")" --arg g "$(epic_short "$e")" "$EPIC_WS_JQ"' .result.workspaces // [] | map(select(epic_ws($o; $g))) | first | .workspace_id // empty' <<<"$wss")
            [[ -n $ws ]] || continue
            visual_row epic "$ws" controller "$(epic_short "$e")" "role=epic" "$wss" "$ags"
        done
        for md in "$TASK_ROOT"/*/TASK.md; do
            [[ -L ${md%/TASK.md} || ! -f $md ]] && continue
            id=$(basename "$(dirname "$md")")
            ws=$(jq -r --arg l "$(task_label "$id")" --arg n "$(task_wslabel "$id")" "$LABEL_JQ$TASK_WS_JQ"' .result.workspaces // [] | map(select(task_ws($l; $n))) | first | .workspace_id // empty' <<<"$wss")
            [[ -n $ws ]] || continue
            e=$(task_epic_of "$id")
            ng=""
            [[ -n $e ]] && ng=$(epic_short "$e")
            nl=$(task_wslabel "$id")
            visual_row task "$ws" "$nl" "$ng" "stage=$(visual_stage "$id") needs_you=$(visual_needs "$id")" "$wss" "$ags" "$id"
        done
    done
}

visual_row() { # kind ws new_label new_group tokens wss ags [id]
    jq -r --arg k "$1" --arg w "$2" --arg nl "$3" --arg ng "$4" --arg tok "$5" --arg id "${8:-}" --argjson ag "$7" '
        (.result.workspaces // [] | map(select(.workspace_id == $w)) | first) as $x |
        ([$ag.result.agents // [] | .[] | select(.workspace_id == $w and (.agent_status == "working" or .agent_status == "blocked")) |
          "\(.name // .pane_id):\(.agent_status)"] | join(" ")) as $busy |
        [$k, $w, ($x.group // ""), ($x.label // ""), (if $ng == "" then ($x.group // "") else $ng end), $nl, $tok, $busy, $id] |
        join("\u001f")' <<<"$6" # (\x1f, not tabs: read collapses empty tab-separated fields)
}

cmd_visual() { # sync [--dry-run] [--names] | report <id> | trail [dir]
    case ${1:-} in
    report) shift; [[ -n ${1:-} ]] || die "usage: task visual report <id>"; require_task "$1"; visual_report "$1" ;;
    sync) shift; visual_sync "$@" ;;
    trail) shift; visual_trail "$@" ;;
    *) die "usage: task visual sync [--dry-run] [--names] | report <id> | trail [dir]" ;;
    esac
}

visual_sync() { # [--dry-run] [--names]: re-reports every live task workspace and every epic group; --names also moves
    # live workspaces to the standard names and groups (label and group only: agents keep running, nothing closes)
    local dry=0 names=0 a plan k ws g l ng nl tok busy id moved=0 sp md e
    for a in "$@"; do case $a in --dry-run | -n) dry=1 ;; --names) names=1 ;; *) die "task visual sync: unknown option $a" ;; esac; done
    in_herdr || { ((dry)) && info "herdr is not running: nothing to sync"; return 0; }
    plan=$(visual_plan)
    if ((dry)); then
        printf 'live workspaces (%s):\n' "$([[ $(layout_mode) == workspaces ]] && echo "workspaces layout" || echo "tabs layout: names unchanged")"
        while IFS=$'\x1f' read -r k ws g l ng nl tok busy id; do
            [[ -n $k ]] || continue
            if [[ $l == "$nl" && $g == "$ng" ]]; then printf '  %-4s %-5s "%s" [%s] unchanged' "$k" "$ws" "$l" "$g"
            else printf '  %-4s %-5s "%s" [%s] → "%s" [%s]' "$k" "$ws" "$l" "$g" "$nl" "$ng"; fi
            [[ -n $tok ]] && printf '  %s' "$(sed 's/needs_you=$/needs_you=-/' <<<"$tok")"
            [[ -n $busy ]] && printf '  (agents %s: label only, untouched)' "$busy"
            printf '\n'
        done <<<"$plan"
        visual_wip_plan
        printf '\nDry run. Metadata only: task visual sync · names and groups too: task visual sync --names\n' >&2
        return 0
    fi
    while IFS=$'\x1f' read -r k ws g l ng nl tok busy id; do
        [[ -n $k ]] || continue
        if ((names)) && [[ $(layout_mode) == workspaces ]]; then
            [[ $l != "$nl" ]] && { hj workspace rename "$ws" "$nl" >/dev/null && moved=$((moved + 1)) || warn "could not rename $ws ($l)"; }
            [[ -n $ng && $g != "$ng" ]] && { hj workspace set-group "$ws" "$ng" >/dev/null || warn "could not move $ws to the group $ng"; }
        fi
        if [[ $k == task ]]; then visual_report "$id" "$ws"; else visual_report_epic "$ws"; fi
    done <<<"$plan"
    for sp in $(all_spaces); do
        use_space "$sp"
        for md in "$(epics_dir)"/*/EPIC.md; do
            [[ -f $md ]] || continue
            e=$(basename "$(dirname "$md")")
            [[ -n $(epic_ws "$e") || -n $(epic_open_tasks "$e") ]] && visual_wip "$e"
        done
    done
    ((names)) && info "visual sync: $moved workspace(s) renamed; metadata reported"
    return 0
}

visual_wip_plan() { # dry run: the group tokens per epic with something on screen
    local sp md e n
    herdr_groups && herdr_group_meta || { printf 'groups: this herdr has no group metadata (skipped)\n'; return 0; }
    for sp in $(all_spaces); do
        use_space "$sp"
        for md in "$(epics_dir)"/*/EPIC.md; do
            [[ -f $md ]] || continue
            e=$(basename "$(dirname "$md")")
            n=$(epic_open_tasks "$e" | grep -c . || true)
            [[ $n -gt 0 || -n $(epic_ws "$e") ]] || continue
            printf '  group %-10s %s\n' "\"$(epic_short "$e")\"" "$(visual_wip_tokens "$n" | sed 's/--token //; s/--clear-token /(clears /; s/$/)/')"
        done
    done
}

# ── the tab bar trail ────────────────────────────────────────────────────────
visual_trail() { # [dir]: "● build ━ ○ check ─ ○ ship" for the task of dir (the stage lit in its color) and "⚑ N"
    # (proposals waiting + blocked agents, all tasks); nothing outside a task folder and nothing when N is 0
    local dir=${1:-$PWD} id s i out="" n=0 c sp md b
    local G=$'\033[38;2;107;107;107m' R=$'\033[0m' RED=$'\033[38;2;244;71;71m'
    use_space "$(space_of_path "$dir")" 2>/dev/null || true
    id=$(task_of_path "$dir" 2>/dev/null || true)
    if [[ -n $id ]]; then
        s=$(visual_stage "$id")
        for i in "${!CYCLE_STAGES[@]}"; do
            if [[ ${CYCLE_STAGES[$i]} == "$s" ]]; then
                c=$(visual_rgb "${VISUAL_STAGE_HEX[$i]}")
                out+="$c● ${CYCLE_STAGES[$i]}$R"
            else
                out+="$G○ ${CYCLE_STAGES[$i]}$R"
            fi
            ((i < ${#CYCLE_STAGES[@]} - 1)) && out+=" $G$([[ ${CYCLE_STAGES[$i]} == "$s" ]] && echo ━ || echo ─)$R "
        done
        [[ $s == paused ]] && out="$G▮ paused$R"
    fi
    # every 5 s from the tab bar: one jq for all tasks and the agents (it was one per task). Line 1 = blocked agents
    # whose pane is in a task or epic folder (an agent blocked elsewhere is not this flag's business), then the
    # state files with a proposal waiting; the status check runs only on those (fm_get is pure bash).
    # Agent list that is not JSON counts as no agents; a state file jq cannot read (half-written) makes the one jq
    # fail, and then each file is read alone as before, so one bad file loses only its own count.
    local files=() roots=() lines res agents prog jqargs
    for sp in $(all_spaces); do
        use_space "$sp"
        roots+=("$TASK_ROOT")
        for md in "$TASK_ROOT"/*/.task/state.json; do
            [[ -f $md && ! -L ${md%/.task/state.json} ]] && files+=("$md")
        done
    done
    agents=$(hj agent list || true)  # set -e: a failing herdr CLI must not blank the whole trail
    prog='($roots | split("\n") | map(select(. != ""))) as $roots
        | ([($agents | try fromjson catch null) | .result.agents[]? | select(.agent_status == "blocked")
            | (.foreground_cwd // .cwd // "") as $d | select(any($roots[]; . as $r | $d | startswith($r + "/")))]
           | length),
          (inputs | select(.ready != null) | input_filename)'
    jqargs=(--arg agents "$agents" --arg roots "$(printf '%s\n' "${roots[@]}")" "$prog")
    if ! res=$(jq -rn "${jqargs[@]}" "${files[@]}" </dev/null 2>/dev/null); then
        res=$(jq -rn "${jqargs[@]}" </dev/null 2>/dev/null)
        for md in "${files[@]}"; do
            jq -e '.ready != null' "$md" >/dev/null 2>&1 && res+=$'\n'"$md"
        done
    fi
    mapfile -t lines <<<"$res"
    n=${lines[0]:-0}
    for md in "${lines[@]:1}"; do
        [[ $(fm_get "${md%/.task/state.json}/TASK.md" status) =~ ^(active|ativa)$ ]] && n=$((n + 1))
    done
    ((n > 0)) && out+="${out:+  }$RED⚑ $n$R"
    printf '%s' "$out"
}

visual_rgb() { printf '\033[38;2;%d;%d;%dm' "0x${1:0:2}" "0x${1:2:2}" "0x${1:4:2}"; }

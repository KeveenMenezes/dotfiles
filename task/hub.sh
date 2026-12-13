# shellcheck shell=bash
# The task hub (ctrl+a T t = `task pick`): one screen for every task and epic. Rows grouped by epic (or, ctrl-g, by
# Azure/GitHub column), "needs you" first; a preview with the cycle, PRs, map and worktrees; keys for every action.
# The list opens from local data and the PR cache (never the network); upstream badges refresh in the background.
#
#   task pick                                   the hub (fzf), grouped by epic
#   task hub --pane <epic>                      the hub pane of an epic's control tab: its tasks by Azure/GitHub column,
#                                               always open, refreshing by itself (TASK_HUB_REFRESH s, 30) and running
#                                               the epic's auto-park every TASK_AUTOPARK_EVERY s (900)
#   task hub --lines [--mode epic|column] [--closed] [--pr]    the rows (tests, scripts)
#   task hub --act <key> <kind> <id>            one action, as the hub runs it (tests, scripts)
#   task hub --preview <kind> <id>              the preview

HUB_ALL_KEYS="y,s,h,p,x,e,R,m,L,S,C,X,n,N,A,q,?"

hub_opt() { # name default -> a hub setting: the hub's state dir (HUB) when there is one, else HUB_<NAME> from the env
    local n=$1 d=$2 v=""
    [[ -n ${HUB:-} && -f $HUB/$n ]] && v=$(<"$HUB/$n")
    [[ -z $v ]] && { local e="HUB_${n^^}"; v=${!e:-}; }
    printf '%s' "${v:-$d}"
}

hub_lines() { # [--pr]: the rows (kind TAB key TAB display)
    local pr="" rows mode closed epic
    [[ ${1:-} == --pr ]] && pr=1
    mode=$(hub_opt mode epic) closed=$(hub_opt closed 0) epic=$(hub_opt epic "")
    if [[ -n $pr ]]; then rows=$(TASK_PR_CACHE_TTL=${TASK_PR_CACHE_TTL:-300} cmd_status --all --json --pr 2>/dev/null)
    else rows=$(TASK_PR_CACHE_ONLY=1 cmd_status --all --json --pr 2>/dev/null); fi # the cache as it is: instant
    [[ -n $rows ]] || rows='[]'
    local C=$'\033[38;2;41;184;219m' D=$'\033[38;2;107;107;107m' Y=$'\033[1;38;2;255;192;102m' G=$'\033[1;38;2;152;195;121m'
    local RB=$'\033[1;38;2;244;71;71m' R=$'\033[0m'
    jq -r --arg C "$C" --arg D "$D" --arg Y "$Y" --arg G "$G" --arg RB "$RB" --arg R "$R" --arg mode "$mode" \
        --argjson closed "$closed" --arg only "$epic" --argjson ep "$(epic_list --json 2>/dev/null || echo '[]')" \
        --argjson cols "$(printf '%s\n' "${BOARD_COLUMNS[@]}" | jq -R . | jq -s .)" '
        def needs: ([.needs // "" | select(. != "")] + (if any(.roles[]?; . == "blocked") then ["blocked agent"] else [] end)) | join(", ");
        def rank: if needs != "" then 0 elif any(.roles[]?; . == "working") then 1 elif .open then 2 elif .parked != "" then 4
                  elif .status == "done" then 5 else 3 end;
        def badge: ([(if (.state // "") != "" then .state else empty end)] +
                    [.prs[]? | if test(": \\?|gh (failed|blocked)") then "?" else
                        (capture("#(?<n>[0-9]+)") // {n: ""} | "#" + .n) +
                        (if test("merged") then " merged" elif test("✗") then " ✗" elif test("awaiting review") then " review"
                         elif test("approved") then " ok" elif test("✓") then " ✓" else "" end) end]) | join(" ");
        # the stage in the visual vocabulary (task/visual.sh): the bar in its color, then the name
        def stage_tag: ((.stage // "") as $s | {build: "41;184;219", check: "255;192;102", ship: "152;195;121",
                        paused: "107;107;107"}[$s] // "51;51;51") as $rgb |
            "\u001b[38;2;" + $rgb + "m▮" + (if (.stage // "") == "" then $D + "—" else .stage end) + $R;
        def role($k; $v): (if $v == "blocked" then $RB elif $v == "working" then $G else $D end) + $k[0:4] + ":" + $v + $R;
        def row: ["task", .id, "   " + (if .open then $C + "●" elif .parked != "" then $D + "◌" else $D + "○" end) + $R + " " + .id +
            "  " + stage_tag +
            (if .accept then " " + (if (.accept | split("/") | .[0] == .[1]) then $G else $D end) + .accept + " passing" + $R else "" end) +
            (if needs != "" then "  " + $Y + "⚑ " + needs + $R else "" end) +
            ([.roles | to_entries[] | " " + role(.key; .value)] | join("")) +
            (if badge != "" then "  " + $D + "[" + badge + "]" + $R else "" end) +
            "  " + $D + ((.next // "") | .[0:90]) + $R] | @tsv;
        [.[] | select($closed == 1 or .status != "done") | select($only == "" or .epic == $only)] |
        ([.[].epic] | unique) as $all_epics |
        if $mode == "column" then
            . as $all | $cols[] as $c | ($all | map(select(.column == $c)) | sort_by(rank, .id)) as $g |
            (["col", $c, $C + "▸ " + $c + $R + $D + "  (" + ($g | length | tostring) + ")" + $R] | @tsv), ($g[] | row)
        else
            group_by(.epic) | sort_by(map(rank) | min) | .[] | .[0].epic as $e |
            (($ep | map(select(.id == $e)) | first) // {label: $e, workspace: null}) as $x |
            ([.[] | select(needs != "")] | length) as $nn |
            (["epic", $e, (if $x.workspace then $C + "▣" else $D + "□" end) + $R + " " + $C + $x.label + $R + $D + "  (" +
              (length | tostring) + " tasks" + (if $nn > 0 then ", " + ($nn | tostring) + " need you" else "" end) + ")" + $R] | @tsv),
            (sort_by(rank, .id)[] | row),
            # epics with nothing listed (new, or every task closed) still get their row: enter / S / C / X reach them
            (if $only == "" then ($ep[] | select(.id as $i | ($all_epics | index($i)) | not) |
                (["epic", .id, (if .workspace then $C + "▣" else $D + "□" end) + $R + " " + $C + .label + $R + $D + "  (no task listed)" + $R] | @tsv)) else empty end)
        end' <<<"$rows"
    [[ $mode == column || -n $epic ]] && return 0
    pick_lines_dirs
}

hub_preview() { # kind key
    local kind=$1 key=$2 d wt
    case $kind in
    task)
        require_task "$key"
        d=$(task_dir "$key")
        BOARD_COLS=${FZF_PREVIEW_COLUMNS:-80} BOARD_LINES=${FZF_PREVIEW_LINES:-40} cmd_cycle "$key" 2>/dev/null | head -n 24
        printf '\n\033[1mPRs\033[0m\n'
        for wt in "$d"/*/; do
            wt=${wt%/}
            [[ -e $wt/.git ]] || continue
            printf '  %s\n' "$(TASK_PR_CACHE_ONLY=1 pr_line "$wt")"
        done
        if [[ -s $(task_note_dir "$key")/.task/map.json ]]; then
            printf '\n\033[1mmap (work order)\033[0m\n'
            python3 -I "$DOT/task/map.py" "$(task_note_dir "$key")/.task/map.json" order 2>/dev/null | head -12 | sed 's/^/  /'
        fi
        printf '\n\033[1mworktrees\033[0m\n'
        for wt in "$d"/*/; do
            wt=${wt%/}
            [[ -e $wt/.git ]] || continue
            printf '  \033[38;2;41;184;219m%s\033[0m %s  %s pending\n' "$(basename "$wt")" "$(git -C "$wt" branch --show-current)" \
                "$(git -C "$wt" status --porcelain | wc -l | tr -d ' ')"
        done ;;
    epic)
        require_epic "$key"
        awk '/^## Goal/{f=1; next} /^## /{f=0} f && NF' "$(epic_md "$EPIC")" | head -8
        printf '\n'
        board_data "$EPIC" 2>/dev/null | jq -r --argjson cols "$(printf '%s\n' "${BOARD_COLUMNS[@]}" | jq -R . | jq -s .)" '
            . as $r | $cols[] as $c | "\u001b[1m\($c)\u001b[0m  " + ([$r[] | select(.column == $c) | .id] | join("  "))' ;;
    col) printf 'Tasks in the %s column (Azure / GitHub only; the cycle stage never moves a row).\n' "$key" ;;
    *) pick_preview "$kind" "$key" ;;
    esac
}

hub_help() { # one key per line: the preview pane is narrow and fzf cuts long lines instead of wrapping them
    local H=$'\033[1;38;2;165;121;195m' K=$'\033[1;38;2;41;184;219m' T=$'\033[38;2;182;182;182m' R=$'\033[0m'
    # wide preview (>= 80 columns): task rows on the left, the rest on the right, so it fits the height too
    local line key desc n w=40 col=0 i left=() lw=() right=()
    while IFS='|' read -r key desc; do
        if [[ $key == ---- ]]; then
            ((${FZF_PREVIEW_COLUMNS:-${COLUMNS:-80}} >= 2 * w)) && { col=1; continue; }
            key='' desc=''
        fi
        if [[ -z $desc ]]; then line="${key:+$H$key$R}" n=${#key}
        else printf -v line '  %s%-7s%s %s%s%s' "$K" "$key" "$R" "$T" "$desc" "$R"; n=$((10 + ${#desc}))
        fi
        if ((col)); then right+=("$line"); else left+=("$line") lw+=("$n"); fi
    done <<'HELP'
task rows
enter|open
y|approve the gate / proposal
s|set the stage
h|stage history
e|edit TASK.md
R|start a role agent
m|move to another epic
L|link to a ticket
p|park
x|close
----
epic rows
enter|open
S|sync
C|controller
X|close
|
anywhere
n|new task
N|new epic
A|auto-park
ctrl-a|show done tasks
ctrl-r|refresh the PRs
/|search (esc: back to keys)
?|this help
q|quit
HELP
    for ((i = 0; i < ${#left[@]} || i < ${#right[@]}; i++)); do
        line=${left[i]:-}
        [[ -n ${right[i]:-} ]] && line+=$(printf '%*s' $((w - ${lw[i]:-0})) '')${right[i]}
        printf '%s\n' "$line"
    done
}

hub_confirm() { # question -> 0 on y (from the hub's terminal, or stdin in tests)
    local a
    read -r -p "$1 [y/N] " a || return 1
    [[ $a == y || $a == Y ]]
}

hub_act() { # key kind id: one hub action (the destructive ones confirm)
    local k=$1 kind=$2 id=$3 s r e
    case "$k:$kind" in
    enter:task) cmd_open "$id" ;;
    enter:epic) epic_open "$id" ;;
    enter:dir) open_dir_workspace "$id" ;;
    enter:new | n:*) cmd_new_wizard ;;
    N:*) epic_new ;;
    A:*) cmd_autopark --dry-run && hub_confirm "park these?" && cmd_autopark ;;
    y:task) cmd_cycle "$id" --key y ;;
    s:task)
        s=$(printf 'build\ncheck\nship\ndone\ndiscarded\npaused\n' | fzf --layout=reverse --height 40% --prompt "stage for $id › ") || return 0
        TASK_STAGE_BY=user cmd_stage "$id" "$s" --yes ;;
    h:task) cmd_cycle "$id" --history ;;
    p:task) hub_confirm "park $id?" && cmd_park "$id" ;;
    x:task) hub_confirm "close $id (checks, worktrees go, branches stay)?" && cmd_close "$id" ;;
    e:task) "${EDITOR:-nvim}" "$(task_md "$id")" ;;
    R:task)
        r=$(printf 'implementer\nreviewer\ntester\n' | fzf --layout=reverse --height 40% --prompt "role for $id › ") || return 0
        cmd_agent "$id" "$r" --focus ;;
    m:task)
        e=$(epic_list --json | jq -r '.[] | "\(.id)\t\(.label)"' | fzf --layout=reverse --height 60% --delimiter=$'\t' --with-nth=2 --prompt "move $id to › " | cut -f1) || return 0
        [[ -n $e ]] && cmd_move "$id" "$e" ;;
    L:task)
        read -r -p "ticket for $id (Azure number or owner/repo#n): " r || return 0
        [[ -n $r ]] || return 0
        cmd_relink "$id" "$r" --rename && hub_confirm "apply it?" && cmd_relink "$id" "$r" --rename --yes ;;
    S:epic) # epic_sync takes task ids: the epic's own tasks
        require_epic "$id"
        local ids=()
        mapfile -t ids < <(epic_tasks "$EPIC")
        ((${#ids[@]})) && epic_sync "${ids[@]}" || echo "$(epic_label "$EPIC"): no active task to sync" ;;
    C:epic) cmd_agent "$id" controller --focus ;;
    X:epic) hub_confirm "close the epic $id (archives it)?" && epic_close "$id" ;;
    *) echo "nothing for $k on a $kind row" ;;
    esac
}

hub_autopark() { # runs `task autopark` in the background when the last run is older than TASK_AUTOPARK_EVERY (900 s)
    local stamp="${XDG_CACHE_HOME:-$HOME/.cache}/task/autopark.stamp"
    mkdir -p "${stamp%/*}"
    [[ -f $stamp ]] && (($(date +%s) - $(mtime "$stamp") < ${TASK_AUTOPARK_EVERY:-900})) && return 0
    : >"$stamp"
    ( "$SELF" autopark >/dev/null 2>&1 & )
}

cmd_hub() { # the hub; --lines / --act / --preview / --help for scripts and tests
    case ${1:-} in
    --lines)
        shift
        while (($#)); do
            case $1 in --mode) export HUB_MODE=$2; shift ;; --closed) export HUB_CLOSED=1 ;; --pr) local pr=--pr ;; esac
            shift
        done
        hub_lines ${pr:-}
        return ;;
    --act) shift; hub_act "$@"; return ;;
    --preview) shift; hub_preview "$@"; return ;;
    --help-keys) hub_help; return ;;
    --pane) shift; if baton_on hub; then baton_tui hub --pane "$@"; else hub_pane "$@"; fi; return ;;
    --toggle) # mode | closed
        case $2 in mode) [[ $(hub_opt mode epic) == epic ]] && echo column >"$HUB/mode" || echo epic >"$HUB/mode" ;;
        closed) [[ $(hub_opt closed 0) == 0 ]] && echo 1 >"$HUB/closed" || echo 0 >"$HUB/closed" ;; esac
        return ;;
    esac
    # baton's hub (Fase 5b); --lines, --act, --preview, --help-keys and --toggle above stay here: baton runs the actions
    # through `task hub --act` until Fase 5a
    if baton_on hub; then baton_tui hub "$@"; return; fi
    hub_autopark # the auto-park timer (the board pane used to be it): at most every 15 min, in the background
    ( "$SELF" visual sync >/dev/null 2>&1 & ) # the sidebar's stage / needs_you / WIP, re-reported (metadata only)
    HUB=$(mktemp -d "${TMPDIR:-/tmp}/task-hub.XXXXXX")
    export HUB
    trap 'rm -rf "$HUB"' EXIT
    local act="$SELF hub --act" k binds=()
    local wait='; printf "\n\033[38;2;107;107;107menter to go back\033[0m "; read -r _'
    for k in y s h p x e m L S X A; do binds+=(--bind "$k:execute($act $k {1} {2}$wait)+reload($SELF hub --lines)"); done
    for k in R C n N; do binds+=(--bind "$k:become($act $k {1} {2})"); done
    # (--with-shell: fzf runs its bindings with $SHELL, which may be nushell; they are bash)
    hub_lines | fzf --with-shell "$BASH -c" --ansi --delimiter=$'\t' --with-nth=3 --layout=reverse --no-sort --cycle \
        --prompt '  ' --pointer '▌' --gutter ' ' \
        --header 'enter open · y approve · s stage · p park · x close · R role · L link ticket · n new task · / search · ? keys · q quit' \
        --color 'bg+:#1d1d1d,hl:#29b8db,hl+:#29b8db,pointer:#29b8db,prompt:#29b8db,header:#6b6b6b,border:#333333' \
        --preview "$SELF hub --preview {1} {2}" --preview-window 'right,55%,border-left' \
        --bind "start:reload($SELF hub --lines --pr)" \
        --bind "enter:become($act enter {1} {2})" \
        "${binds[@]}" \
        --bind "q:abort" --bind "?:preview($SELF hub --help-keys)" \
        --bind "ctrl-a:execute-silent($SELF hub --toggle closed)+reload($SELF hub --lines)" \
        --bind "ctrl-r:reload(TASK_PR_CACHE_TTL=0 $SELF hub --lines --pr)" \
        --bind "/:unbind($HUB_ALL_KEYS)+change-prompt(/ )" \
        --bind "esc:transform:[[ \$FZF_PROMPT == '/ ' ]] && echo 'rebind($HUB_ALL_KEYS)+clear-query+change-prompt(  )' || echo abort" \
        || true
}

hub_pane() { # epic: the hub pane of the epic's control tab — the epic's tasks by Azure/GitHub column (upstream only),
    # always open: q or a key that would leave reopens it at once (ctrl-c ends it); a refresher reloads it every
    # TASK_HUB_REFRESH seconds through fzf's socket and runs the epic's auto-park every TASK_AUTOPARK_EVERY seconds
    local e=${1:?usage: task hub --pane <epic>} rc sock rpid act k binds=()
    require_epic "$e"
    e=$EPIC
    HUB=$(mktemp -d "${TMPDIR:-/tmp}/task-hub.XXXXXX")
    export HUB
    chmod 700 "$HUB"
    echo column >"$HUB/mode"
    echo "$e" >"$HUB/epic"
    sock="$HUB/fzf.sock"
    trap 'kill "${rpid:-0}" 2>/dev/null; rm -rf "$HUB"' EXIT
    hub_refresher "$sock" "$e" &
    rpid=$!
    act="$SELF hub --act"
    local wait='; printf "\n\033[38;2;107;107;107menter to go back\033[0m "; read -r _'
    for k in y s h p x e m L S X A R C n N; do binds+=(--bind "$k:execute($act $k {1} {2}$wait)+reload($SELF hub --lines)"); done
    while :; do
        rc=0
        hub_lines | fzf --with-shell "$BASH -c" --listen-unsafe="$sock" --ansi --delimiter=$'\t' --with-nth=3 --layout=reverse \
            --no-sort --cycle --prompt '  ' --pointer '▌' --gutter ' ' \
            --header "$(epic_label "$e") · Azure/GitHub columns · enter open · y approve · p park · ? keys" \
            --color 'bg+:#1d1d1d,hl:#29b8db,hl+:#29b8db,pointer:#29b8db,prompt:#29b8db,header:#6b6b6b,border:#333333' \
            --preview "$SELF hub --preview {1} {2}" --preview-window 'right,50%,border-left,hidden' \
            --bind "start:reload($SELF hub --lines --pr)" \
            --bind "enter:execute($act enter {1} {2})+reload($SELF hub --lines)" \
            "${binds[@]}" \
            --bind "?:show-preview+preview($SELF hub --help-keys)" --bind "ctrl-p:toggle-preview" \
            --bind "/:unbind($HUB_ALL_KEYS)+change-prompt(/ )" \
            --bind "esc:transform:[[ \$FZF_PROMPT == '/ ' ]] && echo 'rebind($HUB_ALL_KEYS)+clear-query+change-prompt(  )' || echo abort" \
            >/dev/null || rc=$?
        [[ -n ${HUB_PANE_ONCE:-} ]] && break # (tests)
        sleep 1 # q, esc, anything that ends fzf: the hub comes back; closing the pane ends it
    done
    : "$rc"
}

hub_refresher() { # socket epic: reloads the hub pane every TASK_HUB_REFRESH s; the epic's auto-park every
    # TASK_AUTOPARK_EVERY s (the timer the board pane used to be)
    local sock=$1 e=$2 last_auto
    last_auto=$(date +%s)
    while sleep "${TASK_HUB_REFRESH:-30}"; do
        [[ -S $sock ]] && curl -s --max-time 5 --unix-socket "$sock" -X POST http://hub -d "reload($SELF hub --lines --pr)" >/dev/null 2>&1
        if (($(date +%s) - last_auto >= ${TASK_AUTOPARK_EVERY:-900})); then
            "$SELF" autopark "$e" >/dev/null 2>&1 || true
            last_auto=$(date +%s)
        fi
    done
}

hub_pane_up() { # epic: the hub pane in the control tab, right of its left pane (the controller when one runs, else
    # a shell in the epic folder); created when missing
    local e=$1 ws tab p base
    ws=$(epic_workspace "$e")
    tab=$(tab_find "$ws" control)
    [[ -n $tab ]] || return 0
    p=$(tab_pane_labeled "$tab" hub)
    [[ -n $p ]] && return 0
    base=$(tab_pane_labeled "$tab" controller)
    [[ -n $base ]] || base=$(tab_root_pane "$tab")
    p=$(pane_split "$base" right "$(epic_dir "$e")" 0.55) # the left pane keeps 55%
    [[ -n $p && $p != null ]] || { warn "could not open the hub pane"; return 0; }
    pane_label "$p" hub
    hj pane run "$p" "$(task_cmd hub --pane "$e")" >/dev/null || warn "could not start the hub in $p"
}


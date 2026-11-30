# shellcheck shell=bash
# `task board [epic]`: the live board of an epic, built on `task status --all --json` (computed, no tokens).
# Columns: planned / in progress / test / review / parked-done (see STATUS_COLUMN_JQ in task/epic.sh).
# It runs in the control tab next to the controller (task epic open puts it there) and, every
# TASK_AUTOPARK_EVERY seconds (15 min), runs the auto-park of its epic: the board is the timer, no daemon.
#
# Keys: h/l or ←/→ column · j/k or ↑/↓ task · enter/o bring the task up (task open: focus + implementer)
#       u bring it up in the background (no focus) · p park it · a auto-park now · r refresh · q quit

BOARD_COLUMNS=(planned "in progress" test review parked-done)
BOARD_SHORT=(plan prog test rev park)

board_data() { # epic|"" -> JSON array (status rows)
    if [[ -n $1 ]]; then cmd_status "$1" --all --json 2>/dev/null; else cmd_status --all --json 2>/dev/null; fi
}

board_json() { # rows -> {column: [ids]} with every column present
    jq --argjson cols "$(printf '%s\n' "${BOARD_COLUMNS[@]}" | jq -R . | jq -s .)" '
        . as $r | reduce $cols[] as $c ({}; .[$c] = [$r[] | select(.column == $c) | .id])'
}

board_cut() { # text width -> text cut to width (… when cut), padded with spaces
    local t=$1 w=$2
    ((${#t} > w)) && t="${t:0:w-1}…"
    printf '%s%*s' "$t" $((w - ${#t})) ""
}

board_render() { # rows-json epic-title sel-id message
    local rows=$1 title=$2 sel=$3 msg=$4 W H cols c i line maxn=0 n
    local C=$'\033[38;2;41;184;219m' D=$'\033[38;2;107;107;107m' Y=$'\033[38;2;255;192;102m' G=$'\033[38;2;80;200;120m'
    local B=$'\033[1m' INV=$'\033[7m' R=$'\033[0m'
    cols=${COLUMNS:-$(tput cols 2>/dev/null || echo 120)}
    H=${LINES:-$(tput lines 2>/dev/null || echo 40)}
    W=$(((cols - 1) / ${#BOARD_COLUMNS[@]}))
    ((W < 12)) && W=12
    # per column: card lines as "style<TAB>text"
    declare -A cell=()
    declare -A count=()
    for c in "${!BOARD_COLUMNS[@]}"; do
        n=0
        while IFS=$'\t' read -r id roles idle extra next; do
            [[ -n $id ]] || continue
            local st=$C
            [[ $id == "$sel" ]] && st="$INV$C"
            cell[$c,$n]="$st"$'\t'"$( [[ $id == "$sel" ]] && echo "▌" || echo " ")$id"; n=$((n + 1))
            local tone=$D
            [[ $roles == *blocked* ]] && tone=$Y
            [[ $roles == *working* && $roles != *blocked* ]] && tone=$C
            cell[$c,$n]="$tone"$'\t'"  ${roles:+$roles · }$idle${extra:+ · $extra}"; n=$((n + 1))
            cell[$c,$n]="$D"$'\t'"  $next"; n=$((n + 1))
            cell[$c,$n]=""$'\t'""; n=$((n + 1))
        done < <(jq -r --arg c "${BOARD_COLUMNS[$c]}" '
            def d: if . >= 172800 then "\(. / 86400 | floor)d" elif . >= 3600 then "\(. / 3600 | floor)h" else "\(. / 60 | floor)m" end;
            .[] | select(.column == $c) |
            [.id,
             ([.roles | to_entries[] | "\(.key[0:4]):\(.value)"] | join(" ")),
             ("idle " + (.idle_s | d)),
             ([(if .status == "done" then "done" else empty end), (if .parked != "" then "parked" else empty end),
               (if .open then "open" else empty end), (if .state != "" then "[" + .state + "]" else empty end)] | join(" ")),
             (if .next == "" then "⚠ no Next step" else .next end)] | @tsv' <<<"$rows")
        count[$c]=$n
        ((n > maxn)) && maxn=$n
    done
    printf '\033[H\033[2J'
    local open
    open=$(jq '[.[] | select(.open)] | length' <<<"$rows")
    printf '%s%s%s  %s%s · WIP %s/%s · %s%s\n\n' "$B$C" "$title" "$R" "$D" "$(date '+%H:%M')" "$open" "$TASK_WIP_LIMIT" \
        "$(jq length <<<"$rows") tasks" "$R"
    for c in "${!BOARD_COLUMNS[@]}"; do
        local name=${BOARD_COLUMNS[$c]}
        ((W < 18)) && name=${BOARD_SHORT[$c]} # narrow pane: short column names keep the counts visible
        printf '%s%s%s' "$B" "$(board_cut "$name ($(jq --arg c "${BOARD_COLUMNS[$c]}" '[.[] | select(.column == $c)] | length' <<<"$rows"))" "$W")" "$R"
    done
    printf '\n'
    for c in "${!BOARD_COLUMNS[@]}"; do printf '%s%s%s' "$D" "$(board_cut "$(printf '─%.0s' $(seq $((W - 1))))" "$W")" "$R"; done
    printf '\n'
    local rows_max=$((H - 7))
    ((maxn > rows_max)) && maxn=$rows_max
    for ((i = 0; i < maxn; i++)); do
        for c in "${!BOARD_COLUMNS[@]}"; do
            line=${cell[$c,$i]:-$'\t'}
            printf '%s%s%s' "${line%%$'\t'*}" "$(board_cut "${line#*$'\t'}" "$((W - 1))")" "$R "
        done
        printf '\n'
    done
    printf '\033[%d;1H%s%s%s\n' "$((H - 1))" "$D" "$(board_cut "${msg:-enter open · u up (no focus) · p park · a auto-park · r refresh · q quit}" "$cols")" "$R"
}

cmd_board() { # [epic] [--json] [--once] [--interval S]
    local want="" json=0 once=0 interval=${TASK_BOARD_INTERVAL:-10} a rows title sel="" col=0 row=0 key rest msg="" last_auto=0
    local every=${TASK_AUTOPARK_EVERY:-900} ids n out
    while (($#)); do
        case $1 in
        --json) json=1; shift ;;
        --once) once=1; shift ;;
        --interval) interval=$2; shift 2 ;;
        *) want=$1; shift ;;
        esac
    done
    if [[ -z $want && $PWD == */_epics/* ]]; then want=${PWD#*/_epics/}; want=${want%%/*}; fi
    if [[ -n $want ]]; then require_epic "$want"; want=$EPIC; title=$(epic_label "$want"); else title="all epics"; fi
    if ((json)); then board_data "$want" | board_json; return; fi
    if ((once)); then rows=$(board_data "$want"); board_render "$rows" "$title" "" ""; return; fi
    export LC_ALL=${LC_ALL:-en_US.UTF-8}
    printf '\033[?1049h\033[?25l'
    trap 'printf "\033[?25h\033[?1049l"' EXIT
    trap 'COLUMNS=$(tput cols); LINES=$(tput lines)' WINCH
    while :; do
        if (($(date +%s) - last_auto >= every)); then
            out=$( (if [[ -n $want ]]; then autopark_epic "$want" 0; else cmd_autopark; fi) 2>&1 | grep -E 'parked|kept' | tail -1 || true)
            [[ -n $out ]] && msg="auto-park: $(sed 's/\x1b\[[0-9;]*m//g' <<<"$out")"
            last_auto=$(date +%s)
        fi
        rows=$(board_data "$want")
        [[ -n $rows ]] || rows='[]'
        # keep the selection on the same task; otherwise clamp it to the column
        if [[ -n $sel ]] && jq -e --arg s "$sel" 'any(.[]; .id == $s)' <<<"$rows" >/dev/null; then
            col=$(jq -r --arg s "$sel" --argjson cols "$(printf '%s\n' "${BOARD_COLUMNS[@]}" | jq -R . | jq -s .)" \
                '(.[] | select(.id == $s) | .column) as $c | $cols | index($c)' <<<"$rows")
        fi
        mapfile -t ids < <(jq -r --arg c "${BOARD_COLUMNS[$col]}" '.[] | select(.column == $c) | .id' <<<"$rows")
        n=${#ids[@]}
        if ((n == 0)); then sel=""; else
            if [[ -n $sel ]]; then for i in "${!ids[@]}"; do [[ ${ids[$i]} == "$sel" ]] && row=$i; done; fi
            ((row >= n)) && row=$((n - 1))
            ((row < 0)) && row=0
            sel=${ids[$row]}
        fi
        board_render "$rows" "$title" "$sel" "$msg"
        msg=""
        key=""
        if ! IFS= read -rsn1 -t "$interval" key; then continue; fi
        if [[ $key == $'\033' ]]; then IFS= read -rsn2 -t 0.05 rest || true; key+=$rest; fi
        case $key in
        q) break ;;
        j | $'\033[B') ((row < n - 1)) && row=$((row + 1)); sel=${ids[$row]:-} ;;
        k | $'\033[A') ((row > 0)) && row=$((row - 1)); sel=${ids[$row]:-} ;;
        h | $'\033[D') ((col > 0)) && col=$((col - 1)); sel=""; row=0 ;;
        l | $'\033[C') ((col < ${#BOARD_COLUMNS[@]} - 1)) && col=$((col + 1)); sel=""; row=0 ;;
        "" | o) [[ -n $sel ]] && msg=$("$SELF" open "$sel" 2>&1 | tail -1) ;;
        u) [[ -n $sel ]] && msg=$("$SELF" open "$sel" --no-focus 2>&1 | tail -1) ;;
        p) [[ -n $sel ]] && msg=$("$SELF" park "$sel" 2>&1 | tail -1) ;;
        a) last_auto=0 ;;
        r) ;;
        esac
        msg=$(sed 's/\x1b\[[0-9;]*m//g' <<<"$msg")
    done
}

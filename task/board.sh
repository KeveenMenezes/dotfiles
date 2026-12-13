# shellcheck shell=bash
# `task board [epic]`: the live board of an epic, built on `task status --all --json` (computed, no tokens).
# Columns: planned / in progress / review / test / done, from Azure / GitHub only (STATUS_COLUMN_JQ in task/epic.sh;
# PR state cached TASK_PR_CACHE_TTL, 5 min, so gh is not called per refresh). Live agents, screen state, parking and
# the task's cycle stage never move a card: "parked" is a dim tag, the cycle stage a dim tag toggled with c.
# It runs in the control tab, right of the controller's pane (task epic open puts it there) and, every
# TASK_AUTOPARK_EVERY seconds (15 min), runs the auto-park of its epic: the board is the timer, no daemon.
#
# Redraw without flicker: data and the frame are computed off screen, the frame is written in one printf (cursor
# home, every line ends with clear-to-end-of-line, clear-to-end-of-screen after the last) and only when it
# changed; alternate screen, hidden cursor and no echo, restored on exit / ctrl-c / kill; resize redraws.
#
# Data refresh: every TASK_BOARD_INTERVAL s (30, as the hub; r refreshes at once, o/u/p/a refresh after acting).
# Keys: h/l or ←/→ column · j/k or ↑/↓ task · enter/o bring the task up (task open: focus + implementer)
#       u bring it up in the background (no focus) · p park it · c cycle tags · a auto-park now · r refresh
#       ? help · q quit

BOARD_COLUMNS=(planned "in progress" review test done)
BOARD_CYCLE_TAG=${BOARD_CYCLE_TAG:-0} # c toggles the cycle stage tag on the cards (information only)
BOARD_SHORT=(plan prog rev test done)

board_data() { # epic|"" [pr] -> JSON array (status rows); with pr, the PR state too (cached)
    local args=(--all --json)
    [[ -n ${2:-} ]] && args+=(--pr)
    if [[ -n $1 ]]; then TASK_PR_CACHE_TTL=${TASK_PR_CACHE_TTL:-300} cmd_status "$1" "${args[@]}" 2>/dev/null
    else TASK_PR_CACHE_TTL=${TASK_PR_CACHE_TTL:-300} cmd_status "${args[@]}" 2>/dev/null; fi
}

board_json() { # rows -> {column: [ids]} with every column present
    jq --argjson cols "$(printf '%s\n' "${BOARD_COLUMNS[@]}" | jq -R . | jq -s .)" '
        . as $r | reduce $cols[] as $c ({}; .[$c] = [$r[] | select(.column == $c) | .id])'
}

board_cut() { # text width -> sets CUT: text cut to width (… when cut), padded with spaces (no subshell)
    local t=$1 w=$2
    ((w < 1)) && { CUT=""; return; }
    ((${#t} > w)) && t="${t:0:w-1}…"
    printf -v CUT '%s%*s' "$t" $((w - ${#t})) ""
}

# board_prepare rows-json: the slow part of a refresh, done off screen. Sets B_TSV (one card per line:
# column-index id roles idle extra next, separated by \x1f: a tab would let `read` collapse empty fields),
# B_OPEN and B_TOTAL.
board_prepare() {
    local out
    B_ROWS=$1
    out=$(jq -r --argjson cyc "$BOARD_CYCLE_TAG" --argjson cols "$(printf '%s\n' "${BOARD_COLUMNS[@]}" | jq -R . | jq -s .)" '
        def d: if . >= 172800 then "\(. / 86400 | floor)d" elif . >= 3600 then "\(. / 3600 | floor)h" else "\(. / 60 | floor)m" end;
        "\([.[] | select(.open)] | length)\t\(length)\t\([.[] | select(any(.prs[]?; test(": gh (failed|blocked)| · stale ")))] | length)",
        (.[] | .column as $k | [($cols | index($k)), .id,
            ([.roles | to_entries[] | "\(.key[0:4]):\(.value)"] | join(" ")),
            ("idle " + (.idle_s | d)),
            ([(if .status == "done" then "done" else empty end), (if .parked != "" then "parked" else empty end),
              (if .open then "open" else empty end), (if .state != "" then "[" + .state + "]" else empty end),
              (if $cyc == 1 then "cycle " + (.stage // "not set") + (if (.rounds // 0) > 0 then " r\(.rounds)" else "" end) else empty end)] | join(" ")),
            (if .next == "" then "⚠ no Next step" else .next end)] | map(tostring | gsub("[\u001f\n]"; " ")) | join("\u001f"))' <<<"$1" 2>/dev/null)
    IFS=$'\t' read -r B_OPEN B_TOTAL B_STALE <<<"${out%%$'\n'*}" || true
    B_TSV=""
    [[ $out == *$'\n'* ]] && B_TSV=${out#*$'\n'}
}

# board_frame title sel msg cols lines: builds the whole frame into FRAME (lines joined by \n, each ending with
# clear-to-end-of-line). Pure bash: nothing slow happens while the terminal is being written.
board_frame() {
    local title=$1 sel=$2 msg=$3 cols=$4 H=$5 W c i n line maxn=0 st c_id id roles idle extra next name mark
    local C=$'\033[38;2;41;184;219m' D=$'\033[38;2;107;107;107m' Y=$'\033[38;2;255;192;102m'
    local B=$'\033[1m' INV=$'\033[7m' R=$'\033[0m' K=$'\033[K'
    local ncol=${#BOARD_COLUMNS[@]}
    W=$(((cols - 1) / ncol))
    ((W < 6)) && W=6
    declare -A cell=() count=()
    for ((c = 0; c < ncol; c++)); do count[$c]=0; done
    while IFS=$'\x1f' read -r c_id id roles idle extra next; do
        [[ -n $id ]] || continue
        n=${count[$c_id]:-0}
        st=$C mark=" "
        [[ $id == "$sel" ]] && { st="$INV$C"; mark="▌"; }
        board_role_tokens "$roles" "$((W < 18))"
        cell[$c_id,$n]="$st"$'\t'"$mark$id"
        cell[$c_id,$((n + 1))]="@roles"$'\t'"  ${ROLES_TXT:+$ROLES_TXT · }$idle${extra:+ · $extra}"
        cell[$c_id,$((n + 2))]="$D"$'\t'"  $next"
        cell[$c_id,$((n + 3))]=$'\t'
        count[$c_id]=$((n + 4))
        ((n + 4 > maxn)) && maxn=$((n + 4))
    done <<<"$B_TSV"
    local -a L=()
    local hhmm stale="" # builtins, no subshell: the frame is rebuilt on every key press
    printf -v hhmm '%(%H:%M)T' -1
    ((${B_STALE:-0} > 0)) && stale=" · PRs stale for ${B_STALE} (VPN?)"
    board_cut "$title  ${B_ACCOUNT:+$B_ACCOUNT · }$hhmm · WIP ${B_OPEN:-0}/$TASK_WIP_LIMIT · ${B_TOTAL:-0} tasks$stale" "$((cols - 1))"
    line="$B$C${CUT%%  *}$R$D  ${CUT#*  }$R$K"
    if [[ -n ${B_ACCOUNT:-} ]]; then # the account cue: work amber, personal cyan (spec §7)
        local AC=$'\033[38;2;255;192;102m'
        [[ $B_ACCOUNT == personal ]] && AC=$'\033[38;2;86;182;194m'
        line=${line/"  $B_ACCOUNT · "/"  $AC$B_ACCOUNT$R$D · "}
    fi
    L+=("$line")
    L+=("$K")
    line=""
    for ((c = 0; c < ncol; c++)); do
        # narrow pane: short names (and no parentheses when very narrow) keep the counts visible
        if ((W >= 18)); then name="${BOARD_COLUMNS[$c]} ($((count[$c] / 4)))"
        elif ((W >= 10)); then name="${BOARD_SHORT[$c]} ($((count[$c] / 4)))"
        else name="${BOARD_SHORT[$c]} $((count[$c] / 4))"; fi
        board_cut "$name" "$W"
        line+="$B$CUT$R"
    done
    L+=("$line$K")
    printf -v line '%*s' "$((W - 1))" ""
    line=${line// /─}
    printf -v line "$D%s $R" "$line"
    local sep=""
    for ((c = 0; c < ncol; c++)); do sep+=$line; done
    L+=("$sep$K")
    local body=$((H - 6)) # header 4 lines, footer 1, one spare line
    ((maxn > body)) && maxn=$body
    for ((i = 0; i < maxn; i++)); do
        line=""
        for ((c = 0; c < ncol; c++)); do
            local cl=${cell[$c,$i]:-$'\t'} sty
            sty=${cl%%$'\t'*}
            board_cut "${cl#*$'\t'}" "$((W - 1))"
            if [[ $sty == @roles ]]; then board_color_roles; line+="$ROLE_IDLE$CUT$R "; else line+="$sty$CUT$R "; fi
        done
        L+=("$line$K")
    done
    while ((${#L[@]} < H - 1)); do L+=("$K"); done
    board_cut "${msg:-enter open · u up · p park · c cycle tags · a auto-park · ? help · q quit}" "$((cols - 1))"
    L+=("$D$CUT$R$K")
    local IFS=$'\n'
    FRAME="${L[*]}"
}

board_running() { # pane -> 0 while a `task board` runs in it
    hj pane process-info --pane "$1" | jq -e '[.result.process_info.foreground_processes[]? |
        (.cmdline // ((.argv // []) | join(" ")))] | any(test("task.* board|baton board"))' >/dev/null
}

board_restart() { # epic: quits a board pane of the epic's workspace (q: it restores the terminal) and starts the
    # current code there; nothing else is touched; the new board's first auto-park waits a full period
    local e=$1 ws p
    ws=$(epic_ws "$e")
    [[ -n $ws ]] || { info "$(epic_label "$e"): not open, nothing to restart"; return 0; }
    p=$(hj pane list --workspace "$ws" | jq -r '.result.panes[] | select(.label == "board") | .pane_id' | head -1)
    if [[ -z $p ]]; then info "$(epic_label "$e"): no board pane (the hub pane replaced it)"; return 0; fi
    if board_running "$p"; then
        hj pane send-keys "$p" q >/dev/null
        for _ in $(seq 40); do board_running "$p" || break; sleep 0.25; done
        if board_running "$p"; then warn "the board in $p did not quit; left as it is"; return 1; fi
    fi
    hj pane run "$p" "$(task_cmd board "$e" --defer-autopark)" >/dev/null || { warn "could not start the board in $p"; return 1; }
    info "$(epic_label "$e"): board restarted in $p"
}

# Role states by color, one token per role (impl:working green while test:idle stays grey): working green bold,
# blocked red bold (needs the user), done cyan, idle / unknown grey. Narrow panes use one letter and a glyph
# (i● t· r! i✓) so the state reads even without color. Readable on dark and light backgrounds.
ROLE_WORKING=$'\033[1;38;2;152;195;121m' ROLE_BLOCKED=$'\033[1;38;2;244;71;71m' ROLE_DONE=$'\033[38;2;86;182;194m'
ROLE_IDLE=$'\033[38;2;107;107;107m'

board_role_tokens() { # "impl:working test:idle" narrow(0|1) -> sets ROLES_TXT (plain)
    local t out="" r st g
    for t in $1; do
        if (($2)); then
            r=${t%%:*} st=${t#*:}
            case $st in working) g="●" ;; blocked) g="!" ;; done) g="✓" ;; *) g="·" ;; esac
            out+="${out:+ }${r:0:1}$g"
        else out+="${out:+ }$t"; fi
    done
    ROLES_TXT=$out
}

board_color_roles() { # colors the role tokens inside CUT (after cutting, so widths stay right); base tone grey
    local r st col tok
    for r in impl test rev; do
        for st in working blocked done idle unknown; do
            case $st in working) col=$ROLE_WORKING ;; blocked) col=$ROLE_BLOCKED ;; done) col=$ROLE_DONE ;; *) col=$ROLE_IDLE ;; esac
            tok="$r:$st"
            CUT=${CUT//"$tok"/"$col$tok"$'\033[0m'"$ROLE_IDLE"}
        done
        for st in "●:$ROLE_WORKING" "!:$ROLE_BLOCKED" "✓:$ROLE_DONE" "·:$ROLE_IDLE"; do
            tok="${r:0:1}${st%%:*}"
            CUT=${CUT//" $tok"/" ${st#*:}$tok"$'\033[0m'"$ROLE_IDLE"}
        done
    done
}

board_size() { # sets B_COLS / B_LINES: the terminal's size, else COLUMNS / LINES, else 80x24
    local r c
    if read -r r c < <({ stty size </dev/tty; } 2>/dev/null) && ((r > 0 && c > 0)); then B_LINES=$r B_COLS=$c
    else B_COLS=${COLUMNS:-80} B_LINES=${LINES:-24}; fi
    [[ -n ${BOARD_COLS:-} ]] && B_COLS=$BOARD_COLS # tests: a fixed size
    [[ -n ${BOARD_LINES:-} ]] && B_LINES=$BOARD_LINES
    return 0
}

cmd_board() { # [epic] [--json] [--once] [--interval S] [--restart] [--defer-autopark]
    # baton's board (Fase 5b) but --restart, which moves the herdr pane (Fase 5a)
    if [[ " $* " != *" --restart "* ]] && baton_on board; then baton_tui board "$@"; return; fi
    local want="" json=0 once=0 interval=${TASK_BOARD_INTERVAL:-30} rows title sel="" col=0 row=0 key rest msg="" last_auto=0
    local every=${TASK_AUTOPARK_EVERY:-900} ids=() n=0 out i reload=1 next_reload=0 shown="" restart=0 rc=0
    while (($#)); do
        case $1 in
        --json) json=1; shift ;;
        --once) once=1; shift ;;
        --interval) interval=$2; shift 2 ;;
        --restart) restart=1; shift ;;
        --defer-autopark) last_auto=$(date +%s); shift ;;
        *) want=$1; shift ;;
        esac
    done
    if [[ -z $want && $PWD == */_epics/* ]]; then want=${PWD#*/_epics/}; want=${want%%/*}; fi
    if [[ -n $want ]]; then require_epic "$want"; want=$EPIC; title=$(epic_label "$want"); else title="all epics"; fi
    [[ -n $want ]] && B_ACCOUNT=$([[ $TASK_SPACE == personal ]] && echo personal || echo "${TASK_WORK_NAME:-work}")
    if ((json)); then board_data "$want" pr | board_json; return; fi
    if ((restart)); then
        [[ -n $want ]] || die "usage: task board <epic> --restart"
        board_restart "$want"
        return
    fi
    export LC_ALL=${LC_ALL:-en_US.UTF-8}
    if ((once)); then
        board_prepare "$(board_data "$want" pr)"
        B_COLS=${BOARD_COLS:-${COLUMNS:-120}} B_LINES=${BOARD_LINES:-${LINES:-40}}
        board_frame "$title" "" "" "$B_COLS" "$B_LINES"
        printf '%s\n' "${FRAME//$'\033[K'/}"
        return
    fi
    # the live board reads keys from /dev/tty: without one (an agent's shell, a pipe) every read fails at once and
    # the loop would spin without its 1s pause
    { : </dev/tty; } 2>/dev/null || die "task board needs a terminal (use --once or --json)"
    # alternate screen, no cursor, no echo (keys typed while data loads must not land on the board); all three
    # come back on exit, ctrl-c and kill
    BOARD_STTY=$(stty -g </dev/tty 2>/dev/null || true) # global: the EXIT trap runs after this function returns
    stty -echo </dev/tty 2>/dev/null || true
    printf '\033[?1049h\033[?25l\033[H\033[2J'
    trap 'printf "\033[?25h\033[?1049l"; [[ -n ${BOARD_STTY:-} ]] && stty "$BOARD_STTY" </dev/tty 2>/dev/null; true' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    # resize: SIGWINCH does not cut the 1s read short (bash 5.3), so the trap only raises a flag and the next tick
    # reads the size again. The trap can also run inside a $(…) subshell, but the board's own shell gets the signal
    # too (same process group), so the flag is never lost. The size is read again on every data reload as well.
    B_RESIZED=0
    trap 'B_RESIZED=1' WINCH
    board_size
    # idle ticks cost nothing: the selection and the frame are rebuilt only when something changed (a reload, a
    # key, a resize, the header clock's minute); a quiet second spawns no process at all
    local dirty=1 clock="" now id_c
    while :; do
        if ((reload)) || ((SECONDS >= next_reload)); then
            if ((EPOCHSECONDS - last_auto >= every)); then
                out=$( (if [[ -n $want ]]; then autopark_epic "$want" 0; else cmd_autopark; fi) 2>&1 | grep -E 'parked|kept' | tail -1 || true)
                [[ -n $out ]] && msg="auto-park: $(sed 's/\x1b\[[0-9;]*m//g' <<<"$out")"
                last_auto=$EPOCHSECONDS
            fi
            # the first load skips the PRs (gh can be slow): the board shows up at once, the PR state follows
            rows=$(board_data "$want" "$([[ -n $shown ]] && echo pr)")
            board_prepare "${rows:-[]}"
            reload=0
            next_reload=$((SECONDS + interval))
            [[ -n ${BOARD_TRACE:-} ]] && echo reload >>"$BOARD_TRACE"
            board_size
            dirty=1
        fi
        if ((B_RESIZED)); then B_RESIZED=0; board_size; dirty=1; fi
        printf -v now '%(%H:%M)T' -1
        [[ $now != "$clock" ]] && { clock=$now; dirty=1; }
        if ((dirty)); then
            dirty=0
            # the selection follows its task across columns; otherwise it is clamped to the column
            if [[ -n $sel ]]; then
                while IFS=$'\x1f' read -r id_c out _; do [[ $out == "$sel" && -n $id_c ]] && { col=$id_c; break; }; done <<<"$B_TSV"
            fi
            ids=()
            while IFS=$'\x1f' read -r id_c out _; do [[ $id_c == "$col" ]] && ids+=("$out"); done <<<"$B_TSV"
            n=${#ids[@]}
            if ((n == 0)); then sel=""; else
                if [[ -n $sel ]]; then for i in "${!ids[@]}"; do [[ ${ids[$i]} == "$sel" ]] && row=$i; done; fi
                ((row >= n)) && row=$((n - 1))
                ((row < 0)) && row=0
                sel=${ids[$row]}
            fi
            board_frame "$title" "$sel" "$msg" "$B_COLS" "$B_LINES"
            if [[ $FRAME != "$shown" ]]; then # unchanged frame: no write at all
                printf '\033[H%s\033[J' "$FRAME"
                shown=$FRAME
                [[ -n ${BOARD_TRACE:-} ]] && echo write >>"$BOARD_TRACE"
            fi
        fi
        key=""
        # 1s ticks: keys stay instant, data every $interval. A timeout or a signal (>128) is a tick; any other
        # failure (the terminal went away, EOF) ends the board instead of spinning
        rc=0
        IFS= read -rsn1 -t 1 key </dev/tty 2>/dev/null || rc=$?
        if ((rc > 128)); then continue; elif ((rc)); then exit 1; fi
        dirty=1
        if [[ $key == $'\033' ]]; then IFS= read -rsn2 -t 0.05 rest </dev/tty || true; key+=$rest; fi
        msg=""
        case $key in
        q) break ;;
        j | $'\033[B') ((row < n - 1)) && row=$((row + 1)); sel=${ids[$row]:-} ;;
        k | $'\033[A') ((row > 0)) && row=$((row - 1)); sel=${ids[$row]:-} ;;
        h | $'\033[D') ((col > 0)) && col=$((col - 1)); sel=""; row=0 ;;
        l | $'\033[C') ((col < ${#BOARD_COLUMNS[@]} - 1)) && col=$((col + 1)); sel=""; row=0 ;;
        "" | o) [[ -n $sel ]] && msg=$("$SELF" open "$sel" 2>&1 | tail -1); reload=1 ;;
        u) [[ -n $sel ]] && msg=$("$SELF" open "$sel" --no-focus 2>&1 | tail -1); reload=1 ;;
        p) [[ -n $sel ]] && msg=$("$SELF" park "$sel" 2>&1 | tail -1); reload=1 ;;
        a) last_auto=0; reload=1 ;;
        r) reload=1 ;;
        c) BOARD_CYCLE_TAG=$((1 - BOARD_CYCLE_TAG)); board_prepare "$B_ROWS" ;;
        '?') msg="columns from Azure/GitHub only · o/enter open · u up · p park · c cycle stage tags · a auto-park · r refresh · q quit" ;;
        esac
        msg=$(sed 's/\x1b\[[0-9;]*m//g' <<<"$msg")
    done
}

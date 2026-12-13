# shellcheck shell=bash
# task watch: the mechanical part of the controller, without an agent. Sourced by bin/task.
#   task watch [--once] [--interval S]   every S seconds (TASK_WATCH_INTERVAL, 60):
#     - epic sync --all every TASK_WATCH_SYNC_EVERY seconds (900): links tasks, refreshes the EPIC.md task lists;
#     - autopark every TASK_AUTOPARK_EVERY seconds (900), on the stamp the hub and the board share, so it never
#       runs twice in a window when they are open too (needs herdr: without it nothing is on screen to park);
#     - every active task in ship: the PR state (pr_sync, every TASK_PR_CACHE_TTL) and the nudge draft, as the
#       cycle panel's tick does, now also when no panel is open;
#     - a herdr notification when an agent in a task or epic folder turns blocked, once per block.
#   task watch install|uninstall|status  the launchd agent (macOS) that runs `task watch` at login; its plist is
#     task/launchd/task-watch.plist, rendered with this checkout's path and the current PATH.
# Each step fails alone: a missing VPN, gh or herdr skips that step, never the loop.
# With a baton that has `watch` (task/baton.sh), all of it is `baton watch`: same stamps, log lines and label; it
# calls back `task epic sync --all`, `task autopark` and `task __cycle-tick <id> [--sync]` (cycle.sh).

WATCH_LABEL=${TASK_WATCH_LABEL:-dev.task.watch}
watch_cache() { local d="${XDG_CACHE_HOME:-$HOME/.cache}/task"; mkdir -p "$d"; echo "$d"; }
watch_say() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
watch_due() { # stamp-file every-seconds: true (and the stamp touched) when the last run is older than every
    local f=$1 every=$2
    [[ -f $f ]] && (($(date +%s) - $(mtime "$f") < every)) && return 1
    : >"$f"
}
watch_herdr() { hj workspace list >/dev/null; } # the herdr server answers
# epic sync rewrites every task folder's hooks with the paths of the checkout that runs it, so only the home
# checkout (TASK_DOTFILES, ~/dotfiles) may sync or be installed: from a worktree it would re-point them all there
watch_home() { [[ $(cd "$DOT" && pwd -P) == "$(cd "${TASK_DOTFILES:-$HOME/dotfiles}" 2>/dev/null && pwd -P)" ]]; }

watch_tick() {
    local c s md id st n=0 agents
    c=$(watch_cache)
    if watch_due "$c/sync.stamp" "${TASK_WATCH_SYNC_EVERY:-900}"; then
        local err
        if ! watch_home; then watch_say "epic sync: skipped (this checkout, $DOT, is not ${TASK_DOTFILES:-~/dotfiles}: it would re-point every task folder's hooks here)"
        elif err=$( (TASK_NO_AUTOPARK=1 epic_sync --all >/dev/null) 2>&1); then watch_say "epic sync: done"
        else watch_say "epic sync: failed ($(sed 's/\x1b\[[0-9;]*m//g' <<<"$err" | grep -v '→' | tail -1))"; fi
    fi
    if watch_herdr; then
        if watch_due "$c/autopark.stamp" "${TASK_AUTOPARK_EVERY:-900}"; then
            local out
            out=$(cmd_autopark 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'parked|kept' || true)
            watch_say "autopark: ${out:-nothing to park}"
        fi
        watch_blocked
    fi
    for s in $(all_spaces); do
        use_space "$s"
        for md in "$TASK_ROOT"/*/.task/state.json; do
            [[ -f $md && ! -L ${md%/.task/state.json} ]] || continue
            id=$(basename "${md%/.task/state.json}")
            st=$(jq -r '.stage // ""' "$md" 2>/dev/null || true)
            [[ $st == ship && $(fm_get "$(task_dir "$id")/TASK.md" status) =~ ^(active|ativa)$ ]] || continue
            cycle_tick "$id" 2>/dev/null || true
            n=$((n + 1))
        done
    done
    wait # cycle_tick syncs the PRs in the background
    ((n)) && watch_say "ship: $n task(s) checked (PR state, nudge)"
    return 0
}

watch_blocked() { # a notification per agent that turned blocked in a task or epic folder (again only after it unblocks)
    local f roots=() s agents now
    f="$(watch_cache)/watch-blocked.json"
    for s in $(all_spaces); do roots+=("$(space_root "$s")"); done
    agents=$(hj agent list) || return 0
    now=$(jq -c --arg roots "$(printf '%s\n' "${roots[@]}")" '
        ($roots | split("\n") | map(select(. != ""))) as $roots |
        [.result.agents[]? | select(.agent_status == "blocked") |
         (.foreground_cwd // .cwd // "") as $d | select(any($roots[]; . as $r | $d | startswith($r + "/"))) |
         {key: (.pane_id + " " + (.name // "")), name: (.name // .pane_id), dir: $d}]' <<<"$agents" 2>/dev/null) || return 0
    local before new
    before=$(cat "$f" 2>/dev/null || echo '[]')
    new=$(jq -c --argjson b "$before" '[.[] | select(.key as $k | ($b | map(.key) | index($k)) == null)]' <<<"$now")
    jq -c '.[]' <<<"$new" | while IFS= read -r a; do
        local name dir
        name=$(jq -r .name <<<"$a") dir=$(jq -r .dir <<<"$a")
        [[ ${TASK_NOTIFY:-1} == 1 ]] && hj notification show "$name blocked" --body "${dir#"$HOME"/} — it waits on you" --sound request >/dev/null || true
        watch_say "blocked: $name (${dir#"$HOME"/})"
    done
    printf '%s\n' "$now" >"$f"
}

watch_plist() { # -> the launchd plist for this checkout
    # BASH: the bash running this (bin/task's Homebrew bash 4+), never macOS's /bin/bash 3.2
    render "$DOT/task/launchd/task-watch.plist" "LABEL=$WATCH_LABEL" "BASH=$BASH" "TASK=$DOT/bin/task" "PATH=$PATH" \
        "LOG=$HOME/Library/Logs/task-watch.log" "HOME=$HOME"
}

cmd_watch() { # [--once] [--interval S] | install | uninstall | status
    # baton watch when the baton in use has it (TASK_BATON=0: this one): the same stamps, files and log lines; the
    # bash steps it still needs (epic sync, autopark, __cycle-tick) run with this checkout's task
    if baton_on watch; then (export TASK_BIN="$DOT/bin/task"; baton_run watch "$@"); return; fi
    local once=0 interval=${TASK_WATCH_INTERVAL:-60} dir f
    dir=${TASK_LAUNCHAGENTS:-$HOME/Library/LaunchAgents}
    f="$dir/$WATCH_LABEL.plist"
    case ${1:-} in
    install)
        watch_home || die "task watch install: run it from ${TASK_DOTFILES:-~/dotfiles} (this checkout is $DOT; its epic sync would re-point every task folder's hooks here)"
        ((BASH_VERSINFO[0] >= 4)) || die "task watch install: needs bash 4+ (this is $BASH $BASH_VERSION)"
        mkdir -p "$dir"
        watch_plist >"$f.tmp"
        plutil -lint "$f.tmp" >/dev/null || { rm -f "$f.tmp"; die "the rendered plist does not lint"; }
        mv -f "$f.tmp" "$f"
        if [[ ${TASK_WATCH_LAUNCHCTL:-1} == 1 ]]; then
            launchctl bootout "gui/$(id -u)/$WATCH_LABEL" 2>/dev/null || true
            launchctl bootstrap "gui/$(id -u)" "$f" || die "launchctl bootstrap failed ($f)"
        fi
        info "task watch: installed ($f); log in ~/Library/Logs/task-watch.log"
        return ;;
    uninstall)
        [[ ${TASK_WATCH_LAUNCHCTL:-1} == 1 ]] && { launchctl bootout "gui/$(id -u)/$WATCH_LABEL" 2>/dev/null || true; }
        rm -f "$f"
        info "task watch: uninstalled"
        return ;;
    status)
        if [[ ! -f $f ]]; then info "task watch: not installed (task watch install)"; return 0; fi
        info "task watch: installed ($f)"
        launchctl print "gui/$(id -u)/$WATCH_LABEL" 2>/dev/null | grep -E '^\s*(state|pid|last exit code) =' || warn "not loaded"
        return ;;
    esac
    while (($#)); do
        case $1 in
        --once) once=1 ;;
        --interval) interval=${2:?--interval needs seconds}; shift ;;
        *) die "usage: task watch [--once] [--interval S] | install | uninstall | status" ;;
        esac
        shift
    done
    [[ $interval =~ ^[0-9]+$ && $interval -ge 5 ]] || die "--interval: whole seconds, at least 5"
    watch_herdr || watch_say "herdr is not running: autopark and the blocked-agent notifications wait for it"
    while :; do
        watch_tick
        ((once)) && return 0
        sleep "$interval"
    done
}

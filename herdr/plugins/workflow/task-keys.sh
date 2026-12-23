#!/bin/bash
# The which-key's task leaves (ctrl+a e …) for the focused pane's task (task-current.sh); by verb:
#   task-keys.sh stage <s>  baton stage <id> <s> --yes: the key was the choice, no question
#   task-keys.sh approve    gate 1 → baton approve <id>, only with the plan (or nothing) proposed
#   task-keys.sh add-repo   picks a repository of the task's space (fzf) → baton add-repo <id> <repo>
#   task-keys.sh close      baton close <id>: baton lists the worktrees and asks y/N itself (no --yes)
#   task-keys.sh sweep      the done tasks not closed yet (any epic), with each folder's size on disk; fzf --multi,
#                           one y/N for the batch, then baton close <id> --yes one by one
# stage and approve run with the menu open (sh leaves): the last stderr line is its footer. The others run in a tool
# popup, which waits only when this exits non-zero: Esc and "n" exit 0, a success exits 0 and is a notification.
# TASK_KEYS_CURRENT replaces task-current.sh (the tests).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
current=${TASK_KEYS_CURRENT:-$here/task-current.sh}

task_id() {
    local id
    id=$("$current") || return 1
    [[ -n $id ]] || { echo "the focused pane is not in a task" >&2; return 1; }
    echo "$id"
}

# KB → "7.1G", "512M", "40K"
human() {
    awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.1fG", k / 1048576; else if (k >= 1024) printf "%.0fM", k / 1024; else printf "%dK", k }'
}

# text without colors, one line (the notification)
plain() { sed $'s/\x1b\\[[0-9;]*m//g' | grep -v '^[[:space:]]*$' | paste -sd ' ' -; }

# the popup or menu is gone by the time this is read; a failure to notify is not a failure of the action
notify() { "${HERDR_BIN_PATH:-herdr}" notification show "$1" ${2:+--body "$2"} --sound none >/dev/null 2>&1 || true; }

# fzf's exit: Esc (130) and no match (1) are a "no", anything else is an error
fzf_quit() { (($1 == 130 || $1 == 1)); }

# runs baton with the menu open: what it said goes to the footer (failure) or to a notification (success)
baton_menu() { # title, baton args…
    local title=$1 out
    shift
    if ! out=$(baton "$@" 2>&1); then
        echo "$out" >&2
        return 1
    fi
    notify "$title" "$(plain <<<"$out")"
}

cmd_stage() {
    local id s=${1:-}
    [[ -n $s ]] || { echo "usage: task-keys.sh stage <stage>" >&2; return 2; }
    id=$(task_id) || return 1
    baton_menu "$id: $s" stage "$id" "$s" --yes
}

# baton approve drops whatever is proposed: with another proposal waiting it stays, and the footer says which key takes it
cmd_approve() {
    local id st next key
    id=$(task_id) || return 1
    st=$(baton stage "$id" --json) || return 1
    next=$(jq -r 'if .ready == null or .ready.kind == "plan" then "" else .ready.next // "?" end' <<<"$st") || return 1
    if [[ -n $next ]]; then
        case $next in
        paused) key=p ;;
        discarded) key=x ;;
        *) key=${next:0:1} ;;
        esac
        echo "not the plan: $next is proposed (e s $key confirms it)" >&2
        return 1
    fi
    baton_menu "$id: plan approved" approve "$id"
}

cmd_add_repo() {
    local id repos r rc
    id=$(task_id) || return 1
    repos=$("$current" repos "$id") || return 1
    [[ -n $repos ]] || { echo "no repository to add" >&2; return 1; }
    r=$(fzf --layout=reverse --prompt "repository for $id › " <<<"$repos")
    rc=$?
    ((rc == 0)) || { fzf_quit "$rc"; return; }
    baton add-repo "$id" "$r" && notify "$id: $r added"
}

# a "n" to baton's question is an error for baton ("cancelled …"), not for the popup
cmd_close() {
    local id err rc
    id=$(task_id) || return 1
    err=$(mktemp) || return 1
    { baton close "$id" 2>&1 >&3 | tee "$err" >&2; rc=${PIPESTATUS[0]}; } 3>&1
    if ((rc == 0)); then
        notify "$id closed"
    elif grep -q 'cancelled (' "$err"; then
        rc=0
    fi
    rm -f "$err"
    return "$rc"
}

cmd_sweep() {
    local rc rows sizes kb picked ids=() total=0 id title dir n ok=0 failed=() a lines=""
    echo "measuring the done tasks…"
    # status "done" = stage done, not closed (a closed task's note has closed: and the status "closed")
    rows=$(baton list --all --json | jq -r '.[] | select(.status == "done") | [.id, .dir, (.title // "")] | @tsv') || return 1
    [[ -n $rows ]] || { notify "no done task left to close"; return 0; }
    # every folder at once ("<kb>\t<dir>" lines; a missing folder has none and counts 0)
    sizes=$(cut -f2 <<<"$rows" | tr '\n' '\0' | xargs -0 -P 8 -n 1 du -sk 2>/dev/null)
    while IFS=$'\t' read -r id dir title; do
        kb=$(awk -F'\t' -v d="$dir" '$2 == d { print $1; exit }' <<<"$sizes")
        lines+=$(printf '%s\t%6s  %s  %s' "${kb:-0}" "$(human "${kb:-0}")" "$id" "$title")$'\n'
    done <<<"$rows"
    # the KB column is hidden (--with-nth) but comes back in the picked lines: it sums the batch
    picked=$(printf '%s' "$lines" | sort -t$'\t' -k1,1nr |
        fzf --multi --layout=reverse --delimiter $'\t' --with-nth 2.. \
            --header "done tasks not closed · tab marks, enter closes the marked" --prompt "close › ")
    rc=$?
    ((rc == 0)) || { fzf_quit "$rc"; return; }
    while IFS=$'\t' read -r kb a; do
        read -r _ id _ <<<"$a"
        ids+=("$id")
        total=$((total + ${kb:-0}))
    done <<<"$picked"
    n=${#ids[@]}
    printf '\n'
    cut -f2- <<<"$picked"
    printf 'Close these %d task(s) (~%s on disk)? [y/N] ' "$n" "$(human "$total")"
    read -r a
    [[ $a == [yYsS]* ]] || return 0
    for id in "${ids[@]}"; do
        printf '\n── %s\n' "$id"
        if baton close "$id" --yes; then
            ok=$((ok + 1))
        else
            failed+=("$id")
        fi
    done
    ((${#failed[@]})) || { notify "closed $ok task(s)" "${ids[*]}"; return 0; }
    printf '\nclosed %d of %d · failed: %s\n' "$ok" "$n" "${failed[*]}"
    return 1
}

case ${1:-} in
stage) cmd_stage "${2:-}" ;;
approve) cmd_approve ;;
add-repo) cmd_add_repo ;;
close) cmd_close ;;
sweep) cmd_sweep ;;
*)
    echo "usage: task-keys.sh stage <stage>|approve|add-repo|close|sweep" >&2
    exit 2
    ;;
esac

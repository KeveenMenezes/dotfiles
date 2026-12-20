#!/bin/bash
# The which-key's task leaves (ctrl+a e …) for the focused pane's task (task-current.sh); they run in a tool popup:
#   task-keys.sh stage     picks the stage (fzf: build/check/ship/done) → baton stage <id> <stage>
#   task-keys.sh approve   gate 1 → baton approve <id>
#   task-keys.sh close     baton close <id>: baton lists the worktrees and asks y/N itself (no --yes)
#   task-keys.sh sweep     the done tasks not closed yet (any epic), with each folder's size on disk; fzf --multi,
#                          one y/N for the batch, then baton close <id> --yes one by one and a summary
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

cmd_stage() {
    local id cur s
    id=$(task_id) || return 1
    cur=$(baton stage "$id" --json 2>/dev/null | jq -r '.stage // "none"' 2>/dev/null)
    s=$(printf '%s\n' build check ship 'done' |
        fzf --layout=reverse --no-multi --header "$id · now: ${cur:-none}" --prompt "stage › ") || return 0
    [[ -n $s ]] || return 0
    baton stage "$id" "$s"
}

cmd_approve() {
    local id
    id=$(task_id) || return 1
    baton approve "$id"
}

cmd_close() {
    local id
    id=$(task_id) || return 1
    baton close "$id"
}

cmd_sweep() {
    local rows sizes kb picked ids=() total=0 id title dir n ok=0 failed=() a lines=""
    echo "measuring the done tasks…"
    # status "done" = stage done, not closed (a closed task's note has closed: and the status "closed")
    rows=$(baton list --all --json | jq -r '.[] | select(.status == "done") | [.id, .dir, (.title // "")] | @tsv') || return 1
    [[ -n $rows ]] || { echo "no done task left to close"; return 0; }
    # every folder at once ("<kb>\t<dir>" lines; a missing folder has none and counts 0)
    sizes=$(cut -f2 <<<"$rows" | tr '\n' '\0' | xargs -0 -P 8 -n 1 du -sk 2>/dev/null)
    while IFS=$'\t' read -r id dir title; do
        kb=$(awk -F'\t' -v d="$dir" '$2 == d { print $1; exit }' <<<"$sizes")
        lines+=$(printf '%s\t%6s  %s  %s' "${kb:-0}" "$(human "${kb:-0}")" "$id" "$title")$'\n'
    done <<<"$rows"
    # the KB column is hidden (--with-nth) but comes back in the picked lines: it sums the batch
    picked=$(printf '%s' "$lines" | sort -t$'\t' -k1,1nr |
        fzf --multi --layout=reverse --delimiter $'\t' --with-nth 2.. \
            --header "done tasks not closed · tab marks, enter closes the marked" --prompt "close › ") || return 0
    [[ -n $picked ]] || return 0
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
    [[ $a == [yYsS]* ]] || { echo "nothing closed"; return 0; }
    for id in "${ids[@]}"; do
        printf '\n── %s\n' "$id"
        if baton close "$id" --yes; then
            ok=$((ok + 1))
        else
            failed+=("$id")
        fi
    done
    printf '\nclosed %d of %d' "$ok" "$n"
    ((${#failed[@]})) && printf ' · failed: %s' "${failed[*]}"
    printf '\n'
    ((${#failed[@]} == 0))
}

case ${1:-} in
stage) cmd_stage ;;
approve) cmd_approve ;;
close) cmd_close ;;
sweep) cmd_sweep ;;
*)
    echo "usage: task-keys.sh stage|approve|close|sweep" >&2
    exit 2
    ;;
esac

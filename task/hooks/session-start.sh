#!/usr/bin/env bash
# SessionStart hook for task and epic folders (bin/task writes it into <folder>/.claude/settings.json).
#   task folders, every source: the epic's title, Goal paragraph and "Shared decisions" only, not the whole EPIC.md
#     (a task's CLAUDE.md can't import it: it is outside the folder, and Claude asks about external imports in every
#     new folder; the epic's task list and Log are the controller's, not the task's);
#     plus one line on where the task's cycle stands (stage, round, what waits, acceptance, findings, PR), so the agent
#     does not ask `task stage` / `task accept . list` / `task review-finding . list`;
#   compact: also TASK.md (task) / EPIC.md (epic) as they are now, so the agent continues from the files, not the summary;
#   a vault note (<id>.md in the notes vault, outside the code folder: task-v2 storage), every source: the whole note,
#     since the folder's CLAUDE.md cannot import it (task/hooks/note.sh finds it).
set -euo pipefail
input=$(cat || true)
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)
source=$(jq -r '.source // "startup"' <<<"$input" 2>/dev/null || echo startup)
# shellcheck source=note.sh
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/note.sh"
hook_note "${cwd:-$PWD}" || exit 0
note=$HOOK_NOTE
show() { printf '\n<file path="%s">\n%s\n</file>\n' "$1" "$(cat "$1")"; }
epic_digest() { # EPIC.md -> its "# " title, the first paragraph of "## Goal" and the whole "## Shared decisions"
    awk '/^# / && !t {print; print ""; t=1; next}
         /^## / {sec=$0; if (sec ~ /^## Shared decisions/) {if (g) print ""; print}; next}
         sec ~ /^## Goal/ { if (NF) {print (g ? "" : "Goal: ") $0; g=1} else if (g) sec=""; next }
         sec ~ /^## Shared decisions/ {print}' "$1"
}
show_epic() { printf '\n<file path="%s" part="title, Goal, Shared decisions">\n%s\n</file>\n' "$1" "$(epic_digest "$1")"; }
vault=""
[[ ${note##*/} == TASK.md || ${note##*/} == EPIC.md ]] || vault=1
dir=${note%/*} # the note's folder: .task/ lives there in both layouts

if ! hook_is_epic "$note"; then
    e=$(hook_fm "$note" epic)
    epic=""
    [[ -n $e ]] && epic=$(hook_epic_note "$e" "$note" "$HOOK_CODE" || true)
    if [[ $source == compact ]]; then
        printf 'The conversation was compacted. Current task memory (%s is the source of truth; keep it updated):\n' "$note"
        show "$note"
    elif [[ -n $vault ]]; then
        printf "The task's note (the source of truth for this task, outside this folder in the notes vault; read and edit it there, keep it updated):\n"
        show "$note"
        printf "\nThis task belongs to an epic; its shared decisions apply here (they change: re-read the file when in doubt):\n"
    else
        printf "This task belongs to an epic; its shared decisions apply here (they change: re-read the file when in doubt):\n"
    fi
    [[ -n $epic ]] && show_epic "$epic"
    cyc=$(bash "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../cycle-summary.sh" --line "$dir" 2>/dev/null || true)
    [[ -z $cyc ]] || printf '\nTask cycle now: %s (details: task accept . list, task review-finding . list).\n' "$cyc"
elif [[ $source == compact ]]; then
    printf "The conversation was compacted. Current epic memory (%s; each task has its own note):\n" "$note"
    show "$note"
elif [[ -n $vault ]]; then
    printf "The epic's note (outside this folder in the notes vault; read and edit it there; each task has its own note):\n"
    show "$note"
fi
exit 0

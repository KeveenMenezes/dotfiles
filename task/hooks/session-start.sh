#!/usr/bin/env bash
# SessionStart hook for task and epic folders (bin/task writes it into <folder>/.claude/settings.json).
#   task folders, every source: the epic's title, Goal paragraph and "Shared decisions" only, not the whole EPIC.md
#     (a task's CLAUDE.md can't import it: it is outside the folder, and Claude asks about external imports in every
#     new folder; the epic's task list and Log are the controller's, not the task's);
#     plus one line on where the task's cycle stands (stage, round, what waits, acceptance, findings, PR), so the agent
#     does not ask `task stage` / `task accept . list` / `task review-finding . list`;
#   compact: also TASK.md (task) / EPIC.md (epic) as they are now, so the agent continues from the files, not the summary.
set -euo pipefail
input=$(cat || true)
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)
source=$(jq -r '.source // "startup"' <<<"$input" 2>/dev/null || echo startup)
dir=${cwd:-$PWD}
while [[ $dir != / && ! -f $dir/TASK.md && ! -f $dir/EPIC.md ]]; do dir=$(dirname "$dir"); done
show() { printf '\n<file path="%s">\n%s\n</file>\n' "$1" "$(cat "$1")"; }
epic_digest() { # EPIC.md -> its "# " title, the first paragraph of "## Goal" and the whole "## Shared decisions"
    awk '/^# / && !t {print; print ""; t=1; next}
         /^## / {sec=$0; if (sec ~ /^## Shared decisions/) {if (g) print ""; print}; next}
         sec ~ /^## Goal/ { if (NF) {print (g ? "" : "Goal: ") $0; g=1} else if (g) sec=""; next }
         sec ~ /^## Shared decisions/ {print}' "$1"
}
show_epic() { printf '\n<file path="%s" part="title, Goal, Shared decisions">\n%s\n</file>\n' "$1" "$(epic_digest "$1")"; }
epic_of() { awk 'NR==1 && $0=="---"{f=1; next} f && $0=="---"{exit} f && /^epic: /{sub(/^epic: */, ""); print; exit}' "$1"; }

if [[ -f $dir/TASK.md ]]; then
    e=$(epic_of "$dir/TASK.md")
    epic=""
    [[ -n $e && -f $dir/../_epics/$e/EPIC.md ]] && epic="$(cd "$dir/../_epics/$e" && pwd)/EPIC.md"
    if [[ $source == compact ]]; then
        printf 'The conversation was compacted. Current task memory (TASK.md is the source of truth; keep it updated):\n'
        show "$dir/TASK.md"
    else
        printf "This task belongs to an epic; its shared decisions apply here (they change: re-read the file when in doubt):\n"
    fi
    [[ -n $epic ]] && show_epic "$epic"
    cyc=$(bash "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../cycle-summary.sh" --line "$dir" 2>/dev/null || true)
    [[ -z $cyc ]] || printf '\nTask cycle now: %s (details: task accept . list, task review-finding . list).\n' "$cyc"
elif [[ -f $dir/EPIC.md && $source == compact ]]; then
    printf 'The conversation was compacted. Current epic memory (EPIC.md; each task has its own TASK.md):\n'
    show "$dir/EPIC.md"
fi
exit 0

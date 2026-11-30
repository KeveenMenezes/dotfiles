#!/usr/bin/env bash
# SessionStart hook for task and epic folders (bin/task writes it into <folder>/.claude/settings.json).
#   startup / resume / clear: adds the epic's EPIC.md (a task's CLAUDE.md can't import it: it is outside the
#     folder, and Claude asks about external imports in every new folder);
#   compact: adds TASK.md / EPIC.md / DESK.md as they are now, so the agent continues from the files, not the summary.
set -euo pipefail
input=$(cat || true)
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)
source=$(jq -r '.source // "startup"' <<<"$input" 2>/dev/null || echo startup)
dir=${cwd:-$PWD}
while [[ $dir != / && ! -f $dir/TASK.md && ! -f $dir/EPIC.md && ! -f $dir/DESK.md ]]; do dir=$(dirname "$dir"); done
show() { printf '\n<file path="%s">\n%s\n</file>\n' "$1" "$(cat "$1")"; }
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
    [[ -n $epic ]] && show "$epic"
elif [[ -f $dir/EPIC.md && $source == compact ]]; then
    printf 'The conversation was compacted. Current epic memory (EPIC.md; each task has its own TASK.md):\n'
    show "$dir/EPIC.md"
elif [[ -f $dir/DESK.md && $source == compact ]]; then
    printf 'The conversation was compacted. Current desk memory (DESK.md):\n'
    show "$dir/DESK.md"
fi
exit 0

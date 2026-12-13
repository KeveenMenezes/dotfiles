# shellcheck shell=bash disable=SC2034 # HOOK_NOTE and HOOK_CODE are for the hooks that source this
# Sourced by the hooks (they do not load the task library): finds a task's or epic's note from a folder, in either
# layout, with no config — the old one (<folder>/TASK.md, EPIC.md) or the vault one, where the code folder's CLAUDE.md
# names the note ("The note is `<vault>/tasks/<id>/<id>.md` …": task new / baton doctor migrate write it). A bare
# <X>/<X>.md is never taken for a note (a repo's docs/docs.md, the code root's tasks/<id>/<id>.md): with cwd outside
# the code folder (the agent cd'd into the vault note's folder) the session's project folder (CLAUDE_PROJECT_DIR,
# which Claude sets for hooks) names it.

hook_note_at() { # folder -> its note at that level (fails when none)
    local d=$1 id=${1##*/} n
    if [[ -f $d/CLAUDE.md ]]; then # the vault first: it wins when both layouts exist
        # shellcheck disable=SC2016 # the backticks are literal: CLAUDE.md's text
        n=$(sed -n 's/^The note is `\(.*\)` (in the notes vault.*/\1/p' "$d/CLAUDE.md" 2>/dev/null | head -1)
        [[ ${n##*/} == "$id.md" && -f $n ]] && { echo "$n"; return 0; }
    fi
    [[ -f $d/TASK.md ]] && { echo "$d/TASK.md"; return 0; }
    [[ -f $d/EPIC.md ]] && { echo "$d/EPIC.md"; return 0; }
    return 1
}

hook_note() { # folder: HOOK_NOTE = the note of the nearest folder above (or at) it that has one, HOOK_CODE = that
    # folder (globals: call it directly, not in $(…)); fails when there is none
    local d=$1 n
    HOOK_NOTE="" HOOK_CODE=""
    while [[ $d != / && -n $d ]]; do
        if n=$(hook_note_at "$d"); then HOOK_NOTE=$n HOOK_CODE=$d; return 0; fi
        d=${d%/*}
    done
    d=${CLAUDE_PROJECT_DIR:-}
    if [[ -n $d && $d != "$1" ]] && n=$(hook_note_at "$d"); then HOOK_NOTE=$n HOOK_CODE=$d; return 0; fi
    return 1
}

hook_is_epic() { [[ ${1##*/} == EPIC.md || ${1%/*/*} == */epics ]]; }

hook_epic_note() { # epic task-note code-folder -> the epic's note: the task's vault first, then <root>/_epics/<epic>
    local e=$1 n=$2 code=${3:-} v
    if [[ ${n##*/} != TASK.md ]]; then
        v=${n%/*/*/*}
        [[ -f $v/epics/$e/$e.md ]] && { echo "$v/epics/$e/$e.md"; return 0; }
    else code=${code:-${n%/*}}; fi
    [[ -n $code && -d ${code%/*}/_epics/$e ]] && hook_note_at "$(cd "${code%/*}/_epics/$e" && pwd)"
}

hook_fm() { # note key -> the front matter value, quotes and [[wikilink]] brackets (and |label) taken off
    awk -v k="$2" 'NR==1 && $0=="---"{f=1; next} f && $0=="---"{exit}
        f && index($0, k": ")==1 {v=substr($0, length(k)+3); gsub(/^"|"$/, "", v); gsub(/^\[\[|\]\]$/, "", v); sub(/\|.*/, "", v); print v; exit}' "$1"
}

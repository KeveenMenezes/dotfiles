# shellcheck shell=bash disable=SC2034 # HOOK_NOTE and HOOK_CODE are for the hooks that source this
# Sourced by the hooks (they do not load the task library): finds a task's or epic's note from a folder, in either
# layout, with no config — the old one (<folder>/TASK.md, EPIC.md) or the vault one, where the code folder's
# .claude/settings.json names the note's folder in permissions.additionalDirectories (task new / baton doctor migrate
# write it) and the note is <that folder>/<id>.md. A folder inside the vault note's own folder works too.

hook_note_at() { # folder -> its note at that level (fails when none)
    local d=$1 id=${1##*/} nd
    if [[ -f $d/.claude/settings.json ]]; then # the vault first: it wins when both layouts exist
        nd=$(jq -r '.permissions.additionalDirectories[0] // empty' "$d/.claude/settings.json" 2>/dev/null) || nd=""
        [[ -n $nd && ${nd##*/} == "$id" && -f $nd/$id.md ]] && { echo "$nd/$id.md"; return 0; }
    fi
    case ${d%/*} in */tasks | */epics) [[ -f $d/$id.md ]] && { echo "$d/$id.md"; return 0; } ;; esac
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

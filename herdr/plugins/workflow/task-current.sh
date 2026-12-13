#!/bin/bash
# Helps the which-key with baton (task list/config spaces):
#   task-current.sh              id of the focused pane's task: by folder, by the tab name (tab layout: one tab
#                                per task, plus "<label> · bg"), by the workspace name (one workspace per task),
#                                or by a ticket at the start of the tab name
#   task-current.sh repos [id]   repositories available for `baton add-repo` (the task's space: work or personal)
#   task-current.sh epic         epic of the focused pane (task's epic, or the epic folder / workspace)
# The folder comes from WK_CWD (or the current directory), the tab from WK_TAB_LABEL or WK_CTX.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
dir=${WK_CWD:-$PWD}
tab=${WK_TAB_LABEL:-$(jq -r '.tab_label // empty' <<<"${WK_CTX:-{\}}" 2>/dev/null)}
ws=${WK_WORKSPACE_LABEL:-$(jq -r '.workspace_label // empty' <<<"${WK_CTX:-{\}}" 2>/dev/null)}
ws=$(sed -E "s/ · ((build|check|ship|plan|dev|review|test|docs|pr)( r[0-9]+)?|stage not set|paused)$//" <<<"$ws") # an old task workspace label may show its stage
wsid=$(jq -r '.workspace // empty' <<<"${WK_CTX:-{\}}" 2>/dev/null)

current() {
    baton list --json | jq -r --arg d "$dir/" --arg t "$tab" --arg w "$ws" \
        '[.[] | .dir as $p | (.ticket // "" | sub(".*#"; "")) as $k
          | select(($d | startswith($p + "/")) or (.label == $t) or (.label + " · bg" == $t) or (.label == $w) or (.wslabel == $w)
                   or ($k != "" and ($t | startswith($k + " "))))
         ][0].id // empty'
}

case ${1:-} in
repos)
    id=${2:-$(current)}
    space=""
    [[ -n $id ]] && space=$(baton list --all --json | jq -r --arg i "$id" '.[] | select(.id == $i) | .space')
    # the space's clones folder (config.toml's [[spaces]] repos); without the task's space, the first (work) one
    root=$(baton config spaces --json | jq -r --arg s "$space" '(map(select(.name == $s)) + .)[0].repos // empty')
    [[ -n $root ]] || { echo "no repos folder in baton's spaces (baton config spaces)" >&2; exit 1; }
    for m in "$root"/*/; do [[ -d $m/.git ]] && basename "$m"; done
    ;;
epic)
    id=$(current)
    if [[ -n $id ]]; then
        baton list --json | jq -r --arg i "$id" '.[] | select(.id == $i) | .epic'
    else
        g="" # an epic's control workspace is "controller" in the epic's group (the short name)
        [[ $ws == controller && -n $wsid ]] && g=$(herdr workspace get "$wsid" 2>/dev/null | jq -r '.result.workspace.group // empty')
        e=$(baton epic list --json | jq -r --arg w "$ws" --arg g "$g" '[.[] | select(.label == $w or ($g != "" and (.short == $g or .label == $g)))][0].id // empty')
        [[ -n $e ]] || { echo "the focused pane is not in an epic workspace (baton epic list)" >&2; exit 1; }
        echo "$e"
    fi
    ;;
*)
    id=$(current)
    [[ -n $id ]] || { echo "the focused pane is not in a task (baton list)" >&2; exit 1; }
    echo "$id"
    ;;
esac

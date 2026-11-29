#!/bin/bash
# Helps the which-key with bin/task:
#   task-current.sh          id of the focused pane's task (its folder, workspace name or ticket in the name)
#   task-current.sh repos    repositories available for `task add-repo`
# The folder comes from WK_CWD (or the current directory) and the workspace from WK_WORKSPACE_LABEL or WK_CTX.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
if [[ ${1:-} == repos ]]; then
    . "$HOME/.config/task/config.sh"
    for m in "$TASK_REPOS_DIR"/*/; do [[ -d $m/.git ]] && basename "$m"; done
    exit 0
fi
dir=${WK_CWD:-$PWD}
ws=${WK_WORKSPACE_LABEL:-$(jq -r '.workspace_label // empty' <<<"${WK_CTX:-{\}}" 2>/dev/null)}
id=$(task list --json | jq -r --arg d "$dir/" --arg w "$ws" \
    '[.[] | .dir as $t | (.ticket // "") as $k
      | select(($d | startswith($t + "/")) or (.label == $w) or ($k != "" and ($w | startswith($k + " "))))
     ][0].id // empty')
[[ -n $id ]] || { echo "the focused pane is not in a task (task list)" >&2; exit 1; }
echo "$id"

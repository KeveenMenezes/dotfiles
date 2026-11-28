#!/bin/bash
# Ajuda o which-key com o bin/task:
#   task-atual.sh          id da tarefa da pane focada (pasta dela, nome do workspace ou ticket no nome)
#   task-atual.sh repos    repositórios disponíveis para `task add-repo`
# A pasta vem de WK_CWD (ou do diretório atual) e o workspace de WK_WORKSPACE_LABEL ou WK_CTX.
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
[[ -n $id ]] || { echo "a pane focada não está numa tarefa (task list)" >&2; exit 1; }
echo "$id"

#!/bin/bash
# Abre o popup do which-key (ação keveen.workflow.whichkey, ligada ao ctrl+a). Em bash para abrir
# rápido: o contexto da pane focada vai para o popup em WK_CTX; $1 opcional abre já num grupo.
# Se o popup anterior ainda está fechando (ctrl+a logo depois de esc), o herdr responde ui_busy:
# tenta de novo por até ~0,4 s em vez de ignorar a tecla. WK_TREE é a árvore de teste (tests/e2e.sh).
herdr="${HERDR_BIN_PATH:-/opt/homebrew/bin/herdr}"
args=(plugin pane open --plugin keveen.workflow --entrypoint whichkey --focus
      --env "WK_CTX=${HERDR_PLUGIN_CONTEXT_JSON:-}")
[[ -n ${1:-} ]] && args+=(--env "WK_START=$1")
[[ -n ${WK_TREE:-} ]] && args+=(--env "WK_TREE=$WK_TREE")
for _ in {1..40}; do
    err=$("$herdr" "${args[@]}" 2>&1 >/dev/null) && exit 0
    [[ $err == *ui_busy* ]] || { echo "$err" >&2; exit 1; }
    sleep 0.01
done
exit 1

#!/bin/bash
# wiipo-pulse em modal: o painel roda numa sessão dtach que sobrevive ao popup. A primeira abertura cria
# a sessão; as seguintes só anexam. ctrl+q esconde (desanexa: o popup fecha e o pulse segue fazendo o
# keepalive do túnel SSM e o auto-reabrir); q dentro do pulse encerra de verdade.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# PULSE_DIR / PULSE_CMD só existem para os testes (tests/e2e.sh usa um pulse falso)
dir="${PULSE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/herdr-pulse}"
mkdir -p "$dir" && chmod 700 "$dir"
# -A anexa ou cria · -e ^q tecla de esconder · -r winch redesenha ao anexar · -z ctrl+z vai para o pulse
exec dtach -A "$dir/dtach.sock" -e '^q' -r winch -z ${PULSE_CMD:-wiipo-pulse}

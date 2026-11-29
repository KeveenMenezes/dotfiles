#!/bin/bash
# Ponta a ponta do which-key contra uma sessão do herdr isolada ("lab"), sem tocar na sessão principal.
#
#   herdr/plugins/workflow/tests/e2e.sh [c_caso…]   (de dentro de uma pane do herdr; sem args = todos)
#
# Popups só aparecem com um cliente conectado, então o cliente do lab roda numa tab descartável da
# sessão atual (sem foco); a tela é lida com `herdr pane read` e as teclas vão por `pane send-keys`.
# A árvore é tests/fixtures/tree.toml (só ações inofensivas; tarefas e pulse são falsos). Tudo que o
# teste cria — sessão lab, tab, sessão dtach do pulse falso, arquivos — é removido no fim, mesmo em erro.
set -uo pipefail
SO="${*:-}"  # nomes de casos (c_split c_busca…) para rodar só eles; vazio = todos
W=$(cd "$(dirname "$0")/.." && pwd)
H=/opt/homebrew/bin/herdr
LAB_SOCK="$HOME/.config/herdr/sessions/lab/herdr.sock"

[ "${HERDR_ENV:-}" = 1 ] || { echo "rode dentro de uma pane do herdr"; exit 2; }
if "$H" session list --json | jq -e '.sessions[] | select(.name == "lab")' >/dev/null; then
    echo "já existe uma sessão 'lab' do herdr; apague antes (herdr session delete lab)"; exit 2
fi
[ "$LAB_SOCK" != "${HERDR_SOCKET_PATH:-}" ] || { echo "socket do lab = socket atual; abortando"; exit 2; }

TMP=$(mktemp -d)
LOG="/tmp/whichkey-e2e-$USER.log"
PULSE_DIR="$TMP/pulse"
: >"$LOG"
HOST_TAB="" HOST="" WS=""
PASS=0 FAIL=0

lab() { "$H" --session lab "$@"; }

limpar() {
    [ -n "$HOST_TAB" ] && "$H" tab close "$HOST_TAB" >/dev/null 2>&1
    "$H" session stop lab --json >/dev/null 2>&1
    "$H" session delete lab --json >/dev/null 2>&1
    pkill -f "dtach -A $PULSE_DIR/dtach.sock" 2>/dev/null
    pkill -f "$W/tests/fixtures/fake-pulse" 2>/dev/null
    rm -rf "$TMP" "$LOG"
    local sobrou=""
    "$H" session list --json | jq -e '.sessions[] | select(.name == "lab")' >/dev/null && sobrou+=" sessão-lab"
    [ -n "$HOST_TAB" ] && "$H" tab get "$HOST_TAB" >/dev/null 2>&1 && sobrou+=" tab-$HOST_TAB"
    [ -n "$sobrou" ] && echo "ATENÇÃO: sobrou:$sobrou"
    echo "── $PASS ok, $FAIL falharam"
    [ "$FAIL" -eq 0 ] && [ -z "$sobrou" ]
}
trap 'limpar; exit $?' EXIT

# ── sobe o lab ────────────────────────────────────────────────────────────────
env WK_TREE="$W/tests/fixtures/tree.toml" WK_E2E_LOG="$LOG" WK_E2E_PULSE_DIR="$PULSE_DIR" \
    "$H" --session lab server >/dev/null 2>&1 &
for _ in $(seq 50); do [ -S "$LAB_SOCK" ] && lab workspace list >/dev/null 2>&1 && break; sleep 0.1; done
WS=$(lab workspace create --label e2e --cwd "$TMP" --no-focus | jq -r .result.workspace.workspace_id)
WS2=$(lab workspace create --label e2e-dois --cwd "$TMP" --no-focus | jq -r .result.workspace.workspace_id)
TAB2=$(lab tab create --workspace "$WS" --label tab-dois --cwd "$TMP" --no-focus | jq -r .result.tab.tab_id)
TAB1=$(lab tab list --workspace "$WS" | jq -r '.result.tabs[0].tab_id')
R=$("$H" tab create --workspace "$HERDR_WORKSPACE_ID" --label e2e-whichkey --no-focus)
HOST_TAB=$(jq -r .result.tab.tab_id <<<"$R")
HOST=$(jq -r .result.root_pane.pane_id <<<"$R")
"$H" pane run "$HOST" "env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID -u HERDR_SOCKET_PATH $H --session lab" >/dev/null
lab workspace focus "$WS" >/dev/null

# ── utilitários ───────────────────────────────────────────────────────────────
tela() { "$H" pane read "$HOST" --source visible 2>/dev/null; }
espera() {
    "$H" pane wait-output "$HOST" --match "$1" --source visible --timeout "${2:-4000}" >/dev/null 2>&1 && return 0
    echo "        (não apareceu: $1)"; return 1
}
sumiu() { # texto: espera sair da tela (4 s)
    for _ in $(seq 40); do tela | grep -qF -- "$1" || return 0; sleep 0.1; done
    echo "        (não saiu da tela: $1)"; return 1
}
tecla() { "$H" pane send-keys "$HOST" "$@" >/dev/null; }
texto() { "$H" pane send-text "$HOST" "$1" >/dev/null; }
menu() { tecla ctrl+a && espera "/ busca"; }
fecha_menu() { tecla escape; sumiu "┌herdr"; }
npanes() { lab pane list --workspace "$WS" | jq '.result.panes | length'; }
focada() { lab pane list --workspace "$WS" | jq -r '.result.panes[] | select(.focused) | .pane_id'; }
ate() { # comando… : repete até dar certo (2 s)
    for _ in $(seq 20); do "$@" && return 0; sleep 0.1; done
    echo "        (condição não atingida: $*)"; return 1
}
igual() { [ "$($1)" = "$2" ]; }
caso() {
    local nome=$1; shift
    if [ -n "$SO" ] && ! grep -qw -- "$1" <<<"$SO"; then return; fi
    if "$@"; then echo "ok      $nome"; PASS=$((PASS + 1)); else
        echo "FALHOU  $nome"; FAIL=$((FAIL + 1))
        tela | grep -v '^[│ ]*$' | sed 's/^/        │ /' | head -40
        lab plugin log list --plugin keveen.workflow --limit 3 2>/dev/null |
            jq -r --argjson agora "$(python3 -c 'import time;print(int(time.time()*1000))')" \
                '.result.logs[] | "        log: há \(($agora - .started_unix_ms))ms \(.command | join(" ")) → \(.status) \(.stderr[0:200])"'
        echo "        popups: $(lab api snapshot 2>/dev/null | jq -c '[.. | objects | select(has("placement")) | {placement, entrypoint: (.entrypoint // .plugin_entrypoint // null)}]' 2>/dev/null | head -c 300)"
        tecla escape; tecla escape; sleep 0.3
    fi
}

# ── casos ─────────────────────────────────────────────────────────────────────
c_abre() { espera "e2e" 6000 && menu && tela | grep -q "+panes" && fecha_menu; }
c_navega() { menu && texto p && espera "› p panes" && tecla backspace && sumiu "› p panes" && fecha_menu; }
c_nao_mapeada() { menu && texto z && espera "z não está mapeada" && fecha_menu; }
c_split() {
    local n0; n0=$(npanes)
    menu && texto pv && ate igual npanes $((n0 + 1)) && sumiu "┌herdr"
}
c_prompt() {
    menu && texto pr && espera "Novo nome" && texto "renomeada" && tecla enter && sumiu "┌herdr" &&
        ate eval '[ "$(lab pane get "$(focada)" | jq -r .result.pane.label)" = renomeada ]'
}
c_confirm_cancela() {
    local n0; n0=$(npanes)
    menu && texto px && espera "s confirma" && texto n && espera "cancelado" && fecha_menu && [ "$(npanes)" = "$n0" ]
}
c_confirm_ignora_adiantada() { # "s" digitado junto não confirma
    local n0; n0=$(npanes)
    menu && texto pxs && espera "s confirma" && sleep 0.3 && [ "$(npanes)" = "$n0" ] && tecla escape && fecha_menu
}
c_sticky_foco() {
    local antes; antes=$(focada)
    menu && texto pf && espera "foco" && texto h && espera "✓ esquerda" && [ "$(focada)" != "$antes" ] &&
        tela | grep -q "/ busca\|esc fecha" && fecha_menu
}
c_busca() {
    local n0; n0=$(npanes)
    menu && texto / && espera "buscar comando" && texto "split" && espera "split à direita" &&
        tecla enter && ate igual npanes $((n0 + 1)) && sumiu "┌herdr"
}
c_popup_apos_menu() { menu && texto oe && espera "POPUP-OK" && sumiu "POPUP-OK"; }
c_injecao_sh() {
    rm -f "$TMP/PWN"
    menu && texto Ts && espera "Texto:" && texto "a/b 1; touch $TMP/PWN; \$(touch $TMP/PWN)" && tecla enter &&
        sumiu "┌herdr" && ate grep -qF "ARGS [sh] [a/b] [1;] [touch]" "$LOG" && [ ! -e "$TMP/PWN" ]
}
c_pattern_barra() {
    rm -f "$TMP/PWN"
    menu && texto Ti && espera "Issue" && texto "x; touch $TMP/PWN" && tecla enter && espera "formato inválido" &&
        fecha_menu && [ ! -e "$TMP/PWN" ]
}
c_tool_com_input() {
    menu && texto Ti && espera "Issue" && texto "org/repo 12" && tecla enter &&
        ate grep -qF "ARGS [new-from-issue] [org/repo] [12]" "$LOG" && sumiu "┌herdr"
}
c_pulse_modal() {
    menu && texto op || return 1
    espera "PULSE-VIVO" 5000 || { tela | grep -q SEM-PULSE-DIR && echo "        (env do popup não chegou)"; return 1; }
    tecla ctrl+q && sumiu "PULSE-VIVO" || return 1
    local t1; t1=$(grep -c TICK "$LOG"); sleep 1.2
    [ "$(grep -c TICK "$LOG")" -gt "$t1" ] || { echo "        (pulse parou ao esconder)"; return 1; }
    menu && texto op && espera "PULSE-VIVO" 5000 && texto q && ate grep -q PULSE-SAIU "$LOG" && sumiu "PULSE-VIVO" &&
        ate eval '! pgrep -f "dtach -A $PULSE_DIR/dtach.sock" >/dev/null'
}

caso "abre o painel"                       c_abre
caso "entra no grupo e volta com ⌫"        c_navega
caso "tecla não mapeada avisa"             c_nao_mapeada
caso "split pela API"                      c_split
caso "prompt renomeia a pane"              c_prompt
caso "confirm: n cancela"                  c_confirm_cancela
caso "confirm: s adiantado não confirma"   c_confirm_ignora_adiantada
caso "sticky: foco fica aberto"            c_sticky_foco
caso "/ busca e executa"                   c_busca
caso "popup abre depois do menu (ui_busy)" c_popup_apos_menu
caso "input não vira código (sh)"          c_injecao_sh
caso "pattern barra input inválido"        c_pattern_barra
caso "tool recebe input por env"           c_tool_com_input
caso "pulse: ctrl+q esconde e segue vivo"  c_pulse_modal

# ── popup e troca de foco ─────────────────────────────────────────────────────
foco_ws() { lab workspace list | jq -r '.result.workspaces[] | select(.focused) | .workspace_id'; }
volta() { lab workspace focus "$WS" >/dev/null; lab tab focus "$TAB1" >/dev/null; sleep 0.3; }
menu_abre_e_fecha() { menu && fecha_menu; }
c_w_j_reabre() {
    volta
    menu && texto wj && ate igual foco_ws "$WS2" && espera "› w workspaces" && fecha_menu && menu_abre_e_fecha
}
# com ui.popup_follows_focus (build local do herdr) o popup acompanha a tab em foco em vez de ficar
# escondido na tab onde abriu, travando o ctrl+a
c_segue_workspace() {
    volta
    menu && texto ol && espera "POPUP-LONGO" && lab workspace focus "$WS2" >/dev/null && sleep 0.5 &&
        espera "POPUP-LONGO" && tecla ctrl+c && sumiu "POPUP-LONGO" && menu_abre_e_fecha
}
c_segue_tab() {
    volta
    menu && texto ol && espera "POPUP-LONGO" && lab tab focus "$TAB2" >/dev/null && sleep 0.5 &&
        espera "POPUP-LONGO" && tecla ctrl+c && sumiu "POPUP-LONGO" && menu_abre_e_fecha
}
c_segue_pulse() {
    volta
    menu && texto op && espera "PULSE-VIVO" 5000 && lab workspace focus "$WS2" >/dev/null && sleep 0.5 &&
        espera "PULSE-VIVO" && texto q && ate grep -q PULSE-SAIU "$LOG" && sumiu "PULSE-VIVO"
}

caso "w j troca e reabre o menu lá"        c_w_j_reabre
caso "popup segue a troca de workspace"   c_segue_workspace
caso "popup segue a troca de tab"         c_segue_tab
caso "pulse segue o foco e segue vivo"    c_segue_pulse

#!/bin/bash
# End-to-end test of the which-key against an isolated herdr session ("lab"), without touching the main session.
#
#   herdr/plugins/workflow/tests/e2e.sh [c_case…]   (from inside a herdr pane; no args = all)
#
# Popups only show with a client attached, so the lab client runs in a throwaway tab of the
# current session (unfocused); the screen is read with `herdr pane read` and keys go through `pane send-keys`.
# The tree is tests/fixtures/tree.toml (harmless actions only; tasks and pulse are fakes). Everything the
# test creates — lab session, tab, the fake pulse's dtach session, files — is removed at the end, even on error.
set -uo pipefail
SO="${*:-}"  # case names (c_split c_busca…) to run only those; empty = all
W=$(cd "$(dirname "$0")/.." && pwd)
H=/opt/homebrew/bin/herdr
LAB_SOCK="$HOME/.config/herdr/sessions/lab/herdr.sock"

[ "${HERDR_ENV:-}" = 1 ] || { echo "run it inside a herdr pane"; exit 2; }
if "$H" session list --json | jq -e '.sessions[] | select(.name == "lab")' >/dev/null; then
    echo "a herdr 'lab' session already exists; delete it first (herdr session delete lab)"; exit 2
fi
[ "$LAB_SOCK" != "${HERDR_SOCKET_PATH:-}" ] || { echo "lab socket = current socket; aborting"; exit 2; }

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
    "$H" session list --json | jq -e '.sessions[] | select(.name == "lab")' >/dev/null && sobrou+=" lab-session"
    [ -n "$HOST_TAB" ] && "$H" tab get "$HOST_TAB" >/dev/null 2>&1 && sobrou+=" tab-$HOST_TAB"
    [ -n "$sobrou" ] && echo "WARNING: left over:$sobrou"
    echo "── $PASS ok, $FAIL failed"
    [ "$FAIL" -eq 0 ] && [ -z "$sobrou" ]
}
trap 'limpar; exit $?' EXIT

# ── start the lab ─────────────────────────────────────────────────────────────
env WK_TREE="$W/tests/fixtures/tree.toml" WK_E2E_LOG="$LOG" WK_E2E_PULSE_DIR="$PULSE_DIR" \
    "$H" --session lab server >/dev/null 2>&1 &
for _ in $(seq 50); do [ -S "$LAB_SOCK" ] && lab workspace list >/dev/null 2>&1 && break; sleep 0.1; done
WS=$(lab workspace create --label e2e --cwd "$TMP" --no-focus | jq -r .result.workspace.workspace_id)
WS2=$(lab workspace create --label e2e-two --cwd "$TMP" --no-focus | jq -r .result.workspace.workspace_id)
TAB2=$(lab tab create --workspace "$WS" --label tab-two --cwd "$TMP" --no-focus | jq -r .result.tab.tab_id)
TAB1=$(lab tab list --workspace "$WS" | jq -r '.result.tabs[0].tab_id')
R=$("$H" tab create --workspace "$HERDR_WORKSPACE_ID" --label e2e-whichkey --no-focus)
HOST_TAB=$(jq -r .result.tab.tab_id <<<"$R")
HOST=$(jq -r .result.root_pane.pane_id <<<"$R")
"$H" pane run "$HOST" "env -u HERDR_ENV -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID -u HERDR_SOCKET_PATH $H --session lab" >/dev/null
lab workspace focus "$WS" >/dev/null

# ── helpers ───────────────────────────────────────────────────────────────────
tela() { "$H" pane read "$HOST" --source visible 2>/dev/null; }
espera() {
    "$H" pane wait-output "$HOST" --match "$1" --source visible --timeout "${2:-4000}" >/dev/null 2>&1 && return 0
    echo "        (did not show up: $1)"; return 1
}
sumiu() { # text: waits for it to leave the screen (4 s)
    for _ in $(seq 40); do tela | grep -qF -- "$1" || return 0; sleep 0.1; done
    echo "        (did not leave the screen: $1)"; return 1
}
tecla() { "$H" pane send-keys "$HOST" "$@" >/dev/null; }
texto() { "$H" pane send-text "$HOST" "$1" >/dev/null; }
menu() { tecla ctrl+a && espera "/ search"; }
fecha_menu() { tecla escape; sumiu "┌herdr"; }
npanes() { lab pane list --workspace "$WS" | jq '.result.panes | length'; }
focada() { lab pane list --workspace "$WS" | jq -r '.result.panes[] | select(.focused) | .pane_id'; }
ate() { # command… : retries until it succeeds (2 s)
    for _ in $(seq 20); do "$@" && return 0; sleep 0.1; done
    echo "        (condition not met: $*)"; return 1
}
igual() { [ "$($1)" = "$2" ]; }
caso() {
    local nome=$1; shift
    if [ -n "$SO" ] && ! grep -qw -- "$1" <<<"$SO"; then return; fi
    if "$@"; then echo "ok      $nome"; PASS=$((PASS + 1)); else
        echo "FAILED  $nome"; FAIL=$((FAIL + 1))
        tela | grep -v '^[│ ]*$' | sed 's/^/        │ /' | head -40
        lab plugin log list --plugin keveen.workflow --limit 3 2>/dev/null |
            jq -r --argjson agora "$(python3 -c 'import time;print(int(time.time()*1000))')" \
                '.result.logs[] | "        log: \(($agora - .started_unix_ms))ms ago \(.command | join(" ")) → \(.status) \(.stderr[0:200])"'
        echo "        popups: $(lab api snapshot 2>/dev/null | jq -c '[.. | objects | select(has("placement")) | {placement, entrypoint: (.entrypoint // .plugin_entrypoint // null)}]' 2>/dev/null | head -c 300)"
        tecla escape; tecla escape; sleep 0.3
    fi
}

# ── cases ─────────────────────────────────────────────────────────────────────
c_abre() { espera "e2e" 6000 && menu && tela | grep -q "+panes" && fecha_menu; }
c_navega() { menu && texto p && espera "› p panes" && tecla backspace && sumiu "› p panes" && fecha_menu; }
c_nao_mapeada() { menu && texto z && espera "z is not mapped" && fecha_menu; }
c_split() {
    local n0; n0=$(npanes)
    menu && texto pv && ate igual npanes $((n0 + 1)) && sumiu "┌herdr"
}
c_prompt() {
    menu && texto pr && espera "New name" && texto "renamed" && tecla enter && sumiu "┌herdr" &&
        ate eval '[ "$(lab pane get "$(focada)" | jq -r .result.pane.label)" = renamed ]'
}
c_confirm_cancela() {
    local n0; n0=$(npanes)
    menu && texto px && espera "s confirm" && texto n && espera "cancelled" && fecha_menu && [ "$(npanes)" = "$n0" ]
}
c_confirm_ignora_adiantada() { # an "s" typed ahead does not confirm
    local n0; n0=$(npanes)
    menu && texto pxs && espera "s confirm" && sleep 0.3 && [ "$(npanes)" = "$n0" ] && tecla escape && fecha_menu
}
c_sticky_foco() {
    local antes; antes=$(focada)
    menu && texto pf && espera "focus" && texto h && espera "✓ left" && [ "$(focada)" != "$antes" ] &&
        tela | grep -q "/ search\|esc close" && fecha_menu
}
c_busca() {
    local n0; n0=$(npanes)
    menu && texto / && espera "search commands" && texto "split" && espera "split right" &&
        tecla enter && ate igual npanes $((n0 + 1)) && sumiu "┌herdr"
}
c_popup_apos_menu() { menu && texto oe && espera "POPUP-OK" && sumiu "POPUP-OK"; }
c_injecao_sh() {
    rm -f "$TMP/PWN"
    menu && texto Ts && espera "Text:" && texto "a/b 1; touch $TMP/PWN; \$(touch $TMP/PWN)" && tecla enter &&
        sumiu "┌herdr" && ate grep -qF "ARGS [sh] [a/b] [1;] [touch]" "$LOG" && [ ! -e "$TMP/PWN" ]
}
c_pattern_barra() {
    rm -f "$TMP/PWN"
    menu && texto Ti && espera "Issue" && texto "x; touch $TMP/PWN" && tecla enter && espera "invalid format" &&
        fecha_menu && [ ! -e "$TMP/PWN" ]
}
c_tool_com_input() {
    menu && texto Ti && espera "Issue" && texto "org/repo 12" && tecla enter &&
        ate grep -qF "ARGS [new-from-issue] [org/repo] [12]" "$LOG" && sumiu "┌herdr"
}
c_pulse_modal() {
    menu && texto op || return 1
    espera "PULSE-ALIVE" 5000 || { tela | grep -q NO-PULSE-DIR && echo "        (the popup env did not arrive)"; return 1; }
    tecla ctrl+q && sumiu "PULSE-ALIVE" || return 1
    local t1; t1=$(grep -c TICK "$LOG"); sleep 1.2
    [ "$(grep -c TICK "$LOG")" -gt "$t1" ] || { echo "        (pulse stopped when hidden)"; return 1; }
    menu && texto op && espera "PULSE-ALIVE" 5000 && texto q && ate grep -q PULSE-EXITED "$LOG" && sumiu "PULSE-ALIVE" &&
        ate eval '! pgrep -f "dtach -A $PULSE_DIR/dtach.sock" >/dev/null'
}

caso "opens the panel"                     c_abre
caso "enters a group and goes back with ⌫" c_navega
caso "unmapped key warns"                  c_nao_mapeada
caso "split through the API"              c_split
caso "prompt renames the pane"             c_prompt
caso "confirm: n cancels"                  c_confirm_cancela
caso "confirm: typed-ahead s does not confirm" c_confirm_ignora_adiantada
caso "sticky: focus stays open"            c_sticky_foco
caso "/ searches and runs"                  c_busca
caso "popup opens after the menu (ui_busy)" c_popup_apos_menu
caso "input does not become code (sh)"    c_injecao_sh
caso "pattern blocks invalid input"        c_pattern_barra
caso "tool receives input through env"   c_tool_com_input
caso "pulse: ctrl+q hides, keeps running" c_pulse_modal

# ── popup and focus changes ───────────────────────────────────────────────────
foco_ws() { lab workspace list | jq -r '.result.workspaces[] | select(.focused) | .workspace_id'; }
volta() { lab workspace focus "$WS" >/dev/null; lab tab focus "$TAB1" >/dev/null; sleep 0.3; }
menu_abre_e_fecha() { menu && fecha_menu; }
c_w_j_reabre() {
    volta
    menu && texto wj && ate igual foco_ws "$WS2" && espera "› w workspaces" && fecha_menu && menu_abre_e_fecha
}
# with ui.popup_follows_focus (local herdr build) the popup follows the focused tab instead of staying
# hidden in the tab where it opened, blocking ctrl+a
c_segue_workspace() {
    volta
    menu && texto ol && espera "POPUP-LONG" && lab workspace focus "$WS2" >/dev/null && sleep 0.5 &&
        espera "POPUP-LONG" && tecla ctrl+c && sumiu "POPUP-LONG" && menu_abre_e_fecha
}
c_segue_tab() {
    volta
    menu && texto ol && espera "POPUP-LONG" && lab tab focus "$TAB2" >/dev/null && sleep 0.5 &&
        espera "POPUP-LONG" && tecla ctrl+c && sumiu "POPUP-LONG" && menu_abre_e_fecha
}
c_segue_pulse() {
    volta
    menu && texto op && espera "PULSE-ALIVE" 5000 && lab workspace focus "$WS2" >/dev/null && sleep 0.5 &&
        espera "PULSE-ALIVE" && texto q && ate grep -q PULSE-EXITED "$LOG" && sumiu "PULSE-ALIVE"
}

caso "w j switches and reopens the menu there" c_w_j_reabre
caso "popup follows a workspace switch"   c_segue_workspace
caso "popup follows a tab switch"         c_segue_tab
caso "pulse follows focus, keeps running"  c_segue_pulse

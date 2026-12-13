#!/usr/bin/env bash
# Apps the user asked to run, one herdr pane each, in a "run" tab. The app runs inside its pane (a real terminal: the
# user scrolls, presses ctrl+c, restarts) and outlives the agent. Bash 3.2 compatible.
# Usage:
#   run-pool.sh up <label> <cwd> <command…>   start (or restart in its own pane) one app; prints "pane <id> tab <id>"
#   run-pool.sh wait <label> <regex> [secs]   wait for the app's ready line (default 90 s); on failure, its tail
#   run-pool.sh focus                         show the run tab to the user
#   run-pool.sh status                        one line per app: label, state, pane
#   run-pool.sh read <label> [lines]          the last lines of the app's pane (default 40), never the scrollback
#   run-pool.sh restart <label>               ctrl+c, then the same command again in the same pane
#   run-pool.sh stop <label> | --all          ctrl+c and close the pane (--all: every app and the tab)
# Where: inside a task folder whose task is on screen, the task's workspace (`baton run-tab`: "run", or "<task> · run"
# in the tab layout); elsewhere the caller's workspace, tab "run". Outside herdr: exit 3 (use plain Bash instead).
# Layout: each new app splits the largest pane of the tab (to the right when it is wider than twice its height, else
# down): 2 columns, then a 2×2 grid; at most RUN_MAX (6) apps. Pane labels: "<label>", "<label> · ready",
# "<label> · exited <code>". Commands live in state files under ${XDG_STATE_HOME:-~/.local/state}/run-panes/<tab>/.
set -u
here=$(cd "$(dirname "$0")" && pwd)
max=${RUN_MAX:-6}
state_root=${XDG_STATE_HOME:-$HOME/.local/state}/run-panes

[ "${HERDR_ENV:-}" = 1 ] && [ -n "${HERDR_PANE_ID:-}" ] || { echo "not inside herdr: run the app with Bash instead" >&2; exit 3; }
command -v jq >/dev/null || { echo "run-panes needs jq" >&2; exit 2; }

# where: sets ws and tab_label
where() {
  local out
  if command -v baton >/dev/null 2>&1 && out=$(baton run-tab 2>/dev/null) && [ -n "$out" ]; then
    ws=${out%%$'\t'*} tab_label=${out#*$'\t'}
  else
    ws=${HERDR_WORKSPACE_ID:-$(herdr pane get "$HERDR_PANE_ID" | jq -r '.result.pane.workspace_id // empty')}
    tab_label=run
  fi
  [ -n "$ws" ] || { echo "no herdr workspace for this pane" >&2; exit 2; }
}

find_tab() { herdr tab list --workspace "$ws" | jq -r --arg l "$tab_label" '.result.tabs[] | select(.label == $l) | .tab_id' | head -n 1; }

# tab_panes: "pane-id<TAB>label<TAB>width<TAB>height" for every pane of the run tab
tab_panes() {
  local any
  any=$(herdr pane list --workspace "$ws" | jq -r --arg t "$tab" '.result.panes[] | select(.tab_id == $t) | .pane_id' | head -n 1)
  [ -n "$any" ] || return 0
  herdr pane layout --pane "$any" | jq -r --argjson names "$(herdr pane list --workspace "$ws" | jq '[.result.panes[] | {key: .pane_id, value: (.label // "")}] | from_entries')" \
    '.result.layout.panes[] | [.pane_id, ($names[.pane_id] // ""), .rect.width, .rect.height] | @tsv'
}

base() { printf '%s' "${1%% · *}"; } # pane label -> app label
pane_of() { tab_panes | awk -F'\t' -v l="$1" '{ b = $2; sub(/ · .*/, "", b) } b == l { print $1; exit }'; }

need_tab() { # finds the run tab, or prints nothing
  where
  tab=$(find_tab)
}

running() { # pane -> 0 while an app runs in it (run-app.sh in its foreground)
  herdr pane process-info --pane "$1" | jq -e '
    [.result.process_info.foreground_processes[]? | (.cmdline // ((.argv // []) | join(" ")))] | any(test("run-app\\.sh"))' >/dev/null 2>&1
}
shell_only() { ! running "$1" && herdr pane process-info --pane "$1" | jq -e '
    [.result.process_info.foreground_processes[]? | ((.argv0 // .name // "") | split("/") | last | ltrimstr("-"))] |
    all(. as $n | ["nu", "zsh", "bash", "sh", "fish", "login", "dash"] | index($n))' >/dev/null 2>&1; }

interrupt() { # pane: ctrl+c until the app is gone (up to ~10 s, a second ctrl+c after 5 s)
  local p=$1 i=0
  running "$p" || return 0
  herdr pane send-keys "$p" ctrl+c >/dev/null 2>&1
  while [ $i -lt 50 ]; do
    sleep 0.2
    i=$((i + 1))
    running "$p" || { sleep 0.2; return 0; }
    [ $i -eq 25 ] && herdr pane send-keys "$p" ctrl+c >/dev/null 2>&1
  done
  return 1
}

start_in() { # pane state-file
  herdr pane rename "$1" "$label" >/dev/null 2>&1
  herdr pane run "$1" "bash '$here/run-app.sh' '$2'" >/dev/null
}

cmd_up() {
  label=${1:?label} cwd=${2:?cwd}
  shift 2
  [ $# -gt 0 ] || { echo "usage: run-pool.sh up <label> <cwd> <command…>" >&2; exit 2; }
  case $label in *" · "* | *"'"* | "") echo "label: no ' · ' and no quotes" >&2; exit 2 ;; esac
  cwd=$(cd "$cwd" 2>/dev/null && pwd) || { echo "no folder: $2" >&2; exit 2; }
  local cmd="$*" p rows n target dir st
  need_tab
  if [ -z "$tab" ]; then
    read -r tab p < <(herdr tab create --workspace "$ws" --cwd "$cwd" --label "$tab_label" --no-focus | jq -r '.result | "\(.tab.tab_id) \(.root_pane.pane_id)"')
    [ -n "$tab" ] && [ "$tab" != null ] || { echo "herdr did not create the run tab" >&2; exit 1; }
  else
    p=$(pane_of "$label")
    if [ -n "$p" ]; then
      interrupt "$p" || { echo "$label (pane $p) did not stop on ctrl+c; stop it by hand" >&2; exit 1; }
    else
      rows=$(tab_panes)
      # an unlabeled pane with only a shell (the tab's first pane, never used) takes the app
      p=$(awk -F'\t' '$2 == "" { print $1; exit }' <<<"$rows")
      [ -n "$p" ] && ! shell_only "$p" && p=
      if [ -z "$p" ]; then
        n=$(grep -c . <<<"$rows" || true)
        [ "$n" -lt "$max" ] || { echo "the run tab already has $max apps (RUN_MAX); stop one first" >&2; exit 1; }
        read -r target dir < <(awk -F'\t' 'NF { a = $3 * $4; if (a > best) { best = a; t = $1; d = ($3 > 2 * $4) ? "right" : "down" } } END { print t, d }' <<<"$rows")
        p=$(herdr pane split --pane "$target" --direction "$dir" --ratio 0.5 --cwd "$cwd" --no-focus | jq -r '.result.pane.pane_id // empty')
        [ -n "$p" ] || { echo "herdr did not split the run tab" >&2; exit 1; }
      fi
    fi
  fi
  dir="$state_root/$(printf '%s' "$tab" | tr -c 'A-Za-z0-9_.-' '_')"
  mkdir -p "$dir"
  st="$dir/$label.sh"
  printf 'RUN_LABEL=%q\nRUN_CWD=%q\nRUN_CMD=%q\n' "$label" "$cwd" "$cmd" >"$st"
  start_in "$p" "$st"
  echo "pane $p tab $tab"
}

app_pane() { # label -> pane id (exits when there is no such app)
  need_tab
  [ -n "$tab" ] || { echo "no run tab ($tab_label) in this workspace" >&2; exit 1; }
  p=$(pane_of "$1")
  [ -n "$p" ] || { echo "no app '$1' in the run tab" >&2; exit 1; }
}

cmd_wait() {
  local label=${1:?label} re=${2:?regex} secs=${3:-90} end lbl
  app_pane "$label"
  end=$(( $(date +%s) + secs ))
  while [ "$(date +%s)" -lt "$end" ]; do
    if herdr pane wait-output "$p" --regex "$re" --source recent --lines 200 --timeout 2000 >/dev/null 2>&1; then
      herdr pane rename "$p" "$label · ready" >/dev/null 2>&1
      echo "ready: $label ($p)"
      return 0
    fi
    lbl=$(tab_panes | awk -F'\t' -v p="$p" '$1 == p { print $2 }')
    case $lbl in *" · exited "*) echo "$label ended before it was ready ($lbl); its last lines:"; herdr pane read "$p" --source recent --lines 25; return 1 ;; esac
  done
  echo "$label: no /$re/ after ${secs}s; its last lines:"
  herdr pane read "$p" --source recent --lines 25
  return 1
}

cmd_focus() {
  need_tab
  [ -n "$tab" ] || { echo "no run tab" >&2; exit 1; }
  herdr workspace focus "$ws" >/dev/null 2>&1
  herdr tab focus "$tab" >/dev/null && echo "focused $tab"
}

cmd_status() {
  local p l w h st
  need_tab
  [ -n "$tab" ] || { echo "no run tab ($tab_label)"; return 0; }
  echo "tab $tab ($tab_label) in $ws"
  while IFS=$'\t' read -r p l _ _; do
    [ -n "$p" ] || continue
    case $l in
    *" · exited "*) st=${l#* · } ;;
    *" · ready") st=ready ;;
    "") st=empty ;;
    *) if running "$p"; then st=running; else st=stopped; fi ;;
    esac
    printf '%-24s %-12s %s\n' "$(base "$l")" "$st" "$p"
  done < <(tab_panes)
}

cmd_read() {
  app_pane "${1:?label}"
  herdr pane read "$p" --source recent --lines "${2:-40}"
}

cmd_restart() {
  local label=${1:?label} st
  app_pane "$label"
  st="$state_root/$(printf '%s' "$tab" | tr -c 'A-Za-z0-9_.-' '_')/$label.sh"
  [ -f "$st" ] || { echo "no saved command for $label (start it with up)" >&2; exit 1; }
  interrupt "$p" || { echo "$label (pane $p) did not stop on ctrl+c; stop it by hand" >&2; exit 1; }
  start_in "$p" "$st"
  echo "restarted $label ($p)"
}

cmd_stop() {
  local what=${1:?label or --all} p l rows
  need_tab
  [ -n "$tab" ] || { echo "no run tab"; return 0; }
  rows=$(tab_panes)
  while IFS=$'\t' read -r p l _ _; do
    [ -n "$p" ] || continue
    [ "$what" = --all ] || [ "$(base "$l")" = "$what" ] || continue
    interrupt "$p" || echo "$(base "$l") did not stop on ctrl+c (pane $p closed anyway)"
    rm -f "$state_root/$(printf '%s' "$tab" | tr -c 'A-Za-z0-9_.-' '_')/$(base "$l").sh"
    herdr pane close "$p" >/dev/null 2>&1 && echo "stopped ${l:-$p}"
  done <<<"$rows"
  # the last pane closing closes the tab; --all makes sure
  [ "$what" = --all ] && herdr tab close "$tab" >/dev/null 2>&1
  return 0
}

case ${1:-} in
up | wait | focus | status | read | restart | stop) c=$1; shift; "cmd_$c" "$@" ;;
*) sed -n '4,12p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac

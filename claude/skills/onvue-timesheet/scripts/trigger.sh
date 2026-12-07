#!/bin/bash
# Runs every day from launchd. On the trigger day of the month (N business days before the
# last one, see config.json) or on any later day the month is still not done, it opens a
# Claude session that runs /onvue-timesheet: in a Herdr workspace when the Herdr server is up,
# otherwise in Terminal. Pass --force to launch now (still only once a day unless --force).
set -u
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
S="$(cd "$(dirname "$0")/.." && pwd -P)"
LOG="$HOME/.local/share/onvue-timesheet/trigger.log"
mkdir -p "$(dirname "$LOG")"
log() { echo "$(date '+%F %T') $*" >>"$LOG"; }

M=$(python3 "$S/scripts/ot.py" should-run ${1:+"$@"} 2>>"$LOG") || { log "skip: $M"; exit 0; }

CFGDIR=$(python3 -c 'import json,os,sys;print(os.path.expanduser(json.load(open(sys.argv[1]))["trigger"]["claude_config_dir"]))' "$S/config.json")
GROUP=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["trigger"]["herdr_group"])' "$S/config.json")
WORK="$HOME/.local/share/onvue-timesheet/$M"
mkdir -p "$WORK"
CMD="claude --chrome \"/onvue-timesheet $M\""

osascript -e "display notification \"Lançando as horas de $M no OnVue\" with title \"OnVue\" sound name \"Glass\"" >/dev/null 2>&1

if herdr status server 2>/dev/null | grep -q 'status: running'; then
  out=$(herdr workspace create --cwd "$WORK" --label "OnVue $M" --group "$GROUP" \
        --env "CLAUDE_CONFIG_DIR=$CFGDIR" --focus 2>>"$LOG")
  pane=$(printf '%s' "$out" | python3 -c 'import json,sys;print(json.load(sys.stdin)["result"]["root_pane"]["pane_id"])' 2>>"$LOG")
  if [ -n "$pane" ] && herdr pane run "$pane" "$CMD" >>"$LOG" 2>&1; then
    log "launched $M in herdr pane $pane"; exit 0
  fi
  log "herdr launch failed, falling back to Terminal"
fi

osascript >>"$LOG" 2>&1 <<EOF
tell application "Terminal"
  activate
  do script "/bin/bash -lc 'cd $WORK && CLAUDE_CONFIG_DIR=$CFGDIR exec claude --chrome \"/onvue-timesheet $M\"'"
end tell
EOF
log "launched $M in Terminal"

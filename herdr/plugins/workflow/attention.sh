#!/usr/bin/env bash
# Focuses the agent that needs you most: first the one blocked the longest (asking for approval or
# answering a question), then the one that finished the longest ago and you have not seen yet (done).
# Replaces open_notification_target (prefix+o), which only acts on a herdr toast visible on
# screen — and here notifications go to macOS ([ui.toast] delivery = "terminal").
set -euo pipefail

herdr="${HERDR_BIN_PATH:-herdr}"
export PATH="/opt/homebrew/bin:$PATH"

target=$("$herdr" agent list | jq -r '
  [.result.agents[] | select(.focused | not) | select(.agent_status == "blocked" or .agent_status == "done")]
  | sort_by((if .agent_status == "blocked" then 0 else 1 end), .state_change_seq)
  | first | .pane_id // empty')

if [[ -n $target ]]; then
    exec "$herdr" agent focus "$target" >/dev/null
fi
"$herdr" notification show "No agent waiting" --body "none blocked, and none done and unseen" --sound none >/dev/null

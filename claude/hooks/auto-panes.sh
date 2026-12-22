#!/bin/bash
# Claude Code PostToolUse hook (Bash|Agent|Monitor): work that went to the background gets a live pane in Herdr,
# through the pool of skills/background-panes. The model takes no part: nothing is printed and the exit code is
# always 0. The turn only waits for the text match below; a detached process does the rest.
#   Bash     tool_response.backgroundOutputPath (run_in_background, or a command Claude Code moved there by itself)
#   Agent    tool_response.status = async_launched: agentId and outputFile (a link to the transcript)
#   Monitor  tool_response.taskId; its output is in the same tasks/ folder as the others. One on a WebSocket
#            (tool_input.ws) writes no output file, so there is nothing to show and no end to see: no pane
# Calls made inside a subagent carry agent_id and are left out: the subagent's own pane shows them.
# AUTO_PANES_WAIT: seconds a task must outlive to get a pane (10).
[ "${HERDR_ENV:-}" = 1 ] && [ -n "${HERDR_PANE_ID:-}" ] || exit 0

if [ "${1:-}" != --register ]; then
  input=$(cat)
  case $input in
    *'"backgroundOutputPath"'* | *'"async_launched"'* | *'"tool_name":"Monitor"'*) ;;
    *) exit 0 ;;
  esac
  # The Claude process: the first ancestor that is not a shell. Looked up here, before this process goes away.
  owner=$PPID
  while [ "${owner:-0}" -gt 1 ]; do
    read -r parent comm <<<"$(ps -o ppid=,comm= -p "$owner")"
    case ${comm##*/} in sh | -sh | bash | -bash | zsh | -zsh | dash | nu) owner=$parent ;; *) break ;; esac
  done
  (
    trap '' HUP
    printf '%s' "$input" | bash "$0" --register "$owner" &
  ) >/dev/null 2>&1
  exit 0
fi

owner=$2
command -v jq >/dev/null 2>&1 && command -v herdr >/dev/null 2>&1 || exit 0
self=$(readlink "$0" || printf '%s' "$0")
skill=$(cd "$(dirname "$self")/../skills/background-panes" && pwd) || exit 0
# shellcheck source=../skills/background-panes/bg-lib.sh
. "$skill/bg-lib.sh"

# One value per line; the label is flattened to one line.
{ read -r kind; read -r file; read -r ref; read -r cwd; read -r label; } < <(jq -r '
  select(.agent_id == null) | .tool_response as $r
  | (if .tool_name == "Bash" and $r.backgroundOutputPath then ["shell", $r.backgroundOutputPath, "-"]
     elif .tool_name == "Agent" and $r.status == "async_launched" then ["agent", $r.outputFile, $r.agentId]
     elif .tool_name == "Monitor" and $r.taskId and .tool_input.ws == null then
       ["shell", "/" + (.transcript_path | split("/")[-2]) + "/" + .session_id + "/tasks/" + $r.taskId + ".output", "-"]
     else empty end)
    + [.cwd, (.tool_input.description // .tool_input.command // "task" | gsub("\\s+"; " ") | .[0:60])]
  | .[]' 2>/dev/null)
[ -n "${file:-}" ] || exit 0
case $file in /*/*/tasks/*) ;; *) exit 0 ;; esac
[ -d "$(dirname "$file")" ] || file="${CLAUDE_CODE_TMPDIR:-/private/tmp}/claude-$(id -u)$file"

sleep "${AUTO_PANES_WAIT:-10}"
[ -d "$(dirname "$file")" ] || exit 0   # the file itself may come later: a Monitor creates it with its first line
dir="$(dirname "$(dirname "$file")")/bg-panes"   # beside tasks/, one per session
[ "$kind" = agent ] && file=$(readlink "$file" || printf '%s' "$file")
task_state "$file" "$kind"
is_active || exit 0

cd "$cwd" 2>/dev/null || exit 0

# Splitting a tab undoes its zoom: with a pane zoomed, wait until the user leaves it.
while bash "$skill/bg-pool.sh" zoomed; do
  sleep "${AUTO_PANES_ZOOM_WAIT:-5}"
  task_state "$file" "$kind"
  is_active && kill -0 "$owner" 2>/dev/null || exit 0
done

mkdir -p "$dir" && printf '%s\n' "$owner" >"$dir/owner"
if [ "$kind" = agent ]; then
  # the worktree of an isolated agent starts at the same commit
  bash "$skill/bg-pool.sh" add-agent "$dir" "$label" "$file" "$ref" "$(git rev-parse HEAD 2>/dev/null)"
else
  bash "$skill/bg-pool.sh" add "$dir" "$label" "$file"
fi
exit 0

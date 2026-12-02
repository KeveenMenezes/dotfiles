#!/usr/bin/env bash
# Stop hook for task folders (bin/task writes it into <task>/.claude/settings.json): once per stage and round, before
# the agent stops, it reminds it to bring TASK.md's Next step and the change map up to date and to call `task ready`
# when the stage's work is done. Never loops: it does nothing while a Stop hook is already active, outside task
# folders, without a cycle state, on an exit (done / discarded / paused), or when this stage was already reminded.
set -euo pipefail
input=$(cat || true)
[[ ${TASK_STOP_HOOK:-on} == off ]] && exit 0 # (tests: real agents must not act on a reminder)
[[ $(jq -r '.stop_hook_active // false' <<<"$input" 2>/dev/null) == true ]] && exit 0
dir=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)
dir=${dir:-$PWD}
while [[ $dir != / && ! -f $dir/TASK.md ]]; do dir=$(dirname "$dir"); done
state="$dir/.task/state.json"
[[ -f $dir/TASK.md && -s $state ]] || exit 0
stage=$(jq -r '.stage // ""' "$state")
round=$(jq -r '.rounds // 0' "$state")
case $stage in done | discarded | paused | descartada | pausada) exit 0 ;; esac
marker="$dir/.task/reminded-${stage:-none}-r$round"
[[ -e $marker ]] && exit 0
: >"$marker"
if [[ -z $stage ]]; then
    reason="Task cycle: this task has no stage yet. Before you stop, propose one with task ready . <stage> --note \"<why>\", judging only the development work (plan written? code done? tests passing? QA running?), never the PR or the Azure/GitHub state. Then stop."
else
    reason="Task cycle (stage $stage, round $round): before you stop, bring TASK.md's Next step up to date (in English; talk to the user in their own language), set the statuses of the change map nodes you worked on (task map . set <node> doing|done|failed), and if the $stage work is done call task ready . <next> --note \"<what is done>\". If nothing changed, just stop."
fi
jq -n --arg r "$reason" '{decision: "block", reason: $r}'

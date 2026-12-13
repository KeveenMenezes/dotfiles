#!/usr/bin/env bash
# Stop hook for task folders (bin/task writes it into <task>/.claude/settings.json): once per stage and round, before
# the agent stops, it reminds it to rewrite the first line of TASK.md's Next step (the block under it is generated
# from .task/ and refreshed here), the change map when there is one, and to call `task ready` when the stage's work
# is done (and, past task lint's limit, to move long sections out of TASK.md). Never loops: it does nothing while a Stop hook is already active, outside task
# folders, without a cycle state, on an exit (done / discarded / paused), or when this stage was already reminded.
set -euo pipefail
input=$(cat || true)
[[ ${TASK_STOP_HOOK:-on} == off ]] && exit 0 # (tests: real agents must not act on a reminder)
[[ $(jq -r '.stop_hook_active // false' <<<"$input" 2>/dev/null) == true ]] && exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)
lib="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."
# shellcheck source=note.sh
. "$lib/hooks/note.sh"
hook_note "${cwd:-$PWD}" || exit 0
md=$HOOK_NOTE
hook_is_epic "$md" && exit 0
dir=${md%/*} # the note's folder: TASK.md or <id>.md (notes vault), with .task/ beside it
state="$dir/.task/state.json"
[[ -s $state ]] || exit 0
# shellcheck source=../stage.sh
. "$lib/stage.sh"
stage=$(note_stage "$md" "$(jq -r '.stage // ""' "$state")") # the front matter's (task/stage.sh)
round=$(jq -r '.rounds // 0' "$state")
case $stage in done | discarded | paused | descartada | pausada) exit 0 ;; esac
mem() { # memory.py's commands through baton when it is in PATH (task/baton.sh); TASK_BATON=0 keeps memory.py
    if [[ ${TASK_BATON:-} != 0 ]] && command -v "${TASK_BATON_BIN:-baton}" >/dev/null 2>&1; then
        "${TASK_BATON_BIN:-baton}" "$@"
    else python3 -I "$lib/memory.py" "$@"; fi
}
# the generated part of Next step (stage, pending criteria, findings, PR): on every stop, reminded or not
bash "$lib/cycle-summary.sh" --block "$dir" 2>/dev/null | mem next "$md" 2>/dev/null || true
# an invalid baton config.toml stops every baton command, so the hooks' Log lines above are lost: say so once
if [[ ${TASK_BATON:-} != 0 ]] && command -v "${TASK_BATON_BIN:-baton}" >/dev/null 2>&1 \
    && [[ $("${TASK_BATON_BIN:-baton}" help 2>/dev/null) == *$'\n  config '* ]]; then
    broken="$dir/.task/config-broken-reminded"
    if err=$("${TASK_BATON_BIN:-baton}" config check 2>&1 >/dev/null); then
        rm -f "$broken"
    elif [[ ! -e $broken ]]; then
        : >"$broken"
        jq -n --arg r "baton's config is invalid, so every baton command fails (the hooks' Log lines included): ${err%%$'\n'*}. Tell the user (baton config check); do not edit their config yourself. Then stop." \
            '{decision: "block", reason: $r}'
        exit 0
    fi
fi
marker="$dir/.task/reminded-${stage:-none}-r$round"
[[ -e $marker ]] && exit 0
: >"$marker"
if [[ -z $stage ]]; then
    reason="Task cycle: this task has no stage yet. Before you stop, propose one with task ready . <stage> --note \"<why>\", judging only the development work (plan written? code done? tests passing? QA running?), never the PR or the Azure/GitHub state. Then stop."
else
    map=""
    [[ -s $dir/.task/map.json ]] && map=", set the statuses of the change map nodes you worked on (task map . set <node> doing|done|failed)"
    reason="Task cycle (stage $stage, round $round): before you stop, rewrite the first line of TASK.md's Next step: one sentence in English on where it stands and what comes next (the block under it is written by task; talk to the user in their own language)$map, and if the $stage work is done call task ready . <next> --note \"<what is done>\". If nothing changed, just stop."
fi
# memory over the size limit (task lint): one line, same once-per-stage marker; never moves anything itself
lint=$(mem lint --brief "$md" 2>/dev/null | head -1 || true)
[[ -n $lint ]] && reason+=" Also: $lint. Move long sections (PR reviews, inventories) to analises/*.md with a link; keep Next step short."
jq -n --arg r "$reason" '{decision: "block", reason: $r}'

#!/usr/bin/env bash
# The task's cycle state in words, from its .task/ files only (state.json, acceptance.json, review.json, pr.json): no
# task library, jq only, so the hooks can call it on every session start or stop. One source for what the agents get:
#   cycle-summary.sh --line  <task dir>   one line: stage, round, plan / check, what waits, acceptance, findings, PR
#   cycle-summary.sh --block <task dir>   the generated block under TASK.md's "## Next step" (markers included)
#   cycle-summary.sh --brief <task dir>   for a briefing: the line, then every criterion and every open finding
# Prints nothing when the task has no cycle state yet.
set -euo pipefail
mode=${1:?usage: cycle-summary.sh --line|--block|--brief <task dir>}
dir=${2:?usage: cycle-summary.sh --line|--block|--brief <task dir>}
# baton (task/baton.sh) gives the same text when it is in PATH; TASK_BATON=0 keeps this one
if [[ ${TASK_BATON:-} != 0 ]] && command -v "${TASK_BATON_BIN:-baton}" >/dev/null 2>&1; then
    exec "${TASK_BATON_BIN:-baton}" summary "$mode" "$dir"
fi
t="$dir/.task"
[[ -s $t/state.json ]] || exit 0
# shellcheck source=stage.sh
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/stage.sh"
stage=$(note_state_stage "$dir") # the note's front matter (an older note: state.json's)
j() { if [[ -s $1 ]] && jq -e . "$1" >/dev/null 2>&1; then cat "$1"; else echo "$2"; fi; }
jq -nr --arg mode "${mode#--}" --arg stage "$stage" \
    --argjson st "$(j "$t/state.json" '{}')" --argjson acc "$(j "$t/acceptance.json" '[]')" \
    --argjson rev "$(j "$t/review.json" '[]')" --argjson pr "$(j "$t/pr.json" '{}')" '
def plural($n; $w): "\($n) \($w)\(if $n == 1 then "" else "s" end)";
$stage as $s |
($acc | map(select(.passes != true))) as $todo |
($rev | map(select(.status == "open"))) as $open |
($open | map(select(.severity == "blocking"))) as $blk |
($pr.prs // []) as $prs |
def acc_line: if ($acc | length) == 0 then empty
    else "acceptance \($acc | map(select(.passes == true)) | length)/\($acc | length)" end;
def waits:
    if $st.ready then
        (if $st.ready.kind == "plan" then "waiting for the plan approval" else "ready for \($st.ready.next), waiting for the user" end)
    elif ($st.env_blocked // [] | length) > 0 then "blocked: env (\($st.env_blocked | join(", ")))"
    else empty end;
def plan:
    if $s == "build" then (if $st.plan_approved then "plan approved (check \($st.check // "yes"))" else "plan not approved yet" end)
    elif $s == "check" then "check: \($st.check_phase // "review")"
    else empty end;
def findings: if ($open | length) == 0 then empty
    else plural($open | length; "open finding") + (if ($blk | length) > 0 then " (\($blk | length) blocking)" else "" end) end;
def pr1: "\(.repo)#\(.number) \(if .merged then "merged" elif .draft then "draft" else (.state | ascii_downcase) end)";
def prs: if ($prs | length) == 0 then empty
    else "PR " + ($prs | map(pr1) | join(", ")) + (if $pr.stale then " (stale)" else "" end) end;
def crit: "\(.id) \(if .passes == true then "pass" elif .at then "FAIL" else "todo" end): \(.description)";
def find1: "\(.id) \(.severity) \(.file)\(if .line then ":\(.line)" else "" end): \(.summary)";
def line: ["stage \(if $s == "" then "none" else $s end)\(if ($st.rounds // 0) > 0 then " (round \($st.rounds))" else "" end)",
           plan, waits, acc_line, findings, prs] | join(" · ");
if $mode == "line" then line
elif $mode == "brief" then
    "Cycle now: " + line + "."
    + (if ($acc | length) > 0 then " Acceptance criteria: " + ($acc | map(crit) | join("; ")) + "." else "" end)
    + (if ($open | length) > 0 then " Open findings: " + ($open | map(find1) | join("; ")) + "." else "" end)
else
    "<!-- auto:start: written by task from .task/ (stage, criteria, findings, PR); write your own line above it -->",
    "- " + line,
    ($todo[:6][] | "- \(if .at then "FAIL" else "todo" end) \(.id): \(.description | if length > 100 then .[0:99] + "…" else . end)"),
    (if ($todo | length) > 6 then "- … \(($todo | length) - 6) more pending (task accept . list)" else empty end),
    ($open[:5][] | "- finding " + find1),
    "<!-- auto:end -->"
end'

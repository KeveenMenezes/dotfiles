#!/usr/bin/env bash
# SessionStart hook (global, both Claude accounts): when Claude starts in a repository outside any task or epic folder
# (under ~/Documents/wiipo/projects or ~/Documents/projects, dotfiles itself excepted), one line of context asks the
# agent to find out which task the work belongs to. A notice, never a block; silent everywhere else.
set -euo pipefail
input=$(cat || true)
dir=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)
dir=${dir:-$PWD}
case $dir/ in
"$HOME"/Documents/wiipo/projects/* | "$HOME"/Documents/projects/*) ;;
*) exit 0 ;;
esac
case $dir/ in "$HOME"/Documents/projects/dotfiles/*) exit 0 ;; esac
d=$dir
while [[ $d != / && $d != "$HOME" ]]; do # inside a task, epic or desk folder: nothing to say
    [[ -f $d/TASK.md || -f $d/EPIC.md || -f $d/DESK.md ]] && exit 0
    d=$(dirname "$d")
done
msg="This session started outside any task folder. Before working, ask the user which task this belongs to: an existing one (task pick, or task open <id>) or a new one (task new), so the work and its memory (TASK.md) stay in the task. If it is a quick question that belongs to no task, just answer it."
jq -n --arg m "$msg" '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $m}}'

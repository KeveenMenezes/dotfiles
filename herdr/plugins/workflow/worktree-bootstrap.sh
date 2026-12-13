#!/usr/bin/env bash
# worktree.created: brings into the new worktree the local files that git ignores and that the
# project needs to run (.env, .envrc, *.local, Claude's settings.local.json…).
# Only copies what exists in the main worktree and does not exist in the new one yet; never overwrites.
#
#   herdr event (worktree.created):  no arguments, reads HERDR_PLUGIN_EVENT_JSON
#   direct call (baton, bootstrap):   worktree-bootstrap.sh <new-worktree>
set -uo pipefail
export PATH="/opt/homebrew/bin:$PATH"

log() { printf '[worktree-bootstrap] %s\n' "$*" >&2; }

new="${1:-}"
if [[ -z $new ]]; then
    event="${HERDR_PLUGIN_EVENT_JSON:-}"
    [[ -n $event ]] || { log "no HERDR_PLUGIN_EVENT_JSON"; exit 0; }
    # the new worktree's path: the first "path" field that is a git directory
    while read -r p; do
        if [[ -d $p ]] && git -C "$p" rev-parse --is-inside-work-tree >/dev/null 2>&1; then new=$p; break; fi
    done < <(jq -r '[.. | objects | (.path?, .worktree_path?, .checkout_path?, .cwd?) | strings] | unique[]' <<<"$event" 2>/dev/null)
    [[ -n $new ]] || { log "could not find the worktree path in the event: $event"; exit 0; }
fi

# the main worktree is the first in git's list
main=$(git -C "$new" worktree list --porcelain | awk '/^worktree /{print substr($0, 10); exit}')
[[ -n $main && $main != "$new" ]] || { log "main worktree not found for $new"; exit 0; }

copied=0
while IFS= read -r rel; do
    base=${rel##*/}
    [[ $base =~ \.(example|sample|template)$ ]] && continue
    [[ $base =~ ^(\.env(\..+)?|\.envrc|.*\.local(\..+)?|settings\.local\.json|\.lazysql\.toml)$ ]] || continue
    [[ -f $main/$rel && ! -e $new/$rel ]] || continue
    mkdir -p "$new/$(dirname "$rel")"
    cp -p "$main/$rel" "$new/$rel" && copied=$((copied + 1)) && log "copied: $rel"
done < <(git -C "$main" ls-files --others --ignored --exclude-standard 2>/dev/null |
    grep -v -E '(^|/)(node_modules|bin|obj|dist|build|\.venv|vendor|target)/')

if [[ -f $new/.envrc ]] && command -v direnv >/dev/null; then
    direnv allow "$new" && log "direnv allow in $new"
fi

log "$copied file(s) copied from $main to $new"

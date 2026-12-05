#!/usr/bin/env bash
# Keeps the official herdr skill in Claude Code identical to the installed version's.
# Runs at server startup (including after `herdr update`) and through the sync-skill action.
set -euo pipefail

herdr="${HERDR_BIN_PATH:-herdr}"
dest="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/herdr/SKILL.md"

mkdir -p "$(dirname "$dest")"
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
"$herdr" --skill >"$tmp"

if [[ -s $tmp ]] && ! cmp -s "$tmp" "$dest"; then
    cp "$tmp" "$dest"
    echo "herdr skill updated at $dest ($("$herdr" --version))"
else
    echo "herdr skill is already up to date"
fi

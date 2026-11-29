#!/usr/bin/env bash
# The plugin's "github" pane: delegates to the bin/pr-view panel.
#   GITHUB_URL=<link>                    Ctrl+click on a PR/issue link
#   GITHUB_MODE=current GITHUB_CWD=<dir> PR of the focused pane's branch (prefix+ctrl+r)
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
if [[ ${GITHUB_MODE:-} == current ]]; then
    exec pr-view --current "${GITHUB_CWD:-$HOME}"
fi
exec pr-view "${GITHUB_URL:-}"

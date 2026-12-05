#!/bin/bash
# The plugin's "tool" pane: runs TOOL_CMD (lazygit, gh dash, which-key pickers…) in a popup, in the cwd
# of the pane that was focused (TOOL_CWD).
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
cd "${TOOL_CWD:-$HOME}" 2>/dev/null || cd "$HOME"
export HERDR_ACTIVE_PANE_CWD="$PWD"  # what herdr's native popups pass (task capture uses it)
export WK_CWD="$PWD"
exec /bin/bash -c "${TOOL_CMD:-echo no TOOL_CMD; sleep 2}"

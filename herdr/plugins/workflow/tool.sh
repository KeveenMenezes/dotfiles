#!/bin/bash
# Pane "tool" do plugin: roda TOOL_CMD (lazygit, gh dash, seletores do which-key…) em popup, no cwd
# da pane que estava focada (TOOL_CWD).
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
cd "${TOOL_CWD:-$HOME}" 2>/dev/null || cd "$HOME"
export HERDR_ACTIVE_PANE_CWD="$PWD"  # o que os popups nativos do herdr passam (task capture usa)
export WK_CWD="$PWD"
exec /bin/bash -c "${TOOL_CMD:-echo sem TOOL_CMD; sleep 2}"

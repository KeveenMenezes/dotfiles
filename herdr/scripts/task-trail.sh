#!/bin/bash
# herdr bar (tab_bar_right): the cycle trail of the focused pane's task ("● build ━ ○ check ─ ○ ship", the stage lit
# in its color; nothing outside a task folder) and "⚑ N" (task ready proposals waiting for the user + blocked agents;
# nothing when 0). Colors are SGR (the herdr fork keeps them in bar commands). TRAIL_CWD: for testing only.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
cwd=${TRAIL_CWD:-${HERDR_ACTIVE_PANE_CWD:-$(herdr pane current 2>/dev/null | jq -r '.result.pane | .foreground_cwd // .cwd // empty' 2>/dev/null)}}
exec baton visual trail "${cwd:-$HOME}" 2>/dev/null

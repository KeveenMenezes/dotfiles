#!/bin/bash
# Puts the auto-panes hook in Claude Code's settings (both accounts), or takes it out with --remove.
# Usage: apply.sh [--remove] [settings.json…]     default: ~/.claude/settings.json and ~/.claude-wiipo/settings.json
# Only our own entry is touched; the other hooks (herdr's SessionStart, …) stay. Running it again changes nothing.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
mode=add
if [ "${1:-}" = --remove ]; then mode=remove; shift; fi
link="$HOME/.claude/hooks/auto-panes.sh"
command -v jq >/dev/null 2>&1 || { echo "apply.sh: jq not found" >&2; exit 1; }

if [ "$#" -eq 0 ]; then
  for d in "$HOME/.claude" "$HOME/.claude-wiipo"; do [ -d "$d" ] && set -- "$@" "$d/settings.json"; done
fi
if [ "$mode" = add ]; then
  mkdir -p "$(dirname "$link")"
  ln -sfn "$here/auto-panes.sh" "$link"
fi

for f in "$@"; do
  if [ ! -e "$f" ]; then
    [ "$mode" = add ] || continue
    echo '{}' >"$f"
  fi
  tmp="$f.auto-panes.tmp"
  # An invalid file stops here, untouched.
  jq --arg mode "$mode" --arg cmd "bash '$link'" '
    def ours: (.command // "") | contains("/hooks/auto-panes.sh");
    (if any(.hooks.PostToolUse[]?.hooks[]?; ours) then
       .hooks.PostToolUse |= (map(if any(.hooks[]?; ours) then .hooks |= map(select(ours | not)) else . end)
                              | map(select(.hooks != [])))
       | if .hooks.PostToolUse == [] then del(.hooks.PostToolUse) else . end
       | if .hooks == {} then del(.hooks) else . end
     else . end)
    | if $mode == "add" then
        .hooks.PostToolUse += [{matcher: "Bash|Agent|Monitor", hooks: [{type: "command", command: $cmd, timeout: 5}]}]
      else . end' "$f" >"$tmp" || { rm -f "$tmp"; echo "apply.sh: $f is not valid JSON, left as it was" >&2; exit 1; }
  # cat keeps the file itself (a link, its permissions)
  cmp -s "$tmp" "$f" || cat "$tmp" >"$f"
  rm -f "$tmp"
done
[ "$mode" = add ] || rm -f "$link"

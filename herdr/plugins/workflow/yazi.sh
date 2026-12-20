#!/bin/sh
# yazi in a temporary zoomed herdr pane (prefix+ctrl+e). One per tab: if this tab already has one (a repeated or
# held key), this pane closes at once instead of stacking another identical yazi on top.
# Enter on a file or folder closes yazi and opens nvim (nvim-tab.sh): a file in the nvim already open in the same
# git worktree, if any; otherwise in a new tab named after the folder;
# O still shows the other openers. PATH: the herdr server has no /opt/homebrew/bin, and yazi runs fzf (z),
# zoxide (Z), fd (s) and rg (S) by bare name.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
export EDITOR=/opt/homebrew/bin/nvim
here=$(dirname "$0")

lock="${TMPDIR:-/tmp}/herdr-yazi-$(printf '%s' "${HERDR_TAB_ID:-all}" | tr -c 'A-Za-z0-9_-' _)"
if ! mkdir "$lock" 2>/dev/null; then
  # a lock left by a yazi that no longer runs does not count
  if kill -0 "$(cat "$lock/pid" 2>/dev/null)" 2>/dev/null; then exit 0; fi
  rm -rf "$lock"; mkdir "$lock" 2>/dev/null || exit 0
fi
echo $$ >"$lock/pid"

chosen=$(mktemp -t yazi-chosen) || { rm -rf "$lock"; exit 1; }
yazi --chooser-file "$chosen"
rm -rf "$lock"

set --
while IFS= read -r f || [ -n "$f" ]; do
  [ -n "$f" ] && set -- "$@" "$f"
done <"$chosen"
rm -f "$chosen"
[ $# -gt 0 ] && "$here/nvim-tab.sh" "$@"
exit 0

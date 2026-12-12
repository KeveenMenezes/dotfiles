#!/bin/bash
# AeroSpace infra mode (⌃⌥⌘⇧I, the keyboard's Fluxo "infra" key, then w or p): a workspace of Ghostty windows
# (no herdr) in an accordion ("carousel": one window full size, alt-h/l goes to the next). Each tool runs with
# the direnv environment of its folder, so gh, AWS, databases and Kibana are the right accounts:
#   infra.sh wiipo     workspace infra (~/Documents/wiipo):    resterm · lazysql · lazydocker · issues (Azure Boards)
#   infra.sh personal  workspace infra-personal (~/Documents/personal):  dash (gh-dash) · lazydocker
# If the workspace already has windows it is only focused (and put back in an accordion).
case ${1:-wiipo} in
    wiipo)    WS=infra dir=$HOME/Documents/wiipo ;;
    personal) WS=infra-personal dir=$HOME/Documents/personal ;;
    *) echo "usage: infra.sh wiipo|personal" >&2; exit 2 ;;
esac
source "$(dirname "$0")/ws-lib.sh"

aerospace workspace "$WS"
if [[ -n $(ids) ]]; then
    accordion
    exit 0
fi

if [[ $WS == infra ]]; then
    first=$(open_term resterm "$dir" "$HOME/.local/bin/resterm-pick")
    open_term lazysql "$dir" "$HOME/.local/bin/lazysql-kc" >/dev/null
    open_term lazydocker "$dir" /opt/homebrew/bin/lazydocker >/dev/null
    open_term issues "$dir" "$HOME/.local/bin/issues" >/dev/null
else
    first=$(open_term issues "$dir" "$HOME/.local/bin/issues")
    open_term lazydocker "$dir" /opt/homebrew/bin/lazydocker >/dev/null
fi
accordion "$first"

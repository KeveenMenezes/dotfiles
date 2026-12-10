#!/bin/bash
# AeroSpace infra mode (⌃⌥⌘⇧I, the keyboard's Fluxo "infra" key, then w or p): a workspace of Ghostty windows
# (no herdr) in an accordion ("carousel": one window full size, alt-h/l goes to the next). Each tool runs with
# the direnv environment of its folder, so gh, AWS, databases and Kibana are the right accounts:
#   infra.sh wiipo     workspace infra (~/Documents/wiipo):    wiipo-pulse · resterm · lazysql · lazydocker · gh dash
#   infra.sh personal  workspace infra-personal (~/Documents/personal):  gh dash · lazydocker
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
    # the same dtach session as the herdr popup (ctrl+a o p): q hides the window, pulse keeps running
    first=$(open_term wiipo-pulse "$dir" "$HOME/dotfiles/herdr/plugins/workflow/pulse.sh")
    open_term resterm "$dir" "$HOME/.local/bin/resterm-pick" >/dev/null
    open_term lazysql "$dir" "$HOME/.local/bin/lazysql-kc" >/dev/null
    open_term lazydocker "$dir" /opt/homebrew/bin/lazydocker >/dev/null
    open_term "gh dash" "$dir" /opt/homebrew/bin/gh dash >/dev/null
else
    first=$(open_term "gh dash" "$dir" /opt/homebrew/bin/gh dash)
    open_term lazydocker "$dir" /opt/homebrew/bin/lazydocker >/dev/null
fi
accordion "$first"

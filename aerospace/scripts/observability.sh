#!/bin/bash
# AeroSpace ⌃⌥⌘7 (Fluxo "observ."): the observability workspace; when it is empty, opens btop there
# (CPU, memory, processes: catches runaway or orphaned processes).
WS=observability
source "$(dirname "$0")/ws-lib.sh"
aerospace workspace "$WS"
[[ -n $(ids) ]] || open_term btop "$HOME" /opt/homebrew/bin/btop >/dev/null

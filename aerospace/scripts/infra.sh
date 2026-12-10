#!/bin/bash
# AeroSpace ⌃⌥⌘⇧I (the keyboard's Fluxo "infra" key): the infra workspace with three Ghostty windows, without
# herdr, in an accordion ("carousel": one window full size, alt-h/l goes to the next): resterm (collection
# picker) · lazydocker · lazysql. If the workspace already has windows it is only focused (and put back in an
# accordion). The Ghostty rule `if.workspace = 'infra'` keeps them there.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:$PATH"

ids() { aerospace list-windows --workspace infra --format '%{window-id}' | sort -n; }
accordion() {  # flat accordion with every window of the workspace, focus on $1 (or the first)
    local first; first=${1:-$(ids | head -1)}
    [[ -n $first ]] || return
    aerospace flatten-workspace-tree --workspace infra
    aerospace layout --window-id "$first" accordion horizontal
    aerospace focus --window-id "$first"
}

aerospace workspace infra
if [[ -n $(aerospace list-windows --workspace infra --format '%{window-id}') ]]; then
    accordion
    exit 0
fi

# each window is a new Ghostty process (-e replaces the herdr command of the Ghostty config)
open_term() {
    local before; before=$(ids)
    open -na Ghostty --args --title="$1" -e "$2"
    for _ in {1..40}; do  # up to 4 s for the window to show up in the workspace
        sleep 0.1
        new=$(comm -13 <(echo "$before") <(ids) | head -1)
        [[ -n $new ]] && { echo "$new"; return; }
    done
}

aerospace workspace infra
resterm=$(open_term resterm "$HOME/.local/bin/resterm-pick")
aerospace workspace infra
docker=$(open_term lazydocker /opt/homebrew/bin/lazydocker)
aerospace workspace infra
sql=$(open_term lazysql "$HOME/.local/bin/lazysql-kc")

# carousel, starting on resterm
accordion "$resterm"

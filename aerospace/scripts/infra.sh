#!/bin/bash
# AeroSpace ⌃⌥⌘⇧I (the keyboard's Fluxo "infra" key): the infra workspace with three Ghostty windows, without
# herdr: resterm (collection picker) on the left, lazydocker and lazysql stacked on the right. If the workspace
# already has windows it is only focused. The Ghostty rule `if.workspace = 'infra'` keeps them there.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:$PATH"

aerospace workspace infra
[[ -n $(aerospace list-windows --workspace infra --format '%{window-id}') ]] && exit 0

# each window is a new Ghostty process (-e replaces the herdr command of the Ghostty config)
ids() { aerospace list-windows --workspace infra --format '%{window-id}' | sort -n; }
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

# resterm | (lazydocker over lazysql)
if [[ -n $resterm && -n $docker && -n $sql ]]; then
    aerospace flatten-workspace-tree --workspace infra
    aerospace layout --window-id "$resterm" tiles horizontal
    aerospace join-with --window-id "$sql" left
    aerospace focus --window-id "$resterm"
fi

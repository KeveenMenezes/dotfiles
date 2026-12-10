# Shared by infra.sh and observability.sh (sourced): Ghostty windows (without herdr) in one AeroSpace workspace.
# WS must be set by the caller. The Ghostty rules in default-config.toml keep windows opened in these
# workspaces where they are (if.workspace), instead of sending them to code.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

ids() { aerospace list-windows --workspace "$WS" --format '%{window-id}' | sort -n; }

# open_term TITLE DIR CMD… : a new Ghostty process in DIR running CMD with DIR's direnv environment
# (-e replaces the herdr command of the Ghostty config); prints the new window id
open_term() {
    local title=$1 dir=$2 before new; shift 2
    aerospace workspace "$WS"
    before=$(ids)
    open -na Ghostty --args --title="$title" --working-directory="$dir" -e /opt/homebrew/bin/direnv exec "$dir" "$@"
    for _ in {1..40}; do  # up to 4 s for the window to show up in the workspace
        sleep 0.1
        new=$(comm -13 <(echo "$before") <(ids) | head -1)
        [[ -n $new ]] && { echo "$new"; return; }
    done
}

# accordion [ID]: every window of the workspace in one flat accordion ("carousel", alt-h/l between them)
accordion() {
    local first=${1:-$(ids | head -1)}
    [[ -n $first ]] || return 0
    aerospace flatten-workspace-tree --workspace "$WS"
    aerospace layout --window-id "$first" accordion horizontal
    aerospace focus --window-id "$first"
}

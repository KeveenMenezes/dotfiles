# Used by infra.sh (sourced): Ghostty windows (without herdr) in one AeroSpace workspace.
# WS must be set by the caller. The Ghostty rules in default-config.toml keep windows opened in these
# workspaces where they are (if.workspace), instead of sending them to code.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

ids() { aerospace list-windows --workspace "$WS" --format '%{window-id}' | sort -n; }

# ghostty_window DIR CMD: a new window of the running Ghostty (AppleScript, Ghostty ≥ 1.4), so it stays one app
# in the Dock (`open -na` would start another Ghostty process per window); CMD replaces the herdr command
ghostty_window() {
    osascript - "$1" "$2" >/dev/null <<'AS'
on run argv
  tell application "Ghostty" to new window with configuration {initial working directory:(item 1 of argv), command:(item 2 of argv)}
end run
AS
}

# open_term TITLE DIR CMD… : a Ghostty window in DIR running CMD with DIR's direnv environment; prints the new
# window id. TITLE is only for reading the callers (the tools set their own window titles).
open_term() {
    local dir=$2 before new; shift 2
    aerospace workspace "$WS"
    before=$(ids)
    # Ghostty has launchd's PATH (/usr/bin:/bin:…): the tools run commands by bare name (gh-dash runs gh, task).
    # A fixed PATH, not ours: the command is one string, and a PATH with a space would split it
    ghostty_window "$dir" "/usr/bin/env PATH=/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin /opt/homebrew/bin/direnv exec $dir $*"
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

#!/bin/sh
# Claude Code statusLine (receives the official JSON on stdin):
#   - publishes the agent's model and context to the herdr sidebar (tokens $model / $ctx_* and the bar
#     $ctx_bar_ok|warn|high: "▰▰▰▱▱", one fifth per cell, one token per color band; ▰/▱ are missing from
#     JetBrainsMono Nerd Font Mono, so ghostty/config maps them to Arial Unicode MS, whose glyphs fit one cell with a gap — the
#     default fallback, Apple Symbols, is wider than the cell and spilled past the sidebar edge)
#   - stores the plan quota (rate_limits 5h / 7d) for the herdr bar (claude-quota.sh)
#   - prints a compact line for Claude Code itself
# Claude Code calls this on every refresh: the cache and the herdr report are only written when what they hold
# changes (the last report per pane is kept in $CACHE.panes/<pane>).
export PATH="/opt/homebrew/bin:$PATH"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/claude-quota"

IFS='	' read -r model ctx h5 h5r d7 <<EOF
$(jq -r '[
    (.model.display_name // "?"),
    ((.context_window.used_percentage // 0) | floor),
    (.rate_limits.five_hour.used_percentage // "-" | if type == "number" then floor else . end),
    (.rate_limits.five_hour.resets_at // "-"),
    (.rate_limits.seven_day.used_percentage // "-" | if type == "number" then floor else . end)
  ] | @tsv' 2>/dev/null)
EOF
# invalid JSON: jq prints nothing; write no blank quota, report nothing, print nothing
case $ctx in '' | *[!0-9]*) exit 0 ;; esac

# the quota covers the whole account: save it even outside herdr (e.g. another terminal)
if [ "$h5" != - ]; then
    quota="$h5 $h5r $d7"
    if [ "$(cat "$CACHE" 2>/dev/null)" != "$quota" ]; then
        mkdir -p "$(dirname "$CACHE")"
        printf '%s\n' "$quota" > "$CACHE.tmp.$$" && mv "$CACHE.tmp.$$" "$CACHE"
    fi
fi

# context becomes one of three tokens, each with a fixed color in the sidebar (herdr does not accept colors from scripts)
if [ -n "$HERDR_PANE_ID" ]; then
    if [ "$ctx" -ge 80 ]; then lvl=high; elif [ "$ctx" -ge 50 ]; then lvl=warn; else lvl=ok; fi
    set -- --token "model=$model"
    n=$(( (ctx + 19) / 20 )); [ "$n" -gt 5 ] && n=5
    bar=""; i=0
    while [ $i -lt 5 ]; do if [ $i -lt "$n" ]; then bar="${bar}▰"; else bar="${bar}▱"; fi; i=$((i + 1)); done
    for l in ok warn high; do
        if [ "$l" = "$lvl" ]; then set -- "$@" --token "ctx_$l=ctx $ctx%" --token "ctx_bar_$l=$bar"
        else set -- "$@" --clear-token "ctx_$l" --clear-token "ctx_bar_$l"; fi
    done
    # same model and percentage as the last report this minute: herdr already shows it. The minute makes it report
    # again at least once a minute, for a herdr that restarted and lost the tokens while the pane id stayed.
    last="$CACHE.panes/$HERDR_PANE_ID" now="$model $ctx $(($(date +%s) / 60))"
    if [ "$(cat "$last" 2>/dev/null)" != "$now" ]; then
        mkdir -p "$CACHE.panes" && printf '%s\n' "$now" > "$last"
        "${HERDR_BIN_PATH:-herdr}" pane report-metadata "$HERDR_PANE_ID" --source claude-statusline "$@" >/dev/null 2>&1 &
    fi
fi

# Claude Code line in Prometheus colors, the sidebar's bands (green < 50% <= peach < 80% <= red)
c() { if [ "$1" -ge 80 ]; then printf '\033[38;2;244;71;71m'; elif [ "$1" -ge 50 ]; then printf '\033[38;2;255;125;77m'; else printf '\033[38;2;152;195;121m'; fi; }
DIM='\033[38;2;107;107;107m'; SKY='\033[38;2;41;184;219m'; R='\033[0m'

line=$(printf "${SKY}%s${R} ${DIM}ctx${R} $(c "$ctx")%s%%${R}" "$model" "$ctx")
if [ "$h5" != - ]; then
    left=$(( (h5r - $(date +%s)) / 60 )); [ "$left" -lt 0 ] && left=0
    line="$line $(printf "${DIM}· 5h${R} $(c "$h5")%s%%${R} ${DIM}(%dh%02dm)${R}" "$h5" $((left / 60)) $((left % 60)))"
fi
[ "$d7" != - ] && line="$line $(printf "${DIM}· 7d${R} $(c "$d7")%s%%${R}" "$d7")"
printf '%s\n' "$line"

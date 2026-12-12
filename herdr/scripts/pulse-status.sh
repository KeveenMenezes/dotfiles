#!/bin/sh
# herdr bar (tab_bar_right): wiipo-pulse summary next to the Claude quota, only when the focused
# pane is inside ~/Documents/wiipo. Reads the state pulse writes on every check (it runs no
# checks itself) and shows the first broken link of the VPN → SSO → tunnel → database chain.
#   ● pulse ok 42ms   all connected          ◐ pulse sso expired    connected, but with a warning
#   ✕ pulse vpn off   broken link            ◌ pulse stopped        panel closed (ctrl+a o p opens it)
# herdr strips colors from this, hence the symbols. PULSE_STATE / PULSE_CWD: for testing only.
herdr=/opt/homebrew/bin/herdr

# herdr passes the active pane's folder to bar commands; pane current is the fallback
cwd=${PULSE_CWD:-${HERDR_ACTIVE_PANE_CWD:-$("$herdr" pane current 2>/dev/null | /opt/homebrew/bin/jq -r '.result.pane | .foreground_cwd // .cwd // empty' 2>/dev/null)}}
case $cwd in
"$HOME"/Documents/wiipo | "$HOME"/Documents/wiipo/*) ;;
*) exit 0 ;;
esac

# pulse writes to $TMPDIR/wiipo-pulse.XXXXXX/state; with more than one open, the most recent wins
tmp=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || echo /tmp)}
state=${PULSE_STATE:-$(ls -t "${tmp%/}"/wiipo-pulse.*/state 2>/dev/null | head -n 1)}
if [ -z "$state" ] || [ ! -r "$state" ]; then
    echo "◌ pulse stopped"
    exit 0
fi
# one read of the state file (key='value' lines); the first value of a key wins
last='' vpn='' sso='' tun='' db='' gh='' ms=''
while IFS='=' read -r k v || [ -n "$k" ]; do
    v=${v#\'} v=${v%\'}  # pulse writes key='value'
    case $k in
    last_check) [ -n "$last" ] || last=$v ;;
    vpn_state) [ -n "$vpn" ] || vpn=$v ;;
    sso_state) [ -n "$sso" ] || sso=$v ;;
    tun_state) [ -n "$tun" ] || tun=$v ;;
    db_state) [ -n "$db" ] || db=$v ;;
    gh_state) [ -n "$gh" ] || gh=$v ;;
    db_ms) [ -n "$ms" ] || ms=$v ;;
    esac
done <"$state"
case $last in '' | *[!0-9]*) last=0 ;; esac
if [ $(($(date +%s) - last)) -gt 60 ]; then
    echo "◌ pulse stopped"
    exit 0
fi

if [ "$db" = ok ]; then
    if [ "$sso" != ok ]; then echo "◐ pulse sso expired"
    elif [ "$gh" = fail ]; then echo "◐ pulse github no access"
    else echo "● pulse ok${ms:+ ${ms}ms}"
    fi
elif [ "$vpn" != ok ]; then echo "✕ pulse vpn off"
elif [ "$sso" != ok ]; then echo "✕ pulse sso expired"
elif [ "$tun" != ok ]; then echo "✕ pulse tunnel closed"
elif [ "$db" = nopass ]; then echo "◐ pulse no db password"
elif [ -z "$db" ]; then echo "◌ pulse checking"
else echo "✕ pulse db not responding"
fi

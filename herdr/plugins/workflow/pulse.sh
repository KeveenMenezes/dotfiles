#!/bin/bash
# wiipo-pulse as a modal: the panel runs in a dtach session that outlives the popup. The first open creates
# the session; later ones just attach. q hides it (dtach's detach key, so pulse never sees a plain q: the popup
# closes and pulse keeps doing the SSM tunnel keepalive and the auto-reopen); Q (shift) really quits pulse.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# PULSE_DIR / PULSE_CMD only exist for the tests (tests/e2e.sh uses a fake pulse)
dir="${PULSE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/herdr-pulse}"
mkdir -p "$dir" && chmod 700 "$dir"
# -A attach or create · -e q hide key (a literal q; "^q" would be ctrl+q) · -r winch redraws on attach · -z ctrl+z goes to pulse
exec dtach -A "$dir/dtach.sock" -e q -r winch -z ${PULSE_CMD:-wiipo-pulse}

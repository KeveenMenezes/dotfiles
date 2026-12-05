# shellcheck shell=bash
# Shared by bin/wsql (read-only) and bin/wsql-write (asks the user, through a Claude Code permission rule).
#
# The connection comes from the lazysql config (one source): a [[database]] entry with Provider = 'sqlserver' and
# a URL sqlserver://USER:${env:NAME}@HOST:PORT?database=DB&encrypt=…&TrustServerCertificate=…
# The password comes from the macOS Keychain (service "lazysql", account NAME, as lazysql-kc stores it) and reaches
# sqlcmd only through SQLCMDPASSWORD in sqlcmd's own environment: never argv, never printed, never written to a file.
# sqlcmd runs with -x (no variable substitution); lines starting with !! (shell) or a sqlcmd :command (:r, :out,
# :setvar, :connect…) are refused here, because this sqlcmd (go-sqlcmd) cannot combine -X with -i.

WSQL_CONFIG="${WSQL_CONFIG:-${XDG_CONFIG_HOME:-$HOME/Library/Application Support}/lazysql/config.toml}"
WSQL_SQLCMD="${WSQL_SQLCMD:-/opt/homebrew/bin/sqlcmd}"
WSQL_SERVICE=lazysql

wsql_die() { printf '%s: %s\n' "$WSQL_NAME" "$*" >&2; exit 2; }

wsql_usage() {
    cat >&2 <<EOF
usage: $WSQL_NAME "SQL" | $WSQL_NAME -f file.sql   [--conn NAME] [--max-rows N]
EOF
    exit 2
}

wsql_args() { # parses the command line into WSQL_SQL, WSQL_CONN, WSQL_MAX
    WSQL_SQL="" WSQL_CONN="" WSQL_MAX=${WSQL_MAX_ROWS:-200}
    local file=""
    while (($#)); do
        case $1 in
        -f) file=${2:-}; shift 2 || wsql_usage ;;
        --conn) WSQL_CONN=${2:-}; shift 2 || wsql_usage ;;
        --max-rows) WSQL_MAX=${2:-}; shift 2 || wsql_usage ;;
        -h | --help) wsql_usage ;;
        *) [[ -z $WSQL_SQL ]] || wsql_usage; WSQL_SQL=$1; shift ;;
        esac
    done
    if [[ -n $file ]]; then
        [[ -z $WSQL_SQL && -r $file ]] || wsql_usage
        WSQL_SQL=$(<"$file")
    fi
    [[ -n ${WSQL_SQL//[[:space:]]/} ]] || wsql_usage
    if grep -Eq '^[[:space:]]*(!!|:)' <<<"$WSQL_SQL"; then
        wsql_die "refused: sqlcmd commands (lines starting with !! or :, e.g. :r, :out, :setvar) are not allowed"
    fi
    [[ $WSQL_MAX =~ ^[0-9]+$ ]] || wsql_die "--max-rows needs a number"
}

wsql_connection() { # sets WSQL_TITLE, WSQL_USER, WSQL_HOST, WSQL_PORT, WSQL_DB, WSQL_SECRET (the Keychain account
    # name, not the value), WSQL_ENCRYPT, WSQL_TRUST — from the lazysql config
    [[ -r $WSQL_CONFIG ]] || wsql_die "no lazysql config at $WSQL_CONFIG"
    local line
    line=$(python3 -I - "$WSQL_CONFIG" "$WSQL_CONN" <<'EOF'
import sys, tomllib, urllib.parse as u
cfg, want = sys.argv[1], sys.argv[2]
# only the [[database]] blocks: the rest of the file (themes…) need not be strict TOML (lazysql tolerates a
# repeated [theme], tomllib does not)
blocks, keep = [], False
for line in open(cfg, encoding="utf-8").read().splitlines():
    t = line.strip()
    if t.startswith("["):
        keep = t == "[[database]]"
    if keep:
        blocks.append(line)
dbs = [d for d in tomllib.loads("\n".join(blocks)).get("database", []) if d.get("Provider") == "sqlserver"]
if want:
    dbs = [d for d in dbs if d.get("Name") == want]
if len(dbs) != 1:
    names = "; ".join(d.get("Name", "?") for d in dbs) or "none"
    sys.exit(f"choose one sqlserver connection with --conn NAME (found: {names})")
d = dbs[0]
p = u.urlsplit(d["URL"])
q = dict(u.parse_qsl(p.query))
pw = p.netloc.rsplit("@", 1)[0].split(":", 1)[1] if ":" in p.netloc.rsplit("@", 1)[0] else ""
secret = pw[6:-1] if pw.startswith("${env:") and pw.endswith("}") else ""
host = p.netloc.rsplit("@", 1)[1]
h, _, port = host.partition(":")
print("\t".join([d.get("Name", ""), p.username or "", h, port or "1433", q.get("database", d.get("DBName", "")),
                 secret, q.get("encrypt", "false"), q.get("TrustServerCertificate", "false")]))
EOF
    ) || wsql_die "could not read the connection from $WSQL_CONFIG"
    IFS=$'\t' read -r WSQL_TITLE WSQL_USER WSQL_HOST WSQL_PORT WSQL_DB WSQL_SECRET WSQL_ENCRYPT WSQL_TRUST <<<"$line"
    WSQL_HOST=${WSQL_HOST_OVERRIDE:-$WSQL_HOST} # tests: point at another host / an unused port
    WSQL_PORT=${WSQL_PORT_OVERRIDE:-$WSQL_PORT}
    [[ -n $WSQL_SECRET ]] || wsql_die "the connection '$WSQL_TITLE' has no \${env:NAME} password placeholder"
}

wsql_preflight() { # the tunnel first, then the secret: on either, the agent stops and asks the user
    if ! nc -z -G 3 "$WSQL_HOST" "$WSQL_PORT" >/dev/null 2>&1; then
        wsql_die "tunnel $WSQL_HOST:$WSQL_PORT down: ask the user to start it (do not look for another way in)"
    fi
    security find-generic-password -s "$WSQL_SERVICE" -a "$WSQL_SECRET" >/dev/null 2>&1 ||
        wsql_die "no Keychain value for $WSQL_SECRET: ask the user to run lazysql-kc set $WSQL_SECRET (never look for the password elsewhere)"
}

wsql_run() { # wrapped-sql-file: runs it; the password only lives in sqlcmd's environment
    local f=$1 args
    # (go-sqlcmd wants the values attached: -r1, -l10)
    args=(-S "tcp:$WSQL_HOST,$WSQL_PORT" -U "$WSQL_USER" -d "$WSQL_DB" -i "$f" -W -s '|' -b -r1 -x -l10)
    [[ $WSQL_ENCRYPT == true ]] && args+=(-N m)
    [[ $WSQL_TRUST == true ]] && args+=(-C)
    SQLCMDPASSWORD="$(security find-generic-password -s "$WSQL_SERVICE" -a "$WSQL_SECRET" -w 2>/dev/null)" \
        "$WSQL_SQLCMD" "${args[@]}"
}

wsql_cap() { # max-rows: the first N data lines (after the header and its dashes), then a note
    awk -v max="$1" 'NR <= max + 2 { print; next } NF { extra++ } END { if (extra) printf "… %d more lines not shown (--max-rows)\n", extra }'
}

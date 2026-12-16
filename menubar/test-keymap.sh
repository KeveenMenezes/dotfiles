#!/bin/sh
# Tests the keymap window's parts: builds the menu bar app into a temporary folder, runs its self-test (the parser
# on inline cases, the window's keys, the geometry, the transparent keys' ghosts, the layer-switch wave, the tab
# clicks) and compares `--dump-keymap` with the same file read by PyYAML (what keymap-drawer's own output is read with) for testdata/keymap-edge.yaml and the real crosses.yaml.
# Needs swiftc and uv. Usage: ./test-keymap.sh
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -O -o "$tmp/menubar" "$here"/*.swift
"$tmp/menubar" --selftest

compare() {
    "$tmp/menubar" --dump-keymap "$1" > "$tmp/swift.json"
    uv run --quiet --no-project --with pyyaml python3 - "$1" "$tmp/swift.json" <<'PY'
import json, sys, yaml
FIRST = ["Fluxo", "Func", "NumSetas", "Pontuacao", "Base", "Mouse"]
def key(k):
    if k is None:
        return ["", "", None]
    if isinstance(k, (str, int, float)):
        return [str(k), "", None]
    t, h = k.get("t", ""), k.get("h", "")
    return ["" if t is None else str(t), "" if h is None else str(h), k.get("type")]
layers = yaml.safe_load(open(sys.argv[1]))["layers"]
want = {"order": [n for n in FIRST if n in layers] + [n for n in layers if n not in FIRST],
        "layers": {n: [key(k) for k in v] for n, v in layers.items()}}
got = json.load(open(sys.argv[2]))
if got != want:
    for n in want["layers"]:
        for i, (a, b) in enumerate(zip(got["layers"].get(n, []), want["layers"][n])):
            if a != b: print(f"  {n}[{i}]: swift {a} != pyyaml {b}")
    if got["order"] != want["order"]: print(f"  order: swift {got['order']} != pyyaml {want['order']}")
    sys.exit(f"FAIL {sys.argv[1]}")
print(f"ok {sys.argv[1]}: {', '.join(want['order'])}")
PY
}

compare "$here/testdata/keymap-edge.yaml"
real=${KEYMAP_YAML:-$HOME/Documents/personal/projects/zmk-for-crosses/img/crosses.yaml}
if [ -f "$real" ]; then compare "$real"; else echo "skip: $real not found"; fi

# KEYMAP_YAML is the file the app reads; a missing file is a clean error, not a crash
KEYMAP_YAML="$here/testdata/keymap-edge.yaml" "$tmp/menubar" --dump-keymap | grep -q '"Zeta"' || { echo "FAIL KEYMAP_YAML not read"; exit 1; }
echo "ok KEYMAP_YAML"
if KEYMAP_YAML=/nonexistent/crosses.yaml "$tmp/menubar" --dump-keymap 2> "$tmp/err"; then echo "FAIL missing file accepted"; exit 1; fi
grep -q "/nonexistent/crosses.yaml" "$tmp/err" || { echo "FAIL missing file message: $(cat "$tmp/err")"; exit 1; }
echo "ok missing file: $(cat "$tmp/err")"
# herdr's prefix+ctrl+k entry point: posts the toggle and exits at once, without starting an app; under a test-only
# name, so a running Menubar.app does not open or close its window
MENUBAR_KEYMAP_TOGGLE=local.menubar.keymap.toggle.test "$tmp/menubar" --toggle-keymap || { echo "FAIL --toggle-keymap"; exit 1; }
echo "ok --toggle-keymap"
echo "all keymap tests passed"

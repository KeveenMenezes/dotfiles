#!/usr/bin/env bash
# Tests for bin/theme on a copy of the dotfiles with its own HOME and fake herdr, bat and ps (so no running
# herdr or Ghostty is reloaded): the real config and ~/.config/tema are never touched.
#   bash bin/tests/theme.test.sh
set -uo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/theme-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; }
check() { if eval "$2" >"$box/out" 2>&1; then ok "$1"; else fail "$1"; sed 's/^/     /' "$box/out"; fi; }

mkdir -p "$tmp/src" "$tmp/fakebin" "$tmp/log"
(cd "$repo" && tar cf - --exclude .git --exclude target --exclude node_modules .) | tar xf - -C "$tmp/src"
for c in herdr bat ps; do
  printf '#!/bin/sh\nexit 0\n' >"$tmp/fakebin/$c"
  chmod +x "$tmp/fakebin/$c"
done
export PATH="$tmp/fakebin:$PATH"

# Each group of checks gets its own dotfiles copy and HOME, so they run at the same time
setup() { # group
  box="$tmp/$1"
  export HOME="$box/home" DOTFILES_DIR="$box/dot"
  local app="$HOME/Library/Application Support"
  mkdir -p "$HOME/.config/gh-dash" "$app/nushell/autoload" "$app/lazydocker" "$app/lazysql" "$app/resterm"
  cp -R "$tmp/src" "$box/dot"
  # start from Prometheus even when the checkout under test has another theme applied
  theme prometheus >/dev/null || fail "theme prometheus runs"
  cp -R "$box/dot" "$box/base"
}
theme() { bash "$box/dot/bin/theme" "$@"; }
bg() { grep '^background = ' "$box/dot/ghostty/config"; }
glass() { grep -E '^background-(blur|opacity)' "$1/ghostty/config"; }
same() { diff -r "$box/base" "$box/dot"; }

declare -A want=([catppuccin]="#11111c" [kanagawa]="#16161e" [gruvbox]="#1c1610" [zenwritten]="#131211")

one_theme() { # theme
  local t=$1 map
  setup "$t"
  map="$box/dot/themes/$t/map.tsv"
  check "$t: no color repeats and no target is a Prometheus color" \
    '! awk -F"\t" "/^#[0-9a-f]{6}\t/ { print \$1; print \$2 }" "$map" | sort | uniq -d | grep .'
  check "$t applies" 'theme $t'
  check "$t: one background, dark and tinted" '[[ $(bg) == "background = ${want[$t]}" ]]'
  check "$t: glass unchanged" 'diff <(glass "$box/base") <(glass "$box/dot")'
  cp -R "$box/dot" "$box/once"
  check "$t twice changes nothing" 'theme $t && diff -r "$box/once" "$box/dot"'
  check "$t and back is exact" 'theme prometheus && same'
}

all_themes() {
  setup all
  check "prometheus keeps its graphite background" '[[ $(bg) == "background = #101012" ]]'
  if git -C "$repo" show HEAD:ghostty/config >"$box/head" 2>/dev/null; then
    check "prometheus is the committed ghostty/config" 'diff "$box/head" "$box/dot/ghostty/config"'
  fi
  check "no target color is shared by two themes" \
    '! awk -F"\t" "/^#[0-9a-f]{6}\t/ { print \$2 }" "$box"/dot/themes/*/map.tsv | sort | uniq -d | grep .'
  check "through all four and back is exact" 'for t in catppuccin kanagawa gruvbox zenwritten prometheus; do theme $t || exit 1; done; same'
}

generated() {
  setup generate
  check "generate reproduces the committed files" 'theme generate && same'
}

for t in "${!want[@]}"; do one_theme "$t" >"$tmp/log/$t" 2>&1 & done
all_themes >"$tmp/log/all" 2>&1 &
generated >"$tmp/log/generate" 2>&1 &
wait
# claude_verify rewrites tema.json 2 s after a switch: let it finish before the copies go away
sleep 3

cat "$tmp/log/"*
fails=$(cat "$tmp/log/"* | grep -c '^FAIL')
passed=$(cat "$tmp/log/"* | grep -c '^ok ')
((fails == 0 && passed == 29)) && echo "all ok ($passed)" || { echo "$fails failed, $passed of 29 passed"; exit 1; }

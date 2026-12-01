#!/bin/bash
# Dependencies of `task` beyond the usual CLI tools: Graph::Easy draws the change map (task map <id> render).
# Installed from CPAN into ~/.local/perl5 (no root, no cpan setup); task/map.py finds it there. Idempotent.
set -euo pipefail
PREFIX="$HOME/.local/perl5"
VERSION=0.76
URL="https://cpan.metacpan.org/authors/id/S/SH/SHLOMIF/Graph-Easy-$VERSION.tar.gz"

if command -v graph-easy >/dev/null 2>&1 ||
    { [[ -x $PREFIX/bin/graph-easy ]] && PERL5LIB="$PREFIX/lib/perl5" perl -MGraph::Easy -e1 2>/dev/null; }; then
    echo "graph-easy: already installed"
    exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "graph-easy: installing Graph::Easy $VERSION into $PREFIX"
curl -fsSL "$URL" | tar xz -C "$tmp"
cd "$tmp/Graph-Easy-$VERSION"
perl Makefile.PL INSTALL_BASE="$PREFIX" >/dev/null
make >/dev/null
make install >/dev/null
echo "graph-easy: $PREFIX/bin/graph-easy"

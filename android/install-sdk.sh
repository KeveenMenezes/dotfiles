#!/bin/bash

# Android SDK (sem Android Studio) em ~/Library/Android/sdk, o caminho que o nushell/env.nu usa.
# Baixa o command-line tools se faltar e instala platform-tools (adb), build-tools e a plataforma.
# O sdkmanager mostra as licenças do Android SDK para você aceitar.

set -e

SDK="$HOME/Library/Android/sdk"
PACKAGES=("platform-tools" "build-tools;35.0.0" "platforms;android-35")

export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home}"
export ANDROID_HOME="$SDK"

if [ ! -x "$JAVA_HOME/bin/java" ]; then
    echo "Java 17 não encontrado em $JAVA_HOME — rode: brew install openjdk@17" >&2
    exit 1
fi

SDKMANAGER="$SDK/cmdline-tools/latest/bin/sdkmanager"
if [ ! -x "$SDKMANAGER" ]; then
    echo "Baixando Android command-line tools..."
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    # Pega a versão mais nova (e o sha1) no índice oficial do Google
    read -r zip sha < <(curl -fsSL https://dl.google.com/android/repository/repository2-3.xml | python3 -I -c '
import re, sys
best = None
for a in re.findall(r"<archive>(.*?)</archive>", sys.stdin.read(), re.S):
    u = re.search(r"commandlinetools-mac-(\d+)_latest\.zip", a)
    if u:
        n = int(u.group(1))
        if not best or n > best[0]:
            best = (n, u.group(0), re.search(r"<checksum type=\"sha1\">([a-f0-9]+)", a).group(1))
print(best[1], best[2])')
    curl -fsSL "https://dl.google.com/android/repository/$zip" -o "$tmp/clt.zip"
    echo "$sha  $tmp/clt.zip" | shasum -a 1 -c -
    unzip -q "$tmp/clt.zip" -d "$tmp"
    mkdir -p "$SDK/cmdline-tools"
    mv "$tmp/cmdline-tools" "$SDK/cmdline-tools/latest"
fi

echo "Licenças do Android SDK (responda y para aceitar):"
"$SDKMANAGER" --licenses
"$SDKMANAGER" --install "${PACKAGES[@]}"

echo "Pronto: $("$SDK/platform-tools/adb" version | head -1)"

#!/usr/bin/env bash
# Preferências do macOS que combinam com o AeroSpace e com o teclado. Idempotente.
# Algumas só valem depois de sair e entrar de novo na conta (repetição de tecla, Spaces).
set -euo pipefail

# Clicar no papel de parede não esconde as janelas (os vãos do AeroSpace deixam o papel de parede à mostra).
defaults write com.apple.WindowManager EnableStandardClickToShowDesktop -bool false

# Sem o encaixe de janelas do macOS ao arrastar para a borda: quem organiza é o AeroSpace.
defaults write com.apple.WindowManager EnableTilingByEdgeDrag -bool false
defaults write com.apple.WindowManager EnableTopTilingByEdgeDrag -bool false

# "Telas têm Spaces separados" desligado (recomendado pelo AeroSpace; sem monitor externo, não muda nada visível).
defaults write com.apple.spaces spans-displays -bool true

# Spaces não se reordenam sozinhos; Mission Control agrupa janelas por app (recomendado pelo AeroSpace).
defaults write com.apple.dock mru-spaces -bool false
defaults write com.apple.dock expose-group-apps -bool true

# Repetição de tecla mais rápida (hjkl, ⌫). Valores do painel: atraso mínimo 15, velocidade máxima 2.
defaults write -g InitialKeyRepeat -int 12
defaults write -g KeyRepeat -int 2
defaults write -g ApplePressAndHoldEnabled -bool false

killall Dock 2>/dev/null || true
echo "Preferências gravadas. Saia e entre de novo na conta para repetição de tecla e Spaces valerem."

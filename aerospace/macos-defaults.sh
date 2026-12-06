#!/usr/bin/env bash
# macOS preferences that suit AeroSpace, the keyboard and the dark theme. Idempotent.
# Some only take effect after logging out and back in (key repeat, Spaces).
set -euo pipefail

# Clicking the wallpaper doesn't hide the windows (AeroSpace's gaps leave the wallpaper exposed).
defaults write com.apple.WindowManager EnableStandardClickToShowDesktop -bool false

# No macOS window tiling when dragging to the edge: AeroSpace does the arranging.
defaults write com.apple.WindowManager EnableTilingByEdgeDrag -bool false
defaults write com.apple.WindowManager EnableTopTilingByEdgeDrag -bool false

# "Displays have separate Spaces" off (recommended by AeroSpace; without an external display, nothing visible changes).
defaults write com.apple.spaces spans-displays -bool true

# Spaces don't rearrange themselves; Mission Control groups windows by app (recommended by AeroSpace).
defaults write com.apple.dock mru-spaces -bool false
defaults write com.apple.dock expose-group-apps -bool true

# Faster key repeat (hjkl, ⌫). Settings panel values: shortest delay 15, fastest rate 2.
defaults write -g InitialKeyRepeat -int 12
defaults write -g KeyRepeat -int 2
defaults write -g ApplePressAndHoldEnabled -bool false

# Dark mode, with the dark icon and widget style (macOS 26+: Appearance > Icon & widget style > Dark).
defaults write -g AppleInterfaceStyle -string Dark
defaults write -g AppleIconAppearanceTheme -string RegularDark

killall Dock 2>/dev/null || true
echo "Preferences saved. Log out and back in for key repeat and Spaces to take effect."

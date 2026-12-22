#!/bin/bash

# Dotfiles Uninstallation Script
# This script removes symbolic links and restores backups if available

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Get the directory where this script is located
DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo -e "${RED}🗑️  Uninstalling dotfiles...${NC}"

# Function to remove symlink and restore backup
remove_symlink() {
    local target="$1"
    local name="$2"
    
    if [ -L "$target" ]; then
        echo -e "${YELLOW}🔗 Removing symlink: $target${NC}"
        rm "$target"
        
        # Look for most recent backup
        local backup=$(ls -t "${target}.backup."* 2>/dev/null | head -n1)
        if [ -n "$backup" ]; then
            echo -e "${GREEN}📦 Restoring backup: $backup -> $target${NC}"
            mv "$backup" "$target"
        fi
    else
        echo -e "${YELLOW}⚠️  No symlink found for $name at $target${NC}"
    fi
}

# Remove AeroSpace configuration
echo -e "\n${RED}✈️ Removing AeroSpace configuration...${NC}"
remove_symlink "$HOME/.config/aerospace/aerospace.toml" "AeroSpace"

# Remove Ghostty configuration
echo -e "\n${RED}👻 Removing Ghostty configuration...${NC}"
GHOSTTY_CONFIG_DIR="$HOME/.config/ghostty"
remove_symlink "$GHOSTTY_CONFIG_DIR/config" "Ghostty config"
for t in prom-wiki catppuccin kanagawa gruvbox zenwritten; do
    remove_symlink "$GHOSTTY_CONFIG_DIR/themes/$t" "Ghostty $t theme"
done
remove_symlink "$GHOSTTY_CONFIG_DIR/shaders/cursor_warp.glsl" "Ghostty cursor shader"

# Remove herdr configuration
echo -e "\n${RED}🐑 Removing herdr configuration...${NC}"
HERDR_CONFIG_DIR="$HOME/.config/herdr"
remove_symlink "$HERDR_CONFIG_DIR/config.toml" "herdr config"
remove_symlink "$HERDR_CONFIG_DIR/scripts" "herdr scripts"
command -v herdr >/dev/null 2>&1 && herdr plugin unlink keveen.workflow >/dev/null 2>&1 || true

# Remove Claude Code skills linked from this repo (the official herdr skill is not a link and stays)
echo -e "\n${RED}🤖 Removing Claude Code skills...${NC}"
for skill in "$DOTFILES_DIR"/claude/skills/*/; do
    remove_symlink "$HOME/.claude/skills/$(basename "$skill")" "Claude skill $(basename "$skill")"
done

# Take the auto-panes hook out of the Claude Code settings (the other hooks stay)
bash "$DOTFILES_DIR/claude/hooks/apply.sh" --remove || true

# Remove Nushell configuration
echo -e "\n${RED}🐚 Removing Nushell configuration...${NC}"
NU_CONFIG_DIR="$HOME/Library/Application Support/nushell"
remove_symlink "$NU_CONFIG_DIR/config.nu" "Nushell config"
remove_symlink "$NU_CONFIG_DIR/env.nu" "Nushell env"
remove_symlink "$NU_CONFIG_DIR/autoload/direnv.nu" "Nushell direnv hook"
remove_symlink "$NU_CONFIG_DIR/autoload/_fzf_integration.nu" "Nushell fzf integration"

# Remove Starship, atuin, lazygit, git, Colima configuration
echo -e "\n${RED}🚀 Removing Starship, atuin, lazygit, git and Colima configuration...${NC}"
remove_symlink "$HOME/.config/starship.toml" "Starship"
remove_symlink "$HOME/.config/atuin/config.toml" "atuin"
remove_symlink "$HOME/Library/Application Support/lazygit/config.yml" "lazygit"
remove_symlink "$HOME/.local/bin/theme" "theme command"
# Leftover link from before `tema` was renamed to `theme` (only if it points into this repo)
if [ -L "$HOME/.local/bin/tema" ] && [[ "$(readlink "$HOME/.local/bin/tema")" == "$DOTFILES_DIR/"* ]]; then
    echo -e "${YELLOW}🔗 Removing old symlink: $HOME/.local/bin/tema${NC}"
    rm "$HOME/.local/bin/tema"
fi
for cmd in lazysql-kc wsql wsql-write resterm-pick; do
    remove_symlink "$HOME/.local/bin/$cmd" "$cmd command"
done
# orphan-check: the hourly agent stops and goes
launchctl bootout "gui/$(id -u)/local.orphan-check" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/local.orphan-check.plist"
remove_symlink "$HOME/.local/bin/orphan-check" "orphan-check command"
# baton: the watch daemon stops; the binary stays (~/.local/bin/baton, or brew uninstall baton)
command -v baton >/dev/null 2>&1 && { baton watch uninstall >/dev/null 2>&1 || true; }
remove_symlink "$HOME/.local/bin/task" "task command (link to baton)"
remove_symlink "$HOME/.config/baton/config.toml" "baton config"
remove_symlink "$HOME/.local/bin/chrome-open" "chrome-open command"
remove_symlink "$HOME/.local/bin/pr-view" "pr-view command"
remove_symlink "$HOME/.local/bin/kb-ota" "kb-ota command"
remove_symlink "$HOME/.local/bin/herdr-swap" "herdr-swap command"
remove_symlink "$HOME/.config/nvim" "Neovim config"
for t in prom-wiki catppuccin kanagawa gruvbox zenwritten; do
    remove_symlink "$HOME/.config/atuin/themes/$t.toml" "atuin $t theme"
    remove_symlink "$HOME/.config/bat/themes/$t.tmTheme" "bat $t theme"
    remove_symlink "$HOME/Library/Application Support/resterm/themes/$t.toml" "resterm $t theme"
done
remove_symlink "$HOME/.gitconfig" "git config"
remove_symlink "$HOME/.config/git/ignore" "git global ignore"
remove_symlink "$HOME/.colima/_templates/default.yaml" "Colima template"

echo -e "\n${GREEN}✅ Dotfiles uninstallation completed!${NC}"
echo -e "${YELLOW}🔄 You may need to restart applications for changes to take effect.${NC}"
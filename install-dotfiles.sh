#!/usr/bin/env bash
set -euo pipefail
shopt -s dotglob nullglob

GREEN='\033[1;32m'
CYAN='\033[1;36m'
YELLOW='\033[1;33m'
RED='\033[1;31m'
NC='\033[0m'

CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}"
BIN_DIR="$HOME/.local/bin"

declare -A CUSTOM_TARGETS=(
    ["noctalia"]="$STATE_DIR/noctalia"
)

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DIR="$HOME/.dotfiles-backup/$(date +%Y%m%d_%H%M%S)"
BACKUP_USED=0

IGNORE_LIST=("shell" "scripts" "install-dotfiles.sh" "README.md" "LICENSE")

if ! command -v stow >/dev/null 2>&1; then
    echo -e "${RED}Error: GNU Stow is not installed. Install it first (sudo pacman -S stow).${NC}"
    exit 1
fi

is_ignored() {
    local item="$1"
    for ignore in "${IGNORE_LIST[@]}"; do
        if [[ "$ignore" == "$item" ]]; then
            return 0
        fi
    done
    return 1
}

backup_item() {
    local target="$1"
    local rel_path="${target#"$HOME"/}"
    rel_path="${rel_path#/}"
    local backup_dest="$BACKUP_DIR/$rel_path"

    mkdir -p "$(dirname "$backup_dest")"
    mv "$target" "$backup_dest"
    BACKUP_USED=1
    echo -e "${YELLOW}-> Backed up: $target -> $backup_dest${NC}"
}

clean_or_backup_link() {
    local dest="$1"
    local expected_src="$2"
    local raw_target link_target src_real

    raw_target=$(readlink "$dest" 2>/dev/null || true)
    link_target=$(readlink -f "$dest" 2>/dev/null || true)
    src_real=$(readlink -f "$expected_src" 2>/dev/null || true)

    if [ ! -e "$dest" ] || [[ "$link_target" == "$DOTFILES_DIR"* ]]; then
        if [[ "$link_target" != "$src_real" || "$raw_target" == /* ]]; then
            rm "$dest"
        fi
    else
        backup_item "$dest"
    fi
}

backup_conflicts() {
    local src_dir="$1"
    local dest_dir="$2"
    local item name dest

    for item in "$src_dir"/*; do
        name=$(basename "$item")
        if [[ "$name" == ".git" ]]; then
            continue
        fi
        dest="$dest_dir/$name"

        if [ -L "$dest" ]; then
            clean_or_backup_link "$dest" "$item"
        elif [ -d "$item" ] && [ -d "$dest" ]; then
            backup_conflicts "$item" "$dest"
        elif [ -e "$dest" ]; then
            backup_item "$dest"
        fi
    done
}

echo -e "${CYAN}Starting dotfiles installation with Stow...${NC}"
mkdir -p "$CONF_DIR" "$BIN_DIR"

echo -e "${CYAN}-> Stowing config packages into $CONF_DIR...${NC}"

for item_path in "$DOTFILES_DIR"/*; do
    pkg=$(basename "$item_path")

    if [[ "$pkg" == .* ]] || is_ignored "$pkg" || [ ! -d "$item_path" ]; then
        continue
    fi

    if [ -d "$item_path/.config" ]; then
        echo -e "${RED}-> Skipping '$pkg': still contains nested '.config/'. Flatten it first.${NC}"
        continue
    fi

    target="${CUSTOM_TARGETS[$pkg]:-$CONF_DIR/$pkg}"

    # Migra symlinks de directorio completos creados por el script anterior
    if [ -L "$target" ]; then
        link_target=$(readlink -f "$target" 2>/dev/null || true)
        if [ ! -e "$target" ] || [[ "$link_target" == "$DOTFILES_DIR"* ]]; then
            rm "$target"
        else
            backup_item "$target"
        fi
    elif [ -f "$target" ]; then
        backup_item "$target"
    fi

    mkdir -p "$target"
    backup_conflicts "$item_path" "$target"

    stow --no-folding -d "$DOTFILES_DIR" -t "$target" -R "$pkg"
    echo -e "${GREEN}-> Stowed: $pkg${NC}"
done

echo -e "${CYAN}-> Stowing Shell configurations into $HOME...${NC}"

for sub in bash zsh; do
    if [ -d "$DOTFILES_DIR/shell/$sub" ]; then
        backup_conflicts "$DOTFILES_DIR/shell/$sub" "$HOME"
        stow --no-folding -d "$DOTFILES_DIR/shell" -t "$HOME" -R "$sub"
        echo -e "${GREEN}-> Stowed: shell/$sub${NC}"
    fi
done

HAS_LOOSE_SHELL_FILES=0
if [ -d "$DOTFILES_DIR/shell" ]; then
    for item in "$DOTFILES_DIR/shell"/*; do
        if [ -f "$item" ]; then
            HAS_LOOSE_SHELL_FILES=1
            dest="$HOME/$(basename "$item")"
            if [ -L "$dest" ]; then
                clean_or_backup_link "$dest" "$item"
            elif [ -e "$dest" ]; then
                backup_item "$dest"
            fi
        fi
    done

    if [ "$HAS_LOOSE_SHELL_FILES" -eq 1 ]; then
        stow --no-folding -d "$DOTFILES_DIR" -t "$HOME" --ignore='^(bash|zsh)$' -R shell
        echo -e "${GREEN}-> Stowed: shell (root files)${NC}"
    fi
fi

echo -e "${CYAN}-> Linking custom scripts into $BIN_DIR...${NC}"

SCRIPTS_DIR="$DOTFILES_DIR/scripts"
if [ -d "$SCRIPTS_DIR" ]; then
    for script in "$SCRIPTS_DIR"/*.sh; do
        chmod +x "$script"
        base=$(basename "$script" .sh)
        link_name="${base//_/-}"
        ln -sfn "$script" "$BIN_DIR/$link_name"
        echo -e "${GREEN}-> Linked script: $link_name${NC}"
    done
fi

if [ "$BACKUP_USED" -eq 1 ]; then
    echo -e "${YELLOW}Backups of conflicting files were saved to: $BACKUP_DIR${NC}"
fi

echo -e "${GREEN}Installation complete!${NC}"

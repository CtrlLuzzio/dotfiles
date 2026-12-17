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
SHARE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
BIN_DIR="$HOME/.local/bin"
DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DIR="$HOME/.dotfiles-backup/$(date +%Y%m%d_%H%M%S)"
BACKUP_USED=0

IGNORE_LIST=("shell" "scripts" "install-dotfiles.sh" "README.md" "LICENSE")

# Paquetes planos cuyo destino único NO es ~/.config/<paquete>
declare -A CUSTOM_TARGETS=(
    ["noctalia"]="$STATE_DIR/noctalia"
)

# Paquetes divididos en subcarpetas hacia múltiples directorios XDG.
# El paquete padre se excluye automáticamente del bucle normal.
# Si mueves un paquete aquí, quítalo de CUSTOM_TARGETS.
declare -A SPLIT_PACKAGES=(
    # ["noctalia/config"]="$CONF_DIR/noctalia"
    # ["noctalia/state"]="$STATE_DIR/noctalia"
    # ["noctalia/share"]="$SHARE_DIR/noctalia"
)

if ! command -v stow >/dev/null 2>&1; then
    echo -e "${RED}Error: GNU Stow is not installed. Install it first (sudo pacman -S stow).${NC}"
    exit 1
fi

# Registra automáticamente los paquetes padre de SPLIT_PACKAGES y valida colisiones
declare -A SPLIT_PARENTS=()
if (( ${#SPLIT_PACKAGES[@]} > 0 )); then
    for split_key in "${!SPLIT_PACKAGES[@]}"; do
        if [[ "$split_key" != */* ]]; then
            echo -e "${RED}Error: Invalid SPLIT_PACKAGES key '$split_key'. Expected format: 'package/subdir'.${NC}"
            exit 1
        fi
        parent="${split_key%%/*}"
        if [[ -n "${CUSTOM_TARGETS[$parent]:-}" ]]; then
            echo -e "${RED}Error: '$parent' is defined in both CUSTOM_TARGETS and SPLIT_PACKAGES. Keep it in only one.${NC}"
            exit 1
        fi
        SPLIT_PARENTS["$parent"]=1
    done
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
        if [[ "$name" == ".git" || "$name" == ".gitkeep" ]]; then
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

stow_package() {
    local stow_dir="$1"
    local pkg_name="$2"
    local target="$3"
    local label="${4:-$pkg_name}"
    local src_path="$stow_dir/$pkg_name"

    if [ ! -d "$src_path" ]; then
        echo -e "${YELLOW}-> Skipping '$label': directory not found ($src_path).${NC}"
        return 0
    fi

    if [ -d "$src_path/.config" ]; then
        echo -e "${RED}-> Skipping '$label': still contains nested '.config/'. Flatten it first.${NC}"
        return 0
    fi

    # Migra symlinks de directorio completos creados por scripts anteriores
    if [ -L "$target" ]; then
        local link_target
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
    backup_conflicts "$src_path" "$target"

    stow --no-folding -d "$stow_dir" -t "$target" --ignore='^\.gitkeep$' -R "$pkg_name"
    echo -e "${GREEN}-> Stowed: $label -> $target${NC}"
}

echo -e "${CYAN}Starting dotfiles installation with Stow...${NC}"
mkdir -p "$CONF_DIR" "$STATE_DIR" "$SHARE_DIR" "$BIN_DIR"

echo -e "${CYAN}-> Stowing config packages...${NC}"

for item_path in "$DOTFILES_DIR"/*; do
    pkg=$(basename "$item_path")

    if [[ "$pkg" == .* ]] || is_ignored "$pkg" || [[ -n "${SPLIT_PARENTS[$pkg]:-}" ]] || [ ! -d "$item_path" ]; then
        continue
    fi

    target="${CUSTOM_TARGETS[$pkg]:-$CONF_DIR/$pkg}"
    stow_package "$DOTFILES_DIR" "$pkg" "$target" "$pkg"
done

if (( ${#SPLIT_PACKAGES[@]} > 0 )); then
    echo -e "${CYAN}-> Stowing split XDG packages...${NC}"
    mapfile -t sorted_split_keys < <(printf '%s\n' "${!SPLIT_PACKAGES[@]}" | sort)

    for split_key in "${sorted_split_keys[@]}"; do
        stow_dir="$DOTFILES_DIR/$(dirname "$split_key")"
        sub_pkg="$(basename "$split_key")"
        stow_package "$stow_dir" "$sub_pkg" "${SPLIT_PACKAGES[$split_key]}" "$split_key"
    done
fi

echo -e "${CYAN}-> Stowing Shell configurations into $HOME...${NC}"

for sub in bash zsh; do
    if [ -d "$DOTFILES_DIR/shell/$sub" ]; then
        backup_conflicts "$DOTFILES_DIR/shell/$sub" "$HOME"
        stow --no-folding -d "$DOTFILES_DIR/shell" -t "$HOME" --ignore='^\.gitkeep$' -R "$sub"
        echo -e "${GREEN}-> Stowed: shell/$sub${NC}"
    fi
done

HAS_LOOSE_SHELL_FILES=0
if [ -d "$DOTFILES_DIR/shell" ]; then
    for item in "$DOTFILES_DIR/shell"/*; do
        if [ -f "$item" ] && [[ "$(basename "$item")" != ".gitkeep" ]]; then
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
        stow --no-folding -d "$DOTFILES_DIR" -t "$HOME" --ignore='^(bash|zsh|\.gitkeep)$' -R shell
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
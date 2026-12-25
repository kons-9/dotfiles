#!/usr/bin/env bash
set -euo pipefail

if [ "${NO_SUDO:-0}" != "1" ]; then
    sudo apt-get update && sudo apt-get upgrade -y
    sudo apt-get install -y \
        git libssl-dev build-essential pkg-config curl unzip zsh tmux xclip
fi

if ! command -v chezmoi >/dev/null 2>&1; then
    sh -c "$(curl -fsLS get.chezmoi.io)" -- -b "$HOME/.local/bin"
fi

if ! command -v mise >/dev/null 2>&1; then
    curl -fsSL https://mise.run | sh
fi


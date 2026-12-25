#!/usr/bin/env bash
set -euo pipefail

if [ "${NO_SUDO:-0}" != "1" ]; then
    sudo pacman -Syu --noconfirm
    sudo pacman -S --noconfirm --needed \
        git pkg-config openssl curl wget unzip zsh tmux gcc xclip chezmoi mise
fi

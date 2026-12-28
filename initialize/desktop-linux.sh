#!/usr/bin/env bash
set -euo pipefail

if [ "${NO_SUDO:-0}" = 1 ]; then
    echo 'Skipping desktop package installation (NO_SUDO=1).'
    exit 0
fi

if [ -f /etc/arch-release ]; then
    sudo pacman -S --needed --noconfirm sway wofi alacritty pkgconf
    if pacman -Si kanata >/dev/null 2>&1; then
        sudo pacman -S --needed --noconfirm kanata
    fi
elif [ -f /etc/lsb-release ] || [ -f /etc/debian_version ]; then
    sudo apt-get install -y sway wofi alacritty libudev-dev pkg-config
    if apt-cache show kanata >/dev/null 2>&1; then
        sudo apt-get install -y kanata
    fi
elif [ -f /etc/fedora-release ]; then
    sudo dnf install -y sway wofi alacritty systemd-devel pkgconf-pkg-config
    if dnf list --available kanata >/dev/null 2>&1; then
        sudo dnf install -y kanata
    fi
fi

if ! command -v kanata >/dev/null 2>&1; then
    echo 'Kanata is unavailable in the configured repositories. See https://github.com/jtroo/kanata/blob/main/docs/setup-linux.md'
fi

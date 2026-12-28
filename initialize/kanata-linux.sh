#!/usr/bin/env bash
set -euo pipefail

[[ $(uname -s) == Linux ]] || exit 0
grep -qi microsoft /proc/sys/kernel/osrelease && exit 0
export PATH="$HOME/.local/bin:$PATH"
command -v kanata >/dev/null 2>&1 && exit 0

# mise の Rust を使い、ディストリビューションにパッケージがない場合に導入する。
mise exec -- cargo install --locked --root "$HOME/.local" kanata

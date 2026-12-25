export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"

export ZDOTDIR="$XDG_CONFIG_HOME/zsh"

export CARGO_HOME="$XDG_DATA_HOME/rust/cargo"
export RUSTUP_HOME="$XDG_DATA_HOME/rust/rustup"
export PYTHONSTARTUP="$XDG_CONFIG_HOME/python/startup.py"
export NVM_DIR="$XDG_CONFIG_HOME/nvm"
export SHELDON_CONFIG_DIR="$ZDOTDIR/sheldon"
export SHELDON_CONFIG_FILE="$ZDOTDIR/sheldon/plugins.toml"
export DENO_INSTALL="$XDG_DATA_HOME/deno"

export PATH="$HOME/.local/bin:$DENO_INSTALL/bin:$PATH"

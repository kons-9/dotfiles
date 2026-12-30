#!/bin/sh
# Dedicated SSH tab for POSIX systems: attaches/creates a tmux session and
# stays locked on disconnect/failure so local commands cannot run by mistake.
set -eu

target=${1:?missing ssh host}
raw_session=${2:-main}
session=$(printf '%s' "$raw_session" | tr -c 'A-Za-z0-9_-' '_')
[ -n "$session" ] || session=main
remote_cmd="if command -v tmux >/dev/null 2>&1; then exec tmux new-session -A -s '$session'; else exec \"\${SHELL:-/bin/sh}\" -l; fi"

set_wezterm_var() {
    [ -n "${WEZTERM_PANE-}" ] || return 0
    b64=$(printf '%s' "$2" | base64 | tr -d '\r\n')
    printf '\033]1337;SetUserVar=%s=%s\007' "$1" "$b64"
}

read_key() {
    saved=$(stty -g 2>/dev/null || true)
    if [ -n "$saved" ]; then
        stty -icanon -echo min 1 time 0 2>/dev/null || true
    fi
    ch=$(dd bs=1 count=1 2>/dev/null || true)
    if [ -n "$saved" ]; then
        stty "$saved" 2>/dev/null || true
    fi
    printf '%s' "$ch"
}

set_wezterm_var GOTO_SSH_HOST "$target"

while :; do
    set_wezterm_var GOTO_SSH 1
    code=0
    ssh -t "$target" "$remote_cmd" || code=$?
    set_wezterm_var GOTO_SSH disconnected
    printf '\n\033[31m[SSH disconnected: %s (%s, exit %d)]  Enter/r: reconnect | Ctrl+B R: reconnect all | q: close\033[0m\n' "$target" "$session" "$code"
    while :; do
        key=$(read_key)
        case "$key" in
            "" | r | R | "$(printf '\r')" | "$(printf '\n')")
                break
                ;;
            q | Q)
                exit 0
                ;;
        esac
    done
done

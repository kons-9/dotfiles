# Set a pane-local marker around the native ssh client.
if [[ -n ${WEZTERM_PANE-} || ${TERM_PROGRAM-} == WezTerm ]]; then
    function ssh {
        if [[ ! -t 1 ]]; then
            command ssh "$@"
            return
        fi
        {
            printf '\033]1337;SetUserVar=GOTO_SSH=MQ==\007'
            command ssh "$@"
        } always {
            printf '\033]1337;SetUserVar=GOTO_SSH=MA==\007'
        }
    }
fi

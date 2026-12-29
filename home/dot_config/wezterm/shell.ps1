# Set a pane-local marker around the native ssh client; no host name is sent.
if ($env:WEZTERM_PANE) {
    function global:ssh {
        $client = Get-Command ssh.exe -CommandType Application -TotalCount 1 -ErrorAction Stop
        if ([Console]::IsOutputRedirected) {
            & $client.Source @args
            return
        }
        $esc = [char]27
        $bell = [char]7
        try {
            [Console]::Write("${esc}]1337;SetUserVar=GOTO_SSH=MQ==${bell}")
            & $client.Source @args
        } finally {
            [Console]::Write("${esc}]1337;SetUserVar=GOTO_SSH=MA==${bell}")
        }
    }
}

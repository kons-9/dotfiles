param(
    [Parameter(Mandatory = $true)][string]$SshHost,
    [string]$Session = "main"
)

function Set-WezTermVar {
    param([string]$Name, [string]$Value)
    if (-not $env:WEZTERM_PANE) { return }
    $esc = [char]27
    $bell = [char]7
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Value))
    [Console]::Write("${esc}]1337;SetUserVar=${Name}=${b64}${bell}")
}

$client = Get-Command ssh.exe -CommandType Application -TotalCount 1 -ErrorAction Stop
$safeSession = ($Session -replace '[^A-Za-z0-9_-]', '_')
if (-not $safeSession) { $safeSession = 'main' }
$remoteCmd = "if command -v tmux >/dev/null 2>&1; then exec tmux new-session -A -s '$safeSession'; else exec `"`${SHELL:-/bin/sh}`" -l; fi"

Set-WezTermVar 'GOTO_SSH_HOST' $SshHost
while ($true) {
    Set-WezTermVar 'GOTO_SSH' '1'
    & $client.Source -t $SshHost $remoteCmd
    $code = $LASTEXITCODE
    Set-WezTermVar 'GOTO_SSH' 'disconnected'
    Write-Host ""
    Write-Host ("[SSH disconnected: {0} ({1}, exit {2})]  Enter/r: reconnect | Ctrl+B R: reconnect all | q: close" -f $SshHost, $safeSession, $code) -ForegroundColor Red
    while ($true) {
        $key = [Console]::ReadKey($true)
        if ($key.Key -eq 'Enter' -or $key.KeyChar -eq 'r' -or $key.KeyChar -eq 'R') {
            break
        }
        if ($key.KeyChar -eq 'q' -or $key.KeyChar -eq 'Q') {
            exit 0
        }
    }
}

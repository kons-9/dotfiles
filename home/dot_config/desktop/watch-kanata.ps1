# Keep a single observer per user and record why Kanata exited when possible.
$ErrorActionPreference = 'Stop'
$logDir = Join-Path $env:LOCALAPPDATA 'dotfiles-desktop'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir 'Kanata.lifecycle.log'

function Write-KanataLog([string]$message) {
    Add-Content -LiteralPath $log -Value ('{0:yyyy-MM-ddTHH:mm:ssK} {1}' -f (Get-Date), $message) -Encoding UTF8
}

try {
    $lock = [IO.File]::Open((Join-Path $logDir 'Kanata.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
} catch [IO.IOException] {
    return # Another observer already owns the lock.
}
try {
    $process = Get-Process -Name 'kanata_windows_gui_winIOv2*' -ErrorAction SilentlyContinue | Select-Object -First 1
    $started = -not $process
    if ($started) {
        $config = Join-Path $HOME '.config\kanata\kanata.kbd'
        if (-not (Test-Path -LiteralPath $config -PathType Leaf)) { throw "Config not found: $config" }
        $exe = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\jtroo.kanata_gui_*\kanata_windows_gui_winIOv2_x64.exe" -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $exe) { throw 'Kanata WinIOv2 GUI executable not found' }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
        $stdout = Join-Path $logDir "Kanata-$stamp.stdout.log"
        $stderr = Join-Path $logDir "Kanata-$stamp.stderr.log"
        Write-KanataLog "Launching exe=$($exe.FullName); config=$config; stdout=$stdout; stderr=$stderr"
        $process = Start-Process -FilePath $exe.FullName `
            -ArgumentList ('--cfg "{0}" --no-wait --emergency-exit-code 42' -f $config) `
            -WorkingDirectory $logDir -WindowStyle Hidden `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
    }

    $id = $process.Id
    # Open a handle now so exit information survives after the process is gone.
    $null = $process.Handle
    $mode = if ($started) { 'Started' } else { 'Attached to existing' }
    Write-KanataLog "$mode Kanata (PID $id)"
    $process.WaitForExit()
    $code = $process.ExitCode
    $reason = if ($started -and $code -eq 42) { 'emergency shortcut (left Ctrl+Space+Esc)' }
        elseif ($code -eq 0) { 'normal exit; trigger unknown' }
        else { 'non-zero exit' }
    Write-KanataLog "Kanata exited (PID $id, code $code): $reason"
} catch {
    Write-KanataLog "Observer error: $_"
} finally {
    if ($process) { $process.Dispose() }
    $lock.Dispose()
}

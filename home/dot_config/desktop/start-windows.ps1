# Start the desktop tools once per Windows login.
$ErrorActionPreference = 'Stop'
$logDir = Join-Path $env:LOCALAPPDATA 'dotfiles-desktop'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$log = Join-Path $logDir 'startup.log'

function Start-DesktopTool($name, $processPattern, $paths, $arguments, $useShellExecute = $false) {
    try {
        if (Get-Process -Name $processPattern -ErrorAction SilentlyContinue) {
            Write-Host "$name is already running"
            Add-Content $log "$(Get-Date -Format s) $name already running"
            return
        }
        $exe = $paths | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1
        if (-not $exe) { throw 'Executable not found' }
        $options = @{ FilePath = $exe; WindowStyle = 'Hidden' }
        if ($arguments) { $options.ArgumentList = $arguments }
        # Start-Process の成功だけでは、設定エラーで直後に終了した場合を検出できない。
        if ($useShellExecute) {
            # uiAccess アプリは ShellExecute で起動する必要がある。
            # 標準出力の転送とは併用できない。RunAs（管理者昇格）ではない。
            $options.Verb = 'Open'
        } else {
            $options.RedirectStandardOutput = Join-Path $logDir "$name.stdout.log"
            $options.RedirectStandardError = Join-Path $logDir "$name.stderr.log"
        }
        $process = Start-Process @options -PassThru
        if ($process -and $process.WaitForExit(2000)) {
            throw "Exited immediately (code $($process.ExitCode))"
        }
        Write-Host "Started $name"
        Add-Content $log "$(Get-Date -Format s) Started $name (PID $($process.Id))"
    } catch {
        Write-Warning "$name failed: $_"
        Add-Content $log "$(Get-Date -Format s) $name failed: $_"
    }
}

$kanataObserver = Join-Path $PSScriptRoot 'watch-kanata.ps1'
if (Test-Path -LiteralPath $kanataObserver -PathType Leaf) {
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -WindowStyle Hidden `
        -ArgumentList ('-NoLogo -NoProfile -NonInteractive -File "{0}"' -f $kanataObserver)
} else {
    Write-Warning 'Kanata observer is missing; run chezmoi apply.'
    Add-Content $log "$(Get-Date -Format s) Kanata observer missing"
}

$glaze = Join-Path $env:ProgramFiles 'glzr.io\GlazeWM\glazewm.exe'
Start-DesktopTool 'GlazeWM' 'glazewm' @($glaze) $null $true

$tacky = Join-Path $env:LOCALAPPDATA 'Programs\tacky-borders\tacky-borders.exe'
Start-DesktopTool 'Tacky Borders' 'tacky-borders' @($tacky) $null

# Apex blocks AutoHotkey, so leave the pointer script stopped during a game.
if (-not (Get-Process -Name 'r5apex*' -ErrorAction SilentlyContinue)) {
    $ahk = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\AutoHotkey\v2\AutoHotkey64.exe'),
        (Join-Path $env:ProgramFiles 'AutoHotkey\v2\AutoHotkey64.exe')
    )
    $pointer = Join-Path $HOME 'pointer.ahk'
    if (Test-Path $pointer) {
        Start-DesktopTool 'Pointer' 'AutoHotkey*' $ahk ('"{0}"' -f $pointer)
    } else {
        Write-Warning 'Pointer configuration is missing; run chezmoi apply.'
        Add-Content $log "$(Get-Date -Format s) Pointer configuration missing"
    }
}

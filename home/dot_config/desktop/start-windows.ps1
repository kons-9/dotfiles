# Start the desktop tools once per Windows login.
$ErrorActionPreference = 'Stop'
$logDir = Join-Path $env:LOCALAPPDATA 'dotfiles-desktop'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$log = Join-Path $logDir 'startup.log'

function Start-DesktopTool($name, $processPattern, $paths, $arguments) {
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
        Start-Process @options
        Write-Host "Started $name"
        Add-Content $log "$(Get-Date -Format s) Started $name"
    } catch {
        Add-Content $log "$(Get-Date -Format s) $name failed: $_"
    }
}

$kanata = @(Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\jtroo.kanata_gui_*\kanata_windows_gui_winIOv2_x64.exe" -File -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
$config = Join-Path $HOME '.config\kanata\kanata.kbd'
Start-DesktopTool 'Kanata' 'kanata_windows_gui*' $kanata ('-c "{0}"' -f $config)

$glaze = Join-Path $env:ProgramFiles 'glzr.io\GlazeWM\glazewm.exe'
Start-DesktopTool 'GlazeWM' 'glazewm' @($glaze) $null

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

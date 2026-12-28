# Register a per-user startup shortcut. The target is installed by chezmoi.
$ErrorActionPreference = 'Stop'
$startup = [Environment]::GetFolderPath('Startup')
$runner = Join-Path $HOME '.config\desktop\start-windows.ps1'
$shortcut = Join-Path $startup 'Dotfiles Desktop.lnk'
$shell = New-Object -ComObject WScript.Shell
$link = $shell.CreateShortcut($shortcut)
$link.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$link.Arguments = '-NoProfile -WindowStyle Hidden -File "{0}"' -f $runner
$link.WorkingDirectory = $HOME
$link.Save()
Write-Host "Registered desktop startup: $shortcut"

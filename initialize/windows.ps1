# Windows 向け初期化スクリプト (PowerShell)
# WinGet で基本ツールを揃え、mise の shim とユーザーの bin を PATH に加える。
$ErrorActionPreference = "Stop"

winget install --id Git.Git -e --accept-source-agreements --accept-package-agreements
winget install --id twpayne.chezmoi -e --accept-source-agreements --accept-package-agreements
winget install --id jdx.mise -e --accept-source-agreements --accept-package-agreements
winget install --id jtroo.kanata_gui -e --no-upgrade --accept-source-agreements --accept-package-agreements
winget install --id glzr-io.glazewm -e --no-upgrade --accept-source-agreements --accept-package-agreements
winget install --id wez.wezterm -e --no-upgrade --accept-source-agreements --accept-package-agreements
winget install --id DEVCOM.JetBrainsMonoNerdFont -e --no-upgrade --accept-source-agreements --accept-package-agreements
& (Join-Path $PSScriptRoot 'tacky-borders.ps1')
winget install --id AutoHotkey.AutoHotkey -e --no-upgrade --accept-source-agreements --accept-package-agreements
& (Join-Path $PSScriptRoot 'desktop-startup.ps1')
$desktopRunner = Join-Path $HOME '.config\desktop\start-windows.ps1'
if (Test-Path $desktopRunner) {
    & powershell.exe -NoProfile -File $desktopRunner
} else {
    Write-Host 'Desktop tools will start after chezmoi apply.'
}

# mise の gh、pi などを PowerShell から実行できるようにする
$miseShims = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'mise\shims'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (($userPath -split ';') -notcontains $miseShims) {
    [Environment]::SetEnvironmentVariable('Path', "$miseShims;$userPath", 'User')
    Write-Host "Added $miseShims to user PATH (restart shell to take effect)"
}

# chezmoi が配置する Windows 用ラッパーを PowerShell / cmd から実行できるようにする。
$userBin = Join-Path $HOME 'bin'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$pathEntries = @($userPath -split ';' | Where-Object { $_ })
if ($pathEntries -notcontains $userBin) {
    [Environment]::SetEnvironmentVariable('Path', (($pathEntries + $userBin) -join ';'), 'User')
    Write-Host "Added $userBin to user PATH (restart shell to take effect)"
}

# Neovim などで ~/.config を Linux と共通化するため XDG_CONFIG_HOME を設定
if (-not [Environment]::GetEnvironmentVariable("XDG_CONFIG_HOME", "User")) {
    [Environment]::SetEnvironmentVariable("XDG_CONFIG_HOME", "$env:USERPROFILE\.config", "User")
    Write-Host "Set XDG_CONFIG_HOME=$env:USERPROFILE\.config (restart shell to take effect)"
}

Write-Host "Initialization completed! Run 'chezmoi init --source . --apply' and 'mise install'."

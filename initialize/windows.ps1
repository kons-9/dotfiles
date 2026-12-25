# Windows 向け初期化スクリプト (PowerShell)
$ErrorActionPreference = "Stop"

winget install --id Git.Git -e --accept-source-agreements --accept-package-agreements
winget install --id twpayne.chezmoi -e --accept-source-agreements --accept-package-agreements
winget install --id jdx.mise -e --accept-source-agreements --accept-package-agreements

# Neovim などで ~/.config を Linux と共通化するため XDG_CONFIG_HOME を設定
if (-not [Environment]::GetEnvironmentVariable("XDG_CONFIG_HOME", "User")) {
    [Environment]::SetEnvironmentVariable("XDG_CONFIG_HOME", "$env:USERPROFILE\.config", "User")
    Write-Host "Set XDG_CONFIG_HOME=$env:USERPROFILE\.config (restart shell to take effect)"
}

Write-Host "Initialization completed! Run 'chezmoi init --source . --apply' and 'mise install'."

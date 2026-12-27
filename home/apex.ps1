# Apex 起動中だけ、この設定の pointer.ahk を終了する。
# Steam 版用。終了後は元々動いていた pointer.ahk を再起動する。
$ErrorActionPreference = 'Stop'
$log = Join-Path $env:TEMP 'apex-launch.log'
function Write-LaunchLog($message) {
    Add-Content -LiteralPath $log -Value ('{0} {1}' -f (Get-Date -Format s), $message)
}
trap {
    Write-LaunchLog ($_ | Out-String)
    throw
}
Write-LaunchLog 'Apex launcher started'
$pointer = Join-Path $PSScriptRoot 'pointer.ahk'
$sourcePointer = Join-Path $HOME 'Dev\dotfiles\home\pointer.ahk'
$ahk = @(Get-CimInstance Win32_Process | Where-Object { $_.Name -match '^AutoHotkey.*\.exe$' })
$pointerProcesses = @($ahk | ForEach-Object {
    $process = $_
    foreach ($path in @($pointer, $sourcePointer)) {
        if ($process.CommandLine -and $process.CommandLine.IndexOf($path, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            [PSCustomObject]@{ Process = $process; ScriptPath = $path }
            break
        }
    }
})
if ($ahk.Count -ne $pointerProcesses.Count) {
    throw '別の AutoHotkey が動作しています。終了してから再実行してください。'
}
if (Get-Process -Name 'r5apex*' -ErrorAction SilentlyContinue) {
    throw 'Apex はすでに起動しています。'
}
$restore = @()
try {
    foreach ($entry in $pointerProcesses) {
        $process = $entry.Process
        if (-not $process.ExecutablePath) { throw 'AutoHotkey の実行パスを取得できません。' }
        Stop-Process -Id $process.ProcessId -ErrorAction Stop
        $restore += [PSCustomObject]@{ Exe = $process.ExecutablePath; ScriptPath = $entry.ScriptPath }
    }
    Start-Process 'steam://rungameid/1172470'
    Write-LaunchLog 'Steam launch requested'
    # Steam の起動待ち。時間内に起動しなければポインターを戻す。
    $deadline = (Get-Date).AddMinutes(5)
    $game = $null
    do {
        Start-Sleep -Seconds 2
        $game = Get-Process -Name 'r5apex*' -ErrorAction SilentlyContinue
    } until ($game -or (Get-Date) -ge $deadline)
    if (-not $game) { throw 'Apex の起動を確認できませんでした。' }
    Write-LaunchLog 'Apex process detected'
    while (Get-Process -Name 'r5apex*' -ErrorAction SilentlyContinue) {
        Start-Sleep -Seconds 3
    }
} finally {
    foreach ($entry in $restore) {
        Start-Process -FilePath $entry.Exe -ArgumentList ('"{0}"' -f $entry.ScriptPath)
    }
}

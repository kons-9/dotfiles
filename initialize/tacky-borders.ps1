$ErrorActionPreference = 'Stop'
$version = '1.6.0'
$expectedHash = 'EB75AD4B6B22935F6CEB2E12E36C55BCDF907176953EB47EC7038E4B60A48F23'
$installDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs\tacky-borders'
$exe = Join-Path $installDir 'tacky-borders.exe'
if (Test-Path $exe) {
    Write-Host "Tacky Borders is already installed at $exe"
    return
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $zip = Join-Path $temp 'release.zip'
    Invoke-WebRequest "https://github.com/luke-you/tacky-borders/releases/download/v$version/tacky-borders-v$version.zip" -OutFile $zip
    if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $expectedHash) { throw 'Checksum mismatch' }
    Expand-Archive $zip -DestinationPath (Join-Path $temp 'expanded')
    New-Item -ItemType Directory -Path $installDir -Force | Out-Null
    Copy-Item (Join-Path $temp 'expanded\tacky-borders.exe') $exe
    Write-Host "Installed Tacky Borders at $exe"
} finally {
    $resolvedTemp = [IO.Path]::GetFullPath($temp)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if ($resolvedTemp.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
        (Split-Path $resolvedTemp -Leaf) -match '^[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $resolvedTemp -Recurse -Force
    }
}

$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $PSScriptRoot
$AppDir = Join-Path $RootDir "app"
$CoreDir = Join-Path $RootDir "core"
$OutDir = Join-Path $AppDir "windows"
$Dll = Join-Path $OutDir "unigate_core.dll"
$Header = Join-Path $OutDir "unigate_core.h"

Push-Location $CoreDir
try {
    $env:CGO_ENABLED = "1"
    $env:GOOS = "windows"
    $env:GOARCH = "amd64"
    go build -buildmode=c-shared -trimpath -tags "unigate_cshared unigate_desktop with_singbox with_quic with_wireguard with_utls" -ldflags="-s -w" -o $Dll ./cmd/unigate-core
    Write-Host "Wrote $Dll and $Header"
    Write-Host "Copy unigate_core.dll next to unigate.exe (same folder) so FfiCoreBridge can load it."
}
finally {
    Pop-Location
}

# Build the UniGate Go core as a Windows c-shared DLL:
#   app/windows/unigate_core.dll (+ unigate_core.h)
# FFI API: UniGate* exports (see core/cmd/unigate-core/README.md).
#
# Requirements (native Windows build): Go >= 1.26 and a MinGW-w64 GCC
# (cgo). Install e.g. via MSYS2: pacman -S mingw-w64-x86_64-gcc, then put
# C:\msys64\mingw64\bin on PATH; or scoop install mingw.
# Cross-compiling from Linux/macOS: use scripts/build-core.sh shared
# with GOOS=windows and CC=x86_64-w64-mingw32-gcc instead.
#
# Usage: .\scripts\build_windows_core.ps1 [-OutDir <dir>] [-Arch amd64|arm64]
param(
    [string]$OutDir = "",
    [ValidateSet("amd64", "arm64")]
    [string]$Arch = "amd64"
)

$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $PSScriptRoot
$CoreDir = Join-Path $RootDir "core"
if ($OutDir -eq "") {
    $OutDir = Join-Path $RootDir "app\windows"
}
$Dll = Join-Path $OutDir "unigate_core.dll"
$Header = Join-Path $OutDir "unigate_core.h"
$Tags = "unigate_cshared unigate_desktop with_singbox with_quic with_wireguard with_utls"

function Fail($Message) {
    Write-Host "error: $Message" -ForegroundColor Red
    exit 1
}

if (-not (Get-Command go -ErrorAction SilentlyContinue)) {
    Fail "Go not found in PATH. Install Go >= 1.26 from https://go.dev/dl/ and retry."
}
$Gcc = Get-Command gcc -ErrorAction SilentlyContinue
if (-not $Gcc) {
    Fail "gcc (MinGW-w64) not found in PATH; cgo needs it to build the DLL. Install MSYS2 (https://www.msys2.org), run: pacman -S mingw-w64-x86_64-gcc, add C:\msys64\mingw64\bin to PATH, and retry. (scoop install mingw also works.)"
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$SavedEnv = @{}
foreach ($Name in @("CGO_ENABLED", "GOOS", "GOARCH", "CC")) {
    $SavedEnv[$Name] = [Environment]::GetEnvironmentVariable($Name)
}
Push-Location $CoreDir
try {
    $env:CGO_ENABLED = "1"
    $env:GOOS = "windows"
    $env:GOARCH = $Arch
    if ($Arch -eq "arm64") {
        $env:CC = "aarch64-w64-mingw32-gcc"
        if (-not (Get-Command $env:CC -ErrorAction SilentlyContinue)) {
            Fail "aarch64-w64-mingw32-gcc not found; arm64 cross builds need the MinGW arm64 toolchain. Use -Arch amd64 for a native build."
        }
    }
    Write-Host "Building $Dll (GOARCH=$Arch, tags=`"$Tags`") ..."
    go build -buildmode=c-shared -trimpath -tags $Tags -ldflags="-s -w" -o $Dll ./cmd/unigate-core
    if ($LASTEXITCODE -ne 0) {
        Fail "go build failed with exit code $LASTEXITCODE."
    }
}
finally {
    Pop-Location
    foreach ($Name in $SavedEnv.Keys) {
        [Environment]::SetEnvironmentVariable($Name, $SavedEnv[$Name])
    }
}

if (-not (Test-Path $Dll)) {
    Fail "go build finished but $Dll is missing."
}
Write-Host "Wrote $Dll and $Header"
Write-Host "Ship unigate_core.dll next to unigate.exe so the Dart FFI loader finds it."

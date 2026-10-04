# Builds VoiceOS for Windows and packages it into one installer.
#
# What you need first:
#   - Rust           https://rustup.rs
#   - Inno Setup 6   https://jrsoftware.org/isdl.php   (for the installer step)
#   - whisper-cli.exe from a whisper.cpp release, placed next to this script
#
# Run from this folder:  .\build.ps1

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot | Split-Path -Parent
$stage = Join-Path $PSScriptRoot "stage"

Write-Host "==> Building (release)" -ForegroundColor Cyan
Push-Location (Join-Path $root "win")
cargo build --release
Pop-Location

Write-Host "==> Staging files" -ForegroundColor Cyan
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage | Out-Null

Copy-Item (Join-Path $root "win\target\release\voiceos-win.exe") $stage

# whisper.cpp is a separate project with its own release binaries. Put
# whisper-cli.exe (and any DLLs shipped with it) beside this script and they
# will be included. Without it the program still installs and still opens; it
# says on its Models page that the engine is missing and offers to locate it.
Get-ChildItem $PSScriptRoot -Filter "whisper-cli.exe" -ErrorAction SilentlyContinue |
    ForEach-Object { Copy-Item $_.FullName $stage }
Get-ChildItem $PSScriptRoot -Filter "*.dll" -ErrorAction SilentlyContinue |
    ForEach-Object { Copy-Item $_.FullName $stage }

if (-not (Test-Path (Join-Path $stage "whisper-cli.exe"))) {
    Write-Host "    whisper-cli.exe was not found; the installer will not include it." -ForegroundColor Yellow
}

Write-Host "==> Building the installer" -ForegroundColor Cyan
$iscc = @(
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "${env:ProgramFiles}\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $iscc) {
    Write-Host "    Inno Setup was not found. The program is built at:" -ForegroundColor Yellow
    Write-Host "    $stage\voiceos-win.exe"
    exit 0
}

& $iscc (Join-Path $PSScriptRoot "voiceos.iss")
Write-Host "==> Done. The installer is in packaging\win\Output" -ForegroundColor Green

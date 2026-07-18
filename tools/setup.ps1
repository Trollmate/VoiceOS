# Downloads the whisper.cpp Windows runtime and a model into runtime/.
# No C++ toolchain required - uses the official prebuilt release binaries.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$root = Split-Path -Parent $PSScriptRoot
$runtime = Join-Path $root 'runtime'
New-Item -ItemType Directory -Force -Path $runtime | Out-Null

$modelName = 'ggml-large-v3-turbo.bin'
$modelPath = Join-Path $runtime $modelName
$cliPath = Join-Path $runtime 'whisper-cli.exe'

# --- whisper.cpp binaries -------------------------------------------------

$serverPath = Join-Path $runtime 'whisper-server.exe'

if ((Test-Path $cliPath) -and (Test-Path $serverPath)) {
    Write-Host "whisper binaries already present, skipping." -ForegroundColor DarkGray
} else {
    Write-Host "Querying latest whisper.cpp release..." -ForegroundColor Cyan
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/ggml-org/whisper.cpp/releases/latest' `
        -Headers @{ 'User-Agent' = 'VoiceOS-Setup' }

    # Prefer the CUDA 12 build: it is the only one that ships the cuBLAS DLLs, so
    # it runs on the GPU without a CUDA toolkit installed. The 11.8 archive omits
    # cublas64_11.dll and silently falls back to CPU, which is ~60x slower.
    # Order: cublas 12 -> cublas (any) -> BLAS CPU -> plain CPU.
    $patterns = @(
        'cublas-12.*bin-x64\.zip$',
        'cublas.*bin-x64\.zip$',
        'blas-bin-x64\.zip$',
        '^whisper-bin-x64\.zip$'
    )

    $asset = $null
    foreach ($pattern in $patterns) {
        $asset = $release.assets | Where-Object { $_.name -match $pattern } | Select-Object -First 1
        if ($asset) { break }
    }

    if (-not $asset) { throw "No win-x64 asset found in whisper.cpp release $($release.tag_name)." }

    Write-Host "Downloading $($asset.name) ($([math]::Round($asset.size/1MB,1)) MB)..." -ForegroundColor Cyan
    $zip = Join-Path $env:TEMP $asset.name
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zip

    Write-Host "Extracting..." -ForegroundColor Cyan
    $staging = Join-Path $env:TEMP ('whisper-extract-' + [guid]::NewGuid().ToString('N'))
    Expand-Archive -Path $zip -DestinationPath $staging -Force

    # Release archives sometimes nest everything one directory deep. Flatten, and
    # take only what the app needs - the archives also carry a dozen unrelated
    # example and test executables.
    Get-ChildItem -Path $staging -Recurse -File |
        Where-Object { $_.Extension -eq '.dll' -or $_.Name -in 'whisper-cli.exe', 'whisper-server.exe', 'main.exe' } |
        ForEach-Object { Copy-Item $_.FullName -Destination $runtime -Force }

    Remove-Item $staging -Recurse -Force
    Remove-Item $zip -Force

    if (-not (Test-Path $cliPath)) {
        # Older releases shipped the binary as main.exe.
        $legacy = Join-Path $runtime 'main.exe'
        if (Test-Path $legacy) {
            Rename-Item $legacy 'whisper-cli.exe'
        } else {
            throw "Extraction finished but whisper-cli.exe is missing from $runtime."
        }
    }
    Write-Host "whisper-cli.exe ready." -ForegroundColor Green
}

# --- model ----------------------------------------------------------------

if (Test-Path $modelPath) {
    $mb = [math]::Round((Get-Item $modelPath).Length / 1MB, 1)
    Write-Host "$modelName already present ($mb MB), skipping." -ForegroundColor DarkGray
} else {
    $url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$modelName"
    Write-Host "Downloading $modelName (~1.6 GB) - this takes a while..." -ForegroundColor Cyan
    $tmp = "$modelPath.part"
    Invoke-WebRequest -Uri $url -OutFile $tmp
    Move-Item $tmp $modelPath -Force
    Write-Host "Model ready." -ForegroundColor Green
}

Write-Host ""
Write-Host "Runtime ready in $runtime" -ForegroundColor Green
Get-ChildItem $runtime | Select-Object Name, @{n='Size';e={"{0,8:N1} MB" -f ($_.Length/1MB)}} | Format-Table -AutoSize

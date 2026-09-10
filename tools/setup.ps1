# Downloads the whisper.cpp Windows runtime and a model into runtime/.
# No C++ toolchain required - uses the official prebuilt release binaries.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Windows PowerShell 5.1's Invoke-WebRequest parses every response with the old
# Internet Explorer engine unless told not to, and a recent Windows security
# update makes it stop and ask for confirmation first. Run non-interactively
# that prompt fails outright; run interactively it derails the script. So every
# web call here passes -UseBasicParsing.
#
# The downloads themselves go through curl.exe, which ships with Windows 10 and
# later: it streams straight to disk, shows progress, and can resume a transfer
# that broke part way - which matters for a 1.6 GB model on a flaky connection.
function Save-Download {
    param(
        [Parameter(Mandatory)] [string] $Url,
        [Parameter(Mandatory)] [string] $Destination,
        [long] $ExpectedBytes = 0
    )

    $partial = "$Destination.part"

    # A .part left complete by an earlier run needs no request at all; asking the
    # server to resume past its end is an error rather than a no-op.
    $complete = $ExpectedBytes -gt 0 -and (Test-Path $partial) -and
                (Get-Item $partial).Length -eq $ExpectedBytes

    if (-not $complete) {
        $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue |
                Select-Object -First 1

        if ($curl) {
            # -f fails on an HTTP error instead of saving the error page as the
            # file; -C - resumes from whatever .part is already on disk.
            & $curl.Source -L -f --retry 3 --retry-delay 2 -C - -o $partial $Url
            if ($LASTEXITCODE -ne 0) {
                throw "Download failed (curl exit code $LASTEXITCODE): $Url. Run this again to resume."
            }
        } else {
            Invoke-WebRequest -Uri $Url -OutFile $partial -UseBasicParsing
        }
    }

    if ($ExpectedBytes -gt 0) {
        $actual = (Get-Item $partial).Length
        if ($actual -ne $ExpectedBytes) {
            throw "Download incomplete: $actual of $ExpectedBytes bytes. Run this again to resume."
        }
    }

    Move-Item $partial $Destination -Force
}

# Size as the server reports it, so a truncated download is caught rather than
# handed to whisper as a model. Zero if the server will not say.
function Get-RemoteSize([string] $Url) {
    try {
        $head = Invoke-WebRequest -Uri $Url -Method Head -UseBasicParsing
        return [long]($head.Headers['Content-Length'] | Select-Object -First 1)
    } catch {
        return 0
    }
}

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
        -Headers @{ 'User-Agent' = 'VoiceOS-Setup' } -UseBasicParsing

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
    Save-Download -Url $asset.browser_download_url -Destination $zip -ExpectedBytes $asset.size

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
    $size = Get-RemoteSize $url
    $label = if ($size -gt 0) { '{0:N0} MB' -f ($size / 1MB) } else { '~1.6 GB' }
    Write-Host "Downloading $modelName ($label) - this takes a while..." -ForegroundColor Cyan
    Save-Download -Url $url -Destination $modelPath -ExpectedBytes $size
    Write-Host "Model ready." -ForegroundColor Green
}

Write-Host ""
Write-Host "Runtime ready in $runtime" -ForegroundColor Green
Get-ChildItem $runtime | Select-Object Name, @{n='Size';e={"{0,8:N1} MB" -f ($_.Length/1MB)}} | Format-Table -AutoSize

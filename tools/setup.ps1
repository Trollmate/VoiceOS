# Downloads the whisper.cpp Windows runtime and a model into runtime/.
# No C++ toolchain required - uses the official prebuilt release binaries.
#
#   -Cpu      the small CPU-only build (what the installer ships); default is CUDA 12
#   -NoModel  skip the model (the app downloads models itself)
param([switch] $Cpu, [switch] $NoModel)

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
    # Pinned, with the SHA-256 GitHub records for each asset: "latest" moved to
    # tags without Windows binaries (v1.9.x), and the app's GPU pack is this build.
    # Keep in step with Downloads.WhisperBuild in the app.
    $build = 'b5907'
    $asset = if ($Cpu) {
        @{ name = 'whisper-bin-x64.zip'; size = 9168428; sha = 'ecca07b277d943e9b9f4712856a144b857271a6b333104e511e1988e80db582b' }
    } else {
        @{ name = 'whisper-bin-win-cuda-12.4.0-x64.zip'; size = 735571214; sha = '34f872ce724ca1ff0a4afca481853e5ee74250f8cb22153e499f953562846039' }
    }
    $url = "https://github.com/ggml-org/whisper.cpp/releases/download/$build/$($asset.name)"

    Write-Host "Downloading $($asset.name) ($([math]::Round($asset.size/1MB,1)) MB)..." -ForegroundColor Cyan
    $zip = Join-Path $env:TEMP $asset.name
    Save-Download -Url $url -Destination $zip -ExpectedBytes $asset.size
    if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $asset.sha) {
        Remove-Item $zip -Force
        throw "$($asset.name) does not match its pinned SHA-256."
    }

    Write-Host "Extracting..." -ForegroundColor Cyan
    $staging = Join-Path $env:TEMP ('whisper-extract-' + [guid]::NewGuid().ToString('N'))
    Expand-Archive -Path $zip -DestinationPath $staging -Force

    # Release archives sometimes nest everything one directory deep. Flatten, and
    # take only what the app needs - the archives also carry a dozen unrelated
    # example and test executables.
    Get-ChildItem -Path $staging -Recurse -File |
        Where-Object { $_.Extension -eq '.dll' -or $_.Name -in 'whisper-cli.exe', 'whisper-server.exe' } |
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

if ($NoModel) {
    Write-Host "Model skipped." -ForegroundColor DarkGray
} elseif (Test-Path $modelPath) {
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

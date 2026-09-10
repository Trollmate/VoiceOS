<#
.SYNOPSIS
    Builds the VoiceOS Windows installer.

.DESCRIPTION
    Publishes the app self-contained into a staging folder, then compiles
    installer\VoiceOS.iss with Inno Setup. Self-contained is deliberate: the
    installed app then needs no .NET runtime present, so it behaves like any
    other Windows application instead of one with a prerequisite.

    The result is build\VoiceOS-<version>-setup.exe.

.PARAMETER Version
    Version stamped into the installer and the Apps list. Default 1.0.0.

.PARAMETER ExcludeModel
    Leave the ~1.6 GB speech model out, for a small installer. The app then
    prompts to fetch one with tools\setup.ps1 after installing.

.EXAMPLE
    .\tools\build-installer.ps1
    .\tools\build-installer.ps1 -Version 1.1.0 -ExcludeModel
#>
[CmdletBinding()]
param(
    [string] $Version = '1.0.0',
    [switch] $ExcludeModel
)

$ErrorActionPreference = 'Stop'

$root    = Split-Path -Parent $PSScriptRoot
$stage   = Join-Path $root 'build\installer-stage'
$output  = Join-Path $root 'build'
$project = Join-Path $root 'src\VoiceOS\VoiceOS.csproj'
$script  = Join-Path $root 'installer\VoiceOS.iss'

function Find-Iscc {
    # Inno registers its own uninstall entry, and that is the reliable answer:
    # it covers a per-user install - which is what winget does by default,
    # landing in %LOCALAPPDATA%\Programs rather than Program Files - and
    # whichever major version happens to be present.
    $registryRoots = foreach ($hive in 'HKLM:', 'HKCU:') {
        foreach ($branch in 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
                            'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
            $keys = Get-ChildItem (Join-Path $hive $branch) -ErrorAction SilentlyContinue |
                    Where-Object { $_.PSChildName -like 'Inno Setup*' }
            foreach ($key in $keys) {
                (Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue).InstallLocation
            }
        }
    }

    $folderRoots = foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, "$env:LOCALAPPDATA\Programs")) {
        if ($base) { foreach ($version in 7, 6) { Join-Path $base "Inno Setup $version" } }
    }

    foreach ($root in (@($registryRoots) + @($folderRoots) | Where-Object { $_ })) {
        $candidate = Join-Path $root 'ISCC.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    $onPath = Get-Command 'ISCC.exe' -CommandType Application -ErrorAction SilentlyContinue |
              Select-Object -First 1
    if ($onPath -and $onPath.Source -and (Test-Path -LiteralPath $onPath.Source -PathType Leaf)) {
        return $onPath.Source
    }

    return $null
}

$iscc = Find-Iscc

# Checked for a real file, not merely for something non-empty: a blank path
# used to sail past this and fail much later, at the '&' that could not
# invoke it.
if (-not $iscc -or -not (Test-Path -LiteralPath $iscc -PathType Leaf)) {
    throw ("The Inno Setup compiler (ISCC.exe) was not found. Install Inno Setup 6.3 or later " +
           "- 'winget install JRSoftware.InnoSetup' puts it under %LOCALAPPDATA%\Programs - " +
           "then run this again.")
}

Write-Host "Inno Setup : $iscc"
Write-Host "Version    : $Version"

# A stale staging folder would ship files that are no longer part of the build.
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
New-Item -ItemType Directory -Force -Path $output | Out-Null

Write-Host "`nPublishing self-contained..." -ForegroundColor Cyan
dotnet publish $project `
    -c Release `
    -r win-x64 `
    --self-contained true `
    -p:PublishSingleFile=false `
    -p:Version=$Version `
    -o $stage `
    --nologo
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE." }

# The publish drops a copy of runtime\ only if it were content; it is not, so
# the installer script picks the whisper binaries up from the source tree.
$exe = Join-Path $stage 'VoiceOS.exe'
if (-not (Test-Path $exe)) { throw "Publish did not produce $exe." }

$staged = (Get-ChildItem -Recurse -File $stage | Measure-Object -Property Length -Sum).Sum
Write-Host ("Staged     : {0:N0} files, {1:N0} MB" -f `
    (Get-ChildItem -Recurse -File $stage).Count, ($staged / 1MB))

$arguments = @("/DAppVersion=$Version", "`"$script`"")
if ($ExcludeModel) {
    $arguments = @('/DExcludeModel') + $arguments
    Write-Host 'Model      : excluded'
} else {
    $model = Get-ChildItem (Join-Path $root 'runtime') -Filter '*.bin' -ErrorAction SilentlyContinue
    if ($model) {
        Write-Host ("Model      : {0} ({1:N0} MB)" -f $model[0].Name, ($model[0].Length / 1MB))
    } else {
        Write-Warning 'No model found in runtime\. The installer will tell the user to fetch one.'
    }
}

Write-Host "`nCompiling installer..." -ForegroundColor Cyan
Write-Host "  $iscc $($arguments -join ' ')" -ForegroundColor DarkGray
& $iscc @arguments
if ($LASTEXITCODE -ne 0) { throw "ISCC failed with exit code $LASTEXITCODE." }

$setup = Join-Path $output "VoiceOS-$Version-setup.exe"
if (Test-Path $setup) {
    Write-Host ("`nBuilt {0} ({1:N0} MB)" -f $setup, ((Get-Item $setup).Length / 1MB)) -ForegroundColor Green
} else {
    Write-Warning "ISCC reported success but $setup is missing."
}

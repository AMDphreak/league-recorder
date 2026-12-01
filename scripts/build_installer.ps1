param(
    [string]$Version = "0.1.0",
    [ValidateSet("x64", "x86")]
    [string]$Arch = "x64",
    [switch]$SkipTests
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $repoRoot
try {
    $compiler = $null
    if (Get-Command ldc2 -ErrorAction SilentlyContinue) {
        $compiler = "ldc2"
    } elseif (Get-Command dmd -ErrorAction SilentlyContinue) {
        $compiler = "dmd"
    } else {
        throw "No D compiler (ldc2 or dmd) found in PATH."
    }

    $dubArch = if ($Arch -eq "x86") { "x86" } else { "x86_64" }

    if (-not $SkipTests) {
        Write-Host "--- Running unit tests ($compiler, $dubArch) ---" -ForegroundColor Cyan
        & dub test --compiler=$compiler --arch=$dubArch
        if ($LASTEXITCODE -ne 0) { throw "dub test failed with exit code $LASTEXITCODE" }
    }

    Write-Host "--- Building League Recorder release ($compiler, $dubArch) ---" -ForegroundColor Cyan
    & dub build --compiler=$compiler --arch=$dubArch --build=release
    if ($LASTEXITCODE -ne 0) { throw "dub build failed with exit code $LASTEXITCODE" }

    foreach ($artifact in @("league-recorder.exe", "libfreetype-6.dll")) {
        if (-not (Test-Path $artifact)) {
            throw "Expected build artifact missing: $artifact"
        }
    }

    function Find-Iscc {
        $fromPath = Get-Command iscc -ErrorAction SilentlyContinue
        if ($fromPath) { return $fromPath.Source }
        $candidates = @(
            "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
            "C:\Program Files\Inno Setup 6\ISCC.exe",
            (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6\ISCC.exe")
        )
        foreach ($c in $candidates) {
            if (Test-Path $c) { return $c }
        }
        return $null
    }

    $iscc = Find-Iscc
    if (-not $iscc) {
        Write-Host "--- Inno Setup 6 not found. Installing via winget... ---" -ForegroundColor Yellow
        & winget install JRSoftware.InnoSetup --silent --accept-package-agreements --accept-source-agreements
        $env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
        $iscc = Find-Iscc
        if (-not $iscc) {
            throw "ISCC.exe still not found after installing Inno Setup 6."
        }
    }

    if (-not (Test-Path "dist")) {
        New-Item -ItemType Directory -Path "dist" | Out-Null
    }

    Write-Host "--- Generating Windows $Arch Installer ($Version) ---" -ForegroundColor Cyan
    & $iscc "/DMyAppVersion=$Version" "/DMyAppArch=$Arch" "installer.iss"
    if ($LASTEXITCODE -ne 0) { throw "ISCC failed with exit code $LASTEXITCODE" }

    Write-Host "--- Creating Portable ZIP ($Arch) ---" -ForegroundColor Cyan
    $portableZip = Join-Path "dist" "LeagueRecorder-$Version-windows-$Arch-portable.zip"
    if (Test-Path $portableZip) { Remove-Item $portableZip -Force }
    Compress-Archive -Path "league-recorder.exe", "libfreetype-6.dll", "LICENSE" -DestinationPath $portableZip

    $setupExe = Join-Path "dist" "LeagueRecorder-$Version-windows-$Arch-setup.exe"
    $sumsPath = Join-Path "dist" "SHA256SUMS.txt"
    $allFiles = Get-ChildItem -Path "dist" -Filter "LeagueRecorder-$Version-*" | Sort-Object Name
    $lines = foreach ($file in $allFiles) {
        $hash = (Get-FileHash -Path $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        "$hash  $($file.Name)"
    }
    [System.IO.File]::WriteAllText(
        (Join-Path (Resolve-Path "dist").Path "SHA256SUMS.txt"),
        ($lines -join "`n") + "`n",
        (New-Object System.Text.UTF8Encoding($false))
    )

    Write-Host "--- Build complete! ---" -ForegroundColor Green
    Write-Host "  Installer: $setupExe"
    Write-Host "  Portable:  $portableZip"
    Write-Host "  Checksums: $sumsPath"
} finally {
    Pop-Location
}

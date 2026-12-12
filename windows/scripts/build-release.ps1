param(
    [string]$Version = "1.5.6",
    [switch]$SkipTests,
    [switch]$IncludeFrameworkDependent
)

$ErrorActionPreference = "Stop"

$WinRoot = Split-Path -Parent $PSScriptRoot
$DistDir = Join-Path $WinRoot "dist"
$ReleaseDir = Join-Path $DistDir "release"
New-Item -ItemType Directory -Force -Path $ReleaseDir | Out-Null

# 1. Verify official 7-Zip 26.02 Windows x64 binaries
& (Join-Path $PSScriptRoot "fetch-7z-win.ps1")

# 2. Run automated Core engine + shared corpus tests
if (-not $SkipTests) {
    Write-Host "Running ParcelZip.Tests..."
    & (Join-Path $PSScriptRoot "run-tests.ps1") -Configuration Release -SkipFetch7z
}

# 3. Compile native C++ Win11 Explorer Shell Extension & Sparse Package
& (Join-Path $PSScriptRoot "build-shellext.ps1")
$shellOutDir = Join-Path $WinRoot "ParcelZip.ShellExt\bin\Release\x64"

function Copy-ShellExt($targetDir) {
    $dest = Join-Path $targetDir "ShellExt"
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Copy-Item -Force (Join-Path $shellOutDir "ParcelZip.ShellExt.dll") $dest
    $msix = Join-Path $shellOutDir "ParcelZip.ShellExt.msix"
    if (Test-Path $msix) {
        Copy-Item -Force $msix $dest
    }
    $sparseSrc = Join-Path $WinRoot "ParcelZip.ShellExt\SparsePackage"
    if (Test-Path $sparseSrc) {
        $sparseDest = Join-Path $dest "SparsePackage"
        if (Test-Path $sparseDest) { Remove-Item -Recurse -Force $sparseDest }
        Copy-Item -Recurse -Force $sparseSrc $sparseDest
    }
}

function Write-Sha256($filePath) {
    $hash = (Get-FileHash -Path $filePath -Algorithm SHA256).Hash.ToLowerInvariant()
    $name = Split-Path -Leaf $filePath
    "$hash  $name" | Out-File -FilePath "$filePath.sha256" -Encoding ascii -NoNewline
}

# 4. Publish Self-Contained x64 (zero runtime prerequisites; WebView2 is built into Windows 11)
$scDir = Join-Path $DistDir "publish-selfcontained-x64"
if (Test-Path $scDir) { Remove-Item -Recurse -Force $scDir }
Write-Host "Publishing ParcelZip.App (Self-Contained x64)..."
dotnet publish (Join-Path $WinRoot "ParcelZip.App\ParcelZip.App.csproj") `
    -c Release -r win-x64 -p:Platform=x64 `
    --self-contained true `
    -p:Version=$Version `
    -o $scDir
if ($LASTEXITCODE -ne 0) { throw "Self-contained publish failed!" }
Copy-ShellExt $scDir

# 5. Package Portable ZIP
$portableZip = Join-Path $ReleaseDir "ParcelZip-$Version-windows-x64-portable.zip"
if (Test-Path $portableZip) { Remove-Item -Force $portableZip }
Write-Host "Creating $portableZip..."
$sevenZip = Join-Path $WinRoot "ParcelZip.App\Bin\7z.exe"
& $sevenZip a -tzip -mx=9 $portableZip "$scDir\*" | Out-Null
if ($LASTEXITCODE -ne 0) {
    if (Test-Path $portableZip) { Remove-Item -Force $portableZip }
    Compress-Archive -Path "$scDir\*" -DestinationPath $portableZip -CompressionLevel Optimal -Force
}
Write-Sha256 $portableZip

# 6. Optional Framework-Dependent lightweight ZIP (~6-8 MB)
if ($IncludeFrameworkDependent) {
    $fdDir = Join-Path $DistDir "publish-lightweight-x64"
    if (Test-Path $fdDir) { Remove-Item -Recurse -Force $fdDir }
    Write-Host "Publishing ParcelZip.App (Framework-Dependent Lightweight x64)..."
    dotnet publish (Join-Path $WinRoot "ParcelZip.App\ParcelZip.App.csproj") `
        -c Release -r win-x64 -p:Platform=x64 `
        --self-contained false `
        -p:Version=$Version `
        -o $fdDir
    if ($LASTEXITCODE -ne 0) { throw "Framework-dependent publish failed!" }
    Copy-ShellExt $fdDir

    $lightZip = Join-Path $ReleaseDir "ParcelZip-$Version-windows-x64-lightweight.zip"
    if (Test-Path $lightZip) { Remove-Item -Force $lightZip }
    & $sevenZip a -tzip -mx=9 $lightZip "$fdDir\*" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        if (Test-Path $lightZip) { Remove-Item -Force $lightZip }
        Compress-Archive -Path "$fdDir\*" -DestinationPath $lightZip -CompressionLevel Optimal -Force
    }
    Write-Sha256 $lightZip
}

# 7. Build Inno Setup installer (.exe) if ISCC.exe is available
$iscc = Get-ChildItem "${env:ProgramFiles(x86)}\Inno Setup*\ISCC.exe", "${env:ProgramFiles}\Inno Setup*\ISCC.exe", "$env:LOCALAPPDATA\Programs\Inno Setup*\ISCC.exe" -ErrorAction SilentlyContinue |
    Select-Object -First 1
if ($iscc) {
    Write-Host "Building Inno Setup installer via $($iscc.FullName)..."
    & $iscc.FullName "/DMyAppVersion=$Version" "/DSourceDir=$scDir" "/DOutputDir=$ReleaseDir" (Join-Path $PSScriptRoot "ParcelZip.iss")
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup build failed!" }
    $setupExe = Join-Path $ReleaseDir "ParcelZip-$Version-windows-x64-setup.exe"
    if (Test-Path $setupExe) { Write-Sha256 $setupExe }
} else {
    Write-Warning "Inno Setup (ISCC.exe) not found; skipped setup.exe generation. Install via: winget install JRSoftware.InnoSetup"
}

Write-Host "`n=== Release artifacts in $ReleaseDir ==="
Get-ChildItem $ReleaseDir | Format-Table Name, @{N='SizeMB';E={[math]::Round($_.Length/1MB,2)}} -AutoSize

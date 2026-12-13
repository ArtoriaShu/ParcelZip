$ErrorActionPreference = "Stop"

$WinRoot = Split-Path -Parent $PSScriptRoot
$BinDir = Join-Path $WinRoot "ParcelZip.App\Bin"
$ExePath = Join-Path $BinDir "7z.exe"
$DllPath = Join-Path $BinDir "7z.dll"
$SfxPath = Join-Path $BinDir "7z.sfx"

# Official 7-Zip 26.02 x64 MSI. It is unpacked with an administrative install (msiexec /a), which only
# extracts files: nothing is registered, no shell extension is installed and no uninstall entry is created.
$MsiUrl = "https://www.7-zip.org/a/7z2602-x64.msi"
$ExpectedMsiSha = "db407a4f6d4999e5c7bc00ce8a882be94717b56e7fa68140fe3f12605d91643e"
$ExpectedExeSha = "83967f1b02b43c4efeda302795722c809e0e81b8307de73558d10484d5676a7d"
$ExpectedDllSha = "69fd4df057985c40e510e2fac182881c7f85e90aa13ec703f763a8fdb2ce61f8"
# Windows GUI self-extractor module from the official x64 installer.
$ExpectedSfxSha = "b46b816df1f76de1c698fada3c3747f71c7c38eb6bb9ba714b0ab7fef1ca40de"

function Test-Sha256($Path, $Expected) {
    if (-not (Test-Path $Path)) { return $false }
    $actual = (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    return $actual -eq $Expected
}

function Test-AllBinaries {
    return (Test-Sha256 $ExePath $ExpectedExeSha) -and (Test-Sha256 $DllPath $ExpectedDllSha) -and (Test-Sha256 $SfxPath $ExpectedSfxSha)
}

if (Test-AllBinaries) {
    Write-Host "Verified existing 7-Zip 26.02 Windows x64 binaries in $BinDir"
    exit 0
}

New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
$Tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("parcelzip-7z-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $Tmp | Out-Null

try {
    $MsiPath = Join-Path $Tmp "7z2602-x64.msi"
    Write-Host "Downloading official 7-Zip 26.02 x64 MSI..."
    Invoke-WebRequest -Uri $MsiUrl -OutFile $MsiPath -UseBasicParsing

    if (-not (Test-Sha256 $MsiPath $ExpectedMsiSha)) {
        throw "SHA-256 mismatch for 7z2602-x64.msi"
    }

    $ExtractDir = Join-Path $Tmp "extract"
    New-Item -ItemType Directory -Force -Path $ExtractDir | Out-Null
    $LogPath = Join-Path $Tmp "msiexec.log"
    $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList @("/a", "`"$MsiPath`"", "/qn", "TARGETDIR=`"$ExtractDir`"", "/L*v", "`"$LogPath`"") -Wait -PassThru
    if ($proc.ExitCode -ne 0) {
        if (Test-Path $LogPath) {
            Write-Host "--- msiexec.log (tail) ---"
            Get-Content -Path $LogPath -Tail 40 -ErrorAction SilentlyContinue | Write-Host
        }
        throw "msiexec administrative extraction failed with exit code $($proc.ExitCode)"
    }

    foreach ($pair in @(@("7z.exe", $ExePath), @("7z.dll", $DllPath), @("7z.sfx", $SfxPath))) {
        $found = Get-ChildItem -Path $ExtractDir -Recurse -File -Filter $pair[0] | Select-Object -First 1
        if (-not $found) { throw "$($pair[0]) not found in extracted MSI" }
        Copy-Item -Force $found.FullName $pair[1]
    }

    if (-not (Test-AllBinaries)) {
        throw "Extracted 7z.exe / 7z.dll / 7z.sfx failed SHA-256 verification"
    }

    Write-Host "Verified $ExePath, $DllPath and $SfxPath (7-Zip 26.02 x64)"
}
finally {
    if (Test-Path $Tmp) { Remove-Item -Recurse -Force $Tmp -ErrorAction SilentlyContinue }
}

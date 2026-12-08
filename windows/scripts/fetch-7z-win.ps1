$ErrorActionPreference = "Stop"

$WinRoot = Split-Path -Parent $PSScriptRoot
$BinDir = Join-Path $WinRoot "ParcelZip.App\Bin"
$ExePath = Join-Path $BinDir "7z.exe"
$DllPath = Join-Path $BinDir "7z.dll"

$InstallerUrl = "https://www.7-zip.org/a/7z2602-x64.exe"
$ExpectedInstallerSha = "6745fa76dc2ea031596d8678f6f6b99c3c1b435b4164a63485adbbc7b8d82ef0"
$ExpectedExeSha = "83967f1b02b43c4efeda302795722c809e0e81b8307de73558d10484d5676a7d"
$ExpectedDllSha = "69fd4df057985c40e510e2fac182881c7f85e90aa13ec703f763a8fdb2ce61f8"

function Test-Sha256($Path, $Expected) {
    if (-not (Test-Path $Path)) { return $false }
    $actual = (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    return $actual -eq $Expected
}

if ((Test-Sha256 $ExePath $ExpectedExeSha) -and (Test-Sha256 $DllPath $ExpectedDllSha)) {
    Write-Host "Verified existing 7-Zip 26.02 Windows x64 binaries in $BinDir"
    exit 0
}

New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
$Tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("parcelzip-7z-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $Tmp | Out-Null

try {
    $InstallerPath = Join-Path $Tmp "7z2602-x64.exe"
    Write-Host "Downloading official 7-Zip 26.02 x64 installer..."
    Invoke-WebRequest -Uri $InstallerUrl -OutFile $InstallerPath -UseBasicParsing

    if (-not (Test-Sha256 $InstallerPath $ExpectedInstallerSha)) {
        throw "SHA-256 mismatch for 7z2602-x64.exe"
    }

    $ExtractDir = Join-Path $Tmp "extract"
    New-Item -ItemType Directory -Force -Path $ExtractDir | Out-Null

    # 7-Zip NSIS installer requires /D=<dir> unquoted as the final argument (even when path contains spaces)
    $proc = Start-Process -FilePath $InstallerPath -ArgumentList "/S /D=$ExtractDir" -Wait -PassThru
    if ($proc.ExitCode -ne 0) {
        throw "7-Zip installer extraction failed with exit code $($proc.ExitCode)"
    }

    Copy-Item -Force (Join-Path $ExtractDir "7z.exe") $ExePath
    Copy-Item -Force (Join-Path $ExtractDir "7z.dll") $DllPath

    if (-not (Test-Sha256 $ExePath $ExpectedExeSha) -or -not (Test-Sha256 $DllPath $ExpectedDllSha)) {
        throw "Extracted 7z.exe / 7z.dll failed SHA-256 verification"
    }

    Write-Host "Verified $ExePath and $DllPath (7-Zip 26.02 x64)"
}
finally {
    if (Test-Path $Tmp) { Remove-Item -Recurse -Force $Tmp -ErrorAction SilentlyContinue }
}

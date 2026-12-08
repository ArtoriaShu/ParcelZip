param(
    [string]$Configuration = "Release",
    [string]$Filter = "",
    [switch]$SkipFetch7z,
    [switch]$UseExistingX64Build
)

$ErrorActionPreference = "Stop"

$WinRoot = Split-Path -Parent $PSScriptRoot
$RepoRoot = Split-Path -Parent $WinRoot

if (-not $SkipFetch7z) {
    & (Join-Path $PSScriptRoot "fetch-7z-win.ps1")
}

$createdTempCorpus = $false
$corpusDir = $env:PARCELZIP_CORPUS_DIR
$previousCorpusEnv = $env:PARCELZIP_CORPUS_DIR
try {
    if ([string]::IsNullOrWhiteSpace($corpusDir)) {
        $corpusDir = Join-Path ([System.IO.Path]::GetTempPath()) ("ParcelZip-win-corpus-" + [Guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force -Path $corpusDir | Out-Null
        $createdTempCorpus = $true

        $generator = Join-Path $RepoRoot "shared\tools\generate-test-corpus.py"
        $sevenZip = Join-Path $WinRoot "ParcelZip.App\Bin\7z.exe"

        $pythonCandidates = @("py", "python3", "python") | ForEach-Object {
            Get-Command $_ -All -ErrorAction SilentlyContinue
        } | Where-Object {
            $_ -and $_.Source -notlike "*\Microsoft\WindowsApps\python*.exe"
        }
        $pythonCmd = $pythonCandidates | Select-Object -First 1
        if (-not $pythonCmd) {
            throw "Python 3 is required to generate the shared test corpus (or set PARCELZIP_CORPUS_DIR)."
        }

        $pyArgs = @()
        if ($pythonCmd.Name -eq "py.exe" -or $pythonCmd.Name -eq "py") {
            $pyArgs += "-3"
        }
        $pyArgs += @($generator, "--out", $corpusDir, "--7z", $sevenZip)

        Write-Host "Generating shared synthetic test corpus..."
        & $pythonCmd.Source @pyArgs
        if ($LASTEXITCODE -ne 0) {
            throw "Shared corpus generator failed with exit code $LASTEXITCODE"
        }
    }

    $env:PARCELZIP_CORPUS_DIR = $corpusDir
    $testProject = Join-Path $WinRoot "ParcelZip.Tests\ParcelZip.Tests.csproj"
    $dotnetArgs = @("test", $testProject, "-c", $Configuration)
    if ($UseExistingX64Build) {
        $dotnetArgs += @("--no-build", "-p:Platform=x64")
    }
    if (-not [string]::IsNullOrWhiteSpace($Filter)) {
        $dotnetArgs += @("--filter", $Filter)
    }

    Write-Host "Running ParcelZip Windows xUnit test suite ($Configuration)..."
    & dotnet @dotnetArgs
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet test failed with exit code $LASTEXITCODE"
    }
}
finally {
    if ([string]::IsNullOrWhiteSpace($previousCorpusEnv)) {
        Remove-Item Env:PARCELZIP_CORPUS_DIR -ErrorAction SilentlyContinue
    } else {
        $env:PARCELZIP_CORPUS_DIR = $previousCorpusEnv
    }
    if ($createdTempCorpus -and (Test-Path $corpusDir)) {
        Remove-Item -Recurse -Force $corpusDir -ErrorAction SilentlyContinue
    }
}

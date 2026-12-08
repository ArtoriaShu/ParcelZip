$ErrorActionPreference = "Stop"

$WinRoot = Split-Path -Parent $PSScriptRoot
$ExtDir = Join-Path $WinRoot "ParcelZip.ShellExt"
$OutDir = Join-Path $ExtDir "bin\Release\x64"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# Locate vcvars64.bat via vswhere first, then known install paths
$vcvars = $null
$vswhere = Join-Path "${env:ProgramFiles(x86)}" "Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path $vswhere) {
    $vsInstall = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null | Select-Object -First 1
    if ($vsInstall) {
        $cand = Join-Path $vsInstall "VC\Auxiliary\Build\vcvars64.bat"
        if (Test-Path $cand) { $vcvars = $cand }
    }
}
if (-not $vcvars) {
    $vcvarsCandidates = @(
        "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
    )
    $vcvars = $vcvarsCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $vcvars) {
    throw "Could not locate vcvars64.bat (Visual Studio C++ Build Tools required)."
}

$cppFile = Join-Path $ExtDir "ExplorerCommand.cpp"
$defFile = Join-Path $ExtDir "exports.def"
$dllOut = Join-Path $OutDir "ParcelZip.ShellExt.dll"
$objOut = Join-Path $OutDir "ExplorerCommand.obj"

Write-Host "Compiling ParcelZip.ShellExt.dll (x64 Release, /MT static CRT)..."
$cmd = "`"$vcvars`" >nul && cl.exe /nologo /O2 /MT /std:c++20 /EHsc /utf-8 /DUNICODE /D_UNICODE /LD `"$cppFile`" /Fo`"$objOut`" /Fe`"$dllOut`" /link /DEF:`"$defFile`" ole32.lib shell32.lib shlwapi.lib advapi32.lib"
cmd.exe /c $cmd
if ($LASTEXITCODE -ne 0) {
    throw "cl.exe failed compiling ParcelZip.ShellExt.dll (exit code $LASTEXITCODE)"
}
Write-Host "Built $dllOut"

# Build Win11 External Location Sparse Package (.msix) using Windows SDK makeappx.exe
$makeappx = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\makeappx.exe" -ErrorAction SilentlyContinue |
    Sort-Object {
        $verText = Split-Path -Leaf (Split-Path -Parent (Split-Path -Parent $_.FullName))
        try { [version]$verText } catch { [version]"0.0.0.0" }
    } -Descending | Select-Object -First 1

if ($makeappx) {
    $sparseDir = Join-Path $ExtDir "SparsePackage"
    $msixOut = Join-Path $OutDir "ParcelZip.ShellExt.msix"
    if (Test-Path $msixOut) { Remove-Item -Force $msixOut }
    Write-Host "Packing Win11 Sparse Package via $($makeappx.FullName)..."
    & $makeappx.FullName pack /d $sparseDir /p $msixOut /nv /o
    if ($LASTEXITCODE -ne 0) {
        throw "makeappx.exe failed (exit code $LASTEXITCODE)"
    }
    Write-Host "Built $msixOut"
} else {
    Write-Warning "makeappx.exe not found; skipped Sparse Package (.msix) creation."
}

# ParcelZip for Windows (WinUI 3 + .NET 10 + Native C++ Shell Extension)

Native Windows 11 / Windows 10 (2004+) port of **ParcelZip**, engineered with **WinUI 3 (Unpackaged Self-Contained)**, a pure **.NET 10** core archive engine, bundled official **7-Zip 26.02 (x64)**, and a pure native **C++20 Windows 11 `IExplorerCommand`** Explorer context menu DLL.

## Highlights

- **Flagship Windows 11 Native UI**: Mica Alt window backdrop, integrated custom TitleBar with capsule nested breadcrumbs, Fluent Acrylic dialogs/popups, 120Hz DirectComposition animations, and zero Airspace overlap over video/PDF/text previews.
- **Disguised Polyglot Detection & Pure-C# Repair**: `< 0.5 ms` tail EOCD & embedded signature detection for `.mp4`/`.jpg`/`.png`/`.gif`/`.webp`/`.bin` hidden archives. Mode 1 strips disguise prefix & trailing garbage and normalizes ZIP/ZIP64 Central Directory offsets—with a **zero-dependency pure-C# ZIP Local Header Reconstructor** fallback (no external `/usr/bin/zip` needed). Mode 2 salvages intact files from damaged archives.
- **Multi-Layer Nested Unpack**: Double-click to drill into nested archives (e.g. `.7z → disguised .mp4 → encrypted ZIP64`), or click **One-Click Recursive Unpack** to extract the innermost files directly and clean all intermediate scratch workspaces.
- **Fast In-Archive Preview & Spacebar Lightbox**:
  - Images decoded via memory stream (zero Windows file-locking!) with double-click `1:1` original zoom & background adjacent-image preloading.
  - Native `MediaPlayerElement` video/audio playback (auto-releases handles on switch/close).
  - Native `Windows.Data.Pdf` multi-page PDF rendering.
  - Smart UTF-8 / GBK / UTF-16 text & code preview.
  - Press **Space** for a frameless full-window Lightbox (`←` / `→` to flip, `Esc` / `Space` to close).
- **Windows Filesystem Hardening**: `longPathAware` + `\\?\` extended path handling (> 260 chars), illegal character & DOS reserved device name (`CON`, `NUL`, etc.) sanitization, path-traversal & reparse-point escape blocking, and transient-lock resilient temp cleanup.
- **Native C++ Win11 Explorer Context Menu (`ParcelZip.ShellExt.dll`)**:
  - Zero .NET runtime inside `explorer.exe`.
  - Ships with a Windows 11 External Location Sparse Package (`ParcelZip.ShellExt.msix`) for top-level modern context menu placement, plus per-user fallback.
  - Built-in `< 0.5 ms` polyglot pre-check, multi-volume deduplication (`.part1.rar`, `.7z.001`, `.z01`), 8-language live sync, and Named Pipe single-instance IPC.

## Project Structure

```text
windows/
├── ParcelZip.sln
├── Directory.Build.props
├── ParcelZip.Core/          # Pure .NET 10 engine (7z, PolyglotDetector, Repair/Reconstructor, SmartExtract, Nested, Cache, ShellIntegration)
├── ParcelZip.App/           # WinUI 3 Unpackaged desktop app (Mica 3-pane workspace, PreviewInspector, Lightbox, Dialogs)
├── ParcelZip.ShellExt/      # Pure C++20 Win11 IExplorerCommand COM DLL + External Location Sparse Package manifest
├── ParcelZip.Tests/         # xUnit automated end-to-end test suite
└── scripts/                 # Asset generator, 7z verifier, ShellExt builder, Inno Setup script, Release builder
```

## Build & Release on Windows

Prerequisites: Windows 10/11 x64, **.NET 10 SDK**, **Visual Studio 2022/2026 C++ Build Tools**, **Windows 10/11 SDK** (`makeappx.exe`), and optionally **Inno Setup 6** (`winget install JRSoftware.InnoSetup`) for `setup.exe`.

```powershell
# Run core automated tests
dotnet test windows\ParcelZip.Tests\ParcelZip.Tests.csproj -c Release

# Build full release (verifies 7z, runs tests, builds ShellExt DLL + MSIX,
# publishes self-contained x64, packs portable.zip, lightweight.zip, setup.exe + .sha256)
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.1.0 -IncludeFrameworkDependent
```

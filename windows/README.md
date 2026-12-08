# ParcelZip for Windows (.NET 10 + WebView2 + Pure C++20 Shell Extension)

Native Windows 10 (2004+) / Windows 11 (`x64`) edition of **ParcelZip**, built with a frameless DWM Win32 + **WebView2** desktop host, a pure **.NET 10** archive engine, bundled official **7-Zip 26.02 (`7z.exe` + `7z.dll`)**, and a zero-.NET pure native **C++20 Windows 11 `IExplorerCommand`** Explorer context menu DLL.

## Highlights

- **Crisp Native Desktop Workspace**: Frameless Windows 11 rounded-corner DWM host (`HostWindow`) with pure-white Light & Graphite Dark themes, integrated titlebar with capsule nested breadcrumbs, resizable 3-pane workspace, native drag-in & drag-out extraction, and single-instance Named Pipe + Mutex IPC.
- **Zero-Rename Disguised Polyglot Detection & Pure-C# Repair**: `< 0.5 ms` tail EOCD & embedded signature detection for `.mp4`/`.jpg`/`.png`/`.gif`/`.webp`/`.bin` hidden archives (skipping Office OpenXML containers and cloud-only OneDrive files). Mode 1 strips disguise prefix & trailing garbage and normalizes ZIP/ZIP64 Central Directory offsets—with a **zero-dependency pure-C# ZIP/ZIP64 Local Header Reconstructor** fallback. Mode 2 salvages intact files from damaged archives through an isolated staging pass.
- **Multi-Layer Nested Unpack & Headless Double-Click Extract**:
  - Double-click to drill into nested archives (e.g. `.7z → disguised .mp4 → encrypted ZIP64`), or click **One-Click Recursive Unpack** to unwrap straight to the final files.
  - Configurable **When Double-Clicking an Archive** setting (`Open in ParcelZip`, `Smart Extract Directly`, or `Extract Directly to Named Folder`) with zero-flash headless extraction on cold launch.
- **Comprehensive In-Archive Preview, Filmstrip & Spacebar Lightbox**:
  - **Images & Camera RAW**: Native browser formats plus zero-dependency WIC + pure-C# decoders for Camera RAW (`DNG/CR2/CR3/NEF/ARW/RAF/ORF/RW2/...`), `PSD/PSB`, `TGA`, `PPM/PGM/PBM`, `ICNS`, `SVGZ`, `TIFF`, `HEIC`, with EXIF camera model & resolution footer.
  - **Documents, Lyrics, Fonts & Binary**: `PDF`, `DOCX/XLSX/PPTX`, `ODT/ODS/ODP`, `RTF`, `CSV/TSV`, sandboxed offline `HTML`, `Markdown`, Lyrics/Subtitles (`.lrc/.srt/.vtt/.ass/.ssa/...`), live `.ttf/.otf/.woff/.woff2` font specimens, audio/video playback, and built-in **Hex Inspector**.
  - **Bottom Thumbnail Filmstrip & Full-Window Spacebar Lightbox**: Jitter-free filmstrip and full-window lightbox (`←` / `→` flip, zoom/pan, Render/Source toggle, `Space` / `Esc` close), reading cached files without holding Windows file locks.
- **Windows Security & Filesystem Hardening**:
  - `longPathAware` + `\\?\` extended path handling (> 260 chars), DOS reserved device name (`CON`, `NUL`, etc.) and NTFS Alternate Data Stream (`:`) blocking, Zip Slip & chained reparse-point escape validation, 512 MB streaming preview cap, and `:Zone.Identifier` (Mark-of-the-Web) propagation.
  - WebView2 top-level navigation and bridge RPC origin strictly locked to `https://parcelzip.app/`; Named Pipe IPC restricted with `PipeOptions.CurrentUserOnly`; no unauthenticated URL protocol handler registered.
- **Pure C++20 Win11 Explorer Context Menu (`ParcelZip.ShellExt.dll`)**:
  - Zero `.NET` runtime inside `explorer.exe`.
  - Ships with a Windows 11 External Location Sparse Package (`AppxManifest.xml` / `ParcelZip.ShellExt.msix`) for top-level modern context menus, plus automatic per-user classic menu fallback.
  - Built-in `< 0.5 ms` polyglot pre-check, multi-volume deduplication (`.part1.rar`, `.7z.001`, `.z01`), and 8-language live sync.

## Project Structure

```text
windows/
├── ParcelZip.sln
├── Directory.Build.props
├── ParcelZip.Core/          # Pure .NET 10 engine (7z, PolyglotDetector, Repair/Reconstructor, SmartExtract, Nested, Cache, Transcoders, ShellIntegration)
├── ParcelZip.App/           # Frameless Win32 + WebView2 host, ViewModel, WebBridge, WebUI & single-instance IPC
├── ParcelZip.ShellExt/      # Pure C++20 Win11 IExplorerCommand COM DLL + External Location Sparse Package
├── ParcelZip.Tests/         # xUnit automated test suite (23 tests)
└── scripts/                 # Asset generator, 7z verifier, ShellExt builder, Inno Setup script & release builder
```

## Build & Release on Windows

Prerequisites: Windows 10/11 `x64`, **.NET 10 SDK**, **Visual Studio 2022/2026 C++ Build Tools**, **Windows 10/11 SDK** (`makeappx.exe`), and **Inno Setup 6** (`winget install JRSoftware.InnoSetup`) for `setup.exe`.

```powershell
# Run core automated tests
dotnet test windows\ParcelZip.Tests\ParcelZip.Tests.csproj -c Release

# Build full release (verifies 7z 26.02, runs tests, builds ShellExt DLL + MSIX,
# publishes self-contained & framework-dependent x64, packs setup.exe, portable.zip, lightweight.zip + .sha256)
powershell -NoProfile -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.3.3 -IncludeFrameworkDependent
```

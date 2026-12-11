<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/parcelzip_banner_dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/images/parcelzip_banner_light.svg" />
  <img src="docs/images/parcelzip_banner_light.svg" width="100%" alt="ParcelZip — Beyond extraction." />
</picture>

<br />

### A free, native archive manager for macOS and Windows

Open archives disguised as videos or images **without renaming**, unwrap nested archives **in one click**, and preview photos, RAW, Office files and subtitles **without extracting**.

<p>
  <a href="https://artoriashu.github.io/ParcelZip/"><strong>Website</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/latest"><strong>Download</strong></a>
  &nbsp;·&nbsp;
  <strong>English</strong>
  &nbsp;·&nbsp;
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/latest"><img src="https://img.shields.io/github/v/release/ArtoriaShu/ParcelZip?style=flat-square&color=F4713D" alt="Latest Release" /></a>
  <a href="https://github.com/ArtoriaShu/ParcelZip/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ArtoriaShu/ParcelZip/ci.yml?branch=main&style=flat-square&label=CI" alt="CI Status" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20(arm64)-1E2022?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Windows-10%2F11%20(x64)-0078D4?style=flat-square&logo=windows" alt="Windows 10/11" />
  <img src="https://img.shields.io/badge/Engine-7--Zip%2026.02-2563EB?style=flat-square&logoColor=white" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/Languages-8%20Locales-7C3AED?style=flat-square" alt="8 Languages" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 License" /></a>
</p>

<br />

<img src="site/src/assets/workspace-en.svg" width="100%" alt="ParcelZip main window: folder tree, file list and preview pane" />

<sub>Native apps for macOS (SwiftUI + AppKit) and Windows (.NET 10 + WebView2 + C++20) with full feature parity · <a href="https://artoriashu.github.io/ParcelZip/">Explore the interactive feature map →</a></sub>

</div>

<br />

## What Makes ParcelZip Different

| Everyday Scenario | How ParcelZip Handles It |
| :--- | :--- |
| **Disguised archives** | Open `ZIP`, `7z`, and `RAR` hidden behind `.mp4`, `.jpg`, or `.png` **without renaming**, or strip the disguise in one click. |
| **Nested archives** | Unwrap `.7z → disguised .mp4 → encrypted ZIP64` **in one click** to the innermost files with zero leftover temp folders. |
| **Large archives** | Stream-read single entries to **preview photos, Camera RAW, Office, PDF, subtitles & media** without extracting. |
| **Garbled filenames** | Auto-detected on macOS; switch `GBK`, `Shift-JIS`, `Big5`, or `EUC-KR` from the toolbar on both platforms. |
| **Native integration** | Sandboxed Finder Sync extension, pure C++20 Win11 Explorer menu, configurable double-click actions, and 8 languages. |

<br />

## Download

Get the latest build from the [website](https://artoriashu.github.io/ParcelZip/) (auto-picks your platform with SHA-256 checksums) or [GitHub Releases](https://github.com/ArtoriaShu/ParcelZip/releases/latest):

| Platform | Artifact | Notes |
| :--- | :--- | :--- |
| **macOS** *(Apple Silicon)* | `ParcelZip-<version>-arm64.dmg` | macOS 14.0+ native app + Finder Sync extension |
| **Windows 10/11** *(Recommended)* | `ParcelZip-<version>-windows-x64-setup.exe` | Self-contained 8-language installer (**zero prerequisites**) |
| **Windows 10/11** *(Portable)* | `ParcelZip-<version>-windows-x64-portable.zip` | Self-contained portable archive (unzip & run) |
| **Windows 10/11** *(Lightweight)* | `ParcelZip-<version>-windows-x64-lightweight.zip` | ~8 MB portable build (requires .NET 10 Desktop Runtime) |

**macOS Gatekeeper note**: Community DMGs default to ad-hoc signing (`CODE_SIGN_IDENTITY="-"`). If macOS warns on first launch, run once:

```bash
xattr -dr com.apple.quarantine /Applications/ParcelZip.app
```

> [!TIP]
> **Guided First Launch**: Walks through **file associations → context menu → appearance & double-click action**. Every step is skippable and nothing changes until you press Apply. On macOS, enable the Finder extension during setup or in **Settings → Finder Menu**.

---

## Features

### 1. Multi-Layer Nested Archives & One-Click Deep Unpack

- **Seamless layer-by-layer browsing**: Double-click inner archives to drill straight in with a unified top breadcrumb bar.
- **One-click Recursive Unpack**: Unwraps every intermediate layer to the final content in the source folder and discards temp files automatically.
- **Managed scratch space**: Checks free disk space before opening large nested layers and cleans up on exit.

<p align="center">
  <img src="docs/images/nested-unpack-en.svg" width="100%" alt="A disguised MP4 holding payload.zip and inner.7z, extracted to its innermost files in one click" />
</p>

### 2. Zero-Rename Polyglot Detection & Dual-Mode Repair

- **Fast tail-byte detection**: Opens archives hidden in `.mp4`, `.jpg`, `.png`, `.gif`, `.webp`, `.bin`, or extensionless files while skipping iCloud / OneDrive placeholders and Office OpenXML files.
- **Mode 1 — Strip & Repair**: Streams off prepended media and trailing garbage, repairs ZIP/ZIP64 offsets, and verifies CRC integrity in one click.
- **Mode 2 — Salvage Damaged Archives**: Recovers intact files from incomplete or CRC-corrupted archives via isolated staging and outputs a copyable damage report.

<p align="center">
  <img src="docs/images/polyglot-repair-en.svg" width="100%" alt="A disguised MP4: video data followed by a hidden ZIP64 archive, with Open, Strip &amp; Repair and Test Integrity" />
</p>

<sub>ZIP/ZIP64 tail detection is typically sub-millisecond on local SSDs; embedded 7z/RAR scans depend on prefix size—see <a href="docs/BENCHMARKS.md">docs/BENCHMARKS.md</a>.</sub>

### 3. Instant In-Archive Preview, Filmstrip & Lightbox

Stream-extracts single entries on demand with a **right preview inspector**, jitter-free **thumbnail filmstrip**, and **file properties footer** (resolution, EXIF camera, compression ratio, CRC32). Press `Space` for native **Quick Look** on macOS (or full-window Lightbox in Settings) and full-window **Lightbox** on Windows.

| Category | Supported Formats |
| :--- | :--- |
| **Images & RAW** | `JPG` `PNG` `GIF/WebP (animated)` `HEIC` `AVIF` `SVG` `PSD/PSB` `EXR` `DNG` `CR2/CR3` `NEF` `ARW` `RAF` |
| **Docs & Subtitles** | `PDF` `DOCX/XLSX/PPTX` `ODT/ODS/ODP` `CSV/TSV` `Markdown` sandboxed `HTML` `.srt/.ass/.vtt/.lrc` |
| **Fonts, Code & Binary** | `.ttf/.otf/.woff2` specimens, 100+ code/config types (with `.plist`), audio/video playback, and built-in **Hex Inspector** |

### 4. Native Context Menus & Smart Extract

- **Zero-bloat shell integration**: Sandboxed `ParcelZipFinderSync` on macOS and pure C++20 `IExplorerCommand` + Win11 Sparse Package on Windows (zero `.NET` inside `explorer.exe`).
- **Two menu layouts**: Group under a single `ParcelZip ▸` submenu (default) or surface common actions at the top level, with millisecond polyglot pre-check and split-volume grouping.
- **Smart Extract & headless double-click**: Extracts single-root archives cleanly in place and multi-item archives into a named folder; zero-flash direct extraction on cold launch.

<p align="center">
  <img src="docs/images/context-menus-en.svg" width="100%" alt="The two context-menu layouts" />
</p>

### 5. Dual-Engine Formats, Editing & Security-First Design

Standard `ZIP/ZIP64` (Store, Deflate, ZipCrypto, AES-256) runs on a **native multi-threaded fast path**, backed seamlessly by the official **7-Zip 26.02** engine.

| Category | Formats & Capabilities |
| :--- | :--- |
| **Archives** | `ZIP` `ZIPX` `ZIP64` `7z` `RAR` `RAR5` `TAR` `GZ` `BZ2` `XZ` `ZST` `LZ4` `LZMA` `BR` and split volumes |
| **Images & Installers** | `ISO` `IMG` `UDF` `DMG` `WIM/SWM/ESD` `CAB` `MSI` `PKG` `DEB` `RPM` `XAR` `CHM` `NSIS` |
| **Virtual Disks & Books** | `VHD/VHDX` `VMDK` `VDI` `QCOW2` `CBZ/CBR/CB7/CBT` `APK` `IPA` `JAR` `EPUB` |
| **Create & Edit** | Create `.zip/.7z/.tar.*` (`-mx=0` Store, AES-256, header encryption, split volumes), edit entries & comments in place, build **Windows SFX `.exe`** from `.7z` |
| **Security & Privacy** | Blocks Zip Slip / symlink escapes / NTFS ADS, 512 MB zip-bomb cap, Windows MOTW propagation, **never stores passwords**, **8 languages** & Light/Dark themes |

---

## Keyboard Shortcuts

| Action | macOS | Windows |
| :--- | :--- | :--- |
| Open archive (current / new window) | `⌘ O` / `⇧ ⌘ O` | `Ctrl + O` / `Ctrl + Shift + O` |
| Create new archive | `⌘ N` | `Ctrl + N` |
| Quick Look / Full-Window Lightbox | `Space` *(configurable)* | `Space` *(Lightbox)* |
| Navigate files / flip images | `↑` `↓` / `←` `→` | `↑` `↓` / `←` `→` |
| Toggle Fit / `1:1` actual size | Double-click image | Double-click / Scroll wheel |
| Go up folder / parent nested layer | `⌘ ↑` | `Backspace` / `Alt + ↑` |
| Filter filenames / Open Settings | `⌘ F` / `⌘ ,` | `Ctrl + F` / `Ctrl + ,` |
| Toggle directory tree / preview pane | `⌥ ⌘ S` / `⌥ ⌘ P` | `Ctrl + B` / `Ctrl + P` |
| Extract single file or folder | Drag to Finder / Desktop | Drag to Explorer / Desktop |
| Rename / Delete entry (editable) | `Return` / `⌘ Delete` | `F2` / `Delete` |

---

## Requirements & Building from Source

- **macOS**: macOS 14.0+ on Apple Silicon (`arm64`); Xcode required only for source builds.
- **Windows**: Windows 10 (2004+) or Windows 11 (`x64`) with WebView2 Runtime; **.NET 10 SDK**, **VS C++ Build Tools**, **Windows SDK**, and **Inno Setup 6** for source builds.

### macOS Build & Install

```bash
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
./macos/scripts/build-and-install.sh
```

### macOS Release DMG (Default ad-hoc signing)

```bash
./macos/scripts/build-dmg.sh
```

Opt-in Developer ID signing, Hardened Runtime & Apple notarization (store credentials once via `xcrun notarytool store-credentials`):

```bash
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" DEVELOPMENT_TEAM="TEAMID" ENABLE_HARDENED_RUNTIME=1 NOTARY_KEYCHAIN_PROFILE="parcelzip-notary" ./macos/scripts/build-dmg.sh
```

### Windows Release Build

```powershell
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.5.3 -IncludeFrameworkDependent
```

### Tests & Benchmarks

macOS end-to-end + shared corpus test suite:

```bash
./macos/scripts/run-tests.sh
```

Windows xUnit + shared corpus test suite:

```powershell
pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
```

See [docs/BENCHMARKS.md](docs/BENCHMARKS.md) for opt-in 10k / 100k directory and archive benchmarks.

---

## Project Structure

```text
ParcelZip/
├── .github/workflows/           # Native macOS & Windows CI workflows
├── macos/                       # Native macOS app (SwiftUI + AppKit)
│   ├── ParcelZip/               # Main app (App/, Core/, ViewModels/, UI/)
│   ├── ParcelZipFinderSync/     # Sandboxed Finder Sync context menu extension
│   ├── Shared/                  # Shared between main app & FinderSync
│   ├── Resources/               # AppIcon.icns, bundled 7zz binary, 8 .lproj bundles
│   ├── Tests/                   # End-to-end Swift verification suite
│   └── scripts/                 # 7zz fetcher, xcodeproj generator, tests & DMG scripts
├── windows/                     # Native Windows app (.NET 10 + WebView2 + C++20)
│   ├── ParcelZip.Core/          # Core 7z engine, polyglot/repair, preview transcoders
│   ├── ParcelZip.App/           # Frameless Win32/WebView2 desktop workspace
│   ├── ParcelZip.ShellExt/      # Pure C++20 Win11 Explorer menu + Sparse Package
│   ├── ParcelZip.Tests/         # xUnit automated test suite
│   └── scripts/                 # Asset generator, verifier, tests & Inno Setup scripts
├── site/                        # Product website (8 languages, GitHub Pages)
├── shared/                      # Cross-platform assets, shared corpus & perf harness
└── docs/                        # Benchmark guide (BENCHMARKS.md) & diagram generator
```

---

## Third-Party Components & License

- **License**: Free and open-source software under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE).
- **7-Zip 26.02** by Igor Pavlov: Bundled as external CLI executables (`7zz` / `7z.exe` + `7z.dll`). Mostly **GNU LGPL v2.1+**, with unRAR decompression subject to the **unRAR license restriction**. See [THIRD\_PARTY\_LICENSES.md](THIRD_PARTY_LICENSES.md) and [7-zip.org/license.txt](https://www.7-zip.org/license.txt).

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ParcelZip_logo_zip_en_dark.gif" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ParcelZip_logo_zip_en_light.gif" />
    <img src="docs/images/ParcelZip_logo_zip_en_light.gif" width="440" alt="ParcelZip — Beyond extraction." />
  </picture>
</p>

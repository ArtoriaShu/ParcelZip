<p align="center">
  <img src="shared/assets/AppIcon.svg" width="112" height="112" alt="ParcelZip App Icon" />
</p>

<h1 align="center">ParcelZip</h1>

<p align="center">
  <strong>A fast, free, native macOS &amp; Windows archive manager built with Swift, .NET 10, and 7-Zip.</strong><br/>
  Zero-rename disguised archive detection · Multi-layer nested browsing &amp; one-click deep unpack · Instant in-archive image, filmstrip, lightbox &amp; lyric/subtitle preview.
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="windows/README.md">Windows Docs</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20(arm64)-000000?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Windows-10%2F11%20(x64)-0078D4?style=flat-square&logo=windows" alt="Windows 10/11" />
  <img src="https://img.shields.io/badge/Engine-7--Zip%2026.02-2563EB?style=flat-square&logoColor=white" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/Languages-8%20Locales-7C3AED?style=flat-square" alt="8 Languages" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 License" /></a>
</p>

<p align="center">
  <img src="docs/images/workspace-showcase-en.svg" width="100%" alt="ParcelZip Three-Pane Native macOS Workspace" />
</p>

---

## What Makes ParcelZip Different

ParcelZip is crafted natively for Apple Silicon to handle both everyday compression and the trickiest real-world archives without friction:

| Standout Capability | What It Does for You |
| --- | --- |
| **One-Click Nested Unpack** | Drill seamlessly into multi-layer nested archives (e.g. `.7z` → disguised `.mp4` → encrypted `ZIP64`) and unwrap straight through all layers directly to the final payload—zero leftover temp files. |
| **Zero-Rename Disguised Archives** | Automatically detects hidden `ZIP / ZIP64 / 7z / RAR` payloads appended to `.mp4`, `.jpg`, `.png`, `.gif`, `.bin`, or extensionless files in `< 0.5 ms`—browse, extract, or strip back to a clean archive without renaming extensions. |
| **Instant In-Archive Preview** | Preview high-res photos, videos, audio, PDFs, and code inside 5 GB+ encrypted archives without extracting the whole archive (~10 ms single-file stream extraction + `Space` Quick Look + drag-out extraction). |
| **Smart & Clean Extraction** | Automatically prevents both nested duplicate folders and desktop clutter, strips `__MACOSX` / `.DS_Store`, switches garbled encodings (`UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR`) in one click, and applies safe conflict policies. |
| **Native Finder Integration & 8 Languages** | Right-click directly in Finder (including millisecond disguise detection and split-volume deduplication) with 8 mainstream languages switchable live across the app and Finder menu. |

---

## Features

### Multi-Layer Nested Archives & One-Click Deep Unpack
- **Seamless layer-by-layer browsing**: Double-click an archive inside another archive (even encrypted or disguised layers like `.7z` → disguised `.mp4` → encrypted `ZIP64`) to step straight in with a unified top breadcrumb bar.
- **One-click Recursive Unpack**: Automatically unwraps nested archives all the way down to the final content directly in the original archive's folder, discarding every intermediate temporary file automatically.
- **Safe managed workspace**: Checks available disk space before opening large nested layers and automatically cleans up temporary scratch directories when stepping back or closing the window.

<p align="center">
  <img src="docs/images/nested-unpack-en.svg" width="100%" alt="Multi-Layer Nested Archives & Recursive Unpack Flow" />
</p>

### Zero-Rename Polyglot Detection & Dual-Mode Repair
- **Millisecond disguise detection**: Opens disguised `.mp4`, `.jpg`, `.png`, `.gif`, `.webp`, `.bin`, or extensionless files by locating ZIP/ZIP64 EOCD offsets in `< 0.5 ms` (independent of prepended video size) and scanning embedded `7z` / `RAR4` / `RAR5` signatures.
- **Mode 1 — Strip Disguise & Fix Structure**: Streams off prepended video/image bytes and trailing garbage, normalizes ZIP/ZIP64 central directory offsets (with `/usr/bin/zip -FF` fallback), and offers one-click CRC integrity verification on the repaired output.
- **Mode 2 — Salvage Damaged Archives**: Recovers intact files from incomplete downloads or CRC-corrupted archives and generates a copyable per-entry damage report.

<p align="center">
  <img src="docs/images/polyglot-repair-en.svg" width="100%" alt="Zero-Rename Polyglot Detection & Streaming Strip Repair" />
</p>

### Instant In-Archive Preview, Filmstrip & Spacebar Lightbox (macOS & Windows)
- **Built-in right preview inspector & file properties footer**: Stream-extracts individual entries on demand (opening a single photo inside a 5 GB+ encrypted archive in ~10 ms) with auto-fit image viewing, double-click `1:1` / Fit zoom toggle, bottom **thumbnail filmstrip**, **file properties footer** (resolution, EXIF camera model, original/packed size, compression ratio, method, CRC32), and large-file safety guard.
- **Comprehensive cross-platform format preview**:
  - **Images & Camera RAW**: `JPG/JFIF`, `PNG/APNG`, `GIF`, `WebP`, `HEIC/HEIF`, `AVIF`, `BMP`, `TIFF`, `ICO/CUR/ICNS`, `SVG/SVGZ`, `PSD/PSB`, `TGA`, `DDS`, `EXR`, `PPM/PGM/PBM`, and Camera RAW (`DNG`, `CR2/CR3`, `NEF`, `ARW`, `RAF`, `ORF`, `RW2`, `PEF`, `SRW`, etc.) on **both** macOS (ImageIO) and Windows (WIC + built-in RAW/PSD/TGA/PPM/ICNS decoders).
  - **Documents, Spreadsheets, Slides & Rich Text**: `PDF`, `DOCX/XLSX/PPTX`, `ODT/ODS/ODP`, `RTF`, `CSV/TSV` (interactive sticky-header table + raw source toggle), sandboxed `HTML/HTM`, `Markdown`, and **Lyrics/Subtitles** (`.lrc`, `.srt`, `.vtt`, `.ass`, `.ssa`, `.sbv`, `.sub`, `.smi`, `.ttml`).
  - **Fonts, Code, Media & Binary**: Live font specimen (`.ttf`, `.otf`, `.woff`, `.woff2`, `.ttc`), 100+ source/config/script extensions (with binary `.plist` auto-decoding & smart UTF-8/UTF-16/GB18030/Shift-JIS detection), audio/video playback, and built-in **Hex Inspector** (magic signature + hex/ASCII dump) for unknown binary files.
- **Full-window Spacebar Lightbox**: Press `Space` on any entry on both macOS and Windows to launch the full-window lightbox with `←` / `→` instant image flipping, zoom/pan, bottom filmstrip, Render/Source toggle, and `Esc` / `Space` to close (macOS also keeps native Quick Look one click away).
- **Windows 10/11 Native Port (`windows/`)**: Includes a crisp macOS-inspired Light & Graphite Dark desktop app (.NET 10 + WebView2, installer & portable ZIP), native C++20 Win11 Explorer context menu (`IExplorerCommand`), and a zero-dependency pure-C# ZIP/ZIP64 Central Directory reconstructor. See [windows/README.md](windows/README.md) for Windows build details.

### Full Format Support, Smart Extract & Encoding Switcher
- **Official 7-Zip 26.02 engine**: Browse and extract 60+ archive & disk image formats—`ZIP`, `ZIPX`, `ZIP64`, `7z`, `RAR`, `RAR5`, `TAR`, `GZ`, `BZ2`, `XZ`, `ZST`, `LZ4`, `LZMA`, `BR`, `CAB`, `ARJ`, `LZH/LHA`, `CPIO`, `RPM`, `DEB`, `XAR`, `PKG`, `ISO`, `IMG`, `UDF`, `DMG`, `WIM/SWM/ESD`, `MSI`, `CHM`, `NSIS`, `VHD/VHDX`, `VMDK`, `VDI`, `QCOW2`, `CBZ/CBR/CB7/CBT`, `APK/IPA/JAR/EPUB`, and multi-volume split archives.
- **Create & edit archives**: Create `.zip`, `.7z`, `.tar`, `.tar.gz`, `.tar.bz2`, and `.tar.xz` archives with configurable compression levels (including **Store / zero-compression `-mx=0`** for photo packs & media), AES-256 encryption, 7z filename encryption (`-mhe=on`), split volumes, and automatic exclusion of `.DS_Store` and `__MACOSX`. Add, rename, or delete entries in place inside standard `.zip`, `.7z`, and `.tar` archives.
- **Smart Extract & conflict policies**: Automatically extracts single-root archives cleanly into the current folder and multi-item archives into a newly created named folder, staging privately with path-traversal validation before applying your chosen collision policy (**Keep Both**, **Skip**, or **Overwrite**).
- **One-click code page switcher**: Switch between `Auto`, `UTF-8`, `GBK`, `Shift-JIS`, `Big5`, and `EUC-KR` from the toolbar to fix cross-platform garbled filenames instantly.

### Finder Context Menu Extension (`ParcelZipFinderSync`)
- Lightweight sandboxed Finder Sync extension monitoring your Home directory and `/Volumes` (external drives).
- **Two menu layouts** configurable in Settings (`⌘,`):
  - **Compact Submenu (default)**: Keeps Finder tidy with a single `ParcelZip ▸` submenu.
  - **Flat Frequent Actions**: Surfaces common actions directly at the top level with a `More ParcelZip Actions ▸` submenu.
- **Millisecond polyglot pre-check & split-volume grouping**: Automatically exposes hidden-archive actions when right-clicking disguised `.mp4` / `.jpg` / `.png` files or symlinks, and collapses multi-volume selections into a single action.

<p align="center">
  <img src="docs/images/finder-menus-en.svg" width="100%" alt="Finder Context Menu Modes" />
</p>

### Multi-Language Support & Privacy-First Design
- **8 mainstream languages built in**: Automatically follows macOS system language, or switches live in **Settings (`⌘,`) → General → Language** (takes effect immediately in both the main app and Finder menus):
  - **English** · **简体中文** · **繁體中文** · **日本語** · **한국어** · **Deutsch** · **Français** · **Español**
- **No stored passwords**: Passwords are never saved to disk or Keychain—only held transiently in memory for the active window or current batch operation.
- **Independent multi-window support**: Open and work on multiple archives side by side in separate windows.

---

## Requirements

- **macOS 14.0 (Sonoma)** or later
- **Apple Silicon (arm64)**
- **Xcode** (for building from source)

---

## Installation (Build from Source)

```bash
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
./macos/scripts/build-and-install.sh
```

What `macos/scripts/build-and-install.sh` does automatically:
1. Verifies the bundled official `7zz` 26.02 arm64 binary against its pinned SHA-256 checksum (downloading it if absent).
2. Generates `macos/Resources/AppIcon.icns` from `shared/tools/generate-icon.py` if missing.
3. Generates `macos/ParcelZip.xcodeproj` and builds Release arm64 targets (`ParcelZip.app` + `ParcelZipFinderSync.appex`).
4. Signs the app and extension, installs `/Applications/ParcelZip.app`, cleans temporary build products from LaunchServices so Spotlight shows only one copy, and activates the Finder Sync extension via `pluginkit`.

### First-Time Setup
Open **ParcelZip → Settings (`⌘,`)**:
- **Finder Context Menu**: Check live extension status, click **Enable Finder Extension** (or open System Settings), and switch between Compact Submenu and Flat modes.
- **General & Extract**: Click **Set as Default App** to associate `.zip`, `.7z`, `.rar`, `.tar`, `.gz`, `.bz2`, and `.xz` with ParcelZip, pick your language, and configure your preferred conflict policy.

---

## Usage & Keyboard Shortcuts

| Action | Shortcut / Gesture |
| --- | --- |
| Open archive (current window) | `⌘ O` |
| Open archive in new window | `⇧ ⌘ O` |
| Create new archive | `⌘ N` |
| Quick Look selected entry | `Space` |
| Navigate files / flip images | `↑` / `↓` |
| Toggle image Fit / `1:1` actual size | Double-click image |
| Go up one folder / parent nested layer | `⌘ ↑` |
| Filter filenames in archive | `⌘ F` |
| Toggle left sidebar directory tree | `⌥ ⌘ S` |
| Toggle right preview inspector | `⌥ ⌘ P` |
| Open Settings | `⌘ ,` |
| Extract single file or folder | Drag directly to Finder / Desktop |
| Delete selected entries (editable archives) | `⌘ Delete` |

---

## Project Structure

```text
ParcelZip/
├── macos/                       # Native macOS app (SwiftUI + AppKit)
│   ├── ParcelZip/               # Main app (App/, Core/, ViewModels/, UI/)
│   ├── ParcelZipFinderSync/     # Sandboxed Finder Sync context menu extension
│   ├── Shared/                  # Shared between main app & FinderSync
│   ├── Resources/               # AppIcon.icns, bundled 7zz binary, 8 .lproj bundles
│   ├── Tests/                   # End-to-end Swift verification suite
│   └── scripts/                 # 7zz fetcher, xcodeproj generator, build & DMG scripts
├── windows/                     # Native Windows 10/11 app (.NET 10 + WebView2 + C++20)
│   ├── ParcelZip.Core/          # Core 7z engine, polyglot/repair, preview transcoders
│   ├── ParcelZip.App/           # Desktop host + WebView2 workspace UI
│   ├── ParcelZip.ShellExt/      # Native C++20 Win11 IExplorerCommand shell extension
│   ├── ParcelZip.Tests/         # xUnit automated test suite
│   └── scripts/                 # Asset generator, Inno Setup & release scripts
├── shared/                      # Cross-platform single sources of truth
│   ├── assets/AppIcon.svg       # Master vector icon
│   └── tools/                   # Shared icon renderer & 8-language catalog generator
└── docs/images/                 # Bilingual SVG visual guides for READMEs
```

---

## Third-Party Components

- **7-Zip (`7zz` 26.02)** by Igor Pavlov — bundled as an external CLI executable. Most of 7-Zip is licensed under the **GNU LGPL v2.1+**, with the unRAR decompression code subject to the **unRAR license restriction** (cannot be used to recreate a RAR compression algorithm). See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [7-zip.org/license.txt](https://www.7-zip.org/license.txt).

## License

ParcelZip is free and open-source software licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) for the full license text.

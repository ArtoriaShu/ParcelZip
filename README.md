<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/parcelzip_banner_dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/parcelzip_banner_light.svg" />
    <img src="docs/images/parcelzip_banner_light.svg" width="100%" alt="ParcelZip — Beyond extraction." />
  </picture>
</p>

<p align="center">
  A free, native archive manager for macOS and Windows. Opens archives disguised as videos and images without renaming, unwraps nested archives in one click, and previews photos, RAW, Office files and subtitles without extracting.
</p>

<p align="center">
  <a href="https://artoriashu.github.io/ParcelZip/"><strong>Website</strong></a> · <a href="https://github.com/ArtoriaShu/ParcelZip/releases/latest"><strong>Download</strong></a> · <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/latest"><img src="https://img.shields.io/github/v/release/ArtoriaShu/ParcelZip?style=flat-square&color=0EA5E9" alt="Latest Release" /></a>
  <a href="https://github.com/ArtoriaShu/ParcelZip/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ArtoriaShu/ParcelZip/ci.yml?branch=main&style=flat-square&label=CI" alt="CI Status" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20(arm64)-000000?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Windows-10%2F11%20(x64)-0078D4?style=flat-square&logo=windows" alt="Windows 10/11" />
  <img src="https://img.shields.io/badge/Engine-7--Zip%2026.02-2563EB?style=flat-square&logoColor=white" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/Languages-8%20Locales-7C3AED?style=flat-square" alt="8 Languages" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 License" /></a>
</p>

---

## Download

Get the latest version from the [website](https://artoriashu.github.io/ParcelZip/) (it picks the right build for your system and lists sizes and SHA-256 checksums) or from [GitHub Releases](https://github.com/ArtoriaShu/ParcelZip/releases/latest):

| Platform | Artifact | Notes |
| --- | --- | --- |
| **macOS (Apple Silicon)** | `ParcelZip-<version>-arm64.dmg` | macOS 14.0+ native SwiftUI/AppKit app + Finder Sync extension |
| **Windows 10/11 (Recommended)** | `ParcelZip-<version>-windows-x64-setup.exe` | Self-contained 8-language Inno Setup installer (zero prerequisites) |
| **Windows 10/11 (Portable)** | `ParcelZip-<version>-windows-x64-portable.zip` | Self-contained portable archive (unzip & run) |
| **Windows 10/11 (Lightweight)** | `ParcelZip-<version>-windows-x64-lightweight.zip` | ~8 MB portable archive (requires .NET 10 Desktop Runtime) |

> **macOS Gatekeeper note**: Prebuilt community DMGs default to local ad-hoc signing (`CODE_SIGN_IDENTITY="-"`). If macOS warns on first launch for an ad-hoc build, run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/ParcelZip.app
> ```
> Maintainers can also build signed and notarized DMGs with Hardened Runtime using a Developer ID identity and `notarytool` keychain profile—see [macOS Release DMG, Hardened Runtime & Notarization](#macos-release-dmg-hardened-runtime--notarization).

### First Launch

On first launch, ParcelZip walks you through a short setup: **file associations → Finder / Explorer context menu → appearance & double-click action → summary**. Every step can be skipped, and nothing changes on your system until you press Apply / Enable / Save. The summary re-reads the system and shows what actually took effect.

- Rerun the setup anytime from **Settings → General & Extract**.
- **Settings → File Associations** shows the default app the system really uses for each format, with Set as Default and Repair Registration.
- **Settings → Finder Menu** (macOS) / **Explorer Menu** (Windows) shows the extension status, enables it in one click, and switches between the two menu layouts.
- On macOS the Finder extension is opt-in; enable it in the setup or in Settings.

---

## What Makes ParcelZip Different

Native apps for **macOS (Apple Silicon)** and **Windows 10/11 (x64)** with the same features on both, built for everyday archives and the awkward ones:

| | |
| --- | --- |
| **No renaming** | `ZIP`, `7z` and `RAR` hidden behind `.mp4`, `.jpg`, `.png` or extensionless files open directly. Strip the disguise back to a clean archive in one click. |
| **One click to the core** | Archives inside archives (e.g. `.7z` → disguised `.mp4` → encrypted `ZIP64`) unwrap to the innermost files. No leftover temp files. |
| **Preview first** | Reads only the selected entry: photos, Camera RAW, Office, PDF, subtitles, fonts, audio and video, even in large encrypted archives. |
| **Fix garbled names** | Switch between `GBK`, `Shift-JIS`, `Big5` and `EUC-KR` from the toolbar; auto-detected on macOS. |
| **Fits into your system** | Finder and Explorer context menus, file associations, a configurable double-click action, and 8 languages. |

<p align="center">
  <img src="site/src/assets/workspace-en.svg" width="100%" alt="ParcelZip main window: folder tree, file list and preview pane" />
</p>

The [website](https://artoriashu.github.io/ParcelZip/) has an interactive feature map, scenario walkthroughs and the full release history.

---

## Features

### Multi-Layer Nested Archives & One-Click Deep Unpack
- **Seamless layer-by-layer browsing**: Double-click an archive inside another archive (even encrypted or disguised layers like `.7z` → disguised `.mp4` → encrypted `ZIP64`) to step straight in with a unified top breadcrumb bar.
- **One-click Recursive Unpack**: Automatically unwraps nested archives all the way down to the final content directly in the original archive's folder, discarding every intermediate temporary file automatically.
- **Safe managed workspace**: Checks available disk space before opening large nested layers and automatically cleans up temporary scratch directories when stepping back or closing the window.

<p align="center">
  <img src="docs/images/nested-unpack-en.svg" width="100%" alt="A disguised MP4 holding payload.zip and inner.7z, extracted to its innermost files in one click" />
</p>

### Zero-Rename Polyglot Detection & Dual-Mode Repair
- **Fast tail-byte disguise detection**: Opens disguised `.mp4`, `.jpg`, `.png`, `.gif`, `.webp`, `.bin`, or extensionless files by locating ZIP/ZIP64 EOCD offsets from the file tail (typically sub-millisecond on local SSDs, independent of prepended video size; forward signature scans for embedded `7z` / `RAR4` / `RAR5` depend on prefix size and storage—see [docs/BENCHMARKS.md](docs/BENCHMARKS.md))—while safely skipping cloud-offloaded iCloud / OneDrive placeholders and Office OpenXML containers.
- **Mode 1 — Strip Disguise & Fix Structure**: Streams off prepended video/image bytes and trailing garbage, normalizes ZIP/ZIP64 central directory offsets (with `/usr/bin/zip -FF` fallback on macOS and a zero-dependency pure-C# ZIP/ZIP64 Local Header Reconstructor on Windows), and offers one-click CRC integrity verification.
- **Mode 2 — Salvage Damaged Archives**: Recovers intact files from incomplete downloads or CRC-corrupted archives through an isolated staging pass and generates a copyable per-entry damage report.

<p align="center">
  <img src="docs/images/polyglot-repair-en.svg" width="100%" alt="A disguised MP4: video data followed by a hidden ZIP64 archive, with Open, Strip &amp; Repair and Test Integrity" />
</p>

### Instant In-Archive Preview, Filmstrip, Quick Look & Lightbox (macOS & Windows)
- **Built-in right preview inspector, bottom filmstrip & metadata footer**: Stream-extracts individual entries on demand without unpacking the whole archive (typically tens of milliseconds on local SSDs for indexed ZIP/ZIP64 archives; solid `.7z`/`.rar` blocks, encryption, and slower storage take longer—see [docs/BENCHMARKS.md](docs/BENCHMARKS.md)) with auto-fit viewing, double-click `1:1` / Fit zoom toggle, jitter-free **thumbnail filmstrip**, **file properties footer** (resolution, EXIF camera model, original/packed size, compression ratio, method, CRC32), and large-file safety guard.
- **Comprehensive cross-platform format preview**:
  - **Images & Camera RAW**: `JPG/JFIF`, `PNG/APNG`, `GIF` (animated), `WebP` (animated), `HEIC/HEIF`, `AVIF`, `BMP`, `TIFF`, `ICO/CUR/ICNS`, `SVG/SVGZ`, `PSD/PSB`, `TGA`, `DDS`, `EXR`, `PPM/PGM/PBM`, and Camera RAW (`DNG`, `CR2/CR3`, `NEF`, `ARW`, `RAF`, `ORF`, `RW2`, `PEF`, `SRW`, etc.) on **both** macOS (ImageIO) and Windows (WIC + built-in RAW/PSD/TGA/PPM/ICNS decoders).
  - **Documents, Spreadsheets, Slides & Rich Text**: `PDF`, `DOCX/XLSX/PPTX` (interactive multi-sheet tabs & slide cards), `ODT/ODS/ODP`, `RTF`, `CSV/TSV` (sticky-header table + raw source toggle), strictly sandboxed offline `HTML/HTM`, `Markdown`, and **Lyrics/Subtitles** (`.lrc`, `.srt`, `.vtt`, `.ass`, `.ssa`, `.sbv`, `.sub`, `.smi`, `.ttml`).
  - **Fonts, Code, Media & Binary**: Live font specimen (`.ttf`, `.otf`, `.woff`, `.woff2`, `.ttc`), 100+ source/config/script extensions (with binary `.plist` auto-decoding & smart UTF-8/UTF-16/GB18030/Shift-JIS detection), audio/video playback, and built-in **Hex Inspector** (magic signature + hex/ASCII dump) for unknown binary files.
- **Quick Look & Full-Window Lightbox**:
  - **macOS**: Pressing `Space` triggers native **Quick Look** by default; enable **Use Full-Window Lightbox on Spacebar** in Settings (`⌘,`) to use the full-window Lightbox on `Space`, or launch either view from the preview toolbar anytime.
  - **Windows**: Pressing `Space` opens the full-window **Lightbox** with `←` / `→` flipping, zoom/pan, bottom filmstrip, Render/Source toggle, and `Esc` / `Space` to close.

### Full Format Support, Smart Extract, Double-Click Actions & Encoding Switcher
- **Official 7-Zip 26.02 engine + native multi-threaded ZIP/ZIP64 fast path**: Browse and extract 60+ archive & disk image formats—`ZIP`, `ZIPX`, `ZIP64`, `7z`, `RAR`, `RAR5`, `TAR`, `GZ`, `BZ2`, `XZ`, `ZST`, `LZ4`, `LZMA`, `BR`, `CAB`, `ARJ`, `LZH/LHA`, `CPIO`, `RPM`, `DEB`, `XAR`, `PKG`, `ISO`, `IMG`, `UDF`, `DMG`, `WIM/SWM/ESD`, `MSI`, `CHM`, `NSIS`, `VHD/VHDX`, `VMDK`, `VDI`, `QCOW2`, `CBZ/CBR/CB7/CBT`, `APK/IPA/JAR/EPUB`, and multi-volume split archives. Standard `ZIP/ZIP64` archives (Store, Deflate, ZipCrypto, and WinZip AES-256) take a pure-native multi-threaded extraction & instant password pre-check fast path, falling back seamlessly to 7-Zip for methods like Deflate64, LZMA, or BZip2.
- **Create & edit archives**: Create `.zip`, `.7z`, `.tar`, `.tar.gz`, `.tar.bz2`, and `.tar.xz` archives with configurable compression levels (including **Store / zero-compression `-mx=0`** for photo packs & media), AES-256 encryption, 7z filename encryption (`-mhe=on`), split volumes, and automatic exclusion of `.DS_Store` and `__MACOSX`. Add, rename, or delete entries in place inside standard `.zip`, `.7z`, and `.tar` archives.
- **Self-extracting archives & archive comments**: Turn a `.7z` into a **self-extracting Windows `.exe`** (official 7-Zip GUI SFX module; recipients need no archiver) from either platform. View ZIP / RAR **archive comments** (legacy GBK / Shift-JIS / Big5 / EUC-KR comments are auto-decoded and shown as plain text, never as clickable links), and add, edit or remove comments on plain `.zip` archives in place or while creating them.
- **Smart Extract & configurable double-click behavior**:
  - Automatically extracts single-root archives cleanly into the current folder and multi-item archives into a newly created named folder, validating every path & symlink/reparse point before applying **Keep Both**, **Skip**, or **Overwrite** (never overwriting the source archive itself).
  - Configure **When Double-Clicking an Archive** in Settings to **Open in ParcelZip** (default), **Smart Extract Directly**, or **Extract Directly to Named Folder**—with zero-flash headless direct extraction on cold launch (automatically revealing progress or password prompts when needed).
- **Automatic CJK encoding & one-click code page switcher**: Automatically detects legacy `GBK / Shift-JIS / Big5 / EUC-KR` ZIP filenames on macOS (without requiring manual switching), and lets you switch between `Auto`, `UTF-8`, `GBK`, `Shift-JIS`, `Big5`, and `EUC-KR` from the toolbar anytime on both platforms.

### Native System Context Menus (macOS Finder & Windows 11 Explorer)
- **macOS (`ParcelZipFinderSync`)**: Lightweight sandboxed Finder Sync extension monitoring your Home directory and `/Volumes`, communicating with the main app over HMAC-SHA256 authenticated IPC.
- **Windows (`ParcelZip.ShellExt`)**: Pure native C++20 `IExplorerCommand` COM DLL (zero `.NET` runtime inside `explorer.exe`) packaged with a Windows 11 External Location Sparse Package for native top-level context menus (plus automatic per-user classic menu fallback).
- **Two menu layouts** configurable in Settings on both platforms:
  - **Group under one submenu (Recommended, default)**: Keeps context menus tidy with a single `ParcelZip ▸` submenu.
  - **Show common actions at the top level**: Surfaces common actions directly in the menu, with the rest under `More ParcelZip Actions ▸`.
- **Millisecond polyglot pre-check & split-volume grouping**: Automatically exposes hidden-archive actions when right-clicking disguised `.mp4` / `.jpg` / `.png` files, skips cloud-only placeholders, and deduplicates multi-volume selections into a single action.

<p align="center">
  <img src="docs/images/context-menus-en.svg" width="100%" alt="The two context-menu layouts" />
</p>

### 8 Languages, Security-First & Privacy-First Design
- **8 mainstream languages built in**: Follows system language automatically or switches live in **Settings → General & Extract → Language** (updating both the app and Finder/Explorer menus):
  - **English** · **简体中文** · **繁體中文** · **日本語** · **한국어** · **Deutsch** · **Français** · **Español**
- **Light, Dark & System themes**: Crisp pure-white Light and Graphite Dark themes across both macOS and Windows.
- **Hardened against untrusted archives**: Blocks Zip Slip path traversal, chained symlinks/reparse points, Windows DOS reserved names & NTFS Alternate Data Streams (`:`), caps streaming previews at 512 MB against zip bombs, sandboxes HTML previews offline with strict CSP, and propagates Mark-of-the-Web (`:Zone.Identifier`) on Windows.
- **No stored passwords**: Passwords are never written to disk or Keychain—only held transiently in memory for the active window or current batch run.

---

## Requirements

- **macOS**: macOS 14.0 (Sonoma) or later on **Apple Silicon (`arm64`)** (Xcode required only when building from source)
- **Windows**: Windows 10 (2004+) or Windows 11 (`x64`) with WebView2 Runtime (built into Windows 11 and modern Windows 10). Building from source requires **.NET 10 SDK**, **Visual Studio C++ Build Tools**, **Windows 10/11 SDK** (`makeappx.exe`), and **Inno Setup 6**.

---

## Building from Source

### macOS
```bash
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
./macos/scripts/build-and-install.sh
```
This verifies the bundled official `7zz` 26.02 arm64 binary against its SHA-256 checksum, generates `AppIcon.icns` and `ParcelZip.xcodeproj`, builds Release targets (`ParcelZip.app` + `ParcelZipFinderSync.appex`), installs `/Applications/ParcelZip.app`, and activates the Finder Sync extension via `pluginkit` (unlike the DMG, where the extension is opt-in).

#### macOS Release DMG, Hardened Runtime & Notarization
```bash
# Default: ad-hoc signed DMG (no Apple Developer account required)
./macos/scripts/build-dmg.sh

# Opt-in: Developer ID signing + Hardened Runtime + Apple notarization & stapling
# (first store credentials once via `xcrun notarytool store-credentials <profile> ...`)
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
DEVELOPMENT_TEAM="TEAMID" \
ENABLE_HARDENED_RUNTIME=1 \
NOTARY_KEYCHAIN_PROFILE="parcelzip-notary" \
./macos/scripts/build-dmg.sh
```
With `NOTARY_KEYCHAIN_PROFILE` set, `build-dmg.sh` signs `7zz`, the FinderSync extension, and the app with Hardened Runtime and secure timestamps. It then signs the DMG, submits it to Apple, staples and validates the ticket, and writes the final SHA-256 checksum. Local builds default to ad-hoc signing.

### Windows
```powershell
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.5.0 -IncludeFrameworkDependent
```
This verifies bundled official `7z.exe` / `7z.dll` 26.02 x64 binaries, runs all xUnit tests, compiles the C++20 `ParcelZip.ShellExt.dll` and Win11 Sparse Package, publishes self-contained & framework-dependent builds, and packages the Inno Setup installer and portable ZIPs with `.sha256` files.

### Testing & Performance Benchmarks
Both platforms share a deterministic, portable synthetic test corpus (`shared/tools/generate-test-corpus.py`) covering harmless samples, explicit ZIP64, disguised MP4+ZIP64 polyglots, conflict policies, cancellation cleanup, and optional password-protected fixtures:

```bash
# macOS end-to-end + shared corpus test suite
./macos/scripts/run-tests.sh

# Windows xUnit + shared corpus test suite
pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
```

For reproducible **opt-in 10k / 100k large directory and archive benchmarks**, timing qualifications, and optional local real-sample smoke tests, see [docs/BENCHMARKS.md](docs/BENCHMARKS.md).

---

## Keyboard Shortcuts & Gestures

| Action | macOS | Windows |
| --- | --- | --- |
| Open archive (current window) | `⌘ O` | `Ctrl + O` |
| Open archive in new window | `⇧ ⌘ O` | `Ctrl + Shift + O` |
| Create new archive | `⌘ N` | `Ctrl + N` |
| Quick Look / Full-Window Lightbox | `Space` *(Quick Look by default; Lightbox optional in Settings)* | `Space` *(Full-Window Lightbox)* |
| Navigate files / flip images | `↑` / `↓` (`←` / `→` in Lightbox) | `↑` / `↓` (`←` / `→` in Lightbox) |
| Toggle image Fit / `1:1` actual size | Double-click image | Double-click image / Scroll wheel zoom |
| Go up one folder / parent nested layer | `⌘ ↑` | `Backspace` / `Alt + ↑` |
| Filter filenames in archive | `⌘ F` | `Ctrl + F` |
| Toggle left sidebar directory tree | `⌥ ⌘ S` | `Ctrl + B` |
| Toggle right preview inspector | `⌥ ⌘ P` | `Ctrl + P` |
| Open Settings | `⌘ ,` | `Ctrl + ,` |
| Extract single file or folder | Drag directly to Finder / Desktop | Drag directly to Explorer / Desktop |
| Rename / Delete selected entry (editable) | `Return` / `⌘ Delete` | `F2` / `Delete` |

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
│   └── scripts/                 # 7zz fetcher, xcodeproj generator, tests, perf & DMG scripts
├── windows/                     # Native Windows 10/11 app (.NET 10 + WebView2 + C++20)
│   ├── ParcelZip.Core/          # Core 7z engine, polyglot/repair, preview transcoders
│   ├── ParcelZip.App/           # Frameless Win32/WebView2 host & desktop UI
│   ├── ParcelZip.ShellExt/      # Pure C++20 Win11 IExplorerCommand COM DLL + Sparse Package
│   ├── ParcelZip.Tests/         # xUnit automated test suite (including shared corpus tests)
│   └── scripts/                 # Asset generator, 7z verifier, test runner, Inno Setup & release scripts
├── site/                        # Product website (8 languages, deployed to GitHub Pages)
├── shared/                      # Cross-platform single sources of truth
│   ├── assets/AppIcon.svg       # Master vector icon
│   └── tools/                   # Icon/lproj generators, shared test corpus & opt-in perf harness
└── docs/                        # Benchmark guide (BENCHMARKS.md), README diagrams & their generator (tools/make_images.py)
```

---

## Third-Party Components

- **7-Zip (`7zz` on macOS, `7z.exe` + `7z.dll` on Windows, version 26.02)** by Igor Pavlov — bundled as external CLI executables. Most of 7-Zip is licensed under the **GNU LGPL v2.1+**, with the unRAR decompression code subject to the **unRAR license restriction** (cannot be used to recreate a RAR compression algorithm). See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [7-zip.org/license.txt](https://www.7-zip.org/license.txt).

## License

ParcelZip is free and open-source software licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) for the full license text.

<details>
<summary>ParcelZip logo animation</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ParcelZip_logo_zip_en_dark.gif" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ParcelZip_logo_zip_en_light.gif" />
    <img src="docs/images/ParcelZip_logo_zip_en_light.gif" width="520" alt="Animated ParcelZip logo — Beyond extraction." />
  </picture>
</p>
</details>

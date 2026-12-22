<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/parcelzip_banner_dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/images/parcelzip_banner_light.svg" />
  <img src="docs/images/parcelzip_banner_light.svg" width="100%" alt="ParcelZip — Beyond extraction." />
</picture>

<br />

**Cross-platform desktop archive manager for macOS and Windows.**<br />
Open disguised and nested archives directly, preview files without extracting, and drag out only what you need.

<p>
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.7.3"><img src="https://img.shields.io/badge/release-v1.7.3-E85D3F?style=flat-square" alt="Release v1.7.3" /></a>
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B%20%C2%B7%20Windows%2010%2F11-18181B?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/engine-7--Zip%2026.02-3F3F46?style=flat-square" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/languages-8-3F3F46?style=flat-square" alt="8 Languages" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 License" /></a>
</p>

<p>
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-arm64.dmg"><img src="docs/images/download-mac.svg" width="256" alt="Download for macOS 14+ · Apple silicon · DMG" /></a>
  &nbsp;&nbsp;
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-windows-x64-setup.exe"><img src="docs/images/download-win.svg" width="256" alt="Download for Windows 10/11 · x64 · EXE" /></a>
</p>

<p>
  <a href="https://artoriashu.github.io/ParcelZip/"><strong>Website</strong></a> ·
  <a href="https://artoriashu.github.io/ParcelZip/#film">Watch Demo</a> ·
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.7.3">Release Notes</a> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

</div>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="site/src/assets/shot/mac-en.webp" alt="ParcelZip on macOS" />
      <br />
      <sub><strong>macOS</strong> · SwiftUI + AppKit + Finder Sync</sub>
    </td>
    <td align="center" width="50%">
      <img src="site/src/assets/shot/win-en.webp" alt="ParcelZip on Windows" />
      <br />
      <sub><strong>Windows</strong> · .NET 10 + WebView2 + Win11 Explorer</sub>
    </td>
  </tr>
</table>

> [!TIP]
> **New in [v1.7.3](https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.7.3)** — Broad mainstream preview coverage & stability fixes: added custom `.ico`/`.cur` decoding (16/24/32-bit DIB masks, zero-alpha icons, largest-frame selection, damaged-frame fallback, and SVG-in-ICO), added QOI/PCX/XBM/SVGZ decoding and bounded SVG rasterization, raised the audio preview cap from 50 MB to 200 MB with MP3-in-WAV/WebM/MIDI playback on macOS and native Windows Media Foundation + AIFF-to-WAV transcoding (ADPCM, WMA, AMR, AC-3, AIFF), added macro/template Office support, iWork embedded previews on Windows, dotfile/notebook/lock and unknown-file text sniffing, and fixed a macOS Quick Look double-close crash.

---

## Installation

### Direct Downloads

| Platform | Recommended | Portable |
| :--- | :--- | :--- |
| **macOS 14+ (Apple Silicon)** | [ParcelZip-1.7.3-arm64.dmg](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-arm64.dmg) — App + Finder extension | — |
| **Windows 10/11 (x64)** | [ParcelZip-1.7.3-windows-x64-setup.exe](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-windows-x64-setup.exe) — Self-contained 8-language installer | [Self-contained ZIP](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-windows-x64-portable.zip) · [Lightweight ZIP](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-windows-x64-lightweight.zip) *(requires .NET 10 Desktop Runtime)* |

All release packages and SHA-256 checksums are published on the [Releases page](https://github.com/ArtoriaShu/ParcelZip/releases).

### Package Managers

**macOS (Homebrew)**

```bash
brew trust artoriashu/tap
brew install --cask artoriashu/tap/parcelzip && xattr -dr com.apple.quarantine /Applications/ParcelZip.app
```

**Windows (Scoop)**

```powershell
scoop bucket add artoriashu https://github.com/ArtoriaShu/scoop-bucket
scoop install artoriashu/parcelzip
```

> [!NOTE]
> **First launch on macOS**: Drag `ParcelZip.app` into **Applications**. Community builds are ad-hoc signed—if Gatekeeper blocks first launch, verify the DMG SHA-256 checksum and run:
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/ParcelZip.app
> ```
>
> Enable the Finder Sync extension during onboarding or in **Settings** (file associations are optional and can be configured anytime).

---

## Core Capabilities

| Capability | Highlights |
| :--- | :--- |
| **Beyond Extensions** | Open archives disguised as `.mp4`, `.jpg`, or `.png` without renaming; strip media prefixes or salvage readable entries from damaged files. |
| **Beyond Layers** | Drill into nested archives via breadcrumbs or unpack a multi-layer chain all the way to the innermost files in one click. |
| **Beyond Archives** | Preview images, RAW photos, PDF/Office docs, Markdown, subtitles, fonts, 100+ code formats, media, and Hex without extracting. |
| **Native Drag-Out** | Drag files, folders, or sidebar tree roots directly to Finder, Explorer, or the desktop—preserving download provenance marks. |
| **Encoding Switcher** | Switch between `GBK`, `Shift-JIS`, `Big5`, and `EUC-KR` directly in the toolbar to fix garbled archive filenames. |
| **Create & Edit** | Create `.zip`, `.7z`, and `.tar.*` (Store `-mx=0`, AES-256, header encryption, split volumes), edit entries/comments in place, and build Windows SFX `.exe` archives. |

### Multi-Layer Nested Unpacking

Double-click any inner archive to browse deeper with full breadcrumb navigation, or click **Unpack to Innermost** to flatten a nested chain automatically.

<img src="docs/images/nested-unpack-en.svg" width="100%" alt="Multi-layer nested archive extraction" />

### Disguised ZIP Detection & Repair

ParcelZip inspects file signatures instead of trusting file extensions, allowing polyglot media+archive files to open directly or be cleanly stripped into standard archives.

<img src="docs/images/polyglot-repair-en.svg" width="100%" alt="Removing a media prefix from a disguised ZIP" />

<sub>ZIP/ZIP64 tail detection is typically sub-millisecond on local SSDs; embedded 7z/RAR forward scans scale with prefix size—see <a href="docs/BENCHMARKS.md">docs/BENCHMARKS.md</a>.</sub>

### Finder & Explorer Integration

Batch-extract multiple archives into separate folders, unwrap nested chains, or compress directly from the native macOS Finder and Windows 11 Explorer menus.

<img src="docs/images/context-menus-en.svg" width="100%" alt="macOS Finder and Windows Explorer context menus" />

---

## Visual Browsing, Nested Search & Tasks

- **Adaptive Views (Details / Icons / Gallery)**: Switch layouts from the **View** menu next to the filter box. Auto mode switches to **Icons** when a folder has at least 4 files and ≥ 70% are images. Icons offers four size presets plus a continuous slider (preview pane starts collapsed).
- **Quick Preview & Locate**: Navigate with arrow keys and press **Space** for Quick Look / Full-Window Lightbox. Right-click any image in recursive image view or search results and choose **Show in original folder**.
- **Solid Archive Smart Thumbnails**: Files inside solid archives share compressed blocks—thumbnails start off to avoid repeated decoding while scrolling and can be opted into from **View**.
- **Selective Extraction & Task Queue**: Use **Extract all** for the current archive or select items and click **Extract selected** in the status bar. **Tasks** lets you pick output folders, inspect size estimates and free space on destination/temp drives, and cancel queued jobs.
- **Advanced Nested Search**: **View → Advanced search** filters by extension, minimum size, and modified date. Opt into **Include nested archives** to search inner layers (bounded to 45 s, 4 nested levels, 48 archives, 256 MiB inner data, 150,000 entries, and 1,000 hits; incomplete results are flagged clearly).
- **Privacy & Updates**: Recent archives is off by default (opt-in on the welcome screen, up to 10 outer paths). Update checks are manual from Settings.

---

## Supported Formats

### Built-in Preview

| Category | Supported Formats |
| :--- | :--- |
| **Images & RAW** | `JPG` `PNG` `GIF / WebP (animated)` `HEIC` `AVIF` `SVG` `PSD / PSB` `EXR` `DNG` `CR2 / CR3` `NEF` `ARW` `RAF` |
| **Documents & Subtitles** | `PDF` `DOCX / XLSX / PPTX` `ODT / ODS / ODP` `CSV / TSV` `Markdown` sandboxed `HTML` `.srt` `.ass` `.vtt` `.lrc` |
| **Fonts, Code & Binary** | `.ttf / .otf / .woff2` specimens, 100+ code/config types (including `.plist`), audio/video playback, and built-in **Hex Inspector** |

### Archive Engine (7-Zip 26.02)

| Category | Supported Formats & Capabilities |
| :--- | :--- |
| **Common Archives** | `ZIP` `ZIPX` `ZIP64` `7z` `RAR` `RAR5` `TAR` `GZ` `BZ2` `XZ` `ZST` `LZ4` `LZMA` `BR` and split volumes |
| **Disk Images & Installers** | `ISO` `IMG` `UDF` `DMG` `WIM / SWM / ESD` `CAB` `MSI` `PKG` `DEB` `RPM` `XAR` `CHM` `NSIS` |
| **Virtual Disks & Packages** | `VHD / VHDX` `VMDK` `VDI` `QCOW2` `CBZ / CBR / CB7 / CBT` `APK` `IPA` `JAR` `EPUB` |
| **Create & Edit** | Create `.zip / .7z / .tar.*` (`-mx=0` Store, AES-256, header encryption, split volumes), edit entries & comments in place, build **Windows SFX `.exe`** from `.7z` |

> [!IMPORTANT]
> Archive passwords are transmitted via stdin (never on the 7-Zip command line) and reused only in memory for the active window. Extracted files always inherit download provenance (`com.apple.quarantine` on macOS, `Zone.Identifier` Mark-of-the-Web on Windows).

---

## Keyboard Shortcuts

| Action | macOS | Windows |
| :--- | :--- | :--- |
| Open archive (current / new window) | `⌘ O` / `⇧ ⌘ O` | `Ctrl + O` / `Ctrl + Shift + O` |
| Create new archive | `⌘ N` | `Ctrl + N` |
| Quick Look / Full-Window Lightbox | `Space` *(configurable)* | `Space` *(Lightbox)* |
| Navigate list / flip images | `↑` `↓` / `←` `→` | `↑` `↓` / `←` `→` |
| Move in Icons / multi-select | Arrow keys / `⌘` Click | Arrow keys / `Ctrl` Click |
| Toggle Fit / `1:1` actual size | Double-click image | Double-click / Scroll wheel |
| Open folder / inner archive | `Return` / Double-click | `Enter` / Double-click |
| Up one folder / parent layer | `⌘ ↑` | `Backspace` / `Alt + ↑` |
| Filter filenames / Settings | `⌘ F` / `⌘ ,` | `Ctrl + F` / `Ctrl + ,` |
| Toggle directory tree / preview pane | `⌥ ⌘ S` / `⌥ ⌘ P` | `Ctrl + Alt + S` / `Ctrl + Alt + P` |
| Extract single file or folder | Drag to Finder / Desktop | Drag to Explorer / Desktop |
| Rename / delete entry (editable) | Context menu / `⌘ Delete` | `F2` / `Delete` |

---

## Development & Testing

### Prerequisites

- **macOS**: macOS 14.0+ on Apple Silicon (`arm64`) with Xcode.
- **Windows**: Windows 10 (2004+) or Windows 11 (`x64`) with WebView2 Runtime, **.NET 10 SDK**, **VS C++ Build Tools**, **Windows SDK**, and **Inno Setup 6**.

### Build & Package

**macOS — Local build & install**

```bash
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
./macos/scripts/build-and-install.sh
```

**macOS — Release DMG** *(default ad-hoc signing)*

```bash
./macos/scripts/build-dmg.sh
```

Opt-in Developer ID signing, Hardened Runtime & Apple notarization *(store credentials once via `xcrun notarytool store-credentials`)*:

```bash
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
DEVELOPMENT_TEAM="TEAMID" \
ENABLE_HARDENED_RUNTIME=1 \
NOTARY_KEYCHAIN_PROFILE="parcelzip-notary" \
./macos/scripts/build-dmg.sh
```

**Windows — Release installer & portable packages**

```powershell
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.7.3 -IncludeFrameworkDependent
```

### Tests, Acceptance & Benchmarks

- **macOS end-to-end + shared corpus tests**:
  ```bash
  ./macos/scripts/run-tests.sh
  # Password & JPEG preview subset only (temporary generated archives):
  ./macos/scripts/run-tests.sh --password-flow-only
  ```
- **Windows xUnit + shared corpus tests**:
  ```powershell
  pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
  ```
- **Acceptance & Benchmarks**: See [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md), [docs/acceptance.tsv](docs/acceptance.tsv), and [docs/BENCHMARKS.md](docs/BENCHMARKS.md) (opt-in 10k / 100k directory and archive benchmarks).

### Repository Layout

```text
ParcelZip/
├── .github/workflows/           # Native macOS & Windows CI + GitHub Pages workflows
├── macos/                       # Native macOS app (SwiftUI + AppKit)
│   ├── ParcelZip/               # Main app (App/, Core/, ViewModels/, UI/)
│   ├── ParcelZipFinderSync/     # Sandboxed Finder Sync context menu extension
│   ├── Shared/                  # Shared between main app & FinderSync
│   ├── Resources/               # AppIcon.icns, bundled 7zz binary, 8 .lproj bundles
│   ├── Tests/                   # End-to-end Swift verification suite
│   └── scripts/                 # 7zz fetcher, xcodeproj generator, tests & DMG scripts
├── windows/                     # Windows desktop app (.NET 10 + WebView2 + C++20 Explorer ext)
│   ├── ParcelZip.Core/          # Core 7z engine, polyglot/repair, preview transcoders
│   ├── ParcelZip.App/           # Frameless Win32/WebView2 desktop workspace
│   ├── ParcelZip.ShellExt/      # Pure C++20 Win11 Explorer menu + Sparse Package
│   ├── ParcelZip.Tests/         # xUnit automated test suite
│   └── scripts/                 # Asset generator, verifier, tests & Inno Setup scripts
├── site/                        # Product website (8 languages, GitHub Pages)
├── shared/                      # Cross-platform assets, shared corpus & perf harness
└── docs/                        # Benchmarks, acceptance checklist & diagram scripts
```

---

## License & Third-Party Components

- **License**: Free and open-source software under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE).
- **7-Zip 26.02** by Igor Pavlov: Bundled as external CLI executables (`7zz` / `7z.exe` + `7z.dll`). Mostly **GNU LGPL v2.1+**, with unRAR decompression subject to the **unRAR license restriction**. See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [7-zip.org/license.txt](https://www.7-zip.org/license.txt).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ParcelZip_logo_zip_en_dark.gif" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ParcelZip_logo_zip_en_light.gif" />
    <img src="docs/images/ParcelZip_logo_zip_en_light.gif" width="420" alt="ParcelZip — Beyond extraction." />
  </picture>
</p>

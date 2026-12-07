<p align="center">
  <img src="Resources/AppIcon.svg" width="112" height="112" alt="ParcelZip App Icon" />
</p>

<h1 align="center">ParcelZip</h1>

<p align="center">
  <strong>A fast, native macOS archive manager built with Swift, SwiftUI, and 7-Zip.</strong><br/>
  Bandizip-style workflow with automatic detection, browsing, and repair for disguised video/image-seed archives.
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20(arm64)-1D1D1F?style=flat-square" alt="Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
  <img src="https://img.shields.io/badge/Engine-7--Zip%2026.02-2563EB?style=flat-square" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/Languages-8%20Locales-7C3AED?style=flat-square" alt="8 Languages" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 License" /></a>
</p>

<p align="center">
  <img src="docs/images/workspace-showcase-en.svg" width="100%" alt="ParcelZip Three-Pane Native macOS Workspace" />
</p>

---

## Overview

ParcelZip is a free, lightweight, native macOS archive utility designed for Apple Silicon. It combines a familiar three-pane Bandizip-inspired interface with first-class support for **disguised (polyglot) archives**—such as `.mp4`, `.jpg`, `.png`, or `.gif` files with an appended ZIP / ZIP64 / 7z / RAR payload—so you never need to manually rename extensions or fight broken headers again.

## Features

### Full Archive Format Support
- Powered by the bundled official **7-Zip 26.02 (`7zz` arm64)** engine.
- Browse and extract `ZIP`, `ZIP64`, `7z`, `RAR`, `RAR5`, `TAR`, `GZ`, `BZ2`, `XZ`, `ISO`, `DMG`, and multi-volume split archives.
- Create `.zip`, `.7z`, `.tar`, `.tar.gz`, and `.tar.xz` archives with configurable compression levels (including **Store / zero-compression mode** for photo packs & media), AES-256 encryption, optional filename encryption (`-mhe=on`), split volumes, and automatic exclusion of `.DS_Store` and `__MACOSX`.
- Edit standard `.zip`, `.7z`, and `.tar` archives in place: add files/folders, rename entries, and delete items.

### Zero-Rename Polyglot & Nested Archive Handling
- **Automatic disguise detection**: Instantly opens disguised `.mp4`, `.jpg`, `.png`, `.gif`, `.webp`, `.bin`, or extensionless files by locating ZIP/ZIP64 EOCD offsets in `< 0.5 ms` and scanning embedded `7z` / `RAR4` / `RAR5` signatures.
- **Multi-layer nested browsing**: Drill straight through nested archives (e.g. `.7z` → disguised `.mp4` → encrypted `ZIP64`) with a unified top breadcrumb bar, automatic disk-space pre-checks, and automatic cleanup of temporary scratch directories.
- **One-click Recursive Unpack**: Automatically unwrap single-branch nested archives straight to the final payload in the original archive's folder, discarding all intermediate temporary files.

<p align="center">
  <img src="docs/images/polyglot-repair-en.svg" width="100%" alt="Zero-Rename Polyglot Detection & Streaming Strip Repair" />
</p>

<p align="center">
  <img src="docs/images/nested-unpack-en.svg" width="100%" alt="Multi-Layer Nested Archives & Recursive Unpack Flow" />
</p>

### Instant In-Archive Preview & Quick Look
- **Built-in right preview inspector**: Stream-extracts individual entries on demand (opening single images inside 5 GB+ encrypted archives in ~10 ms) with off-main-thread `ImageIO` thumbnail decoding, adjacent-image prefetching, double-click `1:1` / Fit zoom toggle, text/code preview (UTF-8 & GBK fallback), native AppKit `AVPlayerView` video/audio playback, and `PDFKit` viewing.
- **Native Quick Look**: Press `Space` on any entry to open macOS Quick Look with its original filename.
- **Smooth three-pane layout**: Freely drag both split dividers to any width, toggle the sidebar (`⌥⌘S`) or preview inspector (`⌥⌘P`), or pick instant preview proportion presets (`40%`, `55%`, `72%`, Focus Mode).
- **Drag-out extraction**: Drag any file or folder straight from the archive table onto Finder or Desktop to extract only those items.

### Smart Extract, Encoding & Repair
- **Smart Extract**: Automatically extracts single-root archives cleanly into the current folder and multi-item archives into a newly created named folder, skipping `__MACOSX` and `.DS_Store` by default.
- **Safe conflict policies**: Extracts to a private staging directory first with path validation, then publishes using your chosen collision policy (**Keep Both**, **Skip**, or **Overwrite**).
- **One-click code page switcher**: Switch between `Auto`, `UTF-8`, `GBK`, `Shift-JIS`, `Big5`, and `EUC-KR` from the toolbar to fix garbled filenames immediately.
- **Two-mode Archive Repair**:
  1. **Strip Disguise & Fix Structure**: Streams off prepended MP4/image bytes and trailing garbage, normalizes ZIP/ZIP64 central directory offsets (with `/usr/bin/zip -FF` fallback), and lets you verify CRC integrity on the repaired output.
  2. **Salvage Damaged Archives**: Recovers intact files from truncated or CRC-corrupted archives and generates a copyable per-entry damage report.

### Finder Context Menu Extension (`ParcelZipFinderSync`)
- Lightweight sandboxed Finder Sync extension monitoring your Home directory and `/Volumes` (external drives).
- **Two menu styles** configurable in Settings (`⌘,`):
  - **Compact Submenu (default)**: Keeps Finder clean with a single `ParcelZip ▸` submenu.
  - **Flat Frequent Actions**: Surfaces common actions directly at the top level with a `More ParcelZip Actions ▸` submenu.
- **Millisecond polyglot pre-check**: Automatically exposes hidden-archive actions when right-clicking disguised `.mp4` / `.jpg` / `.png` files or symlinks, and automatically collapses multi-volume split selections.

<p align="center">
  <img src="docs/images/finder-menus-en.svg" width="100%" alt="Finder Context Menu Modes" />
</p>

### Multi-Language Support (8 Languages)
- Automatically follows macOS system language, or switch live in **Settings (`⌘,`) → General → Language** (applies instantaneously to both the main app and Finder context menus):
  - **English** · **简体中文** · **繁體中文** · **日本語** · **한국어** · **Deutsch** · **Français** · **Español**

### Clean & Privacy-First
- **No password manager**: Passwords are never saved to disk or Keychain—only held transiently in memory for the active window or current batch operation.
- **Independent multi-window support**: Open multiple archives side-by-side in separate windows.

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
./scripts/build-and-install.sh
```

What `scripts/build-and-install.sh` does automatically:
1. Verifies the bundled official `7zz` 26.02 arm64 binary against its pinned SHA-256 checksum (downloading it if absent).
2. Generates `Resources/AppIcon.icns` from the vector definition if missing.
3. Generates `ParcelZip.xcodeproj` and builds Release arm64 targets (`ParcelZip.app` + `ParcelZipFinderSync.appex`).
4. Signs the app and extension, installs `/Applications/ParcelZip.app`, cleans temporary build products from LaunchServices so Spotlight shows only one copy, and activates the Finder Sync extension via `pluginkit`.

### Enabling Finder Integration & Default File Associations
- Open **ParcelZip → Settings (`⌘,`)**:
  - Under **Finder Context Menu**, check live extension status, click **Enable Finder Extension** (or open System Settings), and switch between Compact Submenu and Flat modes.
  - Under **General & Extract**, click **Set as Default App** to associate `.zip`, `.7z`, `.rar`, `.tar`, `.gz`, `.bz2`, and `.xz` with ParcelZip, and configure your preferred conflict policy.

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
├── Shared/                  # Shared between main app & FinderSync (polyglot detector, IPC bridge, constants)
├── ParcelZip/
│   ├── App/                 # App entry, multi-window AppCoordinator, AppDelegate, AppSettings
│   ├── Core/                # 7zz engine, SmartExtract, ArchiveRepair, NestedWorkspaceManager, PreviewCache
│   ├── ViewModels/          # ArchiveDocumentViewModel
│   └── UI/                  # SwiftUI + AppKit views (NSTableView, QuickLook, SplitView, Preview, Sheets)
├── ParcelZipFinderSync/     # Sandboxed Finder Sync context menu extension
├── Resources/               # AppIcon.svg, AppIcon.icns, bundled 7zz binary
├── Tests/                   # End-to-end Swift verification suite
└── scripts/                 # 7zz fetcher, icon generator, xcodeproj generator, build-and-install script
```

---

## Third-Party Components

- **7-Zip (`7zz` 26.02)** by Igor Pavlov — bundled as an external CLI executable. Most of 7-Zip is licensed under the **GNU LGPL v2.1+**, with the unRAR decompression code subject to the **unRAR license restriction** (cannot be used to recreate a RAR compression algorithm). See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [7-zip.org/license.txt](https://www.7-zip.org/license.txt).

## License

ParcelZip is free and open-source software licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) for the full license text.

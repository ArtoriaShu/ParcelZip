<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/parcelzip_banner_dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/images/parcelzip_banner_light.svg" />
  <img src="docs/images/parcelzip_banner_light.svg" width="100%" alt="ParcelZip — Beyond extraction." />
</picture>

**Open nested archives, preview what’s inside, and drag out just the files you need.**

<p>
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-arm64.dmg"><img src="docs/images/download-mac.svg" width="224" alt="Download for macOS 14+ · Apple silicon · DMG" /></a>
  &nbsp;
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-windows-x64-setup.exe"><img src="docs/images/download-win.svg" width="224" alt="Download for Windows 10/11 · x64 · EXE" /></a>
</p>

[Website](https://artoriashu.github.io/ParcelZip/)　·　[Watch the demo](https://artoriashu.github.io/ParcelZip/#film)　·　[Release notes](https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.6.2)　·　[简体中文](README.zh-CN.md)

<sub>Free and open source · 8 languages · 7-Zip 26.02</sub>

</div>

## Choose your download

| System | Recommended | Portable |
| --- | --- | --- |
| macOS 14+ · Apple silicon | [Disk image](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-arm64.dmg) with Finder extension | — |
| Windows 10/11 · x64 | [Installer](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-windows-x64-setup.exe) with .NET included | [Self-contained ZIP](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-windows-x64-portable.zip) · [Lightweight ZIP](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-windows-x64-lightweight.zip) |

The lightweight ZIP requires .NET 10 Desktop Runtime. [All releases and SHA-256 checksums](https://github.com/ArtoriaShu/ParcelZip/releases).

<details open>
<summary><strong>First launch on macOS and Finder integration</strong></summary>

Drag ParcelZip into Applications. The community build is ad-hoc signed. If Gatekeeper blocks it, verify the DMG against the release checksum and confirm you trust the source before running the following command.

```bash
xattr -dr com.apple.quarantine /Applications/ParcelZip.app
```

Enable the Finder extension during onboarding or in Settings. You can skip file associations and set them later.

</details>

<details>
<summary><strong>Install with Homebrew or Scoop</strong></summary>

macOS (Homebrew):

```bash
brew trust artoriashu/tap
brew install --cask artoriashu/tap/parcelzip && xattr -dr com.apple.quarantine /Applications/ParcelZip.app
```

Windows (Scoop):

```powershell
scoop bucket add artoriashu https://github.com/ArtoriaShu/scoop-bucket
scoop install artoriashu/parcelzip
```

</details>

## Find a file inside an archive

Open a ZIP hidden in a video or image without renaming it. Double-click an inner archive to go deeper. Press **Space** to see the selected file, then drag it to Finder or Explorer.

<img src="site/src/assets/workspace-en.svg" width="100%" alt="Folder tree, file list and image preview" />

**[New in v1.6.2](https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.6.2)**  Full native drag-out extraction across list, grid, and sidebar directory trees on both platforms: zero-latency deferred Win32 OLE drag-out with `IAsyncOperation`, live click-through floating drag icon overlay, and clean subfolder promotion on Windows; plus sidebar folder/root drag-out, single-pass batched multi-item drag extraction for solid archives, and cancellable drag progress HUD on macOS.

## Work with archives

| Task | How it works |
| --- | --- |
| Unpack several layers | Follow a chain of single archives to the files inside, or enter each layer yourself. |
| Read unfamiliar filenames | Switch between GBK, Shift-JIS, Big5 and EUC-KR in the toolbar. |
| Repair a download | Strip the media prefix from a disguised ZIP or recover readable entries from a damaged archive. |
| Extract from the desktop | Use the Finder or Explorer menu to unpack several archives into separate folders. |
| Create a package | Make ZIP, 7z or tar archives, edit supported entries and comments, or build a Windows self-extractor. |

<img src="docs/images/nested-unpack-en.svg" width="100%" alt="Extract a nested archive" />

<details open>
<summary><strong>How disguised ZIP repair works</strong></summary>

<img src="docs/images/polyglot-repair-en.svg" width="100%" alt="Removing a media prefix" />

<sub>ZIP/ZIP64 tail detection is typically sub-millisecond on local SSDs; embedded 7z/RAR scans depend on prefix size—see <a href="docs/BENCHMARKS.md">docs/BENCHMARKS.md</a>.</sub>

</details>

<details open>
<summary><strong>Finder and Explorer menus</strong></summary>

<img src="docs/images/context-menus-en.svg" width="100%" alt="Context menu layouts" />

</details>

<details open>
<summary><strong>Preview and archive formats</strong></summary>

| Category | Supported Formats |
| :--- | :--- |
| **Images & RAW** | `JPG` `PNG` `GIF/WebP (animated)` `HEIC` `AVIF` `SVG` `PSD/PSB` `EXR` `DNG` `CR2/CR3` `NEF` `ARW` `RAF` |
| **Docs & Subtitles** | `PDF` `DOCX/XLSX/PPTX` `ODT/ODS/ODP` `CSV/TSV` `Markdown` sandboxed `HTML` `.srt/.ass/.vtt/.lrc` |
| **Fonts, Code & Binary** | `.ttf/.otf/.woff2` specimens, 100+ code/config types (with `.plist`), audio/video playback, and built-in **Hex Inspector** |

| Category | Formats & Capabilities |
| :--- | :--- |
| **Archives** | `ZIP` `ZIPX` `ZIP64` `7z` `RAR` `RAR5` `TAR` `GZ` `BZ2` `XZ` `ZST` `LZ4` `LZMA` `BR` and split volumes |
| **Images & Installers** | `ISO` `IMG` `UDF` `DMG` `WIM/SWM/ESD` `CAB` `MSI` `PKG` `DEB` `RPM` `XAR` `CHM` `NSIS` |
| **Virtual Disks & Books** | `VHD/VHDX` `VMDK` `VDI` `QCOW2` `CBZ/CBR/CB7/CBT` `APK` `IPA` `JAR` `EPUB` |
| **Create & Edit** | Create `.zip/.7z/.tar.*` (`-mx=0` Store, AES-256, header encryption, split volumes), edit entries & comments in place, build **Windows SFX `.exe`** from `.7z` |

Passwords are reused in memory for the open document. Extracted files inherit the archive’s download mark.

</details>

<details open>
<summary><strong>Keyboard shortcuts</strong></summary>

| Action | macOS | Windows |
| :--- | :--- | :--- |
| Open archive (current / new window) | `⌘ O` / `⇧ ⌘ O` | `Ctrl + O` / `Ctrl + Shift + O` |
| Create new archive | `⌘ N` | `Ctrl + N` |
| Quick Look / Full-Window Lightbox | `Space` *(configurable)* | `Space` *(Lightbox)* |
| Move in Icons / multi-select | Arrow keys / `⌘` click | Arrow keys / `Ctrl` click |
| Navigate files / flip images | `↑` `↓` / `←` `→` | `↑` `↓` / `←` `→` |
| Toggle Fit / `1:1` actual size | Double-click image | Double-click / Scroll wheel |
| Open folder / nested archive | `Return` / Double-click | `Enter` / Double-click |
| Go up folder / parent nested layer | `⌘ ↑` | `Backspace` / `Alt + ↑` |
| Filter filenames / Open Settings | `⌘ F` / `⌘ ,` | `Ctrl + F` / `Ctrl + ,` |
| Toggle directory tree / preview pane | `⌥ ⌘ S` / `⌥ ⌘ P` | `Ctrl + Alt + S` / `Ctrl + Alt + P` |
| Extract single file or folder | Drag to Finder / Desktop | Drag to Explorer / Desktop |
| Rename / Delete entry (editable) | Context menu / `⌘ Delete` | `F2` / `Delete` |

</details>

## Visual browsing, nested search, and tasks

Use **View** beside the filename filter to switch between Details, Icons and Gallery. Automatic mode chooses Icons for folders with at least four files when 70% or more are images. You can also fix a layout or remember your last choice. Icons has four sizes and a slider. Its preview pane starts collapsed.

- Select an image, navigate with the arrow keys and press Space for a temporary preview. Right-click an image in a recursive image view or search result and choose **Show in original folder** to locate it.
- **Extract all** processes the current archive. To extract a subset, select files and click **Extract selected** in the status bar. Use **Tasks** to choose an output folder, check estimates for this layer and your selection, see available space on the destination and temporary drives, or cancel a queued job. Recursive extraction may need more space.
- Files in solid archives can share a compressed block. Thumbnails start off to avoid decoding that block repeatedly while scrolling. You can enable them in **View**.
- **View → Advanced search** filters by extension, minimum size and modification date. Only **Include nested archives** opens inner archives. Each search has a 45-second time budget and limits of four nested levels, 48 archives, 256 MiB of inner archive data, 150,000 entries and 1,000 hits. A notice flags incomplete results when an archive is locked, unreadable or over budget.
- Recent archives is off by default. Enable it on the welcome screen to retain up to ten outer archive paths. Check for updates manually in Settings and choose a download from the official release.

## Development

<details>
<summary><strong>Build from source and package releases</strong></summary>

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
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.6.2 -IncludeFrameworkDependent
```

</details>

<details>
<summary><strong>Tests, acceptance checks and benchmarks</strong></summary>

The [acceptance guide](docs/ACCEPTANCE.md) and [case list](docs/acceptance.tsv) (in Chinese) cover desktop workflows, cross-platform archive exchange, evidence collection and retesting.

macOS end-to-end + shared corpus test suite:

```bash
./macos/scripts/run-tests.sh
```

The macOS suite includes nested archive password and JPEG preview tests. Run `./macos/scripts/run-tests.sh --password-flow-only` to run just those tests with temporary, generated archives.

Windows xUnit + shared corpus test suite:

```powershell
pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
```

See [docs/BENCHMARKS.md](docs/BENCHMARKS.md) for opt-in 10k / 100k directory and archive benchmarks.

</details>

<details>
<summary><strong>Repository layout</strong></summary>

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

</details>

## Third-Party Components & License

- **License**: Free and open-source software under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE).
- **7-Zip 26.02** by Igor Pavlov: Bundled as external CLI executables (`7zz` / `7z.exe` + `7z.dll`). Mostly **GNU LGPL v2.1+**, with unRAR decompression subject to the **unRAR license restriction**. See [THIRD\_PARTY\_LICENSES.md](THIRD_PARTY_LICENSES.md) and [7-zip.org/license.txt](https://www.7-zip.org/license.txt).

<p align="center">
<picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ParcelZip_logo_zip_en_dark.gif" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ParcelZip_logo_zip_en_light.gif" />
    <img src="docs/images/ParcelZip_logo_zip_en_light.gif" width="440" alt="ParcelZip — Beyond extraction." />
  </picture>
</p>

# ParcelZip Project Conventions & Release Guide

This document defines mandatory project norms for contributors and AI agents working in this repository.

## 1. GitHub Release Notes Standard (Mandatory)

Every GitHub Release (`gh release create` / `gh release edit`) **MUST** follow the exact bilingual structure used since `v1.3.5` / `v1.3.6`:

1. **Title**: `ParcelZip vX.Y.Z`
2. **Top language anchor**: `<p><strong>English</strong> · <a href="#简体中文">简体中文</a></p>`
3. **English section**:
   - `## ParcelZip vX.Y.Z`
   - One-line product intro:
     `Cross-platform desktop archive manager for **macOS** (Apple Silicon \`arm64\`, macOS 14.0+, native SwiftUI/AppKit) and **Windows** (\`x64\`, Windows 10/11, .NET 10 + WebView2 + C++20 Explorer extension), powered by 7-Zip 26.02.`
   - `### What's New in vX.Y.Z` with clear grouped `####` subsections.
   - `### Downloads` table (exact 4-row layout below) + the ad-hoc Gatekeeper `macOS note` bullet.
4. **Horizontal rule**: `---`
5. **Chinese section**:
   - `<h2 id="简体中文">简体中文</h2>`
   - One-line Chinese product intro:
     `面向 **macOS 14.0+ Apple Silicon**（原生 SwiftUI/AppKit）与 **Windows 10/11 x64**（.NET 10 + WebView2 + C++20 原生右键扩展）的跨平台桌面压缩管理器，内置 7-Zip 26.02 引擎。`
   - `### vX.Y.Z 更新内容` mirroring the English subsections in idiomatic Chinese.
   - `### 下载与安装` table (exact 4-row layout below) + the `macOS 提示` bullet.
6. **Horizontal rule**: `---`
7. **Checksums section**:
   - `### SHA-256 Checksums` with a fenced `text` code block listing all 4 release binaries in order:
     1. `ParcelZip-X.Y.Z-arm64.dmg`
     2. `ParcelZip-X.Y.Z-windows-x64-setup.exe`
     3. `ParcelZip-X.Y.Z-windows-x64-portable.zip`
     4. `ParcelZip-X.Y.Z-windows-x64-lightweight.zip`

### Exact Release Notes Template

````markdown
<p><strong>English</strong> · <a href="#简体中文">简体中文</a></p>

## ParcelZip vX.Y.Z

Cross-platform desktop archive manager for **macOS** (Apple Silicon `arm64`, macOS 14.0+, native SwiftUI/AppKit) and **Windows** (`x64`, Windows 10/11, .NET 10 + WebView2 + C++20 Explorer extension), powered by 7-Zip 26.02.

### What's New in vX.Y.Z

#### <Category Title>
- **<Highlight>**: <Concise description>

### Downloads

| Platform | File | Description |
| --- | --- | --- |
| **macOS (Apple Silicon)** | `ParcelZip-X.Y.Z-arm64.dmg` | macOS 14.0+ arm64 app + FinderSync extension |
| **Windows 10/11 (Recommended)** | `ParcelZip-X.Y.Z-windows-x64-setup.exe` | Self-contained 8-language installer (zero runtime prerequisites) |
| **Windows 10/11 (Portable)** | `ParcelZip-X.Y.Z-windows-x64-portable.zip` | Self-contained portable ZIP |
| **Windows 10/11 (Lightweight)** | `ParcelZip-X.Y.Z-windows-x64-lightweight.zip` | ~8 MB portable ZIP (requires .NET 10 Desktop Runtime) |

- **macOS note**: Ad-hoc signed build; if Gatekeeper warns on first launch, run `xattr -dr com.apple.quarantine /Applications/ParcelZip.app`.

---

<h2 id="简体中文">简体中文</h2>

面向 **macOS 14.0+ Apple Silicon**（原生 SwiftUI/AppKit）与 **Windows 10/11 x64**（.NET 10 + WebView2 + C++20 原生右键扩展）的跨平台桌面压缩管理器，内置 7-Zip 26.02 引擎。

### vX.Y.Z 更新内容

#### <中文分类标题>
- **<亮点>**: <简明说明>

### 下载与安装

| 平台 | 文件 | 说明 |
| --- | --- | --- |
| **macOS（Apple Silicon）** | `ParcelZip-X.Y.Z-arm64.dmg` | macOS 14.0+ arm64 主程序 + 访达右键扩展 |
| **Windows 10/11（推荐安装版）** | `ParcelZip-X.Y.Z-windows-x64-setup.exe` | 独立运行库 8 语言安装包，开箱即用 |
| **Windows 10/11（便携版）** | `ParcelZip-X.Y.Z-windows-x64-portable.zip` | 独立运行库绿色免安装压缩包 |
| **Windows 10/11（轻量版）** | `ParcelZip-X.Y.Z-windows-x64-lightweight.zip` | 约 8 MB 轻量版（需本机已安装 .NET 10 Desktop Runtime） |

- **macOS 提示**：本地 ad-hoc 签名版本，首次打开若触发 Gatekeeper 拦截，在终端执行 `xattr -dr com.apple.quarantine /Applications/ParcelZip.app` 即可。

---

### SHA-256 Checksums
```text
<sha256>  ParcelZip-X.Y.Z-arm64.dmg
<sha256>  ParcelZip-X.Y.Z-windows-x64-setup.exe
<sha256>  ParcelZip-X.Y.Z-windows-x64-portable.zip
<sha256>  ParcelZip-X.Y.Z-windows-x64-lightweight.zip
```
````

## 2. Version Bump & Release Checklist

Before tagging `vX.Y.Z`, update all 9 version locations (and increment `CFBundleVersion` by 1):

- `macos/ParcelZip/Info.plist` (`CFBundleShortVersionString` & `CFBundleVersion`)
- `macos/ParcelZipFinderSync/Info.plist` (`CFBundleShortVersionString` & `CFBundleVersion`)
- `windows/Directory.Build.props` (`Version`, `AssemblyVersion`, `FileVersion`)
- `windows/ParcelZip.App/app.manifest` (`assemblyIdentity version`)
- `windows/ParcelZip.ShellExt/SparsePackage/AppxManifest.xml` (`Identity Version`)
- `windows/scripts/ParcelZip.iss` (`MyAppVersion`)
- `windows/scripts/build-release.ps1` (default `$Version`)
- `README.md` & `README.zh-CN.md` (download/release URLs and Windows build command example)

### Build, Verification & Upload Flow

1. **macOS**:
   - Validate scripts: `bash -n macos/scripts/*.sh`
   - Run full test suite: `./macos/scripts/run-tests.sh`
   - Package DMG: `./macos/scripts/build-dmg.sh X.Y.Z` (produces `build/release/ParcelZip-X.Y.Z-arm64.dmg` + `.sha256`)
2. **Windows (real Windows 11 x64 build host `win-home`)**:
   - Sync sources: `./windows/scripts/sync-to-win.sh`
   - Build, test, and package:
     `ssh win-home 'cd D:\ParcelZipBuild; powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version X.Y.Z -IncludeFrameworkDependent'`
   - Fetch artifacts from `win-home:D:/ParcelZipBuild/windows/dist/release/ParcelZip-X.Y.Z-windows-x64-*` into `build/release/`.
3. **Verify checksums**: Run `shasum -a 256 -c` locally on all 4 `.sha256` files before uploading.
4. **Commit, tag, and publish**:
   - Create an annotated tag `git tag -a vX.Y.Z -m "ParcelZip vX.Y.Z"` and push `origin main vX.Y.Z`.
   - Upload all **8 assets** (4 binaries + 4 `.sha256` files) via `gh release create vX.Y.Z` using the mandatory bilingual template above.
5. **Website**: Publishing the release redeploys <https://artoriashu.github.io/ParcelZip/> with the new version, sizes and checksums (`.github/workflows/site.yml`). Add the release to the site's timeline in all 8 languages as described in `site/README.md`; until then the build warns and hides the "What's new" badge.

## 3. Cross-Toolchain & CI Compatibility Notes

- CI builds and tests use job-local outputs. When a workflow needs a temporary Actions artifact, upload each output once and set `retention-days: 1` on its `actions/upload-artifact` step. Publish official installers, portable packages, and checksums through GitHub Releases.
- GitHub Actions runs macOS CI on **`macos-15` (Xcode 16.4 / Swift 6.1 / macOS 15.5 SDK)**, which is older than newer local Xcode installs. Keep Swift 6 concurrency compatible with macOS 15.5 SDK (e.g., do not assume `NSImage` is `Sendable` without boxing, and keep `@preconcurrency import AppKit` where needed for SDK delegate signatures).
- When adding `.c`/`.h` sources under `macos/`, wire them into `macos/scripts/generate-xcodeproj.py`, `macos/scripts/run-tests.sh`, `macos/scripts/run-perf-benchmark.sh`, and `shared/acceptance/roundtrip.py`, and regenerate `macos/ParcelZip.xcodeproj`.
- Keep Windows Release builds at **0 warnings, 0 errors** (`dotnet build windows/ParcelZip.sln -c Release -p:Platform=x64`).
- Every user-visible string must exist in all 8 languages. After adding `L10n.s/f` (Swift), `L10n.S/F` (C#) or `t('…')` (WebUI) keys, run `python3 shared/tools/generate-lproj.py` and `python3 windows/scripts/generate-win-assets.py --l10n-only` and commit the regenerated catalogs; CI fails on missing translations or stale catalogs.
- Never pass archive passwords on the 7-Zip command line. Use `PasswordTransport` (stdin) in `SevenZipEngine` on both platforms; argv is only a fallback for passwords that contain line breaks.
- Extraction must keep download provenance: `DownloadProvenance` copies `com.apple.quarantine` (macOS) / `Zone.Identifier` Mark-of-the-Web (Windows) from the archive to everything extracted.
- The bundled official `7z.sfx` (Windows GUI self-extractor from the official x64 installer, SHA-256 pinned in `fetch-7zz.sh` / `fetch-7z-win.ps1`) is used for self-extracting `.exe` archives on both platforms; `fetch-7z-win.ps1` unpacks the official MSI with `msiexec /a` so build hosts never get 7-Zip installed.
- Do not append `Co-Authored-By` or AI attribution trailers to git commit messages or pull request descriptions.

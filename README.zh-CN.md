<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/parcelzip_banner_zh_dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/images/parcelzip_banner_zh_light.svg" />
  <img src="docs/images/parcelzip_banner_zh_light.svg" width="100%" alt="ParcelZip — 不止于解压。" />
</picture>

<br />

### 专为 macOS 与 Windows 打造的免费原生压缩解压工具

伪装成视频或图片的压缩包**免改后缀直开**，多层套娃包**一键解到底**，大包里的图片、RAW、Office 与字幕**不解压直接看**。

<p>
  <a href="https://artoriashu.github.io/ParcelZip/"><strong>官网</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/latest"><strong>下载</strong></a>
  &nbsp;·&nbsp;
  <strong>简体中文</strong>
  &nbsp;·&nbsp;
  <a href="README.md">English</a>
</p>

<p>
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/latest"><img src="https://img.shields.io/github/v/release/ArtoriaShu/ParcelZip?style=flat-square&color=F4713D&label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC" alt="最新版本" /></a>
  <a href="https://github.com/ArtoriaShu/ParcelZip/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ArtoriaShu/ParcelZip/ci.yml?branch=main&style=flat-square&label=CI" alt="CI 状态" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20(arm64)-1E2022?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Windows-10%2F11%20(x64)-0078D4?style=flat-square&logo=windows" alt="Windows 10/11" />
  <img src="https://img.shields.io/badge/内核-7--Zip%2026.02-2563EB?style=flat-square&logoColor=white" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/多语言-8%20种语言-7C3AED?style=flat-square" alt="8 种语言" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/协议-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 License" /></a>
</p>

<br />

<img src="site/src/assets/workspace-zh.svg" width="100%" alt="ParcelZip 主窗口：目录树、文件列表与预览面板" />

<sub>macOS（SwiftUI + AppKit）与 Windows（.NET 10 + WebView2 + C++20）双端原生体验，功能完全一致 · <a href="https://artoriashu.github.io/ParcelZip/">在官网查看交互式功能演示 →</a></sub>

</div>

<br />

## 为什么选择 ParcelZip

| 常见场景 | ParcelZip 的做法 |
| :--- | :--- |
| **视频种 / 图种** | `.mp4`、`.jpg`、`.png` 等伪装包**免改后缀直接打开**，支持一键剥离还原。 |
| **多层套娃包** | `.7z → 伪装 .mp4 → 加密 ZIP64` **一键解到底**，中间临时文件自动清理。 |
| **大包找文件** | 无需整包解压，**秒级预览**图片、相机 RAW、Office、PDF、字幕与音视频。 |
| **文件名乱码** | macOS 自动识别旧编码，双端工具栏可随时切换 `GBK` / `Shift-JIS` / `Big5` / `EUC-KR`。 |
| **系统融入感** | 原生访达扩展与 Win11 顶层右键菜单，支持双击直解与 8 种界面语言。 |

<br />

## 下载安装

前往 [官网](https://artoriashu.github.io/ParcelZip/)（自动匹配系统并附 SHA-256 校验值）或 [GitHub Releases](https://github.com/ArtoriaShu/ParcelZip/releases/latest) 下载：

| 平台 | 文件 | 说明 |
| :--- | :--- | :--- |
| **macOS** *(Apple Silicon)* | `ParcelZip-<version>-arm64.dmg` | macOS 14.0+ 原生应用 + 访达右键扩展 |
| **Windows 10/11** *(推荐安装版)* | `ParcelZip-<version>-windows-x64-setup.exe` | 8 语言独立运行库安装包，**开箱即用** |
| **Windows 10/11** *(绿色便携版)* | `ParcelZip-<version>-windows-x64-portable.zip` | 独立运行库免安装版，解压即用 |
| **Windows 10/11** *(轻量便携版)* | `ParcelZip-<version>-windows-x64-lightweight.zip` | 约 8 MB，需已安装 .NET 10 Desktop Runtime |

**macOS 首次打开提示**：社区默认 DMG 使用本地 ad-hoc 签名，若触发系统 Gatekeeper 拦截，运行一次即可：

```bash
xattr -dr com.apple.quarantine /Applications/ParcelZip.app
```

> [!TIP]
> **首次启动引导**：初次打开提供「文件关联 → 右键菜单 → 外观与双击行为」引导，每步皆可跳过，确认前不改系统设置。macOS 访达扩展需在引导或 **设置 → 访达右键** 手动启用。

---

## 核心功能

### 1. 多层套娃穿透浏览 & 一键解压到底

- **逐层直接进入**：双击包内压缩包即可无缝下钻，顶部胶囊面包屑随时跳回任意外层。
- **一键穿透到底**：自动剥开所有中间层，把最里层文件直接释放到原目录并销毁临时文件。
- **安全缓存管理**：进入大包前自动预检磁盘剩余空间，退出即回收临时目录。

<p align="center">
  <img src="docs/images/nested-unpack-zh.svg" width="100%" alt="藏有 payload.zip 与 inner.7z 的伪装 MP4，一键解压到最里层" />
</p>

### 2. 视频种 / 图种免改后缀识别与修复

- **高速尾字节探测**：直接打开藏在 `.mp4`、`.jpg`、`.png`、`.gif`、`.webp`、`.bin` 或无后缀文件内的压缩包，自动跳过 iCloud / OneDrive 离线占位文件与 Office 文档。
- **模式 1 · 剥离与修复**：流式剔除前置媒体与尾部冗余，重建并校正 ZIP/ZIP64 结构偏移，附一键 CRC 校验。
- **模式 2 · 损坏包抢救**：从残缺下载或局部 CRC 损坏包中安全抢救完好文件，并生成逐条损坏清单。

<p align="center">
  <img src="docs/images/polyglot-repair-zh.svg" width="100%" alt="伪装 MP4 的结构：视频数据后面藏着 ZIP64 压缩包，可直接打开、剥离修复或测试完整性" />
</p>

<sub>本地 SSD 上 ZIP/ZIP64 尾字节探测通常为亚毫秒级；嵌入式 7z / RAR 前向扫描取决于前缀大小，详见 <a href="docs/BENCHMARKS.md">docs/BENCHMARKS.md</a>。</sub>

### 3. 包内全格式极速预览与全窗灯箱

按需流式读取单文件，配备**右侧预览栏**、防跳动**底部胶片条**与**文件属性栏**（分辨率、EXIF 相机型号、压缩率、CRC32）。按 `空格` 即可在 macOS 呼出原生 **Quick Look**（或切全窗灯箱），在 Windows 打开支持翻图、缩放与渲染/源码切换的**全窗灯箱**。

| 预览类型 | 代表格式 |
| :--- | :--- |
| **图片与 RAW** | `JPG` `PNG` `GIF/WebP 动图` `HEIC` `AVIF` `SVG` `PSD/PSB` `EXR` `DNG` `CR2/CR3` `NEF` `ARW` `RAF` |
| **文档与字幕** | `PDF` `DOCX/XLSX/PPTX` `ODT/ODS/ODP` `CSV/TSV` `Markdown` 沙盒 `HTML` `.srt/.ass/.vtt/.lrc` |
| **字体、代码与二进制** | `.ttf/.otf/.woff2` 字体样张、100+ 代码高亮（含 `.plist`）、音视频播放与 **Hex 十六进制检视器** |

### 4. 原生系统右键扩展 & 智能解压

- **零负担系统集成**：macOS 使用沙盒 `ParcelZipFinderSync`；Windows 使用纯 C++20 `IExplorerCommand` COM DLL + Win11 Sparse Package，不向资源管理器注入 `.NET`。
- **两种菜单布局**：默认收进 1 行 `ParcelZip ▸` 子菜单，也可切换为顶层直出常用操作；右键自动预检伪装包并合并多选分卷。
- **智能解压与双击直解**：单根目录直出当前目录，多文件自动建同名文件夹；双击直解全程无空窗闪烁。

<p align="center">
  <img src="docs/images/context-menus-zh.svg" width="100%" alt="两种右键菜单布局对比" />
</p>

### 5. 双引擎格式支持、编辑与安全隐私

常规 `ZIP/ZIP64`（含 ZipCrypto 与 AES-256）走**原生多线程高速通道**，其余格式无缝衔接内置官方 **7-Zip 26.02** 引擎。

| 分类 | 支持格式与能力 |
| :--- | :--- |
| **常见压缩包** | `ZIP` `ZIPX` `ZIP64` `7z` `RAR` `RAR5` `TAR` `GZ` `BZ2` `XZ` `ZST` `LZ4` `LZMA` `BR` 及各类分卷 |
| **镜像与安装包** | `ISO` `IMG` `UDF` `DMG` `WIM/SWM/ESD` `CAB` `MSI` `PKG` `DEB` `RPM` `XAR` `CHM` `NSIS` |
| **虚拟磁盘与电子书** | `VHD/VHDX` `VMDK` `VDI` `QCOW2` `CBZ/CBR/CB7/CBT` `APK` `IPA` `JAR` `EPUB` |
| **打包与编辑** | 创建 `.zip/.7z/.tar.*`（支持 `-mx=0` 仅存储、AES-256、文件名加密、分卷）、原地增删改、注释读写、`.7z` 转 **Windows 自解压 `.exe`** |
| **安全、隐私与语言** | 拦截 Zip Slip / 符号链接逃逸 / NTFS 数据流、512 MB 预览防炸弹、Windows 透传 MOTW、**绝不保存密码**、内置 **8 种语言**与深浅双主题 |

---

## 常用快捷键

| 操作 | macOS | Windows |
| :--- | :--- | :--- |
| 打开压缩包（当前 / 新窗口） | `⌘ O` / `⇧ ⌘ O` | `Ctrl + O` / `Ctrl + Shift + O` |
| 新建压缩包 | `⌘ N` | `Ctrl + N` |
| 快速查看 / 全窗灯箱 | `空格` *(设置可切换)* | `空格` *(全窗灯箱)* |
| 切换文件 / 灯箱翻图 | `↑` `↓` / `←` `→` | `↑` `↓` / `←` `→` |
| 适应窗口 / `1:1` 缩放 | 双击图片 | 双击图片 / 滚轮缩放 |
| 返回上级目录 / 上层嵌套包 | `⌘ ↑` | `Backspace` / `Alt + ↑` |
| 筛选文件名 / 打开设置 | `⌘ F` / `⌘ ,` | `Ctrl + F` / `Ctrl + ,` |
| 切换目录树 / 预览面板 | `⌥ ⌘ S` / `⌥ ⌘ P` | `Ctrl + B` / `Ctrl + P` |
| 提取单个文件或文件夹 | 直接拖出到访达 / 桌面 | 直接拖出到资源管理器 / 桌面 |
| 重命名 / 删除条目（可编辑包） | `回车` / `⌘ Delete` | `F2` / `Delete` |

---

## 系统要求与本地构建

- **macOS**：macOS 14.0+（Apple Silicon `arm64`），源码编译需 Xcode。
- **Windows**：Windows 10（2004+）/ Windows 11（`x64`）与 WebView2；源码编译需 **.NET 10 SDK**、**VS C++ Build Tools**、**Windows SDK** 与 **Inno Setup 6**。

### macOS 本地构建与安装

```bash
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
./macos/scripts/build-and-install.sh
```

### macOS 打包 DMG（默认 ad-hoc 签名）

```bash
./macos/scripts/build-dmg.sh
```

如需 Developer ID 签名、Hardened Runtime 与 Apple 公证（需先配置 `notarytool` 凭据）：

```bash
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" DEVELOPMENT_TEAM="TEAMID" ENABLE_HARDENED_RUNTIME=1 NOTARY_KEYCHAIN_PROFILE="parcelzip-notary" ./macos/scripts/build-dmg.sh
```

### Windows 发布构建

```powershell
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.5.2 -IncludeFrameworkDependent
```

### 自动化测试与基准

macOS 端到端与共享语料测试：

```bash
./macos/scripts/run-tests.sh
```

Windows xUnit 与共享语料测试：

```powershell
pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
```

10k / 100k 大目录与压缩包性能基准详见 [docs/BENCHMARKS.md](docs/BENCHMARKS.md)。

---

## 项目目录结构

```text
ParcelZip/
├── .github/workflows/           # macOS 与 Windows CI 工作流
├── macos/                       # 原生 macOS 客户端（SwiftUI + AppKit）
│   ├── ParcelZip/               # 主程序（App/、Core/、ViewModels/、UI/）
│   ├── ParcelZipFinderSync/     # 沙盒访达右键同步扩展
│   ├── Shared/                  # 主程序与扩展共享模块
│   ├── Resources/               # AppIcon.icns、内置 7zz 引擎、8 套 .lproj 词库
│   ├── Tests/                   # Swift 自动化测试套件
│   └── scripts/                 # 引擎下载、工程生成、测试与 DMG 打包脚本
├── windows/                     # 原生 Windows 客户端（.NET 10 + WebView2 + C++20）
│   ├── ParcelZip.Core/          # 核心引擎、伪装修复、预览解码器
│   ├── ParcelZip.App/           # 无边框 Win32/WebView2 桌面工作台
│   ├── ParcelZip.ShellExt/      # 纯 C++20 Win11 右键扩展 + Sparse Package
│   ├── ParcelZip.Tests/         # xUnit 自动化测试套件
│   └── scripts/                 # 资源生成、校验、测试与 Inno Setup 打包脚本
├── site/                        # 产品官网（8 种语言，GitHub Pages）
├── shared/                      # 双端共享资产、合成测试语料与性能工具
└── docs/                        # 基准文档（BENCHMARKS.md）与 README 配图脚本
```

---

## 第三方组件与开源协议

- **开源协议**：ParcelZip 基于 **GNU General Public License v3.0（GPL-3.0）** 开源，详见 [LICENSE](LICENSE)。
- **7-Zip 26.02**（Igor Pavlov）：以独立 CLI 形式内置（`7zz` / `7z.exe` + `7z.dll`）。主体遵循 **GNU LGPL v2.1+**，unRAR 部分受 **unRAR 许可限制**。详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) 与 [7-zip.org/license.txt](https://www.7-zip.org/license.txt)。

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ParcelZip_logo_zip_zh_dark.gif" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ParcelZip_logo_zip_zh_light.gif" />
    <img src="docs/images/ParcelZip_logo_zip_zh_light.gif" width="440" alt="ParcelZip — 不止于解压。" />
  </picture>
</p>

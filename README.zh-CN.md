<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/parcelzip_banner_zh_dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/images/parcelzip_banner_zh_light.svg" />
  <img src="docs/images/parcelzip_banner_zh_light.svg" width="100%" alt="ParcelZip — 不止于解压。" />
</picture>

<br />

**跨平台桌面压缩管理器（macOS & Windows）。**<br />
直接打开伪装与多层套娃压缩包，不解压就能预览内容，只拖出你需要的文件。

<p>
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.7.3"><img src="https://img.shields.io/badge/%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC-v1.7.3-E85D3F?style=flat-square" alt="最新版本 v1.7.3" /></a>
  <img src="https://img.shields.io/badge/%E6%94%AF%E6%8C%81%E5%B9%B3%E5%8F%B0-macOS%2014%2B%20%C2%B7%20Windows%2010%2F11-18181B?style=flat-square" alt="支持平台" />
  <img src="https://img.shields.io/badge/%E5%86%85%E6%A0%B8-7--Zip%2026.02-3F3F46?style=flat-square" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/%E7%95%8C%E9%9D%A2%E8%AF%AD%E8%A8%80-8%20%E7%A7%8D-3F3F46?style=flat-square" alt="8 种语言" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/%E5%BC%80%E6%BA%90%E5%8D%8F%E8%AE%AE-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 协议" /></a>
</p>

<p>
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-arm64.dmg"><img src="docs/images/download-mac.svg" width="256" alt="下载 macOS 14+ · Apple 芯片 · DMG" /></a>
  &nbsp;&nbsp;
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-windows-x64-setup.exe"><img src="docs/images/download-win.svg" width="256" alt="下载 Windows 10/11 · x64 · EXE" /></a>
</p>

<p>
  <a href="https://artoriashu.github.io/ParcelZip/zh-hans/"><strong>官方网站</strong></a> ·
  <a href="https://artoriashu.github.io/ParcelZip/zh-hans/#film">观看演示</a> ·
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.7.3">更新日志</a> ·
  <a href="README.md">English</a>
</p>

</div>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="site/src/assets/shot/mac-zh.webp" alt="ParcelZip macOS 界面截图" />
      <br />
      <sub><strong>macOS</strong> · SwiftUI + AppKit + 访达右键扩展</sub>
    </td>
    <td align="center" width="50%">
      <img src="site/src/assets/shot/win-zh.webp" alt="ParcelZip Windows 界面截图" />
      <br />
      <sub><strong>Windows</strong> · .NET 10 + WebView2 + Win11 资源管理器</sub>
    </td>
  </tr>
</table>

> [!TIP]
> **[v1.7.3 更新](https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.7.3)** — 全品类主流格式预览增强与稳定性修复：新增自定义 `.ico`/`.cur` 解码（完整支持 16/24/32-bit DIB 掩码、零 Alpha 图标、自动优选最高清帧、损坏帧自动回退及伪装为 `.ico` 的 SVG），新增 QOI/PCX/XBM/SVGZ 解码与安全像素上限控制；音频预览上限从 50 MB 提升至 200 MB，macOS 支持 MP3-in-WAV、WebM 与 MIDI 播放，Windows 新增原生 Media Foundation 与 AIFF 转 WAV（支持 ADPCM WAV、WMA、AMR、AC-3、AIFF 等）；同步补齐带宏/模板 Office 文档、Windows 端 iWork 嵌入预览图、`.env`/`.gitignore`/`.ipynb`/`.lock` 及未知扩展名纯文本嗅探，并修复 macOS 退出 Quick Look 预览时的二次关闭闪退问题。

---

## 下载与安装

### 直接下载

| 平台 | 推荐版本 | 免安装便携版 |
| :--- | :--- | :--- |
| **macOS 14+（Apple 芯片）** | [ParcelZip-1.7.3-arm64.dmg](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-arm64.dmg) — 主程序 + 访达右键扩展 | — |
| **Windows 10/11（x64）** | [ParcelZip-1.7.3-windows-x64-setup.exe](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-windows-x64-setup.exe) — 自带运行库的 8 语言安装包 | [完整便携版](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-windows-x64-portable.zip) · [轻量便携版](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.7.3/ParcelZip-1.7.3-windows-x64-lightweight.zip) *（需已安装 .NET 10 桌面运行库）* |

全部版本安装包与 SHA-256 校验值均发布在 [Releases 页面](https://github.com/ArtoriaShu/ParcelZip/releases)。

### 包管理器安装

**macOS（Homebrew）**

```bash
brew trust artoriashu/tap
brew install --cask artoriashu/tap/parcelzip && xattr -dr com.apple.quarantine /Applications/ParcelZip.app
```

**Windows（Scoop）**

```powershell
scoop bucket add artoriashu https://github.com/ArtoriaShu/scoop-bucket
scoop install artoriashu/parcelzip
```

> [!NOTE]
> **macOS 首次打开提示**：将 `ParcelZip.app` 拖入「应用程序」。社区版为本地 ad-hoc 签名，首次打开如遇系统拦截，请在核对发布页 SHA-256 校验值后执行：
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/ParcelZip.app
> ```
>
> 可在首次引导或「设置」中开启访达右键扩展；文件关联为可选项，随时可修改。

---

## 核心特性

| 特性 | 能力说明 |
| :--- | :--- |
| **突破后缀伪装** | 伪装成 `.mp4`、`.jpg`、`.png` 的压缩包免改后缀直接打开；支持剥离媒体前缀或从损坏包中抢救可读文件。 |
| **突破多层套娃** | 支持面包屑逐层钻取内层压缩包，也可一键直接解到最里层目标文件。 |
| **免解压即刻预览** | 内置图片、相机 RAW、PDF/Office、Markdown、字幕、字体、100+ 代码高亮、音视频与 Hex 十六进制检视器。 |
| **双端原生拖出** | 直接从列表、图标视图或左侧目录树拖出文件/文件夹到访达、资源管理器或桌面，完整保留安全来源标记。 |
| **乱码编码切换** | 在工具栏一键切换 `GBK`、`Shift-JIS`、`Big5`、`EUC-KR` 编码，彻底解决跨平台文件名乱码。 |
| **创建、编辑与自解压** | 创建 `.zip` / `.7z` / `.tar.*`（支持 `-mx=0` 仅存储、AES-256、文件名加密、分卷）、原地增删改与注释读写、一键生成 Windows 自解压 `.exe`。 |

### 多层嵌套解压

双击任意内层压缩包即可通过面包屑逐层浏览；如果每层只有一个内嵌包，也可以一键直接解到底层文件。

<img src="docs/images/nested-unpack-zh.svg" width="100%" alt="多层嵌套压缩包解压示意图" />

### 伪装 ZIP 识别与修复

ParcelZip 通过文件特征签名而非扩展名识别压缩包，既可直接打开「图种 / 视频种」，也能一键剥离媒体前缀还原为标准压缩包。

<img src="docs/images/polyglot-repair-zh.svg" width="100%" alt="剥离伪装 ZIP 媒体前缀示意图" />

<sub>本地 SSD 上 ZIP/ZIP64 尾字节探测通常为亚毫秒级；嵌入式 7z / RAR 前向扫描耗时取决于前缀大小，详见 <a href="docs/BENCHMARKS.md">docs/BENCHMARKS.md</a>。</sub>

### 访达与资源管理器右键集成

选中多个压缩包即可从系统原生右键菜单批量解压到各自文件夹、一键解套娃或直接打包。

<img src="docs/images/context-menus-zh.svg" width="100%" alt="macOS 访达与 Windows 资源管理器右键菜单布局" />

---

## 视图浏览、跨层搜索与任务中心

- **自适应多视图（详细列表 / 大图标 / 画廊）**：点搜索框旁的**视图**即可切换。自动模式下，当前目录至少有 4 个文件且图片占比 ≥ 70% 时会自动切到大图标（提供四档尺寸与连续滑块，默认收起预览栏）。
- **快速预览与定位**：用方向键浏览图片，按 **空格** 启动快速查看 / 全窗灯箱；在「含子目录的图片」或搜索结果中右键选择**在原目录中显示**可立即定位原文件。
- **固实压缩包智能缩略图**：固实包中多份文件共用同一压缩块，为避免滚动反复解码默认只显示图标，可在**视图**菜单中手动开启缩略图。
- **局部提取与任务中心**：支持**全部解压**或选中条目点击底栏**提取所选**；在**任务中心**选择输出目录、查看估算体积与目标盘/临时盘剩余空间，并随时取消排队任务。
- **高级跨层搜索**：**视图 → 高级搜索**支持按扩展名、最小大小与修改日期筛选，主动勾选**包含内层包**才会向内检索（单次上限 45 秒、4 层、48 个内层包、256 MiB 内层数据、15 万条目与 1,000 条命中，触达上限或遇到加密包会明确提示）。
- **隐私与更新**：最近打开默认关闭，可在欢迎页手动开启（最多保留 10 条外层路径）；检查更新为设置内手动触发。

---

## 支持格式一览

### 内置文件预览

| 预览类型 | 支持格式 |
| :--- | :--- |
| **图片与相机 RAW** | `JPG` `PNG` `GIF / WebP 动图` `HEIC` `AVIF` `SVG` `PSD / PSB` `EXR` `DNG` `CR2 / CR3` `NEF` `ARW` `RAF` |
| **文档与字幕** | `PDF` `DOCX / XLSX / PPTX` `ODT / ODS / ODP` `CSV / TSV` `Markdown` 沙盒 `HTML` `.srt` `.ass` `.vtt` `.lrc` |
| **字体、代码与二进制** | `.ttf / .otf / .woff2` 字体样张、100+ 代码与配置高亮（含 `.plist`）、音视频播放及 **Hex 十六进制检视器** |

### 压缩与镜像引擎（7-Zip 26.02）

| 分类 | 支持格式与能力 |
| :--- | :--- |
| **常见压缩包** | `ZIP` `ZIPX` `ZIP64` `7z` `RAR` `RAR5` `TAR` `GZ` `BZ2` `XZ` `ZST` `LZ4` `LZMA` `BR` 及各类分卷 |
| **镜像与安装包** | `ISO` `IMG` `UDF` `DMG` `WIM / SWM / ESD` `CAB` `MSI` `PKG` `DEB` `RPM` `XAR` `CHM` `NSIS` |
| **虚拟磁盘与电子书** | `VHD / VHDX` `VMDK` `VDI` `QCOW2` `CBZ / CBR / CB7 / CBT` `APK` `IPA` `JAR` `EPUB` |
| **打包与编辑** | 创建 `.zip / .7z / .tar.*`（支持 `-mx=0` 仅存储、AES-256、文件名加密、分卷）、原地增删改、注释读写、`.7z` 转 **Windows 自解压 `.exe`** |

> [!IMPORTANT]
> 压缩包密码通过标准输入安全传递（不出现在 7-Zip 命令行参数中），仅在当前窗口内存中复用。解压出的所有文件均会继承原压缩包的下载来源标记（macOS `com.apple.quarantine` / Windows `Zone.Identifier`）。

---

## 常用快捷键

| 操作 | macOS | Windows |
| :--- | :--- | :--- |
| 打开压缩包（当前 / 新窗口） | `⌘ O` / `⇧ ⌘ O` | `Ctrl + O` / `Ctrl + Shift + O` |
| 新建压缩包 | `⌘ N` | `Ctrl + N` |
| 快速查看 / 全窗灯箱 | `空格` *（设置可切换）* | `空格` *（全窗灯箱）* |
| 切换文件 / 灯箱翻图 | `↑` `↓` / `←` `→` | `↑` `↓` / `←` `→` |
| 网格移动 / 多选 | 方向键 / `⌘` 点选 | 方向键 / `Ctrl` 点选 |
| 适应窗口 / `1:1` 缩放 | 双击图片 | 双击图片 / 滚轮缩放 |
| 打开文件夹 / 内层压缩包 | `回车` / 双击 | `Enter` / 双击 |
| 返回上级目录 / 上层嵌套包 | `⌘ ↑` | `Backspace` / `Alt + ↑` |
| 筛选文件名 / 打开设置 | `⌘ F` / `⌘ ,` | `Ctrl + F` / `Ctrl + ,` |
| 切换目录树 / 预览面板 | `⌥ ⌘ S` / `⌥ ⌘ P` | `Ctrl + Alt + S` / `Ctrl + Alt + P` |
| 提取单个文件或文件夹 | 直接拖出到访达 / 桌面 | 直接拖出到资源管理器 / 桌面 |
| 重命名 / 删除条目（可编辑包） | 右键菜单 / `⌘ Delete` | `F2` / `Delete` |

---

## 开发与测试

### 环境要求

- **macOS**：macOS 14.0+（Apple Silicon `arm64`）与 Xcode。
- **Windows**：Windows 10（2004+）/ Windows 11（`x64`）与 WebView2 运行时、**.NET 10 SDK**、**VS C++ Build Tools**、**Windows SDK** 与 **Inno Setup 6**。

### 构建与打包

**macOS 本地构建与安装**

```bash
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
./macos/scripts/build-and-install.sh
```

**macOS 打包 DMG** *（默认 ad-hoc 签名）*

```bash
./macos/scripts/build-dmg.sh
```

如需 Developer ID 签名、Hardened Runtime 与 Apple 公证 *（先通过 `xcrun notarytool store-credentials` 配置凭据）*：

```bash
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
DEVELOPMENT_TEAM="TEAMID" \
ENABLE_HARDENED_RUNTIME=1 \
NOTARY_KEYCHAIN_PROFILE="parcelzip-notary" \
./macos/scripts/build-dmg.sh
```

**Windows 发布构建（安装版 + 便携版）**

```powershell
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.7.3 -IncludeFrameworkDependent
```

### 自动化测试、验收与性能基准

- **macOS 端到端与共享语料测试**：
  ```bash
  ./macos/scripts/run-tests.sh
  # 仅运行嵌套包密码与 JPEG 预览回归子集（临时生成样本）：
  ./macos/scripts/run-tests.sh --password-flow-only
  ```
- **Windows xUnit 与共享语料测试**：
  ```powershell
  pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
  ```
- **验收与基准**：详见 [双平台全量验收指南](docs/ACCEPTANCE.md)、[逐项用例](docs/acceptance.tsv) 与 [性能基准说明](docs/BENCHMARKS.md)（10k / 100k 大目录与压缩包基准）。

### 项目目录结构

```text
ParcelZip/
├── .github/workflows/           # macOS 与 Windows CI + GitHub Pages 工作流
├── macos/                       # 原生 macOS 客户端（SwiftUI + AppKit）
│   ├── ParcelZip/               # 主程序（App/、Core/、ViewModels/、UI/）
│   ├── ParcelZipFinderSync/     # 沙盒访达右键同步扩展
│   ├── Shared/                  # 主程序与扩展共享模块
│   ├── Resources/               # AppIcon.icns、内置 7zz 引擎、8 套 .lproj 词库
│   ├── Tests/                   # Swift 自动化测试套件
│   └── scripts/                 # 引擎下载、工程生成、测试与 DMG 打包脚本
├── windows/                     # Windows 桌面客户端（.NET 10 + WebView2 + C++20 原生右键扩展）
│   ├── ParcelZip.Core/          # 核心引擎、伪装修复、预览解码器
│   ├── ParcelZip.App/           # 无边框 Win32/WebView2 桌面工作台
│   ├── ParcelZip.ShellExt/      # 纯 C++20 Win11 右键扩展 + Sparse Package
│   ├── ParcelZip.Tests/         # xUnit 自动化测试套件
│   └── scripts/                 # 资源生成、校验、测试与 Inno Setup 打包脚本
├── site/                        # 产品官网（8 种语言，GitHub Pages）
├── shared/                      # 双端共享资产、合成测试语料与性能工具
└── docs/                        # 基准文档、验收清单与 README 配图脚本
```

---

## 开源协议与第三方组件

- **开源协议**：ParcelZip 基于 **GNU General Public License v3.0（GPL-3.0）** 开源，详见 [LICENSE](LICENSE)。
- **7-Zip 26.02**（Igor Pavlov）：以独立 CLI 形式内置（`7zz` / `7z.exe` + `7z.dll`）。主体遵循 **GNU LGPL v2.1+**，unRAR 部分受 **unRAR 许可限制**。详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) 与 [7-zip.org/license.txt](https://www.7-zip.org/license.txt)。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ParcelZip_logo_zip_zh_dark.gif" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ParcelZip_logo_zip_zh_light.gif" />
    <img src="docs/images/ParcelZip_logo_zip_zh_light.gif" width="420" alt="ParcelZip — 不止于解压。" />
  </picture>
</p>

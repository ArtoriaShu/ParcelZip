<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/parcelzip_banner_zh_dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/images/parcelzip_banner_zh_light.svg" />
  <img src="docs/images/parcelzip_banner_zh_light.svg" width="100%" alt="ParcelZip — 不止于解压。" />
</picture>

**直接打开多层压缩包，预览内容，只拖出需要的文件。**

<p>
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-arm64.dmg"><img src="docs/images/download-mac.svg" width="224" alt="下载 macOS 14+ · Apple silicon · DMG" /></a>
  &nbsp;
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-windows-x64-setup.exe"><img src="docs/images/download-win.svg" width="224" alt="下载 Windows 10/11 · x64 · EXE" /></a>
</p>

[官网](https://artoriashu.github.io/ParcelZip/)　·　[观看演示](https://artoriashu.github.io/ParcelZip/#film)　·　[更新日志](https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.6.2)　·　[English](README.md)

<sub>免费开源 · 8 种界面语言 · 7-Zip 26.02</sub>

</div>

## 选择下载版本

| 系统 | 推荐下载 | 免安装版 |
| --- | --- | --- |
| macOS 14+ · Apple 芯片 | [DMG 镜像](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-arm64.dmg)，含访达扩展 | — |
| Windows 10/11 · x64 | [安装程序](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-windows-x64-setup.exe)，自带 .NET 运行库 | [完整便携版](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-windows-x64-portable.zip) · [轻量便携版](https://github.com/ArtoriaShu/ParcelZip/releases/download/v1.6.2/ParcelZip-1.6.2-windows-x64-lightweight.zip) |

轻量版需要 .NET 10 桌面运行库。[查看所有版本与 SHA-256 校验值](https://github.com/ArtoriaShu/ParcelZip/releases)。

<details open>
<summary><strong>macOS 首次打开与访达右键设置</strong></summary>

将 ParcelZip 拖入「应用程序」。社区版使用本地临时签名。如果系统阻止打开，请先核对发布页的 DMG 校验值，确认信任来源后再执行以下命令。

```bash
xattr -dr com.apple.quarantine /Applications/ParcelZip.app
```

可以在首次引导或「设置」中启用访达扩展。文件关联可跳过，稍后再设置。

</details>

<details>
<summary><strong>通过 Homebrew 或 Scoop 安装</strong></summary>

macOS（Homebrew）：

```bash
brew trust artoriashu/tap
brew install --cask artoriashu/tap/parcelzip && xattr -dr com.apple.quarantine /Applications/ParcelZip.app
```

Windows（Scoop）：

```powershell
scoop bucket add artoriashu https://github.com/ArtoriaShu/scoop-bucket
scoop install artoriashu/parcelzip
```

</details>

## 从压缩包里找到一个文件

视频或图片里藏着 ZIP，直接打开即可。双击内层压缩包继续浏览，按 **空格** 查看选中的文件，再把它拖到访达或资源管理器。

<img src="site/src/assets/workspace-zh.svg" width="100%" alt="目录树、文件列表和图片预览" />

**[v1.6.2 更新](https://github.com/ArtoriaShu/ParcelZip/releases/tag/v1.6.2)**　双端原生拖出提取全面升级：Windows 重构为零延迟延迟渲染 OLE 拖出引擎（支持 `IAsyncOperation` 异步复制、全程跟手的透明穿透文件/文件夹图标预览浮层、子目录净路径提升与左侧目录树拖出，并完整保留安全来源标记）；macOS 新增左侧目录树文件夹/根目录拖出、多选单次批量提取（固实包免重复解压）以及可取消的浮动拖出进度条。

## 浏览、解压与修复

| 想做什么 | 操作方式 |
| --- | --- |
| 一次解开多层 | 如果每层只有一个内嵌压缩包，可以直接解到底，也可以逐层浏览。 |
| 解决文件名乱码 | 在工具栏切换 GBK、Shift-JIS、Big5 或 EUC-KR 编码。 |
| 修复下载的文件 | 剥离伪装 ZIP 的媒体前缀，或从损坏的压缩包中抢救可读取的文件。 |
| 在桌面批量解压 | 选中多个压缩包，在访达或资源管理器的右键菜单中选择解压到同名文件夹。 |
| 创建和编辑 | 创建 ZIP、7z 或 tar 压缩包，修改支持的条目和注释，也能生成 Windows 自解压程序。 |

<img src="docs/images/nested-unpack-zh.svg" width="100%" alt="多层解压示意图" />

<details open>
<summary><strong>查看伪装 ZIP 的修复过程</strong></summary>

<img src="docs/images/polyglot-repair-zh.svg" width="100%" alt="剥离媒体前缀" />

<sub>本地 SSD 上 ZIP/ZIP64 尾字节探测通常为亚毫秒级；嵌入式 7z / RAR 前向扫描取决于前缀大小，详见 <a href="docs/BENCHMARKS.md">docs/BENCHMARKS.md</a>。</sub>

</details>

<details open>
<summary><strong>查看右键菜单布局</strong></summary>

<img src="docs/images/context-menus-zh.svg" width="100%" alt="两种右键菜单布局" />

</details>

<details open>
<summary><strong>查看预览与压缩格式</strong></summary>

| 预览类型 | 代表格式 |
| :--- | :--- |
| **图片与 RAW** | `JPG` `PNG` `GIF/WebP 动图` `HEIC` `AVIF` `SVG` `PSD/PSB` `EXR` `DNG` `CR2/CR3` `NEF` `ARW` `RAF` |
| **文档与字幕** | `PDF` `DOCX/XLSX/PPTX` `ODT/ODS/ODP` `CSV/TSV` `Markdown` 沙盒 `HTML` `.srt/.ass/.vtt/.lrc` |
| **字体、代码与二进制** | `.ttf/.otf/.woff2` 字体样张、100+ 代码高亮（含 `.plist`）、音视频播放与 **Hex 十六进制检视器** |

| 分类 | 支持格式与能力 |
| :--- | :--- |
| **常见压缩包** | `ZIP` `ZIPX` `ZIP64` `7z` `RAR` `RAR5` `TAR` `GZ` `BZ2` `XZ` `ZST` `LZ4` `LZMA` `BR` 及各类分卷 |
| **镜像与安装包** | `ISO` `IMG` `UDF` `DMG` `WIM/SWM/ESD` `CAB` `MSI` `PKG` `DEB` `RPM` `XAR` `CHM` `NSIS` |
| **虚拟磁盘与电子书** | `VHD/VHDX` `VMDK` `VDI` `QCOW2` `CBZ/CBR/CB7/CBT` `APK` `IPA` `JAR` `EPUB` |
| **打包与编辑** | 创建 `.zip/.7z/.tar.*`（支持 `-mx=0` 仅存储、AES-256、文件名加密、分卷）、原地增删改、注释读写、`.7z` 转 **Windows 自解压 `.exe`** |

密码仅在当前文档的内存中复用。解压出的文件保留原压缩包的下载来源标记。

</details>

<details open>
<summary><strong>常用快捷键</strong></summary>

| 操作 | macOS | Windows |
| :--- | :--- | :--- |
| 打开压缩包（当前 / 新窗口） | `⌘ O` / `⇧ ⌘ O` | `Ctrl + O` / `Ctrl + Shift + O` |
| 新建压缩包 | `⌘ N` | `Ctrl + N` |
| 快速查看 / 全窗灯箱 | `空格` *(设置可切换)* | `空格` *(全窗灯箱)* |
| 网格移动 / 多选 | 方向键 / `⌘` 点选 | 方向键 / `Ctrl` 点选 |
| 切换文件 / 灯箱翻图 | `↑` `↓` / `←` `→` | `↑` `↓` / `←` `→` |
| 适应窗口 / `1:1` 缩放 | 双击图片 | 双击图片 / 滚轮缩放 |
| 打开文件夹 / 内层压缩包 | `回车` / 双击 | `Enter` / 双击 |
| 返回上级目录 / 上层嵌套包 | `⌘ ↑` | `Backspace` / `Alt + ↑` |
| 筛选文件名 / 打开设置 | `⌘ F` / `⌘ ,` | `Ctrl + F` / `Ctrl + ,` |
| 切换目录树 / 预览面板 | `⌥ ⌘ S` / `⌥ ⌘ P` | `Ctrl + Alt + S` / `Ctrl + Alt + P` |
| 提取单个文件或文件夹 | 直接拖出到访达 / 桌面 | 直接拖出到资源管理器 / 桌面 |
| 重命名 / 删除条目（可编辑包） | 右键菜单 / `⌘ Delete` | `F2` / `Delete` |

</details>

## 视图浏览、跨层搜索与任务中心

打开压缩包后，点搜索框旁的**视图**，可切换详细列表、大图标和画廊。默认情况下，当前目录至少有 4 个文件且图片占比达到 70% 时会切换到大图标。可以固定使用列表或大图标，也可以记住上次手动选择。大图标提供四档大小和连续滑块，首次使用时收起预览栏。

- 选中一张图片，用方向键浏览，按空格临时预览。在“含子目录的图片”或搜索结果中，右键选择“在原目录中显示”可找到原文件。
- **全部解压**处理当前压缩包。只需部分文件时，选中后点击底栏的**提取所选**。在**任务中心**选择输出目录，检查整层和所选条目的估算大小、目标盘与临时盘的可用空间。递归展开后的总用量可能更高。可取消排队任务。
- 固实压缩包中的多份文件可能共用同一压缩块。为避免滚动时反复解码，默认只显示图标。如需缩略图，请在**视图**中开启“固实压缩包缩略图（可能较慢）”。
- 从视图菜单打开**高级搜索**，可按扩展名、最小大小和修改日期筛选。主动选择“包含内层包”才会向内查找。一次搜索的时间预算为 45 秒，最多向内 4 层、48 个包、256 MiB 内层包数据、15 万个条目和 1,000 条结果。遇到加密、读取失败或达到限制时会提示搜索不完整。
- 最近打开默认关闭，可在欢迎页开启，最多保留 10 个外层包路径。可在设置中手动检查更新，确认后前往官方发布页下载。

## 开发与测试

<details>
<summary><strong>从源码构建与打包</strong></summary>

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
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.6.2 -IncludeFrameworkDependent
```

</details>

<details>
<summary><strong>自动化测试、验收与基准</strong></summary>

[双平台全量验收指南](docs/ACCEPTANCE.md) 和 [逐项用例](docs/acceptance.tsv) 包含桌面操作、跨平台互解、证据记录及复验方法。

macOS 端到端与共享语料测试：

```bash
./macos/scripts/run-tests.sh
```

macOS 套件包含嵌套压缩包密码与 JPEG 预览回归测试。运行 `./macos/scripts/run-tests.sh --password-flow-only` 可单独执行这组测试，样本会在临时目录中自动生成。

Windows xUnit 与共享语料测试：

```powershell
pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
```

10k / 100k 大目录与压缩包性能基准详见 [docs/BENCHMARKS.md](docs/BENCHMARKS.md)。

</details>

<details>
<summary><strong>项目目录结构</strong></summary>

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

</details>

## 第三方组件与开源协议

- **开源协议**：ParcelZip 基于 **GNU General Public License v3.0（GPL-3.0）** 开源，详见 [LICENSE](LICENSE)。
- **7-Zip 26.02**（Igor Pavlov）：以独立 CLI 形式内置（`7zz` / `7z.exe` + `7z.dll`）。主体遵循 **GNU LGPL v2.1+**，unRAR 部分受 **unRAR 许可限制**。详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) 与 [7-zip.org/license.txt](https://www.7-zip.org/license.txt)。

<p align="center">
<picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ParcelZip_logo_zip_zh_dark.gif" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ParcelZip_logo_zip_zh_light.gif" />
    <img src="docs/images/ParcelZip_logo_zip_zh_light.gif" width="440" alt="ParcelZip — 不止于解压。" />
  </picture>
</p>

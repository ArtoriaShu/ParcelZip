<p align="center">
  <img src="shared/assets/AppIcon.svg" width="112" height="112" alt="ParcelZip 图标" />
</p>

<h1 align="center">ParcelZip</h1>

<p align="center">
  <strong>一款免费、极速的原生 macOS &amp; Windows 跨平台压缩与解压软件（Swift / .NET 10 / C++20 + 7-Zip）。</strong><br/>
  免改后缀识别伪装包 · 多层套娃穿透浏览与一键解压到底 · 加密大包内极速看图、RAW、Office、歌词字幕与音视频预览。
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong> · <a href="https://github.com/ArtoriaShu/ParcelZip/releases/latest">下载最新版本</a>
</p>

<p align="center">
  <a href="https://github.com/ArtoriaShu/ParcelZip/releases/latest"><img src="https://img.shields.io/github/v/release/ArtoriaShu/ParcelZip?style=flat-square&color=0EA5E9&label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC" alt="最新版本" /></a>
  <a href="https://github.com/ArtoriaShu/ParcelZip/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ArtoriaShu/ParcelZip/ci.yml?branch=main&style=flat-square&label=CI" alt="CI 状态" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20(arm64)-000000?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Windows-10%2F11%20(x64)-0078D4?style=flat-square&logo=windows" alt="Windows 10/11" />
  <img src="https://img.shields.io/badge/内核-7--Zip%2026.02-2563EB?style=flat-square" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/多语言-8%20种主流语言-7C3AED?style=flat-square" alt="8 种语言" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/协议-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 License" /></a>
</p>

<p align="center">
  <img src="docs/images/workspace-showcase-zh.svg" width="100%" alt="ParcelZip 原生三栏主界面展示" />
</p>

---

## 下载安装

**macOS** 与 **Windows** 双端预编译安装包均已在 [GitHub Releases](https://github.com/ArtoriaShu/ParcelZip/releases/latest) 同步发布：

| 平台 | 文件 | 说明 |
| --- | --- | --- |
| **macOS（Apple Silicon）** | `ParcelZip-<version>-arm64.dmg` | macOS 14.0+ 原生 SwiftUI/AppKit 主程序 + 访达右键扩展 |
| **Windows 10/11（推荐安装版）** | `ParcelZip-<version>-windows-x64-setup.exe` | 独立运行库 8 语言 Inno Setup 安装包（零环境依赖，开箱即用） |
| **Windows 10/11（绿色便携版）** | `ParcelZip-<version>-windows-x64-portable.zip` | 独立运行库免安装压缩包，解压即用 |
| **Windows 10/11（轻量便携版）** | `ParcelZip-<version>-windows-x64-lightweight.zip` | 约 8 MB 轻量版（需本机已安装 .NET 10 Desktop Runtime） |

> **macOS 首次打开提示**：默认社区发布包使用本地 ad-hoc 签名（`CODE_SIGN_IDENTITY="-"`），若首次启动触发系统 Gatekeeper 拦截，在终端执行一次即可：
> ```bash
> xattr -dr com.apple.quarantine /Applications/ParcelZip.app
> ```
> 维护者也可选用 Developer ID 证书、Hardened Runtime 与 `notarytool` 钥匙串配置打签名并公证的 DMG——详见 [macOS 发布 DMG、Hardened Runtime 与公证](#macos-发布-dmghardened-runtime-与公证)。

---

## 为什么选择 ParcelZip

ParcelZip 分别为 **macOS（Apple Silicon）** 与 **Windows 10/11（x64）** 打造了功能完整齐平的原生客户端，既追求日常解压打包的清爽顺手，也直击日常使用中长期令人头疼的几大痛点：

| 核心特色 | 实际体验 |
| --- | --- |
| **多层套娃穿透 & 一键解压到底** | 压缩包里套压缩包（如 `.7z → 伪装 .mp4 → 加密 ZIP64`）无需手动一层层解压：支持直接双击逐层深入浏览，更支持**一键穿透解压到底**，直出最里层文件并自动清理所有中间缓存。 |
| **视频种 / 图种免改后缀秒开与修复** | 自动识别伪装成 `.mp4` / `.jpg` / `.png` / `.gif` / `.bin` 或无后缀文件的隐藏 `ZIP / ZIP64 / 7z / RAR`（不会误判 `.docx`/`.xlsx`/`.pptx`/`.odt` 等文档容器），采用 O(1) 尾字节 EOCD 探测（在本地 SSD 上的 ZIP/ZIP64 场景通常为亚毫秒级，实际耗时视格式与存储介质而定，见 [基准说明](docs/BENCHMARKS.md)），免改后缀直接浏览、解压或一键剥离还原。 |
| **大包免解压全格式极速预览** | 无需解压整包即可在大体积加密包内按需流式预览高清图片、相机 RAW、Office 文档、PDF、歌词/字幕、字体、音视频、代码与十六进制（本地 SSD 索引型 ZIP/ZIP64 单文件按需提取延迟低，固实 `.7z`/`.rar` 及加密/慢速存储耗时会增加，见 [基准说明](docs/BENCHMARKS.md)），搭配底部缩略图胶片条、Quick Look / 全窗灯箱与单文件直接拖出。 |
| **智能解压与双击直解模式** | 自动避免“套两层文件夹”或“满桌面散落文件”，默认过滤 `__MACOSX` 与 `.DS_Store`，一键切换 `UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR` 消除乱码，并可在设置中自由配置双击压缩包是打开界面还是静默直接解压。 |
| **原生系统右键 & 8 种主流语言** | macOS 原生 **FinderSync** 与 Windows 11 纯 C++20 **`IExplorerCommand`** 右键扩展，自带毫秒级伪装包预检与分卷去重，内置 8 国主流语言实时切换并同步到系统右键菜单。 |

---

## 核心功能

### 多层套娃穿透浏览 & 一键解压到底
- **逐层直接下钻**：遇到“压缩包套压缩包”（例如 `.7z → 伪装 .mp4 → 加密 ZIP64`）时，直接双击内层包即可无缝进入，顶部一体化胶囊面包屑清晰展示当前嵌套层级与子目录，随时一键跳回任意外层。
- **一键穿透解压到底**：自动识别多层单分支套娃，一路剥开所有中间压缩包，直接把最里层的真实内容解压到原文件所在目录，并自动销毁全部中间临时文件，告别手动反复解压再清理。
- **受控缓存与磁盘预检**：进入大体积嵌套包前自动检查磁盘剩余空间，返回上层或关闭窗口时自动回收临时工作区，不留垃圾缓存。

<p align="center">
  <img src="docs/images/nested-unpack-zh.svg" width="100%" alt="多层嵌套压缩包穿透浏览与一键解压到底流程" />
</p>

### 视频种 / 图种免改后缀识别与双模式修复
- **高速尾字节伪装探测**：无论是标准 `.zip`，还是未改后缀的 `.mp4` / `.jpg` / `.png` / `.gif` / `.webp` / `.bin` 或无后缀文件，通过文件尾部 EOCD 定位（本地 SSD 上针对 ZIP/ZIP64 通常为亚毫秒级，与前置视频大小无关；嵌入式 `7z` / `RAR4` / `RAR5` 前向签名扫描耗时取决于前缀大小与磁盘性能，详见 [docs/BENCHMARKS.md](docs/BENCHMARKS.md)）自动识别隐藏压缩包并直接打开；自动跳过 iCloud / OneDrive 离线占位文件与 Office ZIP 文档容器。
- **模式 1 · 剥离伪装头 / 修复结构偏移**：流式剥离前置 MP4/图片数据与尾部冗余字节、自动校正 ZIP/ZIP64 中央目录偏移（macOS 内置 `/usr/bin/zip -FF` 兜底，Windows 内置零外部依赖的纯 C# ZIP/ZIP64 本地文件头重建引擎），修复后支持一键 CRC 完整性校验与复制报告。
- **模式 2 · 残缺 / 损坏包抢救提取**：针对下载不完整或局部 CRC 损坏的压缩包，经独立安全暂存区过滤危险路径后尽量抢救完好文件，并生成可复制的逐条损坏清单。

<p align="center">
  <img src="docs/images/polyglot-repair-zh.svg" width="100%" alt="视频种与图种伪装压缩包免改后缀探测与流式剥离修复原理" />
</p>

### 包内全格式极速预览、胶片条、Quick Look 与全窗灯箱（双端一致）
- **右侧预览面板 + 底部胶片条 + 文件属性栏 + 大文件保护**：按需流式提取单个文件而无需解压整包（本地 SSD 上的索引型 ZIP/ZIP64 通常为数十毫秒级；固实 `.7z`/`.rar`、加密方式与外接/网络存储会显著影响耗时，详见 [docs/BENCHMARKS.md](docs/BENCHMARKS.md)），支持自适应与双击 `1:1` 缩放、丝滑防跳动**底部缩略图胶片条**、**文件属性面板**（固定占位分辨率、EXIF 相机型号、原始大小、压缩后体积与压缩率、压缩方式、CRC32）以及大文件磁盘空间预检保护。
- **双端覆盖全部主流与专业预览格式**：
  - **图片与相机 RAW**：`JPG/JFIF`、`PNG/APNG`、`GIF`（动图）、`WebP`（动图）、`HEIC/HEIF`、`AVIF`、`BMP`、`TIFF`、`ICO/CUR/ICNS`、`SVG/SVGZ`、`PSD/PSB`、`TGA`、`DDS`、`EXR`、`PPM/PGM/PBM` 及全系列相机 RAW（`DNG/CR2/CR3/NEF/ARW/RAF/ORF/RW2/PEF/SRW` 等），macOS 原生 ImageIO 与 Windows WIC + 内置 RAW/PSD/TGA/PPM/ICNS 解码器双端全支持。
  - **文档、表格、演示与富文本**：`PDF`、`DOCX/XLSX/PPTX`（多工作表切换与幻灯片卡片）、`ODT/ODS/ODP`、`RTF`、`CSV/TSV`（交互式固定表头表格 + 源码切换）、严格断网沙盒 `HTML/HTM`、`Markdown` 及 **歌词/字幕**（`.lrc/.srt/.vtt/.ass/.ssa/.sbv/.sub/.smi/.ttml`）。
  - **字体、代码、音视频与二进制**：字体实时样张预览（`.ttf/.otf/.woff/.woff2/.ttc`）、100+ 代码与配置后缀（含二进制 `.plist` 自动解码及 UTF-8/UTF-16/GB18030/Shift-JIS 智能识别）、音视频播放、未知二进制文件内置 **十六进制检视器（Hex Inspector）** 与魔数格式识别。
- **Quick Look 与全窗灯箱**：
  - **macOS**：按 `空格` 默认呼出原生 **系统快速查看（Quick Look）**；可在 **设置（`⌘,`）→ 常规与解压** 中开启 **「按空格键使用全窗灯箱预览」**，预览栏与右键菜单始终同时提供两种方式。
  - **Windows**：按 `空格` 直接打开无边框 **全窗灯箱**，支持 `←` / `→` 翻图、滚轮/双击缩放拖拽、底部胶片条、渲染/源码切换与 `Esc` / `Space` 关闭。

### 全格式支持、智能解压、双击直解与乱码一键切换
- **内置官方 7-Zip 26.02 引擎 + 双端原生多线程 ZIP/ZIP64 高速通道**：支持浏览与解压 60+ 压缩与镜像格式——`ZIP`、`ZIPX`、`ZIP64`、`7z`、`RAR`、`RAR5`、`TAR`、`GZ`、`BZ2`、`XZ`、`ZST`、`LZ4`、`LZMA`、`BR`、`CAB`、`ARJ`、`LZH/LHA`、`CPIO`、`RPM`、`DEB`、`XAR`、`PKG`、`ISO`、`IMG`、`UDF`、`DMG`、`WIM/SWM/ESD`、`MSI`、`CHM`、`NSIS`、`VHD/VHDX`、`VMDK`、`VDI`、`QCOW2`、`CBZ/CBR/CB7/CBT`、`APK/IPA/JAR/EPUB` 及各类分卷压缩包。常规 `ZIP/ZIP64`（Store / Deflate / ZipCrypto / WinZip AES-256）直接走纯原生多线程高速解压与毫秒级密码预检通道，遇到 Deflate64 / LZMA / BZip2 等格式自动回退 7-Zip。
- **打包与包内原地编辑**：支持创建 `.zip`、`.7z`、`.tar`、`.tar.gz`、`.tar.bz2`、`.tar.xz`，提供多档压缩级别（含适合图包/视频极速打包的**无损仅存储模式 `-mx=0`**）、AES-256 加密、7z 文件名加密（`-mhe=on`）、自定义分卷大小，默认自动排除 `.DS_Store` 和 `__MACOSX`；并支持在标准 `.zip` / `.7z` / `.tar` 中直接添加、重命名或删除条目。
- **自解压包与压缩包注释**：双端均可把 `.7z` 一键生成 **Windows 自解压 `.exe`**（官方 7-Zip 图形界面 SFX 模块，接收方无需安装解压软件）；可查看 ZIP / RAR **压缩包注释**（自动识别 GBK / Shift-JIS / Big5 / EUC-KR 旧编码，仅以纯文本显示、链接不会被自动打开），并支持在创建时或对已有标准 `.zip` 原地添加、编辑或删除注释。
- **智能解压与双击压缩包行为可配**：
  - 自动判断顶层结构（单一根目录直接解到当前目录；多散落条目自动新建同名文件夹），先在私有暂存区完成路径与链接安全校验，再按偏好原子发布（**保留两者 / 跳过 / 替换**，且绝不误覆盖源压缩包自身）。
  - 双端 **设置 → 常规与解压 → 双击压缩包时** 支持自由切换 **打开软件界面浏览**（默认）、**直接智能解压** 或 **直接解压到同名文件夹**——冷启动直解全程无空窗闪烁，大包耗时超过 0.9 秒或需输入密码时才自动呈现进度与交互窗口。
- **旧编码自动识别与文件名编码一键切换**：macOS 原生支持在自动模式下自动识别 Windows 生成的 `GBK / Shift-JIS / Big5 / EUC-KR` 旧编码 ZIP（无需手动干预），双端工具栏亦支持随时在 `自动 / UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR` 间一键切换。

### 原生系统右键扩展（macOS 访达 & Windows 11 资源管理器）
- **macOS（`ParcelZipFinderSync`）**：轻量沙盒访达同步扩展，监听用户主目录与 `/Volumes` 外接硬盘，通过每用户私密 HMAC-SHA256 签名通道向主程序派发命令。
- **Windows（`ParcelZip.ShellExt`）**：纯原生 C++20 `IExplorerCommand` COM DLL（`explorer.exe` 进程零 `.NET` 注入），配合 Windows 11 External Location Sparse Package 提供原生顶层右键菜单，并自动兼容经典右键菜单回退。
- **双端一致的两种菜单布局**（可在设置中随时切换）：
  - **方案 B（默认 · 最清爽）**：全部操作收进 1 行 `ParcelZip ▸` 子菜单。
  - **方案 A（高频平铺）**：常用操作直接平铺在一级菜单，其余收进 `更多 ParcelZip 操作 ▸`。
- **右键伪装预检 & 分卷合并**：右键非压缩包后缀文件时毫秒级预检，命中隐藏压缩包直接露出专属解压/浏览菜单；自动跳过云端离线文件，多选分卷自动去重合并为首个主卷。

<p align="center">
  <img src="docs/images/finder-menus-zh.svg" width="100%" alt="系统右键菜单方案 B 与方案 A 对比" />
</p>

### 8 种主流语言、安全加固与隐私优先
- **8 种主流语言原生支持**：默认跟随系统语言，也可在 **设置 → 常规与解压 → 界面语言** 中实时切换（主程序界面与访达 / 资源管理器右键菜单即时同步生效）：
  - **English** · **简体中文** · **繁體中文** · **日本語** · **한국어** · **Deutsch** · **Français** · **Español**
- **浅色 / 深色 / 跟随系统双主题**：macOS 与 Windows 均提供纯白浅色与石墨深色主题。
- **纵深安全防护**：拦截 Zip Slip 路径穿越、链式符号链接/重解析点逃逸、Windows DOS 保留名与 NTFS 数据流（`:`）；单文件流式预览强制 512 MB 上限防 Zip Bomb；HTML 预览严格断网 CSP 沙盒；Windows 预览提取自动透传 Mark-of-the-Web（`:Zone.Identifier`）。
- **不内置密码本**：绝不持久化保存密码到磁盘或钥匙串，仅在当前窗口或单次批量任务的内存中临时使用。

---

## 系统要求

- **macOS**：macOS 14.0（Sonoma）及以上，**Apple Silicon（arm64）**（仅本地源码编译时需要 Xcode）
- **Windows**：Windows 10（2004+）或 Windows 11（`x64`），系统内置 WebView2 运行时（Windows 11 与现代 Windows 10 已自带）。仅本地源码编译时需要 **.NET 10 SDK**、**Visual Studio C++ Build Tools**、**Windows 10/11 SDK**（`makeappx.exe`）与 **Inno Setup 6**。

---

## 本地源码构建

### macOS
```bash
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
./macos/scripts/build-and-install.sh
```
脚本会自动校验官方 `7zz` 26.02 arm64 哈希、按需生成 `AppIcon.icns` 与 `ParcelZip.xcodeproj`、编译 Release 主程序与 `ParcelZipFinderSync.appex`、安装至 `/Applications/ParcelZip.app` 并启用访达右键扩展。

#### macOS 发布 DMG、Hardened Runtime 与公证
```bash
# 默认：本地 ad-hoc 签名 DMG（无需 Apple Developer 账号）
./macos/scripts/build-dmg.sh

# 可选：Developer ID 签名 + Hardened Runtime + Apple 公证与装订
#（先通过 `xcrun notarytool store-credentials <profile> ...` 保存凭据配置）
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
DEVELOPMENT_TEAM="TEAMID" \
ENABLE_HARDENED_RUNTIME=1 \
NOTARY_KEYCHAIN_PROFILE="parcelzip-notary" \
./macos/scripts/build-dmg.sh
```
设置 `NOTARY_KEYCHAIN_PROFILE` 后，`build-dmg.sh` 会为 `7zz`、FinderSync 扩展和主程序启用 Hardened Runtime，并使用安全时间戳签名。脚本随后签名 DMG、提交公证、装订并验证票据，最后生成 SHA-256 校验文件。本地构建默认使用 ad-hoc 签名。

### Windows
```powershell
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
powershell -ExecutionPolicy Bypass -File windows\scripts\build-release.ps1 -Version 1.3.9 -IncludeFrameworkDependent
```
脚本会自动校验官方 `7z.exe` / `7z.dll` 26.02 x64 哈希、运行全量 xUnit 测试、编译纯 C++20 `ParcelZip.ShellExt.dll` 与 Win11 Sparse Package、发布独立版与轻量版，并打包 Inno Setup 8 语言安装包与便携版 ZIP（附 `.sha256` 校验文件）。

### 自动化测试与性能基准
双端共享同一份可移植确定性合成测试语料生成器（`shared/tools/generate-test-corpus.py`），覆盖无害样本、显式 ZIP64、伪装 MP4+ZIP64、冲突策略、取消清理与可选加密样本：

```bash
# macOS 端到端与共享语料测试
./macos/scripts/run-tests.sh

# Windows xUnit 与共享语料测试
pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
```

如需在本机复现**可选 10k / 100k 大目录与大压缩包性能基准**、查看耗时限定说明或运行可选本地真实样本测试，详见 [docs/BENCHMARKS.md](docs/BENCHMARKS.md)。

### 首次使用建议
打开 **设置**（macOS 按 `⌘,`，Windows 按 `Ctrl+,` 或点击右上角齿轮）：
- **访达 / 资源管理器右键**：查看扩展实时状态，一键启用并切换方案 B / 方案 A。
- **常规与解压**：一键关联常见压缩格式，选择语言、外观主题、**双击压缩包行为**及重名文件冲突策略。

---

## 常用快捷键与交互

| 操作 | macOS | Windows |
| --- | --- | --- |
| 打开压缩包（当前窗口） | `⌘ O` | `Ctrl + O` |
| 在新窗口中打开压缩包 | `⇧ ⌘ O` | `Ctrl + Shift + O` |
| 新建压缩包 | `⌘ N` | `Ctrl + N` |
| 快速查看 / 全窗灯箱 | `空格`（默认系统 Quick Look，可在设置切为全窗灯箱） | `空格`（全窗灯箱） |
| 切换文件 / 连续翻图 | `↑` / `↓`（灯箱内支持 `←` / `→`） | `↑` / `↓`（灯箱内支持 `←` / `→`） |
| 切换图片适应窗口 / `1:1` 原图 | 双击预览图片 | 双击预览图片 / 滚轮缩放 |
| 返回上一级目录 / 上一层嵌套包 | `⌘ ↑` | `Backspace` / `Alt + ↑` |
| 筛选文件名 | `⌘ F` | `Ctrl + F` |
| 隐藏 / 显示左侧目录树 | `⌥ ⌘ S` | `Ctrl + B` |
| 隐藏 / 显示右侧预览面板 | `⌥ ⌘ P` | `Ctrl + P` |
| 打开设置 | `⌘ ,` | `Ctrl + ,` |
| 提取单个文件或文件夹 | 直接从列表拖出到访达 / 桌面 | 直接从列表拖出到资源管理器 / 桌面 |
| 重命名 / 删除选中条目（可编辑包） | `回车` / `⌘ Delete` | `F2` / `Delete` |

---

## 项目目录结构

```text
ParcelZip/
├── .github/workflows/           # 原生 macOS 与 Windows GitHub Actions CI 工作流
├── macos/                       # 原生 macOS 客户端（SwiftUI + AppKit）
│   ├── ParcelZip/               # 主程序（App/、Core/、ViewModels/、UI/）
│   ├── ParcelZipFinderSync/     # 沙盒访达右键同步扩展
│   ├── Shared/                  # 主程序与 FinderSync 共享模块
│   ├── Resources/               # AppIcon.icns、内置 7zz 引擎、8 套 .lproj 词库
│   ├── Tests/                   # 端到端 Swift 自动化验收脚本
│   └── scripts/                 # 引擎下载、工程生成、测试、性能基准与 DMG 打包脚本
├── windows/                     # 原生 Windows 10/11 客户端（.NET 10 + WebView2 + C++20）
│   ├── ParcelZip.Core/          # 核心引擎、伪装识别修复、多格式预览解码器
│   ├── ParcelZip.App/           # 无边框 Win32/WebView2 宿主与三栏桌面工作台
│   ├── ParcelZip.ShellExt/      # 纯原生 C++20 Win11 右键扩展（IExplorerCommand）+ Sparse Package
│   ├── ParcelZip.Tests/         # xUnit 自动化测试套件（含共享语料测试）
│   └── scripts/                 # 资源生成、引擎校验、测试脚本、Inno Setup 安装包与发布脚本
├── shared/                      # 双端共享单一真源
│   ├── assets/AppIcon.svg       # 矢量主图标
│   └── tools/                   # 图标/多语言生成器、共享合成测试语料与可选性能基准脚本
└── docs/                        # 基准与测试文档（BENCHMARKS.md）及中英文 README 矢量配图
```

---

## 第三方组件说明

- **7-Zip（macOS 内置 `7zz`，Windows 内置 `7z.exe` + `7z.dll`，版本 26.02）**（Igor Pavlov）：以独立命令行可执行文件形式内置。7-Zip 主体遵循 **GNU LGPL v2.1+**，其中的 unRAR 解压部分受 **unRAR 许可限制**（不得使用 unRAR 源码重建 RAR 压缩器）。详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) 与 [7-zip.org/license.txt](https://www.7-zip.org/license.txt)。

## 开源协议

ParcelZip 基于 **GNU General Public License v3.0（GPL-3.0）** 开源，完整条款见 [LICENSE](LICENSE)。

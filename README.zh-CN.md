<p align="center">
  <img src="shared/assets/AppIcon.svg" width="112" height="112" alt="ParcelZip 图标" />
</p>

<h1 align="center">ParcelZip</h1>

<p align="center">
  <strong>一款免费、极速的原生 macOS &amp; Windows 跨平台压缩与解压软件（Swift / .NET 10 + 7-Zip）。</strong><br/>
  免改后缀识别伪装包 · 多层套娃穿透浏览与一键解压到底 · 5 GB+ 加密大包内极速看图、胶片条、空格灯箱与歌词字幕预览。
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong> · <a href="windows/README.md">Windows 版说明</a>
</p>

<p align="center">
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

## 为什么选择 ParcelZip

ParcelZip 专为 Apple Silicon 原生打造，既追求日常解压打包的清爽顺手，也直击 macOS 压缩工具长期忽略的几大痛点：

| 核心特色 | 实际体验 |
| --- | --- |
| **多层套娃穿透 & 一键解压到底** | 压缩包里套压缩包（如 `.7z → 伪装 .mp4 → 加密 ZIP64`）无需手动一层层解压：支持直接双击逐层深入浏览，更支持**一键穿透解压到底**，直出最里层文件并自动清理所有中间缓存。 |
| **视频种 / 图种免改后缀秒开与修复** | 自动识别伪装成 `.mp4` / `.jpg` / `.png` / `.gif` / `.bin` 或无后缀文件的隐藏 `ZIP / ZIP64 / 7z / RAR`，`< 0.5 ms` 尾字节探测，免改后缀直接浏览、解压，或一键剥离伪装头还原为标准压缩包。 |
| **大包免解压秒看原图与媒体预览** | 无需解压整包即可直接在 5 GB+ 加密大包内流式预览图片、视频、音频、PDF 和代码（单张图提取约 10 ms），支持双击 `1:1` 原图、空格 Quick Look 与单文件直接拖出。 |
| **智能解压、乱码纠偏与无污染打包** | 自动避免“套两层文件夹”或“满桌面散落文件”，默认过滤 `__MACOSX` 与 `.DS_Store`，一键切换 `UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR` 消除乱码，并支持无损仅存储打包与重名冲突策略。 |
| **深度访达右键 & 8 种主流语言** | 访达右键自带毫秒级伪装包预检与分卷自动去重；内置 8 国主流语言，支持在设置中实时切换并即时同步到访达右键菜单。 |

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
- **毫秒级伪装探测**：无论是标准 `.zip`，还是未改后缀的 `.mp4` / `.jpg` / `.png` / `.gif` / `.webp` / `.bin` 或无后缀文件，通过尾字节 EOCD 定位（`< 0.5 ms`，无视前置几 GB 视频体积）与嵌入签名扫描，自动识别隐藏压缩包并直接打开。
- **模式 1 · 剥离伪装头 / 修复结构偏移**：流式剥离前置 MP4/图片数据与尾部冗余字节、自动校正 ZIP/ZIP64 中央目录偏移（含 `/usr/bin/zip -FF` 重建兜底），修复后支持一键 CRC 完整性校验与复制报告。
- **模式 2 · 残缺 / 损坏包抢救提取**：针对下载不完整或局部 CRC 损坏的压缩包，跳过坏块尽量抢救完好文件，并生成可复制的逐条损坏清单。

<p align="center">
  <img src="docs/images/polyglot-repair-zh.svg" width="100%" alt="视频种与图种伪装压缩包免改后缀探测与流式剥离修复原理" />
</p>

### 包内全格式极速预览、胶片条与空格灯箱（macOS & Windows 双端一致）
- **右侧预览面板 + 文件属性面板 + 底部胶片条 + 大文件保护**：按需流式提取单个文件（5 GB+ 加密大包提取单张图片约 10 ms），支持图片自适应与双击 `1:1` 缩放、底部缩略图胶片条（Filmstrip）、底部文件属性面板（分辨率、EXIF 相机型号、原始大小、压缩后体积与压缩率、方式、CRC32）以及大文件磁盘空间预检保护。
- **双端覆盖全部主流与专业预览格式**：
  - **图片与相机 RAW**：`JPG/JFIF`、`PNG/APNG`、`GIF`、`WebP`、`HEIC/HEIF`、`AVIF`、`BMP`、`TIFF`、`ICO/CUR/ICNS`、`SVG/SVGZ`、`PSD/PSB`、`TGA`、`DDS`、`EXR`、`PPM/PGM/PBM` 及各类相机 RAW（`DNG/CR2/CR3/NEF/ARW/RAF/ORF/RW2/PEF/SRW` 等），macOS 原生 ImageIO 与 Windows WIC + 内置 RAW/PSD/TGA/PPM/ICNS 解码器双端全支持。
  - **文档、表格、演示与富文本**：`PDF`、`DOCX/XLSX/PPTX`（含多工作表切换）、`ODT/ODS/ODP`、`RTF`、`CSV/TSV`（交互式固定表头表格 + 源码切换）、安全沙盒 `HTML/HTM`、`Markdown` 及 **歌词/字幕**（`.lrc/.srt/.vtt/.ass/.ssa/.sbv/.sub/.smi/.ttml`）。
  - **字体、代码、音视频与二进制**：字体实时样张预览（`.ttf/.otf/.woff/.woff2/.ttc`）、100+ 代码与配置后缀（含二进制 `.plist` 自动解码及 UTF-8/UTF-16/GB18030/Shift-JIS 智能识别）、音视频播放、未知二进制文件内置 **十六进制检视器（Hex Inspector）** 与魔数格式识别。
- **全窗空格键灯箱（Spacebar Lightbox）**：macOS 与 Windows 双端均支持按 **空格键** 进入全窗沉浸灯箱，支持 `←` / `→` 丝滑翻图、双击/滚轮缩放、底部胶片条、渲染/源码切换、`Esc` / `Space` 关闭（macOS 同时保留一键呼出系统 Quick Look）。
- **原生 Windows 10/11 版（`windows/`）**：基于 .NET 10 + WebView2 打造纯白浅色 / 石墨深色双主题三栏工作台，提供 Inno Setup 多语言安装包与绿色便携版、纯原生 C++20 Win11 资源管理器右键扩展，以及零外部依赖的纯 C# ZIP/ZIP64 中央目录重建引擎。详见 [windows/README.md](windows/README.md)。

### 全格式支持、智能解压与乱码一键切换
- **内置官方 7-Zip 26.02 引擎**：支持浏览与解压 60+ 压缩与镜像格式——`ZIP`、`ZIPX`、`ZIP64`、`7z`、`RAR`、`RAR5`、`TAR`、`GZ`、`BZ2`、`XZ`、`ZST`、`LZ4`、`LZMA`、`BR`、`CAB`、`ARJ`、`LZH/LHA`、`CPIO`、`RPM`、`DEB`、`XAR`、`PKG`、`ISO`、`IMG`、`UDF`、`DMG`、`WIM/SWM/ESD`、`MSI`、`CHM`、`NSIS`、`VHD/VHDX`、`VMDK`、`VDI`、`QCOW2`、`CBZ/CBR/CB7/CBT`、`APK/IPA/JAR/EPUB` 及各类分卷压缩包。
- **打包与包内原地编辑**：支持创建 `.zip`、`.7z`、`.tar`、`.tar.gz`、`.tar.bz2`、`.tar.xz`，提供多档压缩级别（含适合图包/视频极速打包的**无损仅存储模式 `-mx=0`**）、AES-256 加密、7z 文件名加密（`-mhe=on`）、自定义分卷大小，默认自动排除 `.DS_Store` 和 `__MACOSX`；并支持在标准 `.zip` / `.7z` / `.tar` 中直接添加、重命名或删除条目。
- **智能解压（Smart Extract）与冲突策略**：自动判断顶层结构（单一根目录直接解到当前目录；多散落条目自动新建同名文件夹），先解压到私有暂存区做路径安全校验，再按偏好原子发布（支持 **保留两者 / 跳过 / 替换**）。
- **文件名编码一键切换**：工具栏随时切换 `自动 / UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR`，即时刷新消除跨平台压缩包中文/日文/韩文乱码。

### 访达（Finder）右键扩展
- 轻量沙盒 `ParcelZipFinderSync` 扩展，同时监听用户主目录与 `/Volumes` 外接硬盘。
- **两种菜单布局**（可在设置 `⌘,` 中随时切换）：
  - **方案 B（默认 · 最清爽）**：全部操作收进 1 行 `ParcelZip ▸` 子菜单。
  - **方案 A（高频平铺）**：常用操作直接平铺在一级菜单，其余收进 `更多 ParcelZip 操作 ▸`。
- **右键伪装预检 & 分卷合并**：右键非压缩包后缀文件或替身/软链时毫秒级预检，命中隐藏压缩包直接露出专属解压/浏览菜单；多选分卷时自动去重合并为首个主卷。

<p align="center">
  <img src="docs/images/finder-menus-zh.svg" width="100%" alt="访达右键菜单方案 B 与方案 A 对比" />
</p>

### 8 种主流语言 & 清爽无负担设计
- **8 种主流语言原生支持**：默认跟随 macOS 系统语言，也可在 **设置（`⌘,`）→ 常规与解压 → 界面语言** 中实时切换（主程序界面与访达右键菜单即时同步生效）：
  - **English** · **简体中文** · **繁體中文** · **日本語** · **한국어** · **Deutsch** · **Français** · **Español**
- **不内置密码本**：绝不持久化保存密码到磁盘或钥匙串，仅在当前窗口或单次批量任务的内存中临时使用。
- **真正多窗口**：支持同时并排打开多个压缩包窗口互不干扰。

---

## 系统要求

- **macOS 14.0（Sonoma）** 及以上
- **Apple Silicon（arm64）**
- **Xcode**（用于本地源码编译）

---

## 安装与构建

```bash
git clone https://github.com/ArtoriaShu/ParcelZip.git
cd ParcelZip
./macos/scripts/build-and-install.sh
```

执行 `./macos/scripts/build-and-install.sh` 后脚本会自动完成：
1. 校验内置官方 `7zz` 26.02 arm64 二进制的 SHA-256 哈希（若缺失则自动从官方下载验证）。
2. 若缺少图标则通过 `shared/tools/generate-icon.py` 自动生成 10 套 Retina 分辨率的 `macos/Resources/AppIcon.icns`。
3. 生成 `macos/ParcelZip.xcodeproj` 并编译 Release arm64 主程序与访达扩展。
4. 完成代码签名、原子安装至 `/Applications/ParcelZip.app`、清理构建目录的 LaunchServices 注册（确保聚焦搜索仅显示一份），并调用 `pluginkit` 自动启用访达右键扩展。

### 首次使用建议
打开 **ParcelZip → 设置（`⌘,`）**：
- **访达右键**：查看扩展实时启用状态，支持一键启用或直达系统设置；可随时切换方案 B / 方案 A。
- **常规与解压**：可一键将 `.zip / .7z / .rar / .tar / .gz / .bz2 / .xz` 设为 ParcelZip 默认打开方式，选择界面语言，并设置重名文件冲突策略。

---

## 常用快捷键与交互

| 操作 | 快捷键 / 手势 |
| --- | --- |
| 打开压缩包（当前窗口） | `⌘ O` |
| 在新窗口中打开压缩包 | `⇧ ⌘ O` |
| 新建压缩包 | `⌘ N` |
| 系统 Quick Look 快速查看 | `空格` |
| 切换文件 / 连续翻图 | `↑` / `↓` |
| 切换图片适应窗口 / `1:1` 原图 | 双击预览图片 |
| 返回上一级目录 / 上一层嵌套包 | `⌘ ↑` |
| 筛选文件名 | `⌘ F` |
| 隐藏 / 显示左侧目录树 | `⌥ ⌘ S` |
| 隐藏 / 显示右侧预览面板 | `⌥ ⌘ P` |
| 打开设置 | `⌘ ,` |
| 提取单个文件或文件夹 | 直接从列表拖出到访达 / 桌面 |
| 删除选中条目（可编辑压缩包） | `⌘ Delete` |

---

## 项目目录结构

```text
ParcelZip/
├── macos/                       # 原生 macOS 客户端（SwiftUI + AppKit）
│   ├── ParcelZip/               # 主程序（App/、Core/、ViewModels/、UI/）
│   ├── ParcelZipFinderSync/     # 沙盒访达右键同步扩展
│   ├── Shared/                  # 主程序与 FinderSync 共享模块
│   ├── Resources/               # AppIcon.icns、内置 7zz 引擎、8 套 .lproj 词库
│   ├── Tests/                   # 端到端 Swift 自动化验收脚本
│   └── scripts/                 # 引擎下载、工程生成、编译安装与 DMG 打包脚本
├── windows/                     # 原生 Windows 10/11 客户端（.NET 10 + WebView2 + C++20）
│   ├── ParcelZip.Core/          # 核心引擎、伪装识别修复、多格式预览解码器
│   ├── ParcelZip.App/           # 桌面宿主与 WebView2 三栏工作台
│   ├── ParcelZip.ShellExt/      # 原生 C++20 Win11 右键扩展（IExplorerCommand）
│   ├── ParcelZip.Tests/         # xUnit 自动化测试套件
│   └── scripts/                 # 资源生成、Inno Setup 安装包与发布脚本
├── shared/                      # 双端共享单一真源
│   ├── assets/AppIcon.svg       # 矢量主图标
│   └── tools/                   # 双端图标渲染与 8 国多语言词库生成器
└── docs/images/                 # 中英文 README 矢量配图
```

---

## 第三方组件说明

- **7-Zip (`7zz` 26.02)**（Igor Pavlov）：以独立命令行可执行文件形式内置。7-Zip 主体遵循 **GNU LGPL v2.1+**，其中的 unRAR 解压部分受 **unRAR 许可限制**（不得使用 unRAR 源码重建 RAR 压缩器）。详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) 与 [7-zip.org/license.txt](https://www.7-zip.org/license.txt)。

## 开源协议

ParcelZip 基于 **GNU General Public License v3.0（GPL-3.0）** 开源，完整条款见 [LICENSE](LICENSE)。

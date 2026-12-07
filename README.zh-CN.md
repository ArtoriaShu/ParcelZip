<p align="center">
  <img src="Resources/AppIcon.svg" width="112" height="112" alt="ParcelZip 图标" />
</p>

<h1 align="center">ParcelZip</h1>

<p align="center">
  <strong>一款免费、极速的原生 macOS 压缩与解压软件（Swift + SwiftUI + 7-Zip）。</strong><br/>
  对标 Bandizip 的顺滑操作体验，同时原生解决「视频种 / 图种」伪装压缩包与多层套娃包痛点。
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/架构-Apple%20Silicon%20(arm64)-1D1D1F?style=flat-square" alt="Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
  <img src="https://img.shields.io/badge/内核-7--Zip%2026.02-2563EB?style=flat-square" alt="7-Zip 26.02" />
  <img src="https://img.shields.io/badge/多语言-8%20种主流语言-7C3AED?style=flat-square" alt="8 种语言" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/协议-GPL--3.0-16A34A?style=flat-square" alt="GPL-3.0 License" /></a>
</p>

<p align="center">
  <img src="docs/images/workspace-showcase-zh.svg" width="100%" alt="ParcelZip 原生三栏主界面展示" />
</p>

---

## 简介

ParcelZip 是一款专为 Apple Silicon 打造的免费原生 macOS 压缩管理工具。它拥有清爽的三栏原生界面与访达右键集成，核心亮点是**免改后缀自动识别「视频种 / 图种」伪装压缩包**（如前置 MP4/JPG/PNG/GIF 数据的 ZIP / ZIP64 / 7z / RAR），无需手动改后缀即可直接浏览、包内极速看图、一键穿透解压或剥离伪装头修复。

## 核心功能

### 全格式浏览、解压与编辑
- 内置官方开源 **7-Zip 26.02 (`7zz` arm64)** 引擎。
- 支持浏览与解压 `ZIP`、`ZIP64`、`7z`、`RAR`、`RAR5`、`TAR`、`GZ`、`BZ2`、`XZ`、`ISO`、`DMG` 及各类分卷压缩包。
- 支持创建 `.zip`、`.7z`、`.tar`、`.tar.gz`、`.tar.xz`：提供多档压缩级别（含适合图包/视频极速打包的**无损仅存储模式 `-mx=0`**）、AES-256 加密、7z 文件名加密（`-mhe=on`）、自定义分卷大小，默认自动排除 `.DS_Store` 和 `__MACOSX`。
- 支持在标准 `.zip` / `.7z` / `.tar` 压缩包内直接**添加文件、重命名条目、删除条目**。

### 免改后缀识别「视频种 / 图种」与多层套娃穿透
- **毫秒级伪装探测**：无论是 `.zip`，还是未改后缀的 `.mp4` / `.jpg` / `.png` / `.gif` / `.webp` / `.bin` 或无后缀文件，通过尾字节 EOCD 定位（`< 0.5 ms`，无视前置视频体积）与嵌入签名扫描，自动识别隐藏压缩包并直接打开。
- **多层嵌套穿透浏览**：支持 `.7z → 伪装 .mp4 → 加密 ZIP64` 等多层套娃穿透浏览，顶部一体化胶囊面包屑清晰展示当前层级与目录，自动执行磁盘空间预检并在返回上层或关闭窗口时回收临时缓存。
- **一键穿透解压到底**：自动识别单分支套娃，一路剥开中间层直接将最里层的真实内容解压到原文件所在目录，自动销毁全部中间临时文件。

<p align="center">
  <img src="docs/images/polyglot-repair-zh.svg" width="100%" alt="视频种与图种伪装压缩包免改后缀探测与流式剥离修复原理" />
</p>

<p align="center">
  <img src="docs/images/nested-unpack-zh.svg" width="100%" alt="多层嵌套压缩包穿透浏览与一键解压到底流程" />
</p>

### 包内极速看图与原生预览
- **右侧可开关预览面板**：按需流式单文件提取（5 GB+ 加密大包内提取单张图片约 10 ms），支持后台 `ImageIO` 下采样解码、预加载相邻图片、双击图片切换 **适应窗口 / 1:1 原图**、文本/代码预览（UTF-8 & GBK 自动回退）、原生 AppKit `AVPlayerView` 视频/音频播放与 `PDFKit` 浏览。
- **系统原生 Quick Look**：选中包内任意文件按 **空格键** 立即呼出 Quick Look（显示原始文件名，超大文件自动防误触保护）。
- **丝滑自由分栏**：两条分栏线均可自由拖动占比，支持工具栏一键隐藏/展开侧边栏（`⌥⌘S`）与预览面板（`⌥⌘P`），以及预设占比切换（标准 40% / 半屏 55% / 沉浸大图 72% / 专注看图）。
- **原生拖拽提取**：在文件列表中选中任意文件或子目录，直接拖到访达或桌面即可只提取选中项。

### 智能解压、乱码切换与双模式修复
- **智能解压（Smart Extract）**：自动判断压缩包顶层结构（单一根目录直接解到当前目录；多散落条目自动新建同名文件夹），默认跳过 `__MACOSX` 与 `.DS_Store`。
- **安全暂存与重名冲突策略**：先解压到私有暂存目录并校验路径安全，再按你的偏好原子发布（支持 **保留两者 / 跳过 / 替换**）。
- **文件名编码一键切换**：工具栏随时切换 `自动 / UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR`，即时刷新消除跨平台乱码。
- **两类压缩包修复**：
  1. **剥离伪装头 / 修复结构偏移**：流式剥离前置 MP4/图片数据与尾部冗余字节、校正 ZIP/ZIP64 中央目录偏移（含 `/usr/bin/zip -FF` 重建兜底），修复后支持一键 CRC 完整性校验与复制报告。
  2. **残缺 / 损坏包抢救提取**：针对下载不完整或局部 CRC 损坏的压缩包，跳过坏块尽量抢救完好文件并列出损坏条目报告。

### 访达（Finder）右键扩展
- 轻量沙盒 `ParcelZipFinderSync` 扩展，同时监听用户主目录与 `/Volumes` 外接硬盘。
- **两种菜单模式**（可在设置 `⌘,` 中随时切换）：
  - **方案 B（默认 · 最清爽）**：全部操作收进 1 行 `ParcelZip ▸` 子菜单。
  - **方案 A（高频平铺）**：常用操作直接平铺在一级菜单，其余收进 `更多 ParcelZip 操作 ▸`。
- **右键伪装预检 & 分卷合并**：右键非压缩包后缀的文件或替身/软链时毫秒级预检，命中隐藏压缩包直接露出专属解压/浏览菜单；多选分卷时自动去重合并为首个主卷。

<p align="center">
  <img src="docs/images/finder-menus-zh.svg" width="100%" alt="访达右键菜单方案 B 与方案 A 对比" />
</p>

### 8 种主流语言原生支持
- 默认跟随 macOS 系统语言，也可在 **设置（`⌘,`）→ 常规与解压 → 界面语言** 中实时切换（主程序界面与访达右键菜单即时同步生效）：
  - **English** · **简体中文** · **繁體中文** · **日本語** · **한국어** · **Deutsch** · **Français** · **Español**

### 清爽无负担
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
./scripts/build-and-install.sh
```

执行 `./scripts/build-and-install.sh` 后脚本会自动完成：
1. 校验内置官方 `7zz` 26.02 arm64 二进制的 SHA-256 哈希（若缺失则自动从官方下载验证）。
2. 若缺少图标则从矢量定义自动生成 10 套 Retina 分辨率的 `Resources/AppIcon.icns`。
3. 生成 `ParcelZip.xcodeproj` 并编译 Release arm64 主程序与访达扩展。
4. 完成代码签名、原子安装至 `/Applications/ParcelZip.app`、清理构建目录的 LaunchServices 注册（确保聚焦搜索仅显示一份），并调用 `pluginkit` 自动启用访达右键扩展。

### 首次使用建议
打开 **ParcelZip → 设置（`⌘,`）**：
- **访达右键**：查看扩展实时启用状态，支持一键启用或直达系统设置；可随时切换方案 B / 方案 A。
- **常规与解压**：可一键将 `.zip / .7z / .rar / .tar / .gz / .bz2 / .xz` 设为 ParcelZip 默认打开方式，并设置重名文件冲突策略。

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
├── Shared/                  # 主程序与 FinderSync 共享模块（伪装探测、IPC 通信、常量）
├── ParcelZip/
│   ├── App/                 # 应用入口、多窗口 AppCoordinator、AppDelegate、AppSettings
│   ├── Core/                # 7zz 引擎、SmartExtract、ArchiveRepair、NestedWorkspaceManager、PreviewCache
│   ├── ViewModels/          # ArchiveDocumentViewModel
│   └── UI/                  # 原生 SwiftUI + AppKit 视图（NSTableView、QuickLook、分栏、预览、弹窗）
├── ParcelZipFinderSync/     # 沙盒访达右键同步扩展
├── Resources/               # AppIcon.svg、AppIcon.icns、内置 7zz 引擎
├── Tests/                   # 端到端 Swift 自动化验收脚本
└── scripts/                 # 引擎校验下载、图标生成、工程生成与一键编译安装脚本
```

---

## 第三方组件说明

- **7-Zip (`7zz` 26.02)**（Igor Pavlov）：以独立命令行可执行文件形式内置。7-Zip 主体遵循 **GNU LGPL v2.1+**，其中的 unRAR 解压部分受 **unRAR 许可限制**（不得使用 unRAR 源码重建 RAR 压缩器）。详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) 与 [7-zip.org/license.txt](https://www.7-zip.org/license.txt)。

## 开源协议

ParcelZip 基于 **GNU General Public License v3.0（GPL-3.0）** 开源，完整条款见 [LICENSE](LICENSE)。

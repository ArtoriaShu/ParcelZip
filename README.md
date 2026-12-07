# ParcelZip

**ParcelZip** 是一款免费、原生、专为 Apple Silicon（arm64）打造的 macOS 压缩与解压软件——对标 Windows Bandizip 的顺滑交互，同时原生解决 Mac 处理「视频种 / 图种」伪装压缩包的核心痛点。

## 核心特性

- **原生 Swift + SwiftUI + AppKit**：跟随系统深浅色模式、毛玻璃侧边栏目录树、高性能 `NSTableView` 文件列表与原生拖拽提取（`NSFilePromiseProvider`）。
- **免改后缀自动识别视频种 / 图种**：无论是 `.zip`，还是未改后缀的 `.mp4 / .jpg / .png / .gif / .webp / .bin`，毫秒级定位前置伪装偏移与隐藏压缩包（支持 ZIP / ZIP64 / 7z / RAR），无需重命名即可直接浏览、看图、解压或一键剥离伪装头修复。
- **内置官方 7-Zip 26.02 (`7zz` arm64)**：全格式支持 `ZIP / ZIP64 / 7z / RAR / RAR5 / TAR / GZ / BZ2 / XZ / ISO / DMG` 与分卷压缩。
- **包内极速预览与看图**：
  - 选中文件按 **空格** 触发系统原生 **Quick Look**；
  - 右侧可开关内置预览面板，按方向键 `↑ / ↓` 直接在 5 GB+ 大包内秒速翻图（显示分辨率与原图尺寸）、浏览代码文本、播放视频与查看 PDF。
- **访达右键扩展 (`ParcelZipFinderSync`)**：
  - 默认 **方案 B**（收进 1 行清爽子菜单 `ParcelZip ▸`），可在设置页随时切换为 **方案 A**（平铺高频操作 + 更多子菜单）；
  - 对非压缩包后缀的文件执行 `< 0.5 ms` 尾字节预检，命中隐藏压缩包时直接展示「智能解压（隐藏压缩包）」与「浏览隐藏内容」。
- **智能解压与乱码一键切换**：自动判断单一根目录 vs 多散落条目，默认跳过 `__MACOSX` 和 `.DS_Store`；工具栏一键切换 `自动 / UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR`。
- **完整压缩包创建、编辑与两类修复**：
  - 支持 `.zip / .7z / .tar(.gz/.xz)`、无损仅存储模式（`-mx=0`）、AES-256 加密、分卷打包，以及在包内直接添加/删除/重命名；
  - 支持 **伪装头剥离 + ZIP 结构修复** 与 **残缺/CRC 损坏包抢救提取**。
- **清爽无密码本**：仅保留会话级内存密码输入（批量任务可选本次会话复用，不持久化保存）。

## 构建与安装

```bash
./scripts/build-and-install.sh
```

脚本会自动校验内置 `7zz` 26.00 arm64 引擎、生成立体包裹 `AppIcon.icns`、生成 `ParcelZip.xcodeproj`、使用 `xcodebuild` 编译签名，并安装到 `/Applications/ParcelZip.app` 同时注册与启用访达右键扩展。

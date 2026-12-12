# ParcelZip 双平台验收

[逐项清单](acceptance.tsv) 是制表符分隔的 UTF-8 文件。每个编号分别在 macOS 和 Windows 判定一次。当前每端 222 项，合计 444 项。单元测试数量另行记录，不能叠加到验收通过数。

| 编号 | 测试范围 | 每端项数 |
| --- | --- | ---: |
| I、O、N | 安装、启动、引导、文件选择、窗口、导航与搜索 | 32 |
| V、P | 媒体、文档、预览切换、密码、嵌套和大偏移包 | 50 |
| E、R、C | 解压、冲突、校验、抢救、创建与编辑 | 29 |
| S、U | 设置、系统集成、异常、语言与主题布局 | 36 |
| L | 每种语言的键、格式参数、非空值和平台专属译文 | 8 |
| K、X | 本机创建和读取、另一平台创建后本机读取 | 48 |
| B | 1 万和 10 万项的 ZIP 与目录负载 | 4 |
| G | 智能视图、网格、画廊、范围选择、搜索、任务和更新 | 15 |

## 开始前

- 记录构建提交及未提交差异、应用版本、系统、架构、缩放与显示器数量。使用本轮构建、临时配置和合成数据。旧截图只能帮助定位步骤。
- 全新安装、升级、卸载及更改文件关联需要隔离的系统账户或可恢复的测试虚拟机。记录初始设置、安装路径、文件哈希和注册状态，测试后对照。桌面探针采用独立应用身份时标明差异。
- 每次重试使用干净输出目录。混合 DPI 需要真实的不同缩放显示器。低磁盘空间使用限容测试卷，禁止耗尽主机磁盘。不要在记录中写入用户密码或私人样本内容。

## 自动执行

从仓库根目录运行默认套件。macOS 用 `./macos/scripts/run-tests.sh`。Windows 先运行 `dotnet build windows/ParcelZip.sln -c Release -p:Platform=x64`，再运行 `pwsh -File windows/scripts/run-tests.ps1 -Configuration Release`。仅有 Windows PowerShell 时可用 `powershell`。两端都要检查退出码和单项结果，缺少依赖时记录原因。

K 与 X 调用产品的 Swift 和 .NET 引擎。输入树包含中日韩文字、组合字符、空目录、空文件和二进制数据。比较时只统一 Unicode NFC，保留大小写和目录层次。检查全部输出 SHA-256、分卷、加密元数据、注释和 SFX 模块，SFX 只读取归档内容。CI 将各平台的样本作为保留一天的临时产物，分别交给另一平台读取。

手动复跑时先运行默认套件以准备 7-Zip。两端各执行以下命令，Windows 可用 `py -3` 代替 `python3`。将本机输出目录完整复制到另一端的 `build/peer`，保留其中的 `sha256.json`。

```sh
python3 shared/acceptance/roundtrip.py --export build/local
python3 shared/acceptance/roundtrip.py --verify build/peer
```

L 在 macOS 上运行 `python3 shared/acceptance/catalogs.py`，按平台核对八套目录。键完整不能证明翻译自然或界面放得下，仍须执行 U 组。

B 参考[性能测试说明](BENCHMARKS.md)，macOS 用 `./macos/scripts/run-perf-benchmark.sh --scales 10000,100000 --json-out mac-perf.json`，Windows 用 `py -3 shared/tools/run-perf-benchmark.py --scales 10000,100000 --json-out win-perf.json`。记录原始计时和环境。Windows 计时覆盖捆绑的 7-Zip，macOS 另有应用核心计时。

## 桌面操作与复验

1. 准备至少两份同名不同路径的加密嵌套包、异密码包、带 512 MiB 前缀的伪装包、损坏 CRC 与截尾包、多格式媒体和长文件名。用独立工具生成源文件哈希。
2. 按清单执行，并额外连续完成以下流程。解压后不重新选择，观察已锁的预览能否自行刷新。再返回、重入、换同名包。创建后添加、搜索、改名、提取、删除、写注释、重开并校验。播放视频时收放预览，切换字体、切换图片再还原窗口。
3. 每个界面问题保存前后截图或录屏，附复现步骤。动画与播放用逐帧数据或时间变化判断。文件操作核对内容和目录，取消后检查残留。对不可见后端状态可附文档模型日志。
4. 修复后用新构建独立复验，保留首轮失败记录。重跑默认套件与双向交换。未执行、环境受限、只验证了部分步骤都不能记为通过。

### 列表、预览与磁盘提示复测

- N05 在 Windows 详情列表打开有 100 项的样本，拖动预览分隔栏、缩小窗口、筛选至一行再清空筛选，最后关掉预览栏。在每个状态对照可见列标题和第一行对应单元格的左边界，误差应小于 1 个 CSS 像素。检查滚动条出现和消失两种情况。
- V26 在开启动画的桌面静音播放视频，用工具栏按钮和快捷键分别在收起动画结束前反向展开。确认播放时间连续增加，Windows 上音视频节点保持不变。完全收起后确认暂停。保持预览隐藏并改选其他媒体，再展开时应加载新条目。换一个含同名文件的压缩包重复一次。
- S17 在隔离测试卷验证两个边界。文件本身超过可用空间时不写入半成品。文件能放下但加上 100 MB 预留空间就放不下时，提示应分开列出文件所需空间、预留空间和可用空间。另用可用空间大于预留空间的只读卷验证 S16，避免先触发容量检查。

### 同名图片拖出与跨卷复测

- E11 在不同目录中放入内容不同的 `photo.png`、`photo.png`、`PHOTO.png` 和已有编号的文件。在全部图片视图中同时拖出，核对文件数和全部内容哈希，再单独拖出先前被改名的文件，确认仍使用原名。另用明文与加密文件混合的包，连续两次输入错误密码再重试，确认没有前次失败残留。
- 将测试归档标记为下载文件。分别向同卷和另一可写测试卷拖出，逐项比对原始 `com.apple.quarantine` 或 `Zone.Identifier` 的完整值，包含时间和来源字段。测试使用合成值。
- E07、S16、S17 在容量充足的独立测试卷中打开含 4097 MiB 文件的 ZIP64，先提取尾部小文件，再整包提取，中途取消后检查已有文件及原件哈希。重试成功后核对完整内容。另在只读和限容测试卷复验拒写。macOS 需检查 APFS 镜像上重要用途容量为零、普通可用容量为正的情况。
- S18 在临时卷上打开归档，等待列表加载完成，再卸载该卷并选中尚未预览的文件。确认报错后重新挂载、重新打开归档并核对预览字节。只对本轮新建的虚拟磁盘执行此操作。

### 大文本切换复测

V30 使用大量短行，让固定字节数的预览包含足够多的行。将下列脚本保存为临时 Python 文件并在空目录运行。两端使用同一份归档。

```python
from zipfile import ZipFile, ZIP_DEFLATED

with ZipFile("large-text.zip", "x", compression=ZIP_DEFLATED) as archive:
    archive.writestr("large.txt", b"alpha\nbeta\n" * 3_000_000)
    archive.writestr("tiny.txt", b"TINY VERIFIED")
```

选中 `large.txt` 约 100 毫秒后切到 `tiny.txt`。等一秒再检查选择和正文仍为小文件。然后让大文件预览完整显示，核对开头、行号和末尾的截断提示，再切回小文件并关闭窗口。记录操作耗时及进程是否正常退出。Windows 预览超过 4096 行时按块渲染，长行需要横向滚动。

## 汇总证据

在一次运行的目录下创建 `mac/`、`win/` 和 `engine/`。将两端 K 的成功运行日志分别保存为 `engine/mac-local.log` 和 `engine/win-local.log`，X 为 `mac-cross.log` 和 `win-cross.log`，L 为 `catalog.log`，B 为 `mac-perf.json` 和 `win-perf.json`。仅在命令完成后使用日志。

每个平台的其余项目写入 `mac/results.tsv` 或 `win/results.tsv`。表头按顺序为 `id`、`status`、`actual`、`evidence`，字段间为制表符。证据填写相对该平台目录的文件路径，多份以英文分号分隔。状态可选 PASS、FAIL、PARTIAL、BLOCKED、PENDING。复验时只将有新证据的行写入同目录的 `retest.tsv`。汇总工具保留原始结果，并在最终表中使用复验结果。

```sh
python3 -B shared/acceptance/report.py build/review/本轮目录
```

输出为 `acceptance-results.tsv`。有未通过项时退出码为 1。重复编号、失效的证据链接和无证据的通过记录需先更正。

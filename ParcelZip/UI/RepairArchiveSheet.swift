import AppKit
import SwiftUI

public struct RepairArchiveSheet: View {
    public let sourceURL: URL
    public let displayName: String
    public let defaultOutputDirectory: URL
    public let detection: PolyglotDetectionResult?
    public let initialPassword: String?
    public let onClose: () -> Void
    public let onOpenRepaired: (URL) -> Void

    @State private var selectedMode: RepairMode = .stripDisguiseAndFixStructure
    @State private var outputURL: URL
    @State private var password: String = ""
    @State private var isRunning: Bool = false
    @State private var progress: ArchiveTaskProgress?
    @State private var taskHandle: ArchiveTaskHandle?
    @State private var report: RepairReport?
    @State private var errorMessage: String?

    // Post-repair integrity verification
    @State private var isVerifyingRepaired: Bool = false
    @State private var verifiedIntegrityReport: IntegrityTestReport?
    @State private var verifyErrorMessage: String?
    @State private var copiedReport: Bool = false

    public init(
        sourceURL: URL,
        displayName: String? = nil,
        defaultOutputDirectory: URL? = nil,
        detection: PolyglotDetectionResult?,
        initialPassword: String? = nil,
        onClose: @escaping () -> Void,
        onOpenRepaired: @escaping (URL) -> Void
    ) {
        self.sourceURL = sourceURL
        let resolvedName = displayName ?? sourceURL.lastPathComponent
        self.displayName = resolvedName
        let outParent = defaultOutputDirectory ?? sourceURL.deletingLastPathComponent()
        self.defaultOutputDirectory = outParent
        self.detection = detection
        self.initialPassword = initialPassword
        self.onClose = onClose
        self.onOpenRepaired = onOpenRepaired

        let stem = SmartExtractService.shared.cleanArchiveStem(for: URL(fileURLWithPath: resolvedName))
        let ext = detection?.archiveType.sevenZipTypeFlag ?? "zip"
        let defaultRepaired = outParent.appendingPathComponent("\(stem)_已修复.\(ext)")
        _outputURL = State(initialValue: defaultRepaired)
        _password = State(initialValue: initialPassword ?? "")
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("压缩包修复与伪装剥离")
                        .font(.system(size: 16, weight: .bold))
                    Text(displayName)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Detection summary card
                    if let det = detection {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: det.isDisguised ? "sparkles" : "checkmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(det.isDisguised ? .orange : .green)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(det.isDisguised ? "检测到伪装 / 偏移结构" : "标准压缩包结构")
                                    .font(.system(size: 13, weight: .semibold))
                                HStack(spacing: 10) {
                                    Text("格式：\(det.archiveType.displayName)\(det.isZip64 ? " (ZIP64)" : "")")
                                    if det.payloadOffset > 0 {
                                        Text("前置偏移：\(det.formattedOffset)")
                                    }
                                    if let container = det.disguiseContainer {
                                        Text("伪装外壳：\(container)")
                                    }
                                    if det.trailingGarbageBytes > 0 {
                                        Text("尾部冗余：\(formatByteCount(det.trailingGarbageBytes))")
                                    }
                                }
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(
                            (det.isDisguised ? Color.orange : Color.green).opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                    }

                    // Mode picker cards
                    VStack(alignment: .leading, spacing: 8) {
                        Text("选择修复模式")
                            .font(.system(size: 12.5, weight: .semibold))

                        ForEach(RepairMode.allCases) { mode in
                            Button {
                                selectedMode = mode
                                updateDefaultOutputForMode(mode)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: selectedMode == mode ? "largecircle.fill.circle" : "circle")
                                        .font(.system(size: 15))
                                        .foregroundStyle(selectedMode == mode ? Color.accentColor : .secondary)
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(mode.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text(mode.subtitle)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer()
                                }
                                .padding(12)
                                .background(
                                    selectedMode == mode
                                        ? Color.accentColor.opacity(0.10)
                                        : Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(selectedMode == mode ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Output destination
                    VStack(alignment: .leading, spacing: 6) {
                        Text(selectedMode == .stripDisguiseAndFixStructure ? "另存为标准压缩包" : "抢救提取目标文件夹")
                            .font(.system(size: 12.5, weight: .semibold))
                        HStack(spacing: 8) {
                            Text(outputURL.path)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                            Button("更改…") {
                                pickOutputPath()
                            }
                            .controlSize(.small)
                        }
                        Text("不会修改或破坏原始文件。")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    // Optional password (for salvage or post-repair CRC verification)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("解压密码（如压缩包已加密，用于抢救或修复后 CRC 校验）")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        SecureField("无密码请留空", text: $password)
                            .textFieldStyle(.roundedBorder)
                    }

                    // Live progress
                    if isRunning || isVerifyingRepaired, let prog = progress {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(prog.currentItem.isEmpty ? prog.title : prog.currentItem)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                if prog.fractionCompleted >= 0 {
                                    Text("\(Int((prog.fractionCompleted * 100).rounded()))%")
                                        .font(.system(size: 11.5).monospacedDigit())
                                }
                            }
                            if prog.fractionCompleted >= 0 {
                                ProgressView(value: prog.fractionCompleted)
                            } else {
                                ProgressView()
                            }
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }

                    // Error banner
                    if let err = errorMessage {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }

                    // Completion Report
                    if let rep = report {
                        repairReportView(rep)
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                if let rep = report, rep.succeeded {
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([rep.outputURL])
                    }
                    Button(copiedReport ? "已复制报告" : "复制报告") {
                        copyReportToPasteboard(rep)
                    }
                    if rep.mode == .stripDisguiseAndFixStructure {
                        Button("校验完整性") {
                            verifyRepairedArchive(rep.outputURL)
                        }
                        .disabled(isVerifyingRepaired)
                        Button("打开修复包") {
                            onOpenRepaired(rep.outputURL)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                Spacer()
                Button((isRunning || isVerifyingRepaired) ? "停止" : "关闭") {
                    if isRunning || isVerifyingRepaired {
                        taskHandle?.cancel()
                    } else {
                        onClose()
                    }
                }
                .keyboardShortcut(.cancelAction)

                if report == nil {
                    Button("开始修复") {
                        startRepair()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(isRunning)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 580, height: 600)
    }

    private func repairReportView(_ rep: RepairReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: rep.succeeded ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(rep.succeeded ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(rep.mode == .stripDisguiseAndFixStructure
                         ? (rep.succeeded ? "结构剥离与修复完成（可正常打开目录）" : "结构修复未完成")
                         : (rep.succeeded ? "已尽力抢救出完好文件" : "未能抢救出完好文件"))
                        .font(.system(size: 13.5, weight: .bold))
                    Text(rep.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                if rep.strippedPrefixBytes > 0 {
                    GridRow {
                        Text("已剥离前置伪装").foregroundStyle(.secondary)
                        Text(formatByteCount(rep.strippedPrefixBytes)).monospacedDigit()
                    }
                }
                if rep.strippedTrailingBytes > 0 {
                    GridRow {
                        Text("已剥离尾部冗余").foregroundStyle(.secondary)
                        Text(formatByteCount(rep.strippedTrailingBytes)).monospacedDigit()
                    }
                }
                if rep.adjustedOffsets {
                    GridRow {
                        Text("中央目录偏移").foregroundStyle(.secondary)
                        Text("已自动重新校正").foregroundStyle(.green)
                    }
                }
                if rep.mode == .salvageDamagedArchive {
                    GridRow {
                        Text("成功抢救文件").foregroundStyle(.secondary)
                        Text("\(rep.salvagedFileCount) 个").monospacedDigit()
                    }
                    GridRow {
                        Text("损坏/跳过条目").foregroundStyle(.secondary)
                        Text("\(rep.damagedEntries.count) 个").monospacedDigit()
                    }
                }
            }
            .font(.system(size: 11.5))

            if let ver = verifiedIntegrityReport {
                HStack(spacing: 8) {
                    Image(systemName: ver.passed ? "checkmark.shield.fill" : "xmark.shield.fill")
                        .foregroundStyle(ver.passed ? .green : .red)
                    Text(ver.passed
                         ? "全量 CRC 完整性校验通过：共 \(ver.testedFilesCount) 个文件（\(formatByteCount(ver.totalUncompressedBytes))），耗时 \(String(format: "%.2f", ver.durationSeconds)) 秒"
                         : "完整性校验发现 \(ver.errors.count) 处错误：\(ver.errors.first ?? "")")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((ver.passed ? Color.green : Color.red).opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            } else if let vErr = verifyErrorMessage {
                Text("校验提示：\(vErr)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            if !rep.damagedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("损坏条目报告")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.orange)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(rep.damagedEntries) { item in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(item.path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Text(item.reason)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 120)
                    .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(12)
        .background(Color.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func updateDefaultOutputForMode(_ mode: RepairMode) {
        let stem = SmartExtractService.shared.cleanArchiveStem(for: URL(fileURLWithPath: displayName))
        switch mode {
        case .stripDisguiseAndFixStructure:
            let ext = detection?.archiveType.sevenZipTypeFlag ?? "zip"
            outputURL = defaultOutputDirectory.appendingPathComponent("\(stem)_已修复.\(ext)")
        case .salvageDamagedArchive:
            outputURL = defaultOutputDirectory.appendingPathComponent("\(stem)_抢救恢复", isDirectory: true)
        }
    }

    private func pickOutputPath() {
        switch selectedMode {
        case .stripDisguiseAndFixStructure:
            let panel = NSSavePanel()
            panel.directoryURL = outputURL.deletingLastPathComponent()
            panel.nameFieldStringValue = outputURL.lastPathComponent
            if panel.runModal() == .OK, let url = panel.url {
                outputURL = url
            }
        case .salvageDamagedArchive:
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.directoryURL = outputURL.deletingLastPathComponent()
            if panel.runModal() == .OK, let url = panel.url {
                outputURL = url
            }
        }
    }

    private func startRepair() {
        errorMessage = nil
        report = nil
        verifiedIntegrityReport = nil
        verifyErrorMessage = nil
        copiedReport = false
        isRunning = true
        let handle = ArchiveTaskHandle()
        taskHandle = handle
        progress = ArchiveTaskProgress(title: "正在执行修复…", fractionCompleted: -1)

        Task {
            do {
                let result: RepairReport
                switch selectedMode {
                case .stripDisguiseAndFixStructure:
                    result = try await ArchiveRepairService.shared.stripDisguiseAndRepair(
                        sourceURL: sourceURL,
                        destinationURL: outputURL,
                        taskHandle: handle,
                        onProgress: { prog in
                            Task { @MainActor in self.progress = prog }
                        }
                    )
                case .salvageDamagedArchive:
                    result = try await ArchiveRepairService.shared.salvageDamagedArchive(
                        sourceURL: sourceURL,
                        destinationDirectory: outputURL,
                        password: password.isEmpty ? nil : password,
                        taskHandle: handle,
                        onProgress: { prog in
                            Task { @MainActor in self.progress = prog }
                        }
                    )
                }
                isRunning = false
                taskHandle = nil
                progress = nil
                report = result
            } catch ArchiveEngineError.cancelled {
                isRunning = false
                taskHandle = nil
                progress = nil
                errorMessage = "已取消修复操作"
            } catch {
                isRunning = false
                taskHandle = nil
                progress = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func verifyRepairedArchive(_ url: URL) {
        verifyErrorMessage = nil
        verifiedIntegrityReport = nil
        isVerifyingRepaired = true
        let handle = ArchiveTaskHandle()
        taskHandle = handle
        progress = ArchiveTaskProgress(title: "正在校验修复包完整性…", fractionCompleted: -1)

        Task {
            do {
                let rep = try await SevenZipEngine.shared.testIntegrity(
                    at: url,
                    password: password.isEmpty ? nil : password,
                    taskHandle: handle,
                    onProgress: { prog in
                        Task { @MainActor in self.progress = prog }
                    }
                )
                isVerifyingRepaired = false
                taskHandle = nil
                progress = nil
                verifiedIntegrityReport = rep
            } catch ArchiveEngineError.cancelled {
                isVerifyingRepaired = false
                taskHandle = nil
                progress = nil
                verifyErrorMessage = "已取消校验"
            } catch {
                isVerifyingRepaired = false
                taskHandle = nil
                progress = nil
                verifyErrorMessage = error.localizedDescription
            }
        }
    }

    private func copyReportToPasteboard(_ rep: RepairReport) {
        var lines = [
            "ParcelZip 修复报告",
            "源文件：\(displayName)",
            "输出路径：\(rep.outputURL.path)",
            "模式：\(rep.mode.title)",
            "摘要：\(rep.summary)"
        ]
        if rep.strippedPrefixBytes > 0 { lines.append("已剥离前缀：\(rep.strippedPrefixBytes) 字节") }
        if rep.strippedTrailingBytes > 0 { lines.append("已剥离尾部：\(rep.strippedTrailingBytes) 字节") }
        if let ver = verifiedIntegrityReport {
            lines.append("完整性校验：\(ver.passed ? "通过" : "失败")（\(ver.testedFilesCount) 个文件）")
        }
        if !rep.damagedEntries.isEmpty {
            lines.append("损坏条目（\(rep.damagedEntries.count)）：")
            for item in rep.damagedEntries {
                lines.append("  - \(item.path): \(item.reason)")
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copiedReport = true
    }
}

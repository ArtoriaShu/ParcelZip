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

    private enum ScrollTarget {
        case repairReport
    }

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
        let ext = detection?.archiveType.fileExtension ?? "zip"
        let defaultRepaired = outParent.appendingPathComponent("\(stem)_\(L10n.s("已修复")).\(ext)")
        _outputURL = State(initialValue: defaultRepaired)
        _password = State(initialValue: initialPassword ?? "")
    }

    public var body: some View {
        ScrollViewReader { proxy in
            repairSheet
                .onChange(of: report?.succeeded) { _, succeeded in
                    guard succeeded == true else { return }
                    withAnimation(PZMotion.smooth) {
                        proxy.scrollTo(ScrollTarget.repairReport, anchor: .top)
                    }
                }
        }
    }

    private var repairSheet: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("压缩包修复与伪装剥离"))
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
                                Text(det.isDisguised ? L10n.s("检测到伪装 / 偏移结构") : L10n.s("标准压缩包结构"))
                                    .font(.system(size: 13, weight: .semibold))
                                let details = [
                                    L10n.f("格式：%@", det.archiveType.displayName + (det.isZip64 ? " (ZIP64)" : "")),
                                    det.payloadOffset > 0 ? L10n.f("前置偏移：%@", det.formattedOffset) : nil,
                                    det.disguiseContainer.map { L10n.f("伪装外壳：%@", $0) },
                                    det.trailingGarbageBytes > 0 ? L10n.f("尾部冗余：%@", formatByteCount(det.trailingGarbageBytes)) : nil
                                ].compactMap { $0 }.joined(separator: "  ·  ")
                                Text(details)
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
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
                        Text(L10n.s("选择修复模式"))
                            .font(.system(size: 12.5, weight: .semibold))

                        ForEach(RepairMode.allCases) { mode in
                            Button {
                                selectedMode = mode
                                report = nil
                                errorMessage = nil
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
                            .disabled(isRunning || isVerifyingRepaired)
                        }
                    }

                    // Output destination
                    VStack(alignment: .leading, spacing: 6) {
                        Text(selectedMode == .stripDisguiseAndFixStructure ? L10n.s("另存为标准压缩包") : L10n.s("抢救提取目标文件夹"))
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
                            Button(L10n.s("更改…")) {
                                pickOutputPath()
                            }
                            .controlSize(.small)
                            .disabled(isRunning || isVerifyingRepaired)
                        }
                        Text(L10n.s("不会修改或破坏原始文件。"))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    // Optional password (for salvage or post-repair CRC verification)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.s("解压密码（如压缩包已加密，用于抢救或修复后 CRC 校验）"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        SecureField(L10n.s("无密码请留空"), text: $password)
                            .textFieldStyle(.roundedBorder)
                            .disabled(isRunning || isVerifyingRepaired)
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
                                    Text("\(Int((min(max(prog.fractionCompleted, 0), 1) * 100).rounded()))%")
                                        .font(.system(size: 11.5).monospacedDigit())
                                }
                            }
                            if prog.fractionCompleted >= 0 {
                                ProgressView(value: min(max(prog.fractionCompleted, 0), 1))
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
                            .id(ScrollTarget.repairReport)
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button {
                    if isRunning || isVerifyingRepaired {
                        taskHandle?.cancel()
                    } else {
                        onClose()
                    }
                } label: {
                    PZStableLabel((isRunning || isVerifyingRepaired) ? L10n.s("停止") : L10n.s("关闭"),
                                  variants: [L10n.s("停止"), L10n.s("关闭")])
                }
                .keyboardShortcut(.cancelAction)

                if let rep = report, rep.succeeded, rep.mode == .stripDisguiseAndFixStructure {
                    Button(L10n.s("打开修复包")) {
                        onOpenRepaired(rep.outputURL)
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                } else if report == nil || report?.succeeded == false {
                    Button(L10n.s("开始修复")) {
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
        .onDisappear {
            taskHandle?.cancel()
            taskHandle = nil
            progress = nil
            isRunning = false
            isVerifyingRepaired = false
        }
    }

    private func repairReportView(_ rep: RepairReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: rep.succeeded ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(rep.succeeded ? .green : .orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(rep.mode == .stripDisguiseAndFixStructure
                         ? (rep.succeeded ? L10n.s("结构剥离与修复完成（可正常打开目录）") : L10n.s("结构修复未完成"))
                         : (rep.succeeded ? L10n.s("已尽力抢救出完好文件") : L10n.s("未能抢救出完好文件")))
                        .font(.system(size: 13.5, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(rep.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                if rep.strippedPrefixBytes > 0 {
                    GridRow {
                        Text(L10n.s("已剥离前置伪装")).foregroundStyle(.secondary)
                        Text(formatByteCount(rep.strippedPrefixBytes)).monospacedDigit()
                    }
                }
                if rep.strippedTrailingBytes > 0 {
                    GridRow {
                        Text(L10n.s("已剥离尾部冗余")).foregroundStyle(.secondary)
                        Text(formatByteCount(rep.strippedTrailingBytes)).monospacedDigit()
                    }
                }
                if rep.adjustedOffsets {
                    GridRow {
                        Text(L10n.s("中央目录偏移")).foregroundStyle(.secondary)
                        Text(L10n.s("已自动重新校正")).foregroundStyle(.green)
                    }
                }
                if rep.mode == .salvageDamagedArchive {
                    GridRow {
                        Text(L10n.s("成功抢救文件")).foregroundStyle(.secondary)
                        Text(L10n.f("%d 个", rep.salvagedFileCount)).monospacedDigit()
                    }
                    GridRow {
                        Text(L10n.s("损坏/跳过条目")).foregroundStyle(.secondary)
                        Text(L10n.f("%d 个", rep.damagedEntries.count)).monospacedDigit()
                    }
                }
            }
            .font(.system(size: 11.5))

            if let ver = verifiedIntegrityReport {
                HStack(spacing: 8) {
                    Image(systemName: ver.passed ? "checkmark.shield.fill" : "xmark.shield.fill")
                        .foregroundStyle(ver.passed ? .green : .red)
                    Text(ver.passed
                         ? L10n.f("全量 CRC 完整性校验通过：共 %d 个文件（%@），耗时 %.2f 秒", ver.testedFilesCount, formatByteCount(ver.totalUncompressedBytes), ver.durationSeconds)
                         : L10n.f("完整性校验发现 %d 处错误：%@", ver.errors.count, ver.errors.first ?? ""))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((ver.passed ? Color.green : Color.red).opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            } else if let vErr = verifyErrorMessage {
                Text(L10n.f("校验提示：%@", vErr))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            if !rep.damagedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.s("损坏条目报告"))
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
            if rep.succeeded {
                HStack(spacing: 8) {
                    Button(L10n.s("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([rep.outputURL])
                    }
                    Button {
                        copyReportToPasteboard(rep)
                    } label: {
                        PZStableLabel(copiedReport ? L10n.s("已复制报告") : L10n.s("复制报告"),
                                      variants: [L10n.s("已复制报告"), L10n.s("复制报告")])
                    }
                    if rep.mode == .stripDisguiseAndFixStructure {
                        Button(L10n.s("校验完整性")) {
                            verifyRepairedArchive(rep.outputURL)
                        }
                        .disabled(isVerifyingRepaired)
                    }
                    Spacer()
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background((rep.succeeded ? Color.green : Color.orange).opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func updateDefaultOutputForMode(_ mode: RepairMode) {
        let stem = SmartExtractService.shared.cleanArchiveStem(for: URL(fileURLWithPath: displayName))
        switch mode {
        case .stripDisguiseAndFixStructure:
            let ext = detection?.archiveType.fileExtension ?? "zip"
            outputURL = defaultOutputDirectory.appendingPathComponent("\(stem)_\(L10n.s("已修复")).\(ext)")
        case .salvageDamagedArchive:
            outputURL = defaultOutputDirectory.appendingPathComponent("\(stem)_\(L10n.s("抢救恢复"))", isDirectory: true)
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
        guard taskHandle == nil else { return }
        let mode = selectedMode
        let destination = outputURL
        let suppliedPassword = password.isEmpty ? nil : password
        errorMessage = nil
        report = nil
        verifiedIntegrityReport = nil
        verifyErrorMessage = nil
        copiedReport = false
        isRunning = true
        let handle = ArchiveTaskHandle()
        taskHandle = handle
        progress = ArchiveTaskProgress(title: L10n.s("正在执行修复…"), fractionCompleted: -1)

        Task {
            defer {
                if taskHandle === handle {
                    taskHandle = nil
                    progress = nil
                    isRunning = false
                }
            }
            do {
                let result: RepairReport
                switch mode {
                case .stripDisguiseAndFixStructure:
                    result = try await ArchiveRepairService.shared.stripDisguiseAndRepair(
                        sourceURL: sourceURL,
                        destinationURL: destination,
                        taskHandle: handle,
                        onProgress: { prog in
                            Task { @MainActor in
                                guard self.taskHandle === handle, !handle.isCancelled else { return }
                                self.progress = prog
                            }
                        }
                    )
                case .salvageDamagedArchive:
                    result = try await ArchiveRepairService.shared.salvageDamagedArchive(
                        sourceURL: sourceURL,
                        destinationDirectory: destination,
                        password: suppliedPassword,
                        taskHandle: handle,
                        onProgress: { prog in
                            Task { @MainActor in
                                guard self.taskHandle === handle, !handle.isCancelled else { return }
                                self.progress = prog
                            }
                        }
                    )
                }
                guard taskHandle === handle else { return }
                report = result
            } catch ArchiveEngineError.cancelled {
                guard taskHandle === handle else { return }
                errorMessage = L10n.s("已取消修复操作")
            } catch {
                guard taskHandle === handle else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func verifyRepairedArchive(_ url: URL) {
        guard taskHandle == nil else { return }
        let suppliedPassword = password.isEmpty ? nil : password
        verifyErrorMessage = nil
        verifiedIntegrityReport = nil
        isVerifyingRepaired = true
        let handle = ArchiveTaskHandle()
        taskHandle = handle
        progress = ArchiveTaskProgress(title: L10n.s("正在校验修复包完整性…"), fractionCompleted: -1)

        Task {
            defer {
                if taskHandle === handle {
                    taskHandle = nil
                    progress = nil
                    isVerifyingRepaired = false
                }
            }
            do {
                let rep = try await SevenZipEngine.shared.testIntegrity(
                    at: url,
                    password: suppliedPassword,
                    taskHandle: handle,
                    onProgress: { prog in
                        Task { @MainActor in
                            guard self.taskHandle === handle, !handle.isCancelled else { return }
                            self.progress = prog
                        }
                    }
                )
                guard taskHandle === handle else { return }
                verifiedIntegrityReport = rep
            } catch ArchiveEngineError.cancelled {
                guard taskHandle === handle else { return }
                verifyErrorMessage = L10n.s("已取消校验")
            } catch {
                guard taskHandle === handle else { return }
                verifyErrorMessage = error.localizedDescription
            }
        }
    }

    private func copyReportToPasteboard(_ rep: RepairReport) {
        var lines = [
            L10n.s("ParcelZip 修复报告"),
            L10n.f("源文件：%@", displayName),
            L10n.f("输出路径：%@", rep.outputURL.path),
            L10n.f("模式：%@", rep.mode.title),
            L10n.f("摘要：%@", rep.summary)
        ]
        if rep.strippedPrefixBytes > 0 { lines.append(L10n.f("已剥离前缀：%llu 字节", rep.strippedPrefixBytes)) }
        if rep.strippedTrailingBytes > 0 { lines.append(L10n.f("已剥离尾部：%llu 字节", rep.strippedTrailingBytes)) }
        if let ver = verifiedIntegrityReport {
            lines.append(L10n.f("完整性校验：%@（%d 个文件）", ver.passed ? L10n.s("通过") : L10n.s("失败"), ver.testedFilesCount))
        }
        if !rep.damagedEntries.isEmpty {
            lines.append(L10n.f("损坏条目（%d）：", rep.damagedEntries.count))
            for item in rep.damagedEntries {
                lines.append("  - \(item.path): \(item.reason)")
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copiedReport = true
    }
}

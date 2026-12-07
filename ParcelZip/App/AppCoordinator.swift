import AppKit
import Combine

public struct BatchPasswordPromptState: Identifiable {
    public let id = UUID()
    public let archiveURL: URL
    public let isRetry: Bool
}

@MainActor
public final class AppCoordinator: ObservableObject {
    public static let shared = AppCoordinator()

    @Published public var pendingOpenURL: URL?
    @Published public var pendingCreateArchiveSources: [URL]?
    @Published public var pendingRepairURL: URL?
    @Published public var activeBackgroundTask: ArchiveTaskProgress?
    @Published public var batchPasswordPromptState: BatchPasswordPromptState?
    @Published public var toastMessage: String?
    @Published public var alertTitle: String?
    @Published public var alertMessage: String?

    var showMainWindow: (() -> Void)?
    private var recentCommands: [(received: Date, payload: FinderCommandPayload)] = []
    private var queue: [FinderCommandPayload] = []
    private var worker: Task<Void, Never>?
    private var handle: ArchiveTaskHandle?
    private var progressID: UUID?
    private var passwordContinuation: CheckedContinuation<String?, Never>?
    private var rememberPassword = false

    private func activate() {
        showMainWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    public func handleOpenFiles(_ urls: [URL]) {
        guard let first = urls.first else { return }
        activate()
        Task {
            let allArchives = await Task.detached(priority: .userInitiated) {
                urls.allSatisfy { url in
                    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
                    return SharedConstants.isKnownArchiveURL(url) || PolyglotDetector.detect(url: url) != nil
                }
            }.value
            if allArchives { pendingOpenURL = first } else { pendingCreateArchiveSources = urls }
        }
    }

    public func handleFinderCommand(_ payload: FinderCommandPayload) {
        guard !payload.paths.isEmpty, payload.paths.allSatisfy({ $0.hasPrefix("/") }) else { return }
        let now = Date()
        recentCommands.removeAll { now.timeIntervalSince($0.received) > 60 }
        guard !recentCommands.contains(where: { $0.payload == payload }) else { return }
        recentCommands.append((now, payload))
        activate()
        switch payload.action {
        case .open: pendingOpenURL = payload.urls.first
        case .repairArchive: pendingRepairURL = payload.urls.first
        case .addToArchive: pendingCreateArchiveSources = payload.urls
        default:
            queue.append(payload)
            startNextCommand()
        }
    }

    private func startNextCommand() {
        guard worker == nil, !queue.isEmpty else { return }
        let payload = queue.removeFirst()
        let taskHandle = ArchiveTaskHandle()
        handle = taskHandle
        worker = Task {
            do {
                try await perform(payload, handle: taskHandle)
            } catch is CancellationError {
                toastMessage = "操作已取消。"
            } catch ArchiveEngineError.cancelled {
                toastMessage = "操作已取消。"
            } catch {
                showAlert(title: "操作失败", message: error.localizedDescription)
            }
            progressID = nil
            activeBackgroundTask = nil
            handle = nil
            worker = nil
            startNextCommand()
        }
    }

    public func cancelActiveBackgroundTask() {
        worker?.cancel()
        handle?.cancel()
        cancelBatchPassword()
    }

    public func submitBatchPassword(_ password: String, rememberForSession: Bool) {
        guard let continuation = passwordContinuation else { return }
        passwordContinuation = nil
        rememberPassword = rememberForSession
        batchPasswordPromptState = nil
        continuation.resume(returning: password)
    }

    public func cancelBatchPassword() {
        let continuation = passwordContinuation
        passwordContinuation = nil
        batchPasswordPromptState = nil
        rememberPassword = false
        continuation?.resume(returning: nil)
    }

    private func showAlert(title: String, message: String) {
        alertMessage = message
        alertTitle = title
    }

    private func beginProgress(title: String, url: URL) -> @Sendable (ArchiveTaskProgress) -> Void {
        let id = UUID()
        progressID = id
        activeBackgroundTask = ArchiveTaskProgress(title: title, fractionCompleted: -1, currentItem: url.lastPathComponent)
        return { progress in
            Task { @MainActor in
                if self.progressID == id { self.activeBackgroundTask = progress }
            }
        }
    }

    private func withPassword<Result>(for url: URL, sessionPassword: inout String?,
                                      operation: (String?) async throws -> Result) async throws -> Result {
        var candidate = sessionPassword
        while true {
            try Task.checkCancellation()
            do {
                return try await operation(candidate)
            } catch let error as ArchiveEngineError {
                let retry: Bool
                switch error {
                case .passwordRequired: retry = candidate != nil
                case .wrongPassword: retry = true
                default: throw error
                }
                try Task.checkCancellation()
                sessionPassword = nil
                rememberPassword = false
                let response = await withCheckedContinuation { continuation in
                    passwordContinuation = continuation
                    batchPasswordPromptState = BatchPasswordPromptState(archiveURL: url, isRetry: retry)
                }
                guard let response else { throw CancellationError() }
                candidate = response
                if rememberPassword { sessionPassword = response }
            }
        }
    }

    private func perform(_ payload: FinderCommandPayload, handle: ArchiveTaskHandle) async throws {
        let urls = payload.urls
        guard let first = urls.first else { return }
        let mode: ExtractMode
        switch payload.action {
        case .smartExtract: mode = .smart
        case .extractHere: mode = .here
        case .extractToFolder: mode = .toNamedFolder
        case .extractToCustom:
            let panel = NSOpenPanel()
            panel.prompt = "解压到此处"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.directoryURL = first.deletingLastPathComponent()
            guard await panel.begin() == .OK, let directory = panel.url else { return }
            mode = .toCustom(directory)
        case .testIntegrity: mode = .smart // Unused during integrity checks.
        case .compressZip, .compress7z, .compressStoreZip:
            let format: OutputArchiveFormat = payload.action == .compress7z ? .sevenZip : .zip
            let destination = compressionDestination(for: urls, first: first, format: format)
            let options = CompressionOptions(outputURL: destination, format: format,
                                             level: payload.action == .compressStoreZip ? .store : .normal,
                                             excludeMacJunk: true)
            let output = try await SevenZipEngine.shared.createArchive(
                sources: urls, options: options, taskHandle: handle,
                onProgress: beginProgress(title: "正在创建压缩包", url: destination))
            NSWorkspace.shared.activateFileViewerSelecting([output])
            toastMessage = "已创建「\(output.lastPathComponent)」。"
            return
        case .open, .repairArchive, .addToArchive: return
        }

        var sessionPassword: String?
        var outputs: [URL] = []
        var reports: [String] = []
        var failures: [String] = []
        let testing = payload.action == .testIntegrity
        for url in urls {
            try Task.checkCancellation()
            let progress = beginProgress(title: testing ? "正在测试完整性" : "正在解压", url: url)
            do {
                if testing {
                    let report = try await withPassword(for: url, sessionPassword: &sessionPassword) { password in
                        try await SevenZipEngine.shared.testIntegrity(at: url, password: password,
                                                                    taskHandle: handle, onProgress: progress)
                    }
                    if report.passed {
                        reports.append("\(url.lastPathComponent)：通过（\(report.testedFilesCount) 个文件）")
                    } else {
                        let detail = report.errors.isEmpty ? report.rawSummary : report.errors.joined(separator: "\n")
                        failures.append("\(url.lastPathComponent)：未通过\n\(detail)")
                    }
                } else {
                    let output = try await withPassword(for: url, sessionPassword: &sessionPassword) { password in
                        try await SmartExtractService.shared.extract(
                            archiveURL: url, mode: mode, password: password, skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                            taskHandle: handle, onProgress: progress)
                    }
                    outputs.append(output)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch ArchiveEngineError.cancelled {
                throw CancellationError()
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        if !outputs.isEmpty, AppSettings.shared.revealInFinderAfterExtract {
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
        }
        if testing {
            showAlert(title: "完整性测试结果", message: (reports + failures).joined(separator: "\n"))
        } else if !failures.isEmpty {
            showAlert(title: "解压结果", message: "已完成 \(outputs.count) 个，失败 \(failures.count) 个。\n" + failures.joined(separator: "\n"))
        } else {
            toastMessage = "已解压 \(outputs.count) 个压缩包。"
        }
    }

    private func compressionDestination(for urls: [URL], first: URL, format: OutputArchiveFormat) -> URL {
        let parent = first.deletingLastPathComponent()
        let stem = urls.count == 1 ? first.lastPathComponent : "归档"
        var name = stem
        var suffix = 2
        while true {
            let file = parent.appendingPathComponent(name).appendingPathExtension(format.fileExtension)
            if !FileManager.default.fileExists(atPath: file.path) { return file }
            name = "\(stem) \(suffix)"
            suffix += 1
        }
    }
}

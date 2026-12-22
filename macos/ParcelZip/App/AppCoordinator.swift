import AppKit
import Combine

public struct WindowLaunchPayload: Hashable, Codable, Sendable {
    public let id: UUID
    public let openURL: URL?
    public let createSources: [URL]?
    public let repairURL: URL?

    public init(id: UUID = UUID(), openURL: URL? = nil, createSources: [URL]? = nil, repairURL: URL? = nil) {
        self.id = id
        self.openURL = openURL
        self.createSources = createSources
        self.repairURL = repairURL
    }
}

public extension Notification.Name {
    static let parcelZipFocusSearch = Notification.Name("com.parcelzip.focusSearch")
    static let parcelZipNavigateUp = Notification.Name("com.parcelzip.navigateUp")
    static let parcelZipOpenInFocusedWindow = Notification.Name("com.parcelzip.openInFocusedWindow")
    static let parcelZipCreateInFocusedWindow = Notification.Name("com.parcelzip.createInFocusedWindow")
}

public enum BatchPasswordResponse: Sendable {
    case password(String, rememberForSession: Bool)
    case skipArchive
    case cancelAll
}

public struct BatchPasswordPromptState: Identifiable {
    public let id = UUID()
    public let archiveURL: URL
    public let isRetry: Bool
    public let remainingCount: Int
    let verifyPassword: ArchivePasswordVerifier
}

@MainActor
public final class AppCoordinator: ObservableObject {
    public static let shared = AppCoordinator()

    @Published public var activeBackgroundTask: ArchiveTaskProgress?
    @Published public var batchPasswordPromptState: BatchPasswordPromptState?
    @Published public var batchResults: [BatchItemResult]?
    @Published public var batchResultsTitle: String?
    @Published public var toastMessage: String?
    @Published public var alertTitle: String?
    @Published public var alertMessage: String?
    @Published public var coordinatorHostWindowID: UUID?
    @Published public var isUsingCompactHUD: Bool = false

    private var emptyWindowClaims: [(id: UUID, handler: (WindowLaunchPayload) -> Bool)] = []
    private var registeredWindowIDs: [UUID] = []
    public var hasClaimableEmptyWindow: Bool { !emptyWindowClaims.isEmpty }
    var openWindowWithPayload: ((WindowLaunchPayload) -> Void)? {
        didSet {
            guard openWindowWithPayload != nil else { return }
            let pending = pendingWindows
            pendingWindows.removeAll()
            for payload in pending { routeWindow(payload) }
        }
    }
    var showMainWindow: (() -> Void)?
    var prepareMainWindowForWorkspace: (() -> Void)?
    var enterHeadlessDirectExtractIfEligible: (() -> Bool)?
    var finishHeadlessDirectExtract: (() -> Void)?
    var onMarkUserInteractive: (() -> Void)?
    private var pendingWindows: [WindowLaunchPayload] = []
    private var recentCommands: [(received: Date, payload: FinderCommandPayload)] = []
    private var inFlightOpenFilesCount: Int = 0

    public func registerWindow(id: UUID) {
        if !registeredWindowIDs.contains(id) {
            registeredWindowIDs.append(id)
        }
        if coordinatorHostWindowID == nil {
            coordinatorHostWindowID = id
        }
    }

    public func unregisterWindow(id: UUID) {
        registeredWindowIDs.removeAll { $0 == id }
        clearEmptyWindowClaim(id: id)
        if coordinatorHostWindowID == id {
            coordinatorHostWindowID = registeredWindowIDs.last
        }
    }

    public func registerEmptyWindowClaim(id: UUID, handler: @escaping (WindowLaunchPayload) -> Bool) {
        emptyWindowClaims.removeAll { $0.id == id }
        emptyWindowClaims.append((id: id, handler: handler))
    }

    public func clearEmptyWindowClaim(id: UUID) {
        emptyWindowClaims.removeAll { $0.id == id }
    }

    public func markUserInteractiveSession() {
        headlessFinishTask?.cancel()
        headlessSessionActive = false
        onMarkUserInteractive?()
    }

    private struct CompletedBatch {
        let action: FinderCommandAction
        let mode: ExtractMode
        var items: [BatchItemResult]
    }

    private struct QueuedCommand {
        let payload: FinderCommandPayload
        var retry: (batch: CompletedBatch, index: Int)?
        var autoRevealOnDelay: Bool = false
        var useCompactHUD: Bool = false
    }

    private enum PasswordError: Error { case skipped }
    private var lastBatch: CompletedBatch?
    private var queue: [QueuedCommand] = []
    private var worker: Task<Void, Never>?
    private var handle: ArchiveTaskHandle?
    private var progressID: UUID?
    private var slowRevealTask: Task<Void, Never>?
    private var currentCommandAutoReveal = false
    private var passwordContinuation: CheckedContinuation<BatchPasswordResponse, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var headlessFinishTask: Task<Void, Never>?
    private var headlessSessionActive = false

    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_400_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    private func routeWindow(_ payload: WindowLaunchPayload) {
        markUserInteractiveSession()
        prepareMainWindowForWorkspace?()
        var claimed = false
        while let last = emptyWindowClaims.popLast() {
            if last.handler(payload) {
                claimed = true
                break
            }
        }
        if !claimed {
            if let openWindowWithPayload {
                openWindowWithPayload(payload)
            } else {
                pendingWindows.append(payload)
            }
        }
        NSApp?.activate()
    }

    public func openArchiveInNewWindow(_ url: URL) {
        routeWindow(WindowLaunchPayload(openURL: url))
    }

    public func openCreateSheetInNewWindow(_ sources: [URL]) {
        routeWindow(WindowLaunchPayload(createSources: sources))
    }

    public func openRepairInWindow(_ url: URL) {
        routeWindow(WindowLaunchPayload(repairURL: url))
    }

    public func handleOpenFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        headlessFinishTask?.cancel()
        inFlightOpenFilesCount += 1
        Task {
            defer {
                inFlightOpenFilesCount = max(0, inFlightOpenFilesCount - 1)
                if inFlightOpenFilesCount == 0 && headlessSessionActive && worker == nil && queue.isEmpty &&
                    batchResults == nil && alertMessage == nil {
                    scheduleHeadlessFinishIfIdle()
                }
            }
            let (archives, sources) = await Task.detached(priority: .userInitiated) {
                var archives: [URL] = []
                var sources: [URL] = []
                for url in urls {
                    let resolved = url.resolvingSymlinksInPath()
                    let regular = try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile
                    if regular == true && (SharedConstants.isKnownArchiveURL(url) ||
                        SharedConstants.isKnownArchiveURL(resolved) || PolyglotDetector.detect(url: resolved) != nil) {
                        archives.append(url)
                    } else {
                        sources.append(url)
                    }
                }
                return (SharedConstants.primaryVolumes(in: archives), sources)
            }.value

            let doubleClickAction = AppSettings.shared.doubleClickArchiveAction
            if !archives.isEmpty {
                switch doubleClickAction {
                case .openUI:
                    for url in archives { openArchiveInNewWindow(url) }
                case .smartExtract, .extractToFolder:
                    let action: FinderCommandAction = doubleClickAction == .extractToFolder ? .extractToFolder : .smartExtract
                    let headless = sources.isEmpty && (headlessSessionActive || (enterHeadlessDirectExtractIfEligible?() ?? false))
                    if headless { headlessSessionActive = true }
                    queue.append(QueuedCommand(
                        payload: FinderCommandPayload(action: action, paths: archives.map(\.path)),
                        autoRevealOnDelay: true,
                        useCompactHUD: true
                    ))
                    startNextCommand()
                }
            }
            if !sources.isEmpty { openCreateSheetInNewWindow(sources) }
        }
    }

    public func handleFinderCommand(_ payload: FinderCommandPayload) {
        guard !payload.paths.isEmpty,
              payload.paths.allSatisfy({ $0.hasPrefix("/") }),
              FinderCommandAuthenticator.verify(payload) else { return }
        let now = Date()
        recentCommands.removeAll { now.timeIntervalSince($0.received) > 60 }
        guard !recentCommands.contains(where: { $0.payload == payload }) else { return }
        recentCommands.append((now, payload))
        switch payload.action {
        case .open:
            markUserInteractiveSession()
            for url in payload.urls { openArchiveInNewWindow(url) }
        case .repairArchive:
            markUserInteractiveSession()
            for url in payload.urls { openRepairInWindow(url) }
        case .addToArchive:
            markUserInteractiveSession()
            openCreateSheetInNewWindow(payload.urls)
        default:
            let headless = headlessSessionActive || (enterHeadlessDirectExtractIfEligible?() ?? false)
            if headless { headlessSessionActive = true }
            queue.append(QueuedCommand(payload: payload, autoRevealOnDelay: true, useCompactHUD: true))
            startNextCommand()
        }
    }

    private func scheduleSlowRevealIfNeeded() {
        guard currentCommandAutoReveal else { return }
        if isUsingCompactHUD && CompactExtractHUDController.shared.isVisible { return }
        slowRevealTask?.cancel()
        slowRevealTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self, self.activeBackgroundTask != nil else { return }
            if self.isUsingCompactHUD {
                CompactExtractHUDController.shared.show(needsFocus: false)
            } else {
                self.revealWindowForBackgroundTask()
            }
        }
    }

    private func startNextCommand() {
        guard worker == nil, batchResults == nil, alertMessage == nil, !queue.isEmpty else { return }
        headlessFinishTask?.cancel()
        let command = queue.removeFirst()
        let taskHandle = ArchiveTaskHandle()
        handle = taskHandle
        isUsingCompactHUD = command.useCompactHUD
        currentCommandAutoReveal = command.autoRevealOnDelay
        slowRevealTask?.cancel()
        slowRevealTask = nil
        worker = Task {
            do {
                try await perform(command, handle: taskHandle)
            } catch is CancellationError {
                showToast(L10n.s("操作已取消。"))
            } catch ArchiveEngineError.cancelled {
                showToast(L10n.s("操作已取消。"))
            } catch {
                alertTitle = L10n.s("操作失败")
                alertMessage = error.localizedDescription
                if isUsingCompactHUD {
                    CompactExtractHUDController.shared.show(needsFocus: true)
                } else {
                    headlessSessionActive = false
                    revealWindowForBackgroundTask()
                }
            }
            slowRevealTask?.cancel()
            slowRevealTask = nil
            currentCommandAutoReveal = false
            progressID = nil
            activeBackgroundTask = nil
            handle = nil
            worker = nil
            if !queue.isEmpty {
                startNextCommand()
            } else if batchResults == nil && alertMessage == nil {
                if isUsingCompactHUD {
                    CompactExtractHUDController.shared.hide()
                    isUsingCompactHUD = false
                }
                if headlessSessionActive {
                    scheduleHeadlessFinishIfIdle()
                }
            }
        }
    }

    public func dismissCompactHUDIfIdle() {
        if worker == nil && batchResults == nil && alertMessage == nil && batchPasswordPromptState == nil && !queue.isEmpty {
            startNextCommand()
            return
        }
        guard worker == nil && batchResults == nil && alertMessage == nil && batchPasswordPromptState == nil else { return }
        CompactExtractHUDController.shared.hide()
        isUsingCompactHUD = false
        if headlessSessionActive {
            scheduleHeadlessFinishIfIdle()
        }
    }

    private func revealWindowForBackgroundTask() {
        showMainWindow?()
        if coordinatorHostWindowID == nil {
            coordinatorHostWindowID = registeredWindowIDs.last
        }
        NSApp?.activate()
    }

    private func scheduleHeadlessFinishIfIdle() {
        headlessFinishTask?.cancel()
        headlessFinishTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.headlessSessionActive && self.inFlightOpenFilesCount == 0 && self.worker == nil && self.queue.isEmpty &&
                self.batchResults == nil && self.alertMessage == nil {
                self.finishHeadlessDirectExtract?()
            }
        }
    }

    public func cancelActiveBackgroundTask() {
        // Cancel means "stop", not "skip to the next queued Finder command".
        queue.removeAll()
        worker?.cancel()
        handle?.cancel()
        cancelBatchPassword()
    }

    public func submitBatchPassword(_ password: String, rememberForSession: Bool, for id: UUID) async throws {
        guard let state = batchPasswordPromptState, state.id == id else { return }
        try await state.verifyPassword(password)
        try Task.checkCancellation()
        guard batchPasswordPromptState?.id == id else { return }
        resolvePassword(.password(password, rememberForSession: rememberForSession))
    }

    public func skipCurrentBatchArchive() { resolvePassword(.skipArchive) }

    public func cancelBatchPassword() { resolvePassword(.cancelAll) }

    private func resolvePassword(_ response: BatchPasswordResponse) {
        guard let continuation = passwordContinuation else { return }
        passwordContinuation = nil
        batchPasswordPromptState = nil
        continuation.resume(returning: response)
    }

    public func retryBatchItem(_ item: BatchItemResult) {
        guard !item.succeeded, let lastBatch,
              let index = lastBatch.items.firstIndex(where: { $0.id == item.id }) else { return }
        let payload = FinderCommandPayload(action: lastBatch.action, paths: [item.archiveURL.path])
        queue.insert(QueuedCommand(payload: payload, retry: (lastBatch, index), autoRevealOnDelay: true, useCompactHUD: isUsingCompactHUD), at: 0)
        dismissBatchResults()
    }

    public func dismissBatchResults() {
        batchResults = nil
        batchResultsTitle = nil
        if !queue.isEmpty {
            startNextCommand()
        } else {
            dismissCompactHUDIfIdle()
        }
    }

    private func beginProgress(title: String, url: URL) -> @Sendable (ArchiveTaskProgress) -> Void {
        let id = UUID()
        progressID = id
        activeBackgroundTask = ArchiveTaskProgress(title: title, fractionCompleted: -1, currentItem: url.lastPathComponent)
        scheduleSlowRevealIfNeeded()
        return { progress in
            Task { @MainActor in
                if self.progressID == id { self.activeBackgroundTask = progress }
            }
        }
    }

    private func promptBatchPassword(
        for url: URL, archiveName: String? = nil, isRetry: Bool, remainingCount: Int,
        verifyPassword: @escaping ArchivePasswordVerifier
    ) async -> BatchPasswordResponse {
        if handle?.isCancelled == true || Task.isCancelled {
            return .cancelAll
        }
        let displayURL: URL
        if let archiveName, archiveName != url.lastPathComponent {
            displayURL = url.deletingLastPathComponent().appendingPathComponent(archiveName)
        } else {
            displayURL = url
        }
        return await withCheckedContinuation { continuation in
            passwordContinuation = continuation
            batchPasswordPromptState = BatchPasswordPromptState(
                archiveURL: displayURL,
                isRetry: isRetry,
                remainingCount: remainingCount,
                verifyPassword: verifyPassword
            )
            if isUsingCompactHUD {
                CompactExtractHUDController.shared.show(needsFocus: true)
            } else {
                revealWindowForBackgroundTask()
            }
        }
    }

    private func perform(_ command: QueuedCommand, handle: ArchiveTaskHandle) async throws {
        let payload = command.payload
        let urls = payload.urls
        guard let first = urls.first else { return }
        let mode: ExtractMode
        switch payload.action {
        case .smartExtract, .testIntegrity: mode = .smart
        case .extractHere: mode = .here
        case .extractToFolder: mode = .toNamedFolder
        case .extractToCustom:
            if let retry = command.retry {
                mode = retry.batch.mode
            } else {
                let panel = NSOpenPanel()
                panel.prompt = L10n.s("解压到此处")
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.directoryURL = first.deletingLastPathComponent()
                NSApp?.activate()
                guard await panel.begin() == .OK, let directory = panel.url else { return }
                mode = .toCustom(directory)
            }
        case .compressZip, .compress7z, .compressStoreZip:
            let format: OutputArchiveFormat = payload.action == .compress7z ? .sevenZip : .zip
            _ = beginProgress(title: L10n.s("排队中"), url: first)
            try await ArchiveWriter.shared.acquire(first.lastPathComponent, handle: handle)
            defer { ArchiveWriter.shared.release(handle) }
            let destination = compressionDestination(for: urls, first: first, format: format)
            let options = CompressionOptions(outputURL: destination, format: format,
                                             level: payload.action == .compressStoreZip ? .store : .normal,
                                             excludeMacJunk: true)
            let output = try await SevenZipEngine.shared.createArchive(
                sources: urls, options: options, taskHandle: handle,
                onProgress: beginProgress(title: L10n.s("正在创建压缩包"), url: destination))
            BrowserTasks.shared.record(output.lastPathComponent, output: output)
            NSWorkspace.shared.activateFileViewerSelecting([output])
            showToast(L10n.f("已创建「%@」。", output.lastPathComponent))
            return
        case .open, .repairArchive, .addToArchive: return
        }

        let testing = payload.action == .testIntegrity
        var sessionPassword: String?
        var results: [BatchItemResult] = []
        for (index, url) in urls.enumerated() {
            do {
                if testing {
                    var testPassword = sessionPassword
                    var isRetry = false
                    var result: BatchItemResult?
                    while result == nil {
                        try handle.checkCancellation()
                        let progress = self.beginProgress(title: L10n.s("正在测试完整性"), url: url)
                        do {
                            let report = try await SevenZipEngine.shared.testIntegrity(
                                at: url, password: testPassword, taskHandle: handle, onProgress: progress)
                            let detail = report.errors.isEmpty ? report.rawSummary : report.errors.joined(separator: "\n")
                            result = BatchItemResult(
                                archiveURL: url, succeeded: report.passed,
                                summary: report.passed ? L10n.f("通过（%d 个文件）", report.testedFilesCount) : L10n.s("未通过"),
                                errorMessage: report.passed ? nil : detail
                            )
                        } catch ArchiveEngineError.passwordRequired {
                            isRetry = false
                        } catch ArchiveEngineError.wrongPassword {
                            isRetry = !(testPassword?.isEmpty ?? true)
                        }
                        if result == nil {
                            let response = await self.promptBatchPassword(
                                for: url,
                                isRetry: isRetry,
                                remainingCount: urls.count - index,
                                verifyPassword: { candidate in
                                    guard !candidate.isEmpty else { throw ArchiveEngineError.passwordRequired }
                                    let fast = try await FastZipExtractor.shared.tryVerifyPassword(
                                        archiveURL: url, password: candidate, skipMacJunk: false, taskHandle: handle
                                    )
                                    if fast == .wrongPassword { throw ArchiveEngineError.wrongPassword }
                                }
                            )
                            switch response {
                            case .password(let pw, let remember):
                                testPassword = pw
                                if remember { sessionPassword = pw }
                            case .skipArchive:
                                throw PasswordError.skipped
                            case .cancelAll:
                                throw CancellationError()
                            }
                        }
                    }
                    if let result { results.append(result) }
                } else {
                    final class BatchPasswordOutcome: @unchecked Sendable {
                        private let lock = NSLock()
                        private var _skippedByUser = false
                        private var _rememberedPassword: String?

                        func markSkipped() { lock.withLock { _skippedByUser = true } }
                        func remember(_ pw: String) { lock.withLock { _rememberedPassword = pw } }
                        var skippedByUser: Bool { lock.withLock { _skippedByUser } }
                        var rememberedPassword: String? { lock.withLock { _rememberedPassword } }
                    }

                    _ = self.beginProgress(title: L10n.s("排队中"), url: url)
                    try await ArchiveWriter.shared.acquire(url.lastPathComponent, handle: handle)
                    defer { ArchiveWriter.shared.release(handle) }
                    let progress = self.beginProgress(title: L10n.s("正在解压"), url: url)
                    let settings = AppSettings.shared
                    let remaining = urls.count - index
                    let outcome = BatchPasswordOutcome()

                    let report: RecursiveExtractReport
                    do {
                        report = try await NestedWorkspaceManager.shared.recursiveExtract(
                            from: url,
                            destinationParent: url.deletingLastPathComponent(),
                            mode: mode,
                            initialPassword: sessionPassword,
                            codePage: .auto,
                            skipMacJunk: settings.skipMacJunkOnExtract,
                            conflictPolicy: settings.extractConflictPolicy,
                            taskHandle: handle,
                            passwordProvider: { archiveName, isRetry, verifyPassword in
                                let response = await self.promptBatchPassword(
                                    for: url,
                                    archiveName: archiveName,
                                    isRetry: isRetry,
                                    remainingCount: remaining,
                                    verifyPassword: verifyPassword
                                )
                                switch response {
                                case .password(let pw, let remember):
                                    if remember { outcome.remember(pw) }
                                    return pw
                                case .skipArchive:
                                    outcome.markSkipped()
                                    return nil
                                case .cancelAll:
                                    return nil
                                }
                            },
                            onProgress: progress
                        )
                    } catch ArchiveEngineError.cancelled {
                        if outcome.skippedByUser {
                            throw PasswordError.skipped
                        }
                        throw CancellationError()
                    }

                    if let remembered = outcome.rememberedPassword {
                        sessionPassword = remembered
                    }
                    let summary = report.layersTraversed.count > 1
                        ? L10n.f("逐层解压完成（%d 层 · %d 个文件）：%@", report.layersTraversed.count, report.extractedFileCount, report.outputURL.lastPathComponent)
                        : L10n.s("已解压")
                    results.append(BatchItemResult(archiveURL: url, succeeded: true, outputURL: report.outputURL, summary: summary))
                }
            } catch PasswordError.skipped {
                results.append(BatchItemResult(archiveURL: url, succeeded: false, skipped: true, summary: L10n.s("已跳过")))
            } catch is CancellationError, ArchiveEngineError.cancelled {
                if urls.count == 1 && command.retry == nil {
                    throw CancellationError()
                }
                results += urls[index...].map {
                    BatchItemResult(archiveURL: $0, succeeded: false, skipped: true, summary: L10n.s("批处理已取消"))
                }
                break
            } catch {
                results.append(BatchItemResult(archiveURL: url, succeeded: false, summary: testing ? L10n.s("测试失败") : L10n.s("解压失败"),
                                               errorMessage: error.localizedDescription))
            }
        }
        let outputs = results.compactMap(\.outputURL)
        if !outputs.isEmpty, AppSettings.shared.revealInFinderAfterExtract {
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
        }

        for result in results {
            BrowserTasks.shared.record(result.archiveURL.lastPathComponent, output: result.outputURL,
                                       state: result.succeeded ? L10n.s("完成") : result.summary)
        }
        var batch = CompletedBatch(action: payload.action, mode: mode, items: results)
        if let retry = command.retry, let retried = results.first {
            batch = retry.batch
            batch.items[retry.index] = retried
        }
        let title = testing ? L10n.s("完整性测试结果") : L10n.s("解压结果")
        if batch.items.count > 1 || batch.items.contains(where: { !$0.succeeded }) {
            lastBatch = batch
            batchResultsTitle = title
            batchResults = batch.items
            if isUsingCompactHUD {
                CompactExtractHUDController.shared.show(needsFocus: true)
            } else {
                headlessSessionActive = false
                revealWindowForBackgroundTask()
            }
        } else if let item = batch.items.first {
            showToast(L10n.f("「%@」%@。", item.archiveURL.lastPathComponent, item.summary))
        }
    }

    private func compressionDestination(for urls: [URL], first: URL, format: OutputArchiveFormat) -> URL {
        let parent = first.deletingLastPathComponent()
        let stem = urls.count == 1 ? first.lastPathComponent : L10n.s("归档")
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

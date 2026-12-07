import AppKit
import Combine
import Foundation
import SwiftUI

public enum ArchiveSortColumn: String, CaseIterable, Sendable {
    case name
    case size
    case packedSize
    case modifiedDate
    case method
}

public struct PendingPasswordRequest: Identifiable, Sendable {
    public let id = UUID()
    public let title: String
    public let subtitle: String
    public let isRetry: Bool
    public let showSessionReuseOption: Bool

    public init(title: String, subtitle: String, isRetry: Bool = false, showSessionReuseOption: Bool = false) {
        self.title = title
        self.subtitle = subtitle
        self.isRetry = isRetry
        self.showSessionReuseOption = showSessionReuseOption
    }
}

public struct RenamePromptState: Identifiable, Sendable {
    public let id = UUID()
    public let entry: ArchiveEntry
    public var newName: String
}

@MainActor
public final class ArchiveDocumentViewModel: ObservableObject {
    // MARK: - Open Archive State
    @Published public var archiveURL: URL?
    @Published public var metadata: ArchiveMetadata?
    @Published public var allEntries: [ArchiveEntry] = []
    @Published public var rootDirectoryNode: ArchiveDirectoryNode?
    @Published public var selectedDirectoryPath: String = ""
    @Published public var selectedEntryIDs: Set<String> = []
    @Published public var searchQuery: String = ""
    @Published public var codePage: CodePageOption = .auto
    @Published public var sortColumn: ArchiveSortColumn = .name
    @Published public var sortAscending: Bool = true
    @Published public var isLoadingArchive: Bool = false
    @Published public var loadErrorMessage: String?

    // MARK: - Nested Archive Stack
    @Published public var nestedStack: [NestedArchiveFrame] = []

    // MARK: - Preview Inspector State
    @Published public var isPreviewVisible: Bool = AppSettings.shared.showPreviewInspectorByDefault
    @Published public var previewFileURL: URL?
    @Published public var previewEntryID: String?
    @Published public var isLoadingPreview: Bool = false
    @Published public var previewErrorMessage: String?
    @Published public var previewNeedsPassword: Bool = false
    @Published public var previewSkippedTooLarge: Bool = false

    private static let autoPreviewImageTextLimitBytes: UInt64 = 100 * 1024 * 1024 // 100 MB
    private static let autoPreviewMediaOtherLimitBytes: UInt64 = 50 * 1024 * 1024 // 50 MB

    // MARK: - Task / Progress / Sheets
    @Published public var activeTask: ArchiveTaskProgress?
    @Published public var passwordRequest: PendingPasswordRequest?
    @Published public var integrityReport: IntegrityTestReport?
    @Published public var showRepairSheet: Bool = false
    @Published public var showCreateSheet: Bool = false
    @Published public var createInitialSources: [URL] = []
    @Published public var renamePrompt: RenamePromptState?
    @Published public var toastBanner: String?

    // Session-only password (strictly in-memory for the open archive session; NO password manager)
    public private(set) var sessionPassword: String?

    private var activeTaskHandle: ArchiveTaskHandle?
    private var previewTask: Task<Void, Never>?
    private var passwordContinuation: CheckedContinuation<String?, Never>?
    private var toastDismissTask: Task<Void, Never>?

    public init(initialURL: URL? = nil) {
        if let url = initialURL {
            Task { await openArchive(url: url) }
        }
    }

    // MARK: - Computed Properties

    public var isArchiveOpen: Bool {
        archiveURL != nil && metadata != nil
    }

    public var isEditableArchive: Bool {
        metadata?.isEditable ?? false
    }

    public var explicitArchiveType: DetectedArchiveType? {
        metadata?.polyglotDetection?.archiveType
    }

    public var displayedEntries: [ArchiveEntry] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base: [ArchiveEntry]

        if !query.isEmpty {
            // Global search across entire archive
            base = allEntries.filter { entry in
                !isMacJunkPath(entry.id) &&
                (entry.name.lowercased().contains(query) || entry.id.lowercased().contains(query))
            }
        } else {
            // Direct children of selectedDirectoryPath, synthesizing virtual directory rows if archive omitted folder entries
            var directFiles: [ArchiveEntry] = []
            var folderMap: [String: ArchiveEntry] = [:]

            for entry in allEntries {
                if isMacJunkPath(entry.id) { continue }
                if entry.parentPath == selectedDirectoryPath {
                    if entry.isDirectory {
                        folderMap[entry.id] = entry
                    } else {
                        directFiles.append(entry)
                    }
                } else if selectedDirectoryPath.isEmpty || entry.id.hasPrefix(selectedDirectoryPath + "/") {
                    // Synthesize immediate child folder if not explicitly listed
                    let remainder: String
                    if selectedDirectoryPath.isEmpty {
                        remainder = entry.id
                    } else {
                        remainder = String(entry.id.dropFirst(selectedDirectoryPath.count + 1))
                    }
                    if let slashIdx = remainder.firstIndex(of: "/") {
                        let childFolderName = String(remainder[..<slashIdx])
                        let childFolderPath = selectedDirectoryPath.isEmpty ? childFolderName : "\(selectedDirectoryPath)/\(childFolderName)"
                        if folderMap[childFolderPath] == nil {
                            folderMap[childFolderPath] = ArchiveEntry(
                                path: childFolderPath,
                                isDirectory: true,
                                size: 0,
                                packedSize: 0,
                                modifiedDate: entry.modifiedDate,
                                isEncrypted: entry.isEncrypted
                            )
                        }
                    }
                }
            }
            base = Array(folderMap.values) + directFiles
        }

        return base.sorted { lhs, rhs in
            // Folders always grouped before files for crisp macOS Finder/Bandizip feel
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            let ordered: ComparisonResult
            switch sortColumn {
            case .name:
                ordered = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                ordered = lhs.size == rhs.size ? lhs.name.localizedStandardCompare(rhs.name)
                    : (lhs.size < rhs.size ? .orderedAscending : .orderedDescending)
            case .packedSize:
                ordered = lhs.packedSize == rhs.packedSize ? lhs.name.localizedStandardCompare(rhs.name)
                    : (lhs.packedSize < rhs.packedSize ? .orderedAscending : .orderedDescending)
            case .modifiedDate:
                let ld = lhs.modifiedDate ?? .distantPast
                let rd = rhs.modifiedDate ?? .distantPast
                ordered = ld == rd ? lhs.name.localizedStandardCompare(rhs.name)
                    : (ld < rd ? .orderedAscending : .orderedDescending)
            case .method:
                let lm = (lhs.method ?? "") + (lhs.isEncrypted ? "1" : "0")
                let rm = (rhs.method ?? "") + (rhs.isEncrypted ? "1" : "0")
                ordered = lm.localizedStandardCompare(rm)
            }
            return sortAscending ? (ordered == .orderedAscending) : (ordered == .orderedDescending)
        }
    }

    public var selectedEntries: [ArchiveEntry] {
        let lookup = Dictionary(uniqueKeysWithValues: displayedEntries.map { ($0.id, $0) })
        return selectedEntryIDs.compactMap { lookup[$0] }
    }

    public var primarySelectedEntry: ArchiveEntry? {
        if selectedEntryIDs.count == 1, let id = selectedEntryIDs.first {
            return displayedEntries.first(where: { $0.id == id })
        }
        return displayedEntries.first(where: { selectedEntryIDs.contains($0.id) && !$0.isDirectory })
            ?? displayedEntries.first(where: { selectedEntryIDs.contains($0.id) })
    }

    public var totalFileCount: Int {
        allEntries.filter { !$0.isDirectory && !isMacJunkPath($0.id) }.count
    }

    public var totalUncompressedSize: UInt64 {
        allEntries.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) }
    }

    public var totalPackedSize: UInt64 {
        allEntries.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.packedSize) }
    }

    public var selectedTotalSize: UInt64 {
        selectedEntries.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) }
    }

    // MARK: - Open & Reload Archive

    public func openArchive(url: URL, resetNestedStack: Bool = true, initialPassword: String? = nil) async {
        isLoadingArchive = true
        loadErrorMessage = nil
        previewTask?.cancel()
        previewFileURL = nil
        previewEntryID = nil
        previewErrorMessage = nil
        previewNeedsPassword = false
        previewSkippedTooLarge = false
        selectedEntryIDs = []
        selectedDirectoryPath = ""
        searchQuery = ""

        if resetNestedStack {
            sessionPassword = initialPassword
            nestedStack = [NestedArchiveFrame(displayName: url.lastPathComponent, archiveURL: url, sourceEntryPath: nil, password: initialPassword)]
        } else if let pw = initialPassword {
            sessionPassword = pw
        }

        do {
            let (meta, entries) = try await loadWithPasswordLoop(url: url, codePage: codePage)
            self.archiveURL = url
            self.metadata = meta
            self.allEntries = entries
            self.rootDirectoryNode = ArchiveDirectoryNode.buildTree(from: entries, rootName: url.lastPathComponent)
            self.isLoadingArchive = false

            // Auto-select first folder if archive has a single top-level directory for super clean browsing
            if let root = self.rootDirectoryNode,
               root.children.count == 1,
               root.directFileCount == 0 {
                self.selectedDirectoryPath = root.children[0].fullPath
            } else {
                self.selectedDirectoryPath = ""
            }
        } catch ArchiveEngineError.cancelled {
            self.isLoadingArchive = false
        } catch {
            self.isLoadingArchive = false
            self.loadErrorMessage = error.localizedDescription
        }
    }

    public func reloadCurrentArchive() async {
        guard let url = archiveURL else { return }
        let previousDir = selectedDirectoryPath
        isLoadingArchive = true
        loadErrorMessage = nil
        do {
            let (meta, entries) = try await loadWithPasswordLoop(url: url, codePage: codePage)
            self.metadata = meta
            self.allEntries = entries
            self.rootDirectoryNode = ArchiveDirectoryNode.buildTree(from: entries, rootName: url.lastPathComponent)
            self.selectedDirectoryPath = previousDir
            self.isLoadingArchive = false
            refreshPreviewForSelection()
        } catch ArchiveEngineError.cancelled {
            self.isLoadingArchive = false
        } catch {
            self.isLoadingArchive = false
            showToast("重新加载失败：\(error.localizedDescription)")
        }
    }

    public func setCodePage(_ newCodePage: CodePageOption) {
        guard codePage != newCodePage else { return }
        codePage = newCodePage
        Task { await reloadCurrentArchive() }
    }

    private func loadWithPasswordLoop(url: URL, codePage: CodePageOption) async throws -> (ArchiveMetadata, [ArchiveEntry]) {
        var pw = sessionPassword
        var isRetry = false
        while true {
            do {
                let result = try await SevenZipEngine.shared.listArchive(
                    at: url,
                    password: pw,
                    codePage: codePage,
                    explicitType: nil
                )
                if let pw { sessionPassword = pw }
                return result
            } catch ArchiveEngineError.passwordRequired {
                guard let entered = await promptForPassword(
                    title: "打开加密压缩包",
                    subtitle: "「\(url.lastPathComponent)」已加密文件名，请输入密码查看内容。",
                    isRetry: false
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
                isRetry = true
            } catch ArchiveEngineError.wrongPassword {
                guard let entered = await promptForPassword(
                    title: "密码不正确",
                    subtitle: "请重新输入「\(url.lastPathComponent)」的解压密码。",
                    isRetry: true
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
                isRetry = isRetry || true
            }
        }
    }

    // MARK: - Selection, Navigation & Preview

    public func updateSelection(_ ids: Set<String>) {
        selectedEntryIDs = ids
        refreshPreviewForSelection()
    }

    public func navigateToDirectory(_ path: String) {
        selectedDirectoryPath = path
        selectedEntryIDs = []
        previewTask?.cancel()
        previewFileURL = nil
        previewEntryID = nil
        previewErrorMessage = nil
        previewNeedsPassword = false
        previewSkippedTooLarge = false
    }

    public func navigateUpDirectory() {
        guard !selectedDirectoryPath.isEmpty else { return }
        if let lastSlash = selectedDirectoryPath.lastIndex(of: "/") {
            navigateToDirectory(String(selectedDirectoryPath[..<lastSlash]))
        } else {
            navigateToDirectory("")
        }
    }

    public func handleDoubleClick(on entry: ArchiveEntry) {
        if entry.isDirectory {
            navigateToDirectory(entry.id)
            return
        }
        if entry.isPotentiallyNestedArchive {
            Task { await openNestedOrQuickLook(entry) }
        } else {
            Task { await toggleQuickLookForSelected() }
        }
    }

    public func drillIntoNestedArchive(_ entry: ArchiveEntry) async {
        guard let currentArchiveURL = archiveURL else { return }
        do {
            let extracted = try await ensureCachedFile(for: entry, archiveURL: currentArchiveURL, showProgressIfLarge: true)
            if PolyglotDetector.detect(url: extracted) != nil || SharedConstants.isKnownArchiveURL(extracted) {
                let nextFrame = NestedArchiveFrame(
                    displayName: entry.name,
                    archiveURL: extracted,
                    sourceEntryPath: entry.path,
                    password: nil
                )
                nestedStack.append(nextFrame)
                sessionPassword = nil
                await openArchive(url: extracted, resetNestedStack: false, initialPassword: nil)
                showToast("已穿透打开嵌套压缩包：\(entry.name)")
            } else {
                showToast("「\(entry.name)」不是嵌套压缩包，已为你预览")
                QuickLookCoordinator.shared.showPreview(url: extracted)
            }
        } catch ArchiveEngineError.cancelled {
            showToast("已取消提取")
            return
        } catch {
            showToast("无法穿透打开：\(error.localizedDescription)")
        }
    }

    private func openNestedOrQuickLook(_ entry: ArchiveEntry) async {
        guard let currentArchiveURL = archiveURL else { return }
        do {
            let extracted = try await ensureCachedFile(for: entry, archiveURL: currentArchiveURL, showProgressIfLarge: true)
            if PolyglotDetector.detect(url: extracted) != nil {
                let nextFrame = NestedArchiveFrame(
                    displayName: entry.name,
                    archiveURL: extracted,
                    sourceEntryPath: entry.path,
                    password: nil
                )
                nestedStack.append(nextFrame)
                sessionPassword = nil
                await openArchive(url: extracted, resetNestedStack: false, initialPassword: nil)
                showToast("已穿透打开嵌套压缩包：\(entry.name)")
            } else {
                QuickLookCoordinator.shared.showPreview(url: extracted)
            }
        } catch ArchiveEngineError.cancelled {
            showToast("已取消提取")
            return
        } catch {
            showToast("预览失败：\(error.localizedDescription)")
        }
    }

    public func navigateToNestedFrame(at index: Int) {
        guard index >= 0 && index < nestedStack.count - 1 else { return }
        let target = nestedStack[index]
        nestedStack = Array(nestedStack.prefix(index + 1))
        Task {
            await openArchive(url: target.archiveURL, resetNestedStack: false, initialPassword: target.password)
        }
    }

    public func refreshPreviewForSelection(forceLargeFile: Bool = false) {
        previewTask?.cancel()
        guard isPreviewVisible,
              let archiveURL,
              let entry = primarySelectedEntry else {
            isLoadingPreview = false
            previewFileURL = nil
            previewEntryID = nil
            previewErrorMessage = nil
            previewNeedsPassword = false
            previewSkippedTooLarge = false
            return
        }

        if entry.isDirectory {
            isLoadingPreview = false
            previewFileURL = nil
            previewEntryID = entry.id
            previewErrorMessage = nil
            previewNeedsPassword = false
            previewSkippedTooLarge = false
            return
        }

        // Smart auto-preview size guard: never silently extract multi-GB files on single click!
        let limit = (entry.isImageFile || entry.isTextLikeFile || entry.isPDFFile)
            ? Self.autoPreviewImageTextLimitBytes
            : Self.autoPreviewMediaOtherLimitBytes
        if !forceLargeFile && entry.size > limit {
            isLoadingPreview = false
            previewFileURL = nil
            previewEntryID = entry.id
            previewErrorMessage = nil
            previewNeedsPassword = false
            previewSkippedTooLarge = true
            return
        }

        // If encrypted and no password yet, show crisp inline unlock prompt instead of popping modal on every arrow press!
        if entry.isEncrypted && (sessionPassword == nil || sessionPassword?.isEmpty == true) {
            isLoadingPreview = false
            previewFileURL = nil
            previewEntryID = entry.id
            previewErrorMessage = nil
            previewSkippedTooLarge = false
            previewNeedsPassword = true
            return
        }

        previewNeedsPassword = false
        previewSkippedTooLarge = false
        previewErrorMessage = nil
        previewEntryID = entry.id
        isLoadingPreview = true

        let pw = sessionPassword
        let cp = codePage
        let explicit = explicitArchiveType

        previewTask = Task { [weak self] in
            // Tiny debounce (25ms) keeps rapid arrow-key scrolling silky smooth without spawning redundant 7zz runs
            try? await Task.sleep(nanoseconds: 25_000_000)
            guard !Task.isCancelled else { return }
            do {
                let cached = try await PreviewCacheManager.shared.cachedFileURL(
                    for: archiveURL,
                    entry: entry,
                    password: pw,
                    codePage: cp,
                    explicitType: explicit
                )
                guard !Task.isCancelled else { return }
                self?.previewFileURL = cached
                self?.isLoadingPreview = false
                self?.previewErrorMessage = nil
                self?.previewNeedsPassword = false
                self?.previewSkippedTooLarge = false
            } catch ArchiveEngineError.passwordRequired, ArchiveEngineError.wrongPassword {
                guard !Task.isCancelled else { return }
                self?.sessionPassword = nil
                self?.previewFileURL = nil
                self?.isLoadingPreview = false
                self?.previewNeedsPassword = true
                self?.previewErrorMessage = "密码错误或需要密码才能预览此文件"
            } catch {
                guard !Task.isCancelled else { return }
                self?.previewFileURL = nil
                self?.isLoadingPreview = false
                self?.previewErrorMessage = error.localizedDescription
            }
        }
    }

    public func forcePreviewSelected() {
        guard let archiveURL, let entry = primarySelectedEntry, !entry.isDirectory else { return }
        Task {
            do {
                let url = try await ensureCachedFile(for: entry, archiveURL: archiveURL, showProgressIfLarge: true)
                self.previewSkippedTooLarge = false
                self.previewNeedsPassword = false
                self.previewErrorMessage = nil
                self.isLoadingPreview = false
                self.previewEntryID = entry.id
                self.previewFileURL = url
            } catch ArchiveEngineError.cancelled {
                showToast("已取消提取预览")
            } catch {
                self.previewErrorMessage = error.localizedDescription
            }
        }
    }

    public func unlockAndPreviewSelected() {
        Task {
            guard archiveURL != nil, let entry = primarySelectedEntry else { return }
            guard let pw = await promptForPassword(
                title: "输入密码以预览文件",
                subtitle: "「\(entry.name)」位于加密压缩包内，密码仅在当前窗口会话中生效。",
                isRetry: previewErrorMessage != nil
            ) else { return }
            sessionPassword = pw
            // Update current nested stack frame password so navigating back retains it
            if !nestedStack.isEmpty {
                let last = nestedStack[nestedStack.count - 1]
                nestedStack[nestedStack.count - 1] = NestedArchiveFrame(
                    displayName: last.displayName,
                    archiveURL: last.archiveURL,
                    sourceEntryPath: last.sourceEntryPath,
                    password: pw
                )
            }
            refreshPreviewForSelection()
        }
    }

    public func selectPreviousPreviewItem() {
        let items = displayedEntries.filter { !$0.isDirectory }
        guard !items.isEmpty else { return }
        guard let current = primarySelectedEntry,
              let idx = items.firstIndex(where: { $0.id == current.id }) else {
            updateSelection([items[0].id])
            return
        }
        let prevIdx = max(0, idx - 1)
        updateSelection([items[prevIdx].id])
    }

    public func selectNextPreviewItem() {
        let items = displayedEntries.filter { !$0.isDirectory }
        guard !items.isEmpty else { return }
        guard let current = primarySelectedEntry,
              let idx = items.firstIndex(where: { $0.id == current.id }) else {
            updateSelection([items[0].id])
            return
        }
        let nextIdx = min(items.count - 1, idx + 1)
        updateSelection([items[nextIdx].id])
    }

    public func toggleQuickLookForSelected() async {
        if QuickLookCoordinator.shared.isVisible {
            QuickLookCoordinator.shared.close()
            return
        }
        guard let archiveURL,
              let entry = primarySelectedEntry,
              !entry.isDirectory else { return }
        do {
            let cached = try await ensureCachedFile(for: entry, archiveURL: archiveURL)
            QuickLookCoordinator.shared.showPreview(url: cached)
        } catch ArchiveEngineError.cancelled {
            return
        } catch {
            showToast("快速查看失败：\(error.localizedDescription)")
        }
    }

    private func ensureCachedFile(for entry: ArchiveEntry, archiveURL: URL, showProgressIfLarge: Bool = false) async throws -> URL {
        let isLarge = showProgressIfLarge && entry.size > 20 * 1024 * 1024
        var pw = sessionPassword
        var isRetry = false
        while true {
            do {
                if isLarge {
                    // Stream large nested/preview files into temp dir with live progress & cancel support!
                    let tempDir = FileManager.default.temporaryDirectory
                        .appendingPathComponent("ParcelZipNestedCache", isDirectory: true)
                        .appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

                    let handle = ArchiveTaskHandle()
                    activeTaskHandle = handle
                    activeTask = ArchiveTaskProgress(
                        title: "正在提取 \(entry.name)（\(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))）",
                        fractionCompleted: -1,
                        currentItem: entry.path
                    )
                    defer {
                        activeTask = nil
                        activeTaskHandle = nil
                    }
                    try await SevenZipEngine.shared.extractEntries(
                        from: archiveURL,
                        entries: [entry.path],
                        destination: tempDir,
                        password: pw,
                        codePage: codePage,
                        explicitType: explicitArchiveType,
                        skipMacJunk: false,
                        keepDirectoryStructure: false,
                        totalExpectedBytes: entry.size,
                        taskHandle: handle,
                        onProgress: { progress in
                            Task { @MainActor [weak self] in
                                self?.activeTask = progress
                            }
                        }
                    )
                    if let pw { sessionPassword = pw }
                    let candidate = tempDir.appendingPathComponent(entry.name)
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        return candidate
                    }
                    if let first = try? FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil).first {
                        return first
                    }
                    throw ArchiveEngineError.notAnArchive(entry.name)
                } else {
                    let url = try await PreviewCacheManager.shared.cachedFileURL(
                        for: archiveURL,
                        entry: entry,
                        password: pw,
                        codePage: codePage,
                        explicitType: explicitArchiveType
                    )
                    if let pw { sessionPassword = pw }
                    return url
                }
            } catch ArchiveEngineError.passwordRequired {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: "输入压缩包密码",
                    subtitle: "提取「\(entry.name)」需要密码（仅本次会话有效）。",
                    isRetry: false
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
                isRetry = true
            } catch ArchiveEngineError.wrongPassword {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: "密码错误",
                    subtitle: "请重新输入密码以提取「\(entry.name)」。",
                    isRetry: true
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
                isRetry = isRetry || true
            }
        }
    }

    // MARK: - Extraction Actions

    public func smartExtractCurrentArchive() {
        guard let archiveURL else { return }
        Task { await runExtract(archiveURL: archiveURL, mode: .smart) }
    }

    public func extractHereCurrentArchive() {
        guard let archiveURL else { return }
        Task { await runExtract(archiveURL: archiveURL, mode: .here) }
    }

    public func extractToNamedFolderCurrentArchive() {
        guard let archiveURL else { return }
        Task { await runExtract(archiveURL: archiveURL, mode: .toNamedFolder) }
    }

    public func extractToChosenFolder(selectedOnly: Bool) {
        guard let archiveURL else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = selectedOnly ? "提取选中项到此处" : "解压到此处"
        panel.directoryURL = archiveURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        if selectedOnly && !selectedEntries.isEmpty {
            let entriesToExtract = expandSelectedPathsForExtraction(selectedEntries)
            Task { await runExtractSelected(archiveURL: archiveURL, entryPaths: entriesToExtract, destination: dest) }
        } else {
            Task { await runExtract(archiveURL: archiveURL, mode: .toCustom(dest)) }
        }
    }

    private func runExtract(archiveURL: URL, mode: ExtractMode) async {
        let handle = ArchiveTaskHandle()
        activeTaskHandle = handle
        activeTask = ArchiveTaskProgress(title: "正在解压 \(archiveURL.lastPathComponent)", fractionCompleted: -1)
        defer {
            activeTask = nil
            activeTaskHandle = nil
        }

        var pw = sessionPassword
        while true {
            do {
                let outputURL = try await SmartExtractService.shared.extract(
                    archiveURL: archiveURL,
                    mode: mode,
                    password: pw,
                    codePage: codePage,
                    skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                    taskHandle: handle,
                    onProgress: { progress in
                        Task { @MainActor [weak self] in
                            self?.activeTask = progress
                        }
                    }
                )
                if let pw { sessionPassword = pw }
                showToast("解压完成：\(outputURL.lastPathComponent)")
                if AppSettings.shared.revealInFinderAfterExtract {
                    NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                }
                return
            } catch ArchiveEngineError.passwordRequired {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: "输入解压密码",
                    subtitle: "「\(archiveURL.lastPathComponent)」受密码保护。",
                    isRetry: false
                ) else { return }
                pw = entered
                activeTask = ArchiveTaskProgress(title: "正在解压 \(archiveURL.lastPathComponent)", fractionCompleted: -1)
            } catch ArchiveEngineError.wrongPassword {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: "密码错误",
                    subtitle: "请重新输入「\(archiveURL.lastPathComponent)」的解压密码。",
                    isRetry: true
                ) else { return }
                pw = entered
                activeTask = ArchiveTaskProgress(title: "正在解压 \(archiveURL.lastPathComponent)", fractionCompleted: -1)
            } catch ArchiveEngineError.cancelled {
                showToast("已取消解压")
                return
            } catch {
                showToast("解压失败：\(error.localizedDescription)")
                return
            }
        }
    }

    private func runExtractSelected(archiveURL: URL, entryPaths: [String], destination: URL) async {
        let handle = ArchiveTaskHandle()
        activeTaskHandle = handle
        activeTask = ArchiveTaskProgress(title: "正在提取 \(entryPaths.count) 个项目", fractionCompleted: -1)
        defer {
            activeTask = nil
            activeTaskHandle = nil
        }

        let expectedBytes = selectedTotalSize
        var pw = sessionPassword
        while true {
            do {
                try await SevenZipEngine.shared.extractEntries(
                    from: archiveURL,
                    entries: entryPaths,
                    destination: destination,
                    password: pw,
                    codePage: codePage,
                    explicitType: explicitArchiveType,
                    skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                    keepDirectoryStructure: true,
                    totalExpectedBytes: expectedBytes,
                    taskHandle: handle,
                    onProgress: { progress in
                        Task { @MainActor [weak self] in
                            self?.activeTask = progress
                        }
                    }
                )
                if let pw { sessionPassword = pw }
                showToast("已提取选中项到 \(destination.lastPathComponent)")
                if AppSettings.shared.revealInFinderAfterExtract {
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                }
                return
            } catch ArchiveEngineError.passwordRequired {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: "输入解压密码",
                    subtitle: "提取选中文件需要密码。",
                    isRetry: false
                ) else { return }
                pw = entered
                activeTask = ArchiveTaskProgress(title: "正在提取 \(entryPaths.count) 个项目", fractionCompleted: -1)
            } catch ArchiveEngineError.wrongPassword {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: "密码错误",
                    subtitle: "密码不正确，请重试。",
                    isRetry: true
                ) else { return }
                pw = entered
                activeTask = ArchiveTaskProgress(title: "正在提取 \(entryPaths.count) 个项目", fractionCompleted: -1)
            } catch ArchiveEngineError.cancelled {
                showToast("已取消提取")
                return
            } catch {
                showToast("提取失败：\(error.localizedDescription)")
                return
            }
        }
    }

    /// Used by `NSFilePromiseProviderDelegate` when the user drags a file/folder out of the archive table to Finder/Desktop.
    public func extractPromisedEntry(_ entry: ArchiveEntry, to destinationFileURL: URL) async throws {
        guard let archiveURL else {
            throw ArchiveEngineError.notAnArchive("未打开压缩包")
        }

        if entry.isDirectory {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ParcelZipDrag-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let subPaths = expandSelectedPathsForExtraction([entry])
            try await SevenZipEngine.shared.extractEntries(
                from: archiveURL,
                entries: subPaths,
                destination: tempDir,
                password: sessionPassword,
                codePage: codePage,
                explicitType: explicitArchiveType,
                skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                keepDirectoryStructure: true
            )
            let extractedFolder = tempDir.appendingPathComponent(entry.id)
            if FileManager.default.fileExists(atPath: destinationFileURL.path) {
                try? FileManager.default.removeItem(at: destinationFileURL)
            }
            if FileManager.default.fileExists(atPath: extractedFolder.path) {
                try FileManager.default.moveItem(at: extractedFolder, to: destinationFileURL)
            } else {
                try FileManager.default.moveItem(at: tempDir, to: destinationFileURL)
            }
        } else {
            if FileManager.default.fileExists(atPath: destinationFileURL.path) {
                try? FileManager.default.removeItem(at: destinationFileURL)
            }
            _ = try await SevenZipEngine.shared.extractSingleFileToTemp(
                from: archiveURL,
                entryPath: entry.path,
                destinationFile: destinationFileURL,
                password: sessionPassword,
                codePage: codePage,
                explicitType: explicitArchiveType
            )
        }
    }

    private func expandSelectedPathsForExtraction(_ entries: [ArchiveEntry]) -> [String] {
        var result: [String] = []
        for entry in entries {
            if entry.isDirectory {
                let prefix = entry.id + "/"
                let children = allEntries.filter { $0.id == entry.id || $0.id.hasPrefix(prefix) }.map(\.path)
                if children.isEmpty {
                    result.append(entry.path)
                } else {
                    result.append(contentsOf: children)
                }
            } else {
                result.append(entry.path)
            }
        }
        return Array(Set(result))
    }

    // MARK: - Integrity Test

    public func testCurrentArchiveIntegrity() {
        guard let archiveURL else { return }
        Task {
            let handle = ArchiveTaskHandle()
            activeTaskHandle = handle
            activeTask = ArchiveTaskProgress(title: "正在测试完整性 \(archiveURL.lastPathComponent)", fractionCompleted: -1)
            defer {
                activeTask = nil
                activeTaskHandle = nil
            }

            let expected = totalUncompressedSize
            var pw = sessionPassword
            while true {
                do {
                    let report = try await SevenZipEngine.shared.testIntegrity(
                        at: archiveURL,
                        password: pw,
                        explicitType: explicitArchiveType,
                        totalExpectedBytes: expected,
                        taskHandle: handle,
                        onProgress: { progress in
                            Task { @MainActor [weak self] in
                                self?.activeTask = progress
                            }
                        }
                    )
                    if let pw { sessionPassword = pw }
                    self.integrityReport = report
                    return
                } catch ArchiveEngineError.passwordRequired {
                    activeTask = nil
                    guard let entered = await promptForPassword(
                        title: "输入密码以测试完整性",
                        subtitle: "校验加密文件 CRC 需要密码。",
                        isRetry: false
                    ) else { return }
                    pw = entered
                    activeTask = ArchiveTaskProgress(title: "正在测试完整性 \(archiveURL.lastPathComponent)", fractionCompleted: -1)
                } catch ArchiveEngineError.wrongPassword {
                    activeTask = nil
                    guard let entered = await promptForPassword(
                        title: "密码错误",
                        subtitle: "请重新输入正确的解压密码。",
                        isRetry: true
                    ) else { return }
                    pw = entered
                    activeTask = ArchiveTaskProgress(title: "正在测试完整性 \(archiveURL.lastPathComponent)", fractionCompleted: -1)
                } catch ArchiveEngineError.cancelled {
                    showToast("已取消完整性测试")
                    return
                } catch {
                    showToast("测试失败：\(error.localizedDescription)")
                    return
                }
            }
        }
    }

    // MARK: - Edit Archive (Add / Delete / Rename)

    public func addFilesViaPanel() {
        guard isEditableArchive else {
            showToast("当前格式或伪装压缩包不支持直接修改，请先剥离伪装头修复。")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加到压缩包"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        addExternalFiles(panel.urls)
    }

    public func addExternalFiles(_ urls: [URL]) {
        guard let archiveURL, isEditableArchive else {
            showToast("当前压缩包为只读状态，无法直接添加文件。")
            return
        }
        Task {
            let handle = ArchiveTaskHandle()
            activeTaskHandle = handle
            activeTask = ArchiveTaskProgress(title: "正在添加 \(urls.count) 个文件到压缩包", fractionCompleted: -1)
            defer {
                activeTask = nil
                activeTaskHandle = nil
            }
            do {
                try await SevenZipEngine.shared.addFiles(
                    to: archiveURL,
                    files: urls,
                    targetSubdirectory: selectedDirectoryPath,
                    password: sessionPassword,
                    taskHandle: handle,
                    onProgress: { progress in
                        Task { @MainActor [weak self] in
                            self?.activeTask = progress
                        }
                    }
                )
                showToast("已添加 \(urls.count) 个项目")
                await reloadCurrentArchive()
            } catch ArchiveEngineError.cancelled {
                showToast("已取消添加")
            } catch {
                showToast("添加失败：\(error.localizedDescription)")
            }
        }
    }

    public func deleteSelectedEntries() {
        guard let archiveURL, isEditableArchive, !selectedEntries.isEmpty else { return }
        let targets = expandSelectedPathsForExtraction(selectedEntries)
        let count = selectedEntries.count

        let alert = NSAlert()
        alert.messageText = "确定从压缩包中删除选中的 \(count) 个项目？"
        alert.informativeText = "此操作将直接修改「\(archiveURL.lastPathComponent)」，无法撤销。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task {
            activeTask = ArchiveTaskProgress(title: "正在删除 \(count) 个项目", fractionCompleted: -1)
            defer { activeTask = nil }
            do {
                try await SevenZipEngine.shared.deleteEntries(
                    from: archiveURL,
                    entryPaths: targets,
                    password: sessionPassword
                )
                selectedEntryIDs = []
                showToast("已删除 \(count) 个项目")
                await reloadCurrentArchive()
            } catch {
                showToast("删除失败：\(error.localizedDescription)")
            }
        }
    }

    public func beginRenameSelectedEntry() {
        guard isEditableArchive, let entry = primarySelectedEntry else { return }
        renamePrompt = RenamePromptState(entry: entry, newName: entry.name)
    }

    public func commitRename(entry: ArchiveEntry, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let archiveURL, !trimmed.isEmpty, trimmed != entry.name, !trimmed.contains("/") else {
            renamePrompt = nil
            return
        }
        let newPath = entry.parentPath.isEmpty ? trimmed : "\(entry.parentPath)/\(trimmed)"
        renamePrompt = nil

        Task {
            activeTask = ArchiveTaskProgress(title: "正在重命名为 \(trimmed)", fractionCompleted: -1)
            defer { activeTask = nil }
            do {
                try await SevenZipEngine.shared.renameEntry(
                    in: archiveURL,
                    oldPath: entry.path,
                    newPath: newPath,
                    password: sessionPassword
                )
                showToast("已重命名为 \(trimmed)")
                await reloadCurrentArchive()
            } catch {
                showToast("重命名失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Open File Dialog & Drop Handling

    public func openArchiveViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "支持标准压缩包及未改后缀的视频种 / 图种伪装包（.mp4 / .jpg / .png 等）"
        panel.prompt = "打开"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await openArchive(url: url) }
    }

    public func openCreateArchiveSheet(with sources: [URL] = []) {
        createInitialSources = sources
        showCreateSheet = true
    }

    public func handleDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if urls.count == 1, let first = urls.first {
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir)
            if exists && !isDir.boolValue {
                if SharedConstants.isKnownArchiveURL(first) || PolyglotDetector.detect(url: first) != nil {
                    Task { await openArchive(url: first) }
                    return
                }
            }
        }

        // If an editable archive is already open, offer to add dropped files directly into it
        if isArchiveOpen && isEditableArchive {
            let alert = NSAlert()
            alert.messageText = "如何处理拖入的 \(urls.count) 个项目？"
            alert.informativeText = "你可以将它们直接添加到当前压缩包，或打包成新的压缩包。"
            alert.addButton(withTitle: "添加到当前压缩包")
            alert.addButton(withTitle: "新建压缩包…")
            alert.addButton(withTitle: "取消")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                addExternalFiles(urls)
            } else if response == .alertSecondButtonReturn {
                openCreateArchiveSheet(with: urls)
            }
        } else {
            openCreateArchiveSheet(with: urls)
        }
    }

    // MARK: - Task Cancel & Password Prompt Plumbing

    public func cancelActiveTask() {
        activeTaskHandle?.cancel()
    }

    public func promptForPassword(
        title: String,
        subtitle: String,
        isRetry: Bool,
        showSessionReuseOption: Bool = false
    ) async -> String? {
        await withCheckedContinuation { continuation in
            self.passwordContinuation = continuation
            self.passwordRequest = PendingPasswordRequest(
                title: title,
                subtitle: subtitle,
                isRetry: isRetry,
                showSessionReuseOption: showSessionReuseOption
            )
        }
    }

    public func submitPassword(_ password: String) {
        let cont = passwordContinuation
        passwordContinuation = nil
        passwordRequest = nil
        cont?.resume(returning: password)
    }

    public func cancelPasswordPrompt() {
        let cont = passwordContinuation
        passwordContinuation = nil
        passwordRequest = nil
        cont?.resume(returning: nil)
    }

    public func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastBanner = message
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            self?.toastBanner = nil
        }
    }

    private func isMacJunkPath(_ path: String) -> Bool {
        guard AppSettings.shared.skipMacJunkOnExtract else { return false }
        let parts = path.split(separator: "/")
        return parts.contains("__MACOSX") || parts.last == ".DS_Store"
    }
}

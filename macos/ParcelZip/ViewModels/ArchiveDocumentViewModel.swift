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

/// Immutable snapshot captured at drag-start so NSFilePromiseProvider never reads a mutated window state.
public struct DragPromiseSnapshot: Sendable {
    public let archiveURL: URL
    public let entry: ArchiveEntry
    public let descendantPaths: [String]
    public let password: String?
    public let codePage: CodePageOption
    public let explicitType: DetectedArchiveType?
}

public struct RepairTargetRequest: Identifiable, Sendable {
    public let id = UUID()
    public let sourceURL: URL
    public let displayName: String
    public let defaultOutputDirectory: URL
    public let detection: PolyglotDetectionResult?
    public let initialPassword: String?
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
    @Published public var searchQuery: String = "" {
        didSet {
            if oldValue != searchQuery {
                refreshPreviewForSelection()
            }
        }
    }
    @Published public var codePage: CodePageOption = .auto
    @Published public var sortColumn: ArchiveSortColumn = .name
    @Published public var sortAscending: Bool = true
    @Published public var isLoadingArchive: Bool = false
    @Published public var loadErrorMessage: String?
    @Published public var workspaceErrorMessage: String?

    // MARK: - Nested Archive Stack
    @Published public var nestedStack: [NestedArchiveFrame] = []

    // MARK: - Preview Inspector & Lightbox State
    @Published public var isPreviewVisible: Bool = AppSettings.shared.showPreviewInspectorByDefault
    @Published public var isLightboxPresented: Bool = false
    @Published public var previewFileURL: URL?
    @Published public var previewEntryID: String?
    @Published public var isLoadingPreview: Bool = false
    @Published public var previewErrorMessage: String?
    @Published public var previewNeedsPassword: Bool = false
    @Published public var previewSkippedTooLarge: Bool = false

    private static let autoPreviewRAWLimitBytes: UInt64 = 200 * 1024 * 1024       // 200 MB (high-MP camera RAW)
    private static let autoPreviewImageTextLimitBytes: UInt64 = 100 * 1024 * 1024 // 100 MB
    private static let autoPreviewMediaOtherLimitBytes: UInt64 = 50 * 1024 * 1024 // 50 MB
    private static let prefetchImageMaxBytes: UInt64 = 120 * 1024 * 1024          // 120 MB

    private static func autoPreviewLimitBytes(for entry: ArchiveEntry) -> UInt64 {
        if entry.isCameraRAWFile {
            return autoPreviewRAWLimitBytes
        }
        if entry.isImageFile || entry.isSVGFile || entry.isTextLikeFile || entry.isPDFFile || entry.isRTFFile || entry.isFontFile || entry.isOfficeDocumentFile {
            return autoPreviewImageTextLimitBytes
        }
        return autoPreviewMediaOtherLimitBytes
    }

    // MARK: - Task / Progress / Sheets
    @Published public var activeTask: ArchiveTaskProgress?
    @Published public var activeTaskCancellable: Bool = true
    @Published public var passwordRequest: PendingPasswordRequest?
    @Published public var integrityReport: IntegrityTestReport?
    @Published public var repairTargetRequest: RepairTargetRequest?
    @Published public var showCreateSheet: Bool = false
    @Published public var createInitialSources: [URL] = []
    @Published public var renamePrompt: RenamePromptState?
    @Published public var toastBanner: String?

    // Session-only password (strictly in-memory for the active archive frame; NO password manager)
    public private(set) var sessionPassword: String?

    private var openGeneration: UInt64 = 0
    private var activeTaskHandle: ArchiveTaskHandle?
    private var previewTask: Task<Void, Never>?
    private var previewLoadingSpinnerTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var quickLookTask: Task<Void, Never>?
    private var previewScratchDirectory: URL?
    private var passwordContinuation: CheckedContinuation<String?, Never>?
    private var passwordWaiters: [(request: PendingPasswordRequest, continuation: CheckedContinuation<String?, Never>)] = []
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

    public var isInsideNestedArchive: Bool {
        nestedStack.count > 1
    }

    /// Always resolves to the outermost real archive's parent folder (e.g. ~/Downloads),
    /// never the hidden temporary scratch directory!
    public var outermostArchiveParentDirectory: URL? {
        nestedStack.first?.archiveURL.deletingLastPathComponent()
            ?? archiveURL?.deletingLastPathComponent()
    }

    public var currentDisplayName: String {
        nestedStack.last?.displayName ?? archiveURL?.lastPathComponent ?? "ParcelZip"
    }

    public var isEditableArchive: Bool {
        // Nested copies live in temporary scratch storage and should never silently mutate without writing back.
        guard !isInsideNestedArchive else { return false }
        return metadata?.isEditable ?? false
    }

    public var explicitArchiveType: DetectedArchiveType? {
        if let det = metadata?.polyglotDetection?.archiveType { return det }
        if let typeStr = metadata?.archiveType { return DetectedArchiveType.fromSevenZipType(typeStr) }
        return nil
    }

    /// Detects classic single-file nested/disguised archives (e.g. mitsu008.7z containing only 圣诞树.mp4).
    public var singleNestedCandidate: ArchiveEntry? {
        let realFiles = allEntries.filter { !$0.isDirectory && !isMacJunkPath($0.normalizedPath) }
        guard realFiles.count == 1, let only = realFiles.first, only.isPotentiallyNestedArchive else {
            return nil
        }
        return only
    }

    public var smartExtractMenuTitle: String {
        guard archiveURL != nil, let outParent = outermostArchiveParentDirectory else {
            return L10n.s("智能解压到此处")
        }
        let targetName = SmartExtractService.shared.previewDestinationName(
            for: URL(fileURLWithPath: currentDisplayName),
            entries: allEntries,
            mode: .smart,
            destinationParent: outParent,
            skipMacJunk: AppSettings.shared.skipMacJunkOnExtract
        )
        return L10n.f("智能解压（→ %@）", targetName)
    }

    public var displayedEntries: [ArchiveEntry] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base: [ArchiveEntry]

        if !query.isEmpty {
            base = allEntries.filter { entry in
                !isMacJunkPath(entry.normalizedPath) &&
                (entry.name.lowercased().contains(query) || entry.normalizedPath.lowercased().contains(query))
            }
        } else {
            var directFiles: [ArchiveEntry] = []
            var folderMap: [String: ArchiveEntry] = [:]

            for entry in allEntries {
                if isMacJunkPath(entry.normalizedPath) { continue }
                if entry.parentPath == selectedDirectoryPath {
                    if entry.isDirectory {
                        folderMap[entry.normalizedPath] = entry
                    } else {
                        directFiles.append(entry)
                    }
                } else if selectedDirectoryPath.isEmpty || entry.normalizedPath.hasPrefix(selectedDirectoryPath + "/") {
                    let remainder: String
                    if selectedDirectoryPath.isEmpty {
                        remainder = entry.normalizedPath
                    } else {
                        remainder = String(entry.normalizedPath.dropFirst(selectedDirectoryPath.count + 1))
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

    public var imageEntriesInCurrentView: [ArchiveEntry] {
        displayedEntries.filter { !$0.isDirectory && $0.isImageFile }
    }

    public var selectedEntries: [ArchiveEntry] {
        guard !selectedEntryIDs.isEmpty else { return [] }
        let lookup = Dictionary(displayedEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
        allEntries.filter { !$0.isDirectory && !isMacJunkPath($0.normalizedPath) }.count
    }

    public var totalUncompressedSize: UInt64 {
        allEntries.reduce(0) { acc, entry in
            guard !entry.isDirectory else { return acc }
            let (sum, ov) = acc.addingReportingOverflow(entry.size)
            return ov ? UInt64.max : sum
        }
    }

    public var selectedTotalSize: UInt64 {
        selectedEntries.reduce(0) { acc, entry in
            guard !entry.isDirectory else { return acc }
            let (sum, ov) = acc.addingReportingOverflow(entry.size)
            return ov ? UInt64.max : sum
        }
    }

    // MARK: - Open, Reload & Transactional Nested Stack

    public func openArchive(url: URL, initialPassword: String? = nil) async {
        openGeneration &+= 1
        let gen = openGeneration

        isLoadingArchive = true
        loadErrorMessage = nil
        workspaceErrorMessage = nil
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()

        do {
            let (meta, entries, resolvedPW) = try await loadWithPasswordLoop(
                url: url,
                codePage: codePage,
                startingPassword: initialPassword
            )
            guard openGeneration == gen else { return }

            // Release any scratch directories owned by the previous nested stack before replacing!
            releaseAllScratchFromStack()

            let rootFrame = NestedArchiveFrame(
                displayName: url.lastPathComponent,
                archiveURL: url,
                sourceEntryPath: nil,
                password: resolvedPW,
                isDisguised: meta.polyglotDetection?.isDisguised ?? (meta.payloadOffset > 0),
                isZip64: meta.isZip64,
                formatLabel: meta.archiveType.uppercased()
            )
            nestedStack = [rootFrame]
            commitOpenedArchive(url: url, metadata: meta, entries: entries, password: resolvedPW, restoreDirectory: nil, restoreSelection: [])
            isLoadingArchive = false
        } catch ArchiveEngineError.cancelled {
            if openGeneration == gen { isLoadingArchive = false }
        } catch {
            if openGeneration == gen {
                isLoadingArchive = false
                if isArchiveOpen {
                    workspaceErrorMessage = L10n.f("无法打开「%@」：%@", url.lastPathComponent, error.localizedDescription)
                } else {
                    loadErrorMessage = error.localizedDescription
                }
            }
        }
    }

    public func reloadCurrentArchive() async {
        guard let url = archiveURL else { return }
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()
        quickLookTask?.cancel()
        openGeneration &+= 1
        let gen = openGeneration
        let previousDir = selectedDirectoryPath
        let previousSel = selectedEntryIDs

        isLoadingArchive = true
        workspaceErrorMessage = nil
        do {
            let (meta, entries, resolvedPW) = try await loadWithPasswordLoop(
                url: url,
                codePage: codePage,
                startingPassword: sessionPassword
            )
            guard openGeneration == gen else { return }
            commitOpenedArchive(
                url: url,
                metadata: meta,
                entries: entries,
                password: resolvedPW,
                restoreDirectory: previousDir,
                restoreSelection: previousSel
            )
            isLoadingArchive = false
        } catch ArchiveEngineError.cancelled {
            if openGeneration == gen { isLoadingArchive = false }
        } catch {
            if openGeneration == gen {
                isLoadingArchive = false
                workspaceErrorMessage = L10n.f("重新加载失败：%@", error.localizedDescription)
            }
        }
    }

    private func commitOpenedArchive(
        url: URL,
        metadata meta: ArchiveMetadata,
        entries: [ArchiveEntry],
        password: String?,
        restoreDirectory: String?,
        restoreSelection: Set<String>
    ) {
        self.archiveURL = url
        self.metadata = meta
        self.allEntries = entries
        self.sessionPassword = password
        if !nestedStack.isEmpty {
            nestedStack[nestedStack.count - 1].password = password
        }
        let treeRootName = nestedStack.last?.displayName ?? url.lastPathComponent
        self.rootDirectoryNode = ArchiveDirectoryNode.buildTree(from: entries, rootName: treeRootName)
        self.searchQuery = ""
        self.workspaceErrorMessage = nil
        self.loadErrorMessage = nil
        self.previewFileURL = nil
        self.previewEntryID = nil
        self.previewErrorMessage = nil
        self.previewNeedsPassword = false
        self.previewSkippedTooLarge = false
        self.isLightboxPresented = false

        if let restoreDirectory {
            self.selectedDirectoryPath = restoreDirectory
        } else if let root = self.rootDirectoryNode,
                  root.children.count == 1,
                  root.directFileCount == 0 {
            self.selectedDirectoryPath = root.children[0].fullPath
        } else {
            self.selectedDirectoryPath = ""
        }
        self.selectedEntryIDs = restoreSelection
        refreshPreviewForSelection()
    }

    public func setCodePage(_ newCodePage: CodePageOption) {
        guard codePage != newCodePage else { return }
        codePage = newCodePage
        Task { await reloadCurrentArchive() }
    }

    private func loadWithPasswordLoop(
        url: URL,
        codePage: CodePageOption,
        startingPassword: String?
    ) async throws -> (ArchiveMetadata, [ArchiveEntry], String?) {
        var pw = startingPassword
        while true {
            do {
                let result = try await SevenZipEngine.shared.listArchive(
                    at: url,
                    password: pw,
                    codePage: codePage,
                    explicitType: nil
                )
                return (result.metadata, result.entries, pw)
            } catch ArchiveEngineError.passwordRequired {
                guard let entered = await promptForPassword(
                    title: L10n.s("打开加密压缩包"),
                    subtitle: L10n.f("「%@」已加密文件名，请输入密码查看内容。", url.lastPathComponent),
                    isRetry: false
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
            } catch ArchiveEngineError.wrongPassword {
                guard let entered = await promptForPassword(
                    title: L10n.s("密码不正确"),
                    subtitle: L10n.f("请重新输入「%@」的解压密码。", url.lastPathComponent),
                    isRetry: true
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
            }
        }
    }

    // MARK: - Selection, Navigation & Nested Drill-Down

    public func updateSelection(_ ids: Set<String>) {
        selectedEntryIDs = ids
        refreshPreviewForSelection()
    }

    public func navigateToDirectory(_ path: String) {
        searchQuery = ""
        selectedDirectoryPath = path
        selectedEntryIDs = []
        isLightboxPresented = false
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()
        isLoadingPreview = false
        previewFileURL = nil
        previewEntryID = nil
        previewErrorMessage = nil
        previewNeedsPassword = false
        previewSkippedTooLarge = false
    }

    public func navigateUpDirectoryOrLayer() {
        if !selectedDirectoryPath.isEmpty {
            if let lastSlash = selectedDirectoryPath.lastIndex(of: "/") {
                navigateToDirectory(String(selectedDirectoryPath[..<lastSlash]))
            } else {
                navigateToDirectory("")
            }
        } else if nestedStack.count > 1 {
            navigateToNestedFrame(at: nestedStack.count - 2)
        }
    }

    public func handleDoubleClick(on entry: ArchiveEntry) {
        if entry.isDirectory {
            navigateToDirectory(entry.normalizedPath)
            return
        }
        if entry.isPotentiallyNestedArchive {
            Task { await drillIntoNestedArchive(entry, fallbackToQuickLook: true) }
        } else {
            Task { await toggleQuickLookForSelected() }
        }
    }

    /// Transactional nested archive drill-down:
    /// 1) Pre-checks disk space, 2) Extracts into owned scratch dir with live progress & cancel,
    /// 3) Detects polyglot off-main-actor & lists child archive, 4) ONLY commits stack frame AFTER child succeeds!
    public func drillIntoNestedArchive(_ entry: ArchiveEntry, fallbackToQuickLook: Bool = false) async {
        guard let currentArchiveURL = archiveURL else { return }
        let startGeneration = openGeneration

        // Check disk space upfront before touching disk
        let space = NestedWorkspaceManager.shared.checkDiskSpace(requiredBytes: entry.size)
        if !space.isSufficient {
            workspaceErrorMessage = ArchiveEngineError.insufficientDiskSpace(
                required: space.requiredBytes,
                available: space.availableBytes
            ).localizedDescription
            return
        }

        var ownedScratchDir: URL?
        var committedToStack = false
        defer {
            if !committedToStack, let scratch = ownedScratchDir {
                NestedWorkspaceManager.shared.releaseScratchDirectory(scratch)
            }
        }

        do {
            let scratchDir = try NestedWorkspaceManager.shared.allocateScratchDirectory(requiredBytes: entry.size)
            ownedScratchDir = scratchDir

            let extractedFile = try await extractEntryIntoScratch(
                entry: entry,
                archiveURL: currentArchiveURL,
                scratchDir: scratchDir
            )
            guard openGeneration == startGeneration, self.archiveURL == currentArchiveURL else { return }

            // Off-main-actor polyglot detection
            let det = await Task.detached(priority: .userInitiated) {
                PolyglotDetector.detect(url: extractedFile)
            }.value
            guard openGeneration == startGeneration, self.archiveURL == currentArchiveURL else { return }
            let isArchive = det != nil || SharedConstants.isKnownArchiveURL(extractedFile)

            if !isArchive {
                if fallbackToQuickLook {
                    // Keep file briefly? Better: move to preview cache or show directly if small
                    if entry.size <= Self.autoPreviewImageTextLimitBytes,
                       let cached = try? await PreviewCacheManager.shared.cachedFileURL(
                           for: currentArchiveURL,
                           entry: entry,
                           password: sessionPassword,
                           codePage: codePage,
                           explicitType: explicitArchiveType
                       ) {
                        QuickLookCoordinator.shared.showPreview(url: cached, title: entry.name)
                    } else {
                        showToast(L10n.f("「%@」不是嵌套压缩包", entry.name))
                    }
                } else {
                    showToast(L10n.f("「%@」不是有效的嵌套压缩包", entry.name))
                }
                return
            }

            // Open child archive BEFORE mutating stack!
            openGeneration &+= 1
            let gen = openGeneration
            isLoadingArchive = true
            let (childMeta, childEntries, childPW) = try await loadWithPasswordLoop(
                url: extractedFile,
                codePage: codePage,
                startingPassword: nil
            )
            guard openGeneration == gen else {
                return
            }

            // Save current frame's folder & selection before pushing child
            if !nestedStack.isEmpty {
                nestedStack[nestedStack.count - 1].savedDirectoryPath = selectedDirectoryPath
                nestedStack[nestedStack.count - 1].savedSelectedIDs = selectedEntryIDs
                nestedStack[nestedStack.count - 1].password = sessionPassword
            }

            let nextFrame = NestedArchiveFrame(
                displayName: entry.name,
                archiveURL: extractedFile,
                sourceEntryPath: entry.path,
                password: childPW,
                ownedScratchDirectory: scratchDir,
                isDisguised: childMeta.polyglotDetection?.isDisguised ?? (childMeta.payloadOffset > 0),
                isZip64: childMeta.isZip64,
                formatLabel: childMeta.archiveType.uppercased()
            )
            nestedStack.append(nextFrame)
            committedToStack = true
            commitOpenedArchive(
                url: extractedFile,
                metadata: childMeta,
                entries: childEntries,
                password: childPW,
                restoreDirectory: nil,
                restoreSelection: []
            )
            isLoadingArchive = false
            showToast(L10n.f("已穿透第 %d 层：%@", nestedStack.count, entry.name))
        } catch ArchiveEngineError.cancelled {
            isLoadingArchive = false
            showToast(L10n.s("已取消穿透打开"))
        } catch {
            isLoadingArchive = false
            workspaceErrorMessage = L10n.f("无法穿透打开「%@」：%@", entry.name, error.localizedDescription)
        }
    }

    public func navigateToNestedFrame(at index: Int) {
        guard index >= 0 && index < nestedStack.count - 1 else { return }
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()
        quickLookTask?.cancel()
        let target = nestedStack[index]
        let poppedFrames = Array(nestedStack[(index + 1)...])
        nestedStack = Array(nestedStack.prefix(index + 1))

        // Immediately release temporary multi-GB scratch directories of popped deeper layers!
        for frame in poppedFrames {
            if let scratch = frame.ownedScratchDirectory {
                NestedWorkspaceManager.shared.releaseScratchDirectory(scratch)
            }
        }

        Task {
            openGeneration &+= 1
            let gen = openGeneration
            isLoadingArchive = true
            do {
                let (meta, entries, resolvedPW) = try await loadWithPasswordLoop(
                    url: target.archiveURL,
                    codePage: codePage,
                    startingPassword: target.password
                )
                guard openGeneration == gen else { return }
                commitOpenedArchive(
                    url: target.archiveURL,
                    metadata: meta,
                    entries: entries,
                    password: resolvedPW,
                    restoreDirectory: target.savedDirectoryPath,
                    restoreSelection: target.savedSelectedIDs
                )
                isLoadingArchive = false
            } catch {
                if openGeneration == gen {
                    isLoadingArchive = false
                    workspaceErrorMessage = L10n.f("返回上一层失败：%@", error.localizedDescription)
                }
            }
        }
    }

    /// One-click Recursive Unpack ("一键穿透解压到底")!
    public func recursiveExtractCurrentArchive() {
        guard let archiveURL, let destinationParent = outermostArchiveParentDirectory else { return }
        Task {
            let handle = ArchiveTaskHandle()
            activeTaskHandle = handle
            activeTaskCancellable = true
            activeTask = ArchiveTaskProgress(title: L10n.f("正在一键穿透解压 %@", currentDisplayName), fractionCompleted: -1)
            defer {
                activeTask = nil
                activeTaskHandle = nil
            }
            do {
                let report = try await NestedWorkspaceManager.shared.recursiveExtract(
                    from: archiveURL,
                    destinationParent: destinationParent,
                    initialPassword: sessionPassword,
                    codePage: codePage,
                    skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                    conflictPolicy: AppSettings.shared.extractConflictPolicy,
                    taskHandle: handle,
                    passwordProvider: { [weak self] archiveName, isRetry in
                        guard let self else { return nil }
                        return await self.promptForPassword(
                            title: isRetry ? L10n.s("密码错误，请重试") : L10n.s("穿透解压需要密码"),
                            subtitle: L10n.f("内层压缩包「%@」受密码保护。", archiveName),
                            isRetry: isRetry
                        )
                    },
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.activeTask = progress
                        }
                    }
                )
                let chain = report.layersTraversed.joined(separator: " → ")
                showToast(L10n.f("穿透解压完成（%d 层 · %d 个文件）：%@", report.layersTraversed.count, report.extractedFileCount, report.outputURL.lastPathComponent))
                if AppSettings.shared.revealInFinderAfterExtract {
                    NSWorkspace.shared.activateFileViewerSelecting([report.outputURL])
                }
                _ = chain
            } catch ArchiveEngineError.cancelled {
                showToast(L10n.s("已取消穿透解压"))
            } catch {
                workspaceErrorMessage = L10n.f("穿透解压失败：%@", error.localizedDescription)
            }
        }
    }

    /// Export current nested layer file directly to user-chosen location (anchored to outermost original archive folder).
    public func exportCurrentNestedLayer() {
        guard let currentURL = archiveURL, let defaultParent = outermostArchiveParentDirectory else { return }
        let panel = NSSavePanel()
        panel.directoryURL = defaultParent
        panel.nameFieldStringValue = currentDisplayName
        panel.prompt = L10n.s("导出此层")
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        Task {
            activeTaskCancellable = false
            activeTask = ArchiveTaskProgress(title: L10n.f("正在导出 %@", currentDisplayName), fractionCompleted: -1)
            defer { activeTask = nil }
            do {
                try await Task.detached(priority: .userInitiated) {
                    let fm = FileManager.default
                    if fm.fileExists(atPath: dest.path) {
                        try fm.removeItem(at: dest)
                    }
                    try fm.copyItem(at: currentURL, to: dest)
                }.value
                showToast(L10n.f("已导出到：%@", dest.lastPathComponent))
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                workspaceErrorMessage = L10n.f("导出失败：%@", error.localizedDescription)
            }
        }
    }

    public func openRepairSheetForCurrentArchive() {
        guard let url = archiveURL else { return }
        repairTargetRequest = RepairTargetRequest(
            sourceURL: url,
            displayName: currentDisplayName,
            defaultOutputDirectory: outermostArchiveParentDirectory ?? url.deletingLastPathComponent(),
            detection: metadata?.polyglotDetection ?? PolyglotDetector.detect(url: url),
            initialPassword: sessionPassword
        )
    }

    public func openRepairSheetForExternalURL(_ url: URL) {
        repairTargetRequest = RepairTargetRequest(
            sourceURL: url,
            displayName: url.lastPathComponent,
            defaultOutputDirectory: url.deletingLastPathComponent(),
            detection: PolyglotDetector.detect(url: url),
            initialPassword: nil
        )
    }

    public func cleanupAllOwnedScratchDirectories() {
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()
        quickLookTask?.cancel()
        activeTaskHandle?.cancel()
        cancelAllPasswordPrompts()
        releasePreviewScratchDirectory()
        releaseAllScratchFromStack()
    }

    private func releasePreviewScratchDirectory() {
        if let dir = previewScratchDirectory {
            previewScratchDirectory = nil
            NestedWorkspaceManager.shared.releaseScratchDirectory(dir)
        }
    }

    private func releaseAllScratchFromStack() {
        for frame in nestedStack {
            if let scratch = frame.ownedScratchDirectory {
                NestedWorkspaceManager.shared.releaseScratchDirectory(scratch)
            }
        }
    }

    private func extractEntryIntoScratch(entry: ArchiveEntry, archiveURL: URL, scratchDir: URL) async throws -> URL {
        let handle = ArchiveTaskHandle()
        activeTaskHandle = handle
        activeTaskCancellable = true
        activeTask = ArchiveTaskProgress(
            title: L10n.f("正在提取 %@（%@）", entry.name, formatByteCount(entry.size)),
            fractionCompleted: -1,
            currentItem: entry.path
        )
        defer {
            activeTask = nil
            activeTaskHandle = nil
        }

        var pw = sessionPassword
        while true {
            do {
                try await SevenZipEngine.shared.extractEntries(
                    from: archiveURL,
                    entries: [entry.path],
                    destination: scratchDir,
                    password: pw,
                    codePage: codePage,
                    explicitType: explicitArchiveType,
                    skipMacJunk: false,
                    keepDirectoryStructure: false,
                    totalExpectedBytes: entry.size,
                    taskHandle: handle,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.activeTask = progress
                        }
                    }
                )
                if let pw {
                    sessionPassword = pw
                    if !nestedStack.isEmpty { nestedStack[nestedStack.count - 1].password = pw }
                }
                let candidate = scratchDir.appendingPathComponent(entry.name)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
                if let first = try? FileManager.default.contentsOfDirectory(at: scratchDir, includingPropertiesForKeys: nil).first {
                    return first
                }
                throw ArchiveEngineError.notAnArchive(entry.name)
            } catch ArchiveEngineError.passwordRequired {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: L10n.s("输入压缩包密码"),
                    subtitle: L10n.f("提取「%@」需要密码（仅本次会话有效）。", entry.name),
                    isRetry: false
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
                activeTask = ArchiveTaskProgress(title: L10n.f("正在提取 %@", entry.name), fractionCompleted: -1)
            } catch ArchiveEngineError.wrongPassword {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: L10n.s("密码错误"),
                    subtitle: L10n.f("请重新输入密码以提取「%@」。", entry.name),
                    isRetry: true
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
                activeTask = ArchiveTaskProgress(title: L10n.f("正在提取 %@", entry.name), fractionCompleted: -1)
            }
        }
    }

    // MARK: - Preview, Image Sequence & Adjacent Prefetch

    public func refreshPreviewForSelection(forceLargeFile: Bool = false) {
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()
        releasePreviewScratchDirectory()
        guard (isPreviewVisible || isLightboxPresented),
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

        let limit = Self.autoPreviewLimitBytes(for: entry)
        if !forceLargeFile && entry.size > limit {
            isLoadingPreview = false
            previewFileURL = nil
            previewEntryID = entry.id
            previewErrorMessage = nil
            previewNeedsPassword = false
            previewSkippedTooLarge = true
            return
        }

        if entry.isEncrypted && (sessionPassword == nil || sessionPassword?.isEmpty == true) {
            isLoadingPreview = false
            previewFileURL = nil
            previewEntryID = entry.id
            previewErrorMessage = nil
            previewSkippedTooLarge = false
            previewNeedsPassword = true
            return
        }

        let pw = sessionPassword
        let cp = codePage
        let explicit = explicitArchiveType

        // Zero-latency synchronous fast path: if already extracted in disk cache, commit in the same tick!
        if let existing = PreviewCacheManager.shared.existingCachedFileURL(
            for: archiveURL,
            entry: entry,
            password: pw,
            codePage: cp,
            explicitType: explicit
        ) {
            previewNeedsPassword = false
            previewSkippedTooLarge = false
            previewErrorMessage = nil
            isLoadingPreview = false
            previewEntryID = entry.id
            previewFileURL = existing
            if entry.isImageFile {
                prefetchAdjacentImages(around: entry, archiveURL: archiveURL, password: pw, codePage: cp, explicitType: explicit)
            }
            return
        }

        // Stale-while-revalidate: keep the currently displayed preview visible while extracting
        // so switching files never flashes a blank white screen or spinner for fast extractions.
        let hadExistingPreview = (previewFileURL != nil)
        previewNeedsPassword = false
        previewSkippedTooLarge = false
        previewErrorMessage = nil
        if !hadExistingPreview {
            previewEntryID = entry.id
            isLoadingPreview = true
        } else {
            isLoadingPreview = false
            previewLoadingSpinnerTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                self?.isLoadingPreview = true
            }
        }

        previewTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000)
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
                self?.previewLoadingSpinnerTask?.cancel()
                self?.previewEntryID = entry.id
                self?.previewFileURL = cached
                self?.isLoadingPreview = false
                self?.previewErrorMessage = nil
                self?.previewNeedsPassword = false
                self?.previewSkippedTooLarge = false

                // Silently prefetch & pre-decode adjacent images for zero-latency photo flipping!
                if entry.isImageFile {
                    self?.prefetchAdjacentImages(around: entry, archiveURL: archiveURL, password: pw, codePage: cp, explicitType: explicit)
                }
            } catch ArchiveEngineError.passwordRequired, ArchiveEngineError.wrongPassword {
                guard !Task.isCancelled else { return }
                self?.previewLoadingSpinnerTask?.cancel()
                self?.sessionPassword = nil
                self?.previewEntryID = entry.id
                self?.previewFileURL = nil
                self?.isLoadingPreview = false
                self?.previewNeedsPassword = true
                self?.previewErrorMessage = L10n.s("密码错误或需要密码才能预览此文件")
            } catch {
                guard !Task.isCancelled else { return }
                self?.previewLoadingSpinnerTask?.cancel()
                self?.previewEntryID = entry.id
                self?.previewFileURL = nil
                self?.isLoadingPreview = false
                self?.previewErrorMessage = error.localizedDescription
            }
        }
    }

    private func prefetchAdjacentImages(
        around entry: ArchiveEntry,
        archiveURL: URL,
        password: String?,
        codePage: CodePageOption,
        explicitType: DetectedArchiveType?
    ) {
        let images = imageEntriesInCurrentView
        guard let idx = images.firstIndex(where: { $0.id == entry.id }) else { return }
        var neighbors: [ArchiveEntry] = []
        if idx + 1 < images.count { neighbors.append(images[idx + 1]) }
        if idx - 1 >= 0 { neighbors.append(images[idx - 1]) }
        if idx + 2 < images.count { neighbors.append(images[idx + 2]) }
        let eligible = neighbors.filter { $0.size <= Self.prefetchImageMaxBytes }
        guard !eligible.isEmpty else { return }

        prefetchTask?.cancel()
        prefetchTask = Task.detached(priority: .utility) {
            for item in eligible {
                guard !Task.isCancelled else { return }
                if let cached = try? await PreviewCacheManager.shared.cachedFileURL(
                    for: archiveURL,
                    entry: item,
                    password: password,
                    codePage: codePage,
                    explicitType: explicitType
                ) {
                    guard !Task.isCancelled else { return }
                    _ = PreviewInspectorView.decodeAndCacheDisplayImage(
                        at: cached,
                        maxPixelSize: 2200,
                        isRAW: item.isCameraRAWFile,
                        checkAnimated: item.isAnimatedImageCandidate
                    )
                }
            }
        }
    }

    public func forcePreviewSelected() {
        guard let archiveURL, let entry = primarySelectedEntry, !entry.isDirectory else { return }
        let space = NestedWorkspaceManager.shared.checkDiskSpace(requiredBytes: entry.size)
        if !space.isSufficient {
            workspaceErrorMessage = ArchiveEngineError.insufficientDiskSpace(
                required: space.requiredBytes,
                available: space.availableBytes
            ).localizedDescription
            return
        }
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        previewSkippedTooLarge = false
        previewErrorMessage = nil
        isLoadingPreview = true
        previewTask = Task { [weak self] in
            guard let self else { return }
            self.releasePreviewScratchDirectory()
            var allocatedScratch: URL?
            var succeeded = false
            defer {
                if !succeeded, let allocatedScratch {
                    NestedWorkspaceManager.shared.releaseScratchDirectory(allocatedScratch)
                }
            }
            do {
                let scratchDir = try NestedWorkspaceManager.shared.allocateScratchDirectory(requiredBytes: entry.size)
                allocatedScratch = scratchDir
                let url = try await self.extractEntryIntoScratch(entry: entry, archiveURL: archiveURL, scratchDir: scratchDir)
                guard !Task.isCancelled,
                      self.archiveURL == archiveURL,
                      self.primarySelectedEntry?.id == entry.id else {
                    return
                }
                self.previewScratchDirectory = scratchDir
                succeeded = true
                self.previewSkippedTooLarge = false
                self.previewNeedsPassword = false
                self.previewErrorMessage = nil
                self.isLoadingPreview = false
                self.previewEntryID = entry.id
                self.previewFileURL = url
            } catch ArchiveEngineError.cancelled {
                if self.primarySelectedEntry?.id == entry.id {
                    self.isLoadingPreview = false
                    self.previewSkippedTooLarge = true
                }
                self.showToast(L10n.s("已取消提取预览"))
            } catch {
                if !Task.isCancelled && self.primarySelectedEntry?.id == entry.id {
                    self.isLoadingPreview = false
                    self.previewErrorMessage = error.localizedDescription
                }
            }
        }
    }

    public func unlockAndPreviewSelected() {
        Task {
            guard archiveURL != nil, let entry = primarySelectedEntry else { return }
            guard let pw = await promptForPassword(
                title: L10n.s("输入密码以预览文件"),
                subtitle: L10n.f("「%@」位于加密压缩包内，密码仅在当前窗口会话中生效。", entry.name),
                isRetry: previewErrorMessage != nil
            ) else { return }
            sessionPassword = pw
            if !nestedStack.isEmpty {
                nestedStack[nestedStack.count - 1].password = pw
            }
            refreshPreviewForSelection()
        }
    }

    public func selectPreviousPreviewItem() {
        // When browsing an image inside a folder with images, walk the image sequence cleanly!
        if let current = primarySelectedEntry, current.isImageFile {
            let images = imageEntriesInCurrentView
            if let idx = images.firstIndex(where: { $0.id == current.id }), idx > 0 {
                updateSelection([images[idx - 1].id])
                return
            }
        }
        let items = displayedEntries.filter { !$0.isDirectory }
        guard !items.isEmpty else { return }
        guard let current = primarySelectedEntry,
              let idx = items.firstIndex(where: { $0.id == current.id }) else {
            updateSelection([items[0].id])
            return
        }
        updateSelection([items[max(0, idx - 1)].id])
    }

    public func selectNextPreviewItem() {
        if let current = primarySelectedEntry, current.isImageFile {
            let images = imageEntriesInCurrentView
            if let idx = images.firstIndex(where: { $0.id == current.id }), idx + 1 < images.count {
                updateSelection([images[idx + 1].id])
                return
            }
        }
        let items = displayedEntries.filter { !$0.isDirectory }
        guard !items.isEmpty else { return }
        guard let current = primarySelectedEntry,
              let idx = items.firstIndex(where: { $0.id == current.id }) else {
            updateSelection([items[0].id])
            return
        }
        updateSelection([items[min(items.count - 1, idx + 1)].id])
    }

    public func toggleLightboxForSelected() {
        if isLightboxPresented {
            isLightboxPresented = false
            if !isPreviewVisible {
                previewTask?.cancel()
                previewLoadingSpinnerTask?.cancel()
                prefetchTask?.cancel()
            }
            return
        }
        guard archiveURL != nil,
              let entry = primarySelectedEntry,
              !entry.isDirectory else { return }

        isLightboxPresented = true
        if previewEntryID != entry.id || previewFileURL == nil {
            refreshPreviewForSelection()
        }
    }

    public func toggleQuickLookForSelected() async {
        if QuickLookCoordinator.shared.isVisible {
            quickLookTask?.cancel()
            QuickLookCoordinator.shared.close()
            return
        }
        guard let archiveURL,
              let entry = primarySelectedEntry,
              !entry.isDirectory else { return }

        // Respect large-file guard on Spacebar too!
        let limit = Self.autoPreviewLimitBytes(for: entry)
        if entry.size > limit {
            showToast(L10n.f("「%@」体积达 %@，请在右侧预览卡片中确认提取或穿透打开", entry.name, formatByteCount(entry.size)))
            if !isPreviewVisible {
                isPreviewVisible = true
                refreshPreviewForSelection()
            }
            return
        }

        quickLookTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let cached = try await self.ensureSmallCachedFile(for: entry, archiveURL: archiveURL)
                guard !Task.isCancelled,
                      self.archiveURL == archiveURL,
                      self.primarySelectedEntry?.id == entry.id,
                      !self.isLightboxPresented else {
                    return
                }
                QuickLookCoordinator.shared.showPreview(url: cached, title: entry.name)
            } catch ArchiveEngineError.cancelled {
                return
            } catch {
                if !Task.isCancelled {
                    self.showToast(L10n.f("快速查看失败：%@", error.localizedDescription))
                }
            }
        }
        quickLookTask = task
        await task.value
    }

    private func ensureSmallCachedFile(for entry: ArchiveEntry, archiveURL: URL) async throws -> URL {
        var pw = sessionPassword
        while true {
            do {
                let url = try await PreviewCacheManager.shared.cachedFileURL(
                    for: archiveURL,
                    entry: entry,
                    password: pw,
                    codePage: codePage,
                    explicitType: explicitArchiveType
                )
                if let pw {
                    sessionPassword = pw
                    if !nestedStack.isEmpty { nestedStack[nestedStack.count - 1].password = pw }
                }
                return url
            } catch ArchiveEngineError.passwordRequired {
                guard let entered = await promptForPassword(
                    title: L10n.s("输入压缩包密码"),
                    subtitle: L10n.f("提取「%@」需要密码（仅本次会话有效）。", entry.name),
                    isRetry: false
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
            } catch ArchiveEngineError.wrongPassword {
                guard let entered = await promptForPassword(
                    title: L10n.s("密码错误"),
                    subtitle: L10n.f("请重新输入密码以提取「%@」。", entry.name),
                    isRetry: true
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
            }
        }
    }

    // MARK: - Extraction Actions (Anchored to Outermost Archive Folder!)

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
        panel.prompt = selectedOnly ? L10n.s("提取选中项到此处") : L10n.s("解压到此处")
        panel.directoryURL = outermostArchiveParentDirectory ?? archiveURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        if selectedOnly && !selectedEntries.isEmpty {
            let entriesToExtract = expandSelectedEntriesForExtraction(selectedEntries)
            Task { await runExtractSelected(archiveURL: archiveURL, entries: entriesToExtract, destination: dest) }
        } else {
            Task { await runExtract(archiveURL: archiveURL, mode: .toCustom(dest)) }
        }
    }

    private func runExtract(archiveURL: URL, mode: ExtractMode) async {
        let handle = ArchiveTaskHandle()
        activeTaskHandle = handle
        activeTaskCancellable = true
        activeTask = ArchiveTaskProgress(title: L10n.f("正在解压 %@", currentDisplayName), fractionCompleted: -1)
        defer {
            activeTask = nil
            activeTaskHandle = nil
        }

        let destinationParent = outermostArchiveParentDirectory ?? archiveURL.deletingLastPathComponent()
        let initialPW = sessionPassword
        do {
            let report = try await NestedWorkspaceManager.shared.recursiveExtract(
                from: archiveURL,
                destinationParent: destinationParent,
                mode: mode,
                initialPassword: initialPW,
                codePage: codePage,
                skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                conflictPolicy: AppSettings.shared.extractConflictPolicy,
                taskHandle: handle,
                passwordProvider: { [weak self] archiveName, isRetry in
                    await Task { @MainActor [weak self] () -> String? in
                        guard let self else { return nil }
                        self.activeTask = nil
                        let entered = await self.promptForPassword(
                            title: isRetry ? L10n.s("密码错误") : L10n.s("输入解压密码"),
                            subtitle: isRetry
                                ? L10n.f("请重新输入「%@」的解压密码。", archiveName)
                                : L10n.f("「%@」受密码保护。", archiveName),
                            isRetry: isRetry
                        )
                        if let entered {
                            if archiveName == archiveURL.lastPathComponent {
                                self.sessionPassword = entered
                                if !self.nestedStack.isEmpty {
                                    self.nestedStack[self.nestedStack.count - 1].password = entered
                                }
                            }
                            self.activeTask = ArchiveTaskProgress(title: L10n.f("正在解压 %@", archiveName), fractionCompleted: -1)
                        }
                        return entered
                    }.value
                },
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.activeTask = progress
                    }
                }
            )
            if report.layersTraversed.count > 1 {
                showToast(L10n.f("穿透解压完成（%d 层 · %d 个文件）：%@", report.layersTraversed.count, report.extractedFileCount, report.outputURL.lastPathComponent))
            } else {
                showToast(L10n.f("解压完成：%@", report.outputURL.lastPathComponent))
            }
            if AppSettings.shared.revealInFinderAfterExtract {
                NSWorkspace.shared.activateFileViewerSelecting([report.outputURL])
            }
        } catch ArchiveEngineError.cancelled {
            showToast(L10n.s("已取消解压"))
        } catch {
            workspaceErrorMessage = L10n.f("解压失败：%@", error.localizedDescription)
        }
    }

    private func runExtractSelected(archiveURL: URL, entries: [ArchiveEntry], destination: URL) async {
        let handle = ArchiveTaskHandle()
        activeTaskHandle = handle
        activeTaskCancellable = true
        activeTask = ArchiveTaskProgress(title: L10n.f("正在提取 %d 个项目", entries.count), fractionCompleted: -1)
        defer {
            activeTask = nil
            activeTaskHandle = nil
        }

        var pw = sessionPassword
        while true {
            do {
                _ = try await SmartExtractService.shared.extractSelectedEntries(
                    archiveURL: archiveURL,
                    entries: entries,
                    destinationDirectory: destination,
                    password: pw,
                    codePage: codePage,
                    explicitType: explicitArchiveType,
                    skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                    conflictPolicy: AppSettings.shared.extractConflictPolicy,
                    taskHandle: handle,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.activeTask = progress
                        }
                    }
                )
                if let pw, self.archiveURL == archiveURL {
                    sessionPassword = pw
                    if !nestedStack.isEmpty { nestedStack[nestedStack.count - 1].password = pw }
                }
                showToast(L10n.f("已提取选中项到 %@", destination.lastPathComponent))
                if AppSettings.shared.revealInFinderAfterExtract {
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                }
                return
            } catch ArchiveEngineError.passwordRequired {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: L10n.s("输入解压密码"),
                    subtitle: L10n.s("提取选中文件需要密码。"),
                    isRetry: false
                ) else { return }
                pw = entered
                activeTask = ArchiveTaskProgress(title: L10n.f("正在提取 %d 个项目", entries.count), fractionCompleted: -1)
            } catch ArchiveEngineError.wrongPassword {
                activeTask = nil
                guard let entered = await promptForPassword(
                    title: L10n.s("密码错误"),
                    subtitle: L10n.s("密码不正确，请重试。"),
                    isRetry: true
                ) else { return }
                pw = entered
                activeTask = ArchiveTaskProgress(title: L10n.f("正在提取 %d 个项目", entries.count), fractionCompleted: -1)
            } catch ArchiveEngineError.cancelled {
                showToast(L10n.s("已取消提取"))
                return
            } catch {
                workspaceErrorMessage = L10n.f("提取失败：%@", error.localizedDescription)
                return
            }
        }
    }

    // MARK: - Safe Drag-Out Extraction (Immutable Snapshot + Staged Publish + Encrypted Password Prompt)

    public func makeDragSnapshot(for entry: ArchiveEntry) -> DragPromiseSnapshot? {
        guard let archiveURL else { return nil }
        let safeName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeName.isEmpty, safeName != ".", safeName != "..", !safeName.contains("/") else { return nil }
        return DragPromiseSnapshot(
            archiveURL: archiveURL,
            entry: entry,
            descendantPaths: entry.isDirectory ? expandSelectedPathsForExtraction([entry]) : [entry.path],
            password: sessionPassword,
            codePage: codePage,
            explicitType: explicitArchiveType
        )
    }

    public func fulfillDragPromise(snapshot: DragPromiseSnapshot, to destinationFileURL: URL) async throws {
        let safeName = snapshot.entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeName.isEmpty, safeName != ".", safeName != "..", !safeName.contains("/") else {
            throw ArchiveEngineError.unsupportedOperation(L10n.s("检测到非法目录路径，已阻止提取。"))
        }
        var pw = snapshot.password ?? (self.archiveURL == snapshot.archiveURL ? self.sessionPassword : nil)

        while true {
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ParcelZipDrag-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: stagingDir) }

            do {
                let stagedItem: URL
                if snapshot.entry.isDirectory {
                    try await SevenZipEngine.shared.extractEntries(
                        from: snapshot.archiveURL,
                        entries: snapshot.descendantPaths,
                        destination: stagingDir,
                        password: pw,
                        codePage: snapshot.codePage,
                        explicitType: snapshot.explicitType,
                        skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                        keepDirectoryStructure: true
                    )
                    try SmartExtractService.validateStagedDirectory(stagingDir)
                    let candidate = stagingDir.appendingPathComponent(snapshot.entry.normalizedPath)
                    guard candidate.standardizedFileURL.path.hasPrefix(stagingDir.standardizedFileURL.path + "/") else {
                        throw ArchiveEngineError.unsupportedOperation(L10n.s("检测到非法目录路径，已阻止提取。"))
                    }
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        stagedItem = candidate
                    } else {
                        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
                        stagedItem = candidate
                    }
                } else {
                    let tempFile = stagingDir.appendingPathComponent(safeName)
                    stagedItem = try await SevenZipEngine.shared.extractSingleFileToTemp(
                        from: snapshot.archiveURL,
                        entryPath: snapshot.entry.path,
                        destinationFile: tempFile,
                        password: pw,
                        codePage: snapshot.codePage,
                        explicitType: snapshot.explicitType
                    )
                }

                // Publish ONLY AFTER extraction & validation succeed! Supports cross-volume drops (USB/SMB).
                let fm = FileManager.default
                if fm.fileExists(atPath: destinationFileURL.path) {
                    do {
                        _ = try fm.replaceItemAt(destinationFileURL, withItemAt: stagedItem)
                    } catch {
                        try fm.removeItem(at: destinationFileURL)
                        try fm.copyItem(at: stagedItem, to: destinationFileURL)
                    }
                } else {
                    do {
                        try fm.moveItem(at: stagedItem, to: destinationFileURL)
                    } catch {
                        try fm.copyItem(at: stagedItem, to: destinationFileURL)
                    }
                }
                if let pw, self.archiveURL == snapshot.archiveURL {
                    self.sessionPassword = pw
                    if !nestedStack.isEmpty { nestedStack[nestedStack.count - 1].password = pw }
                }
                return
            } catch ArchiveEngineError.passwordRequired {
                if let reused = self.archiveURL == snapshot.archiveURL ? self.sessionPassword : nil, reused != pw {
                    pw = reused
                    continue
                }
                guard let entered = await promptForPassword(
                    title: L10n.s("输入密码以拖出提取"),
                    subtitle: L10n.f("「%@」位于加密压缩包内。", snapshot.entry.name),
                    isRetry: false
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
            } catch ArchiveEngineError.wrongPassword {
                guard let entered = await promptForPassword(
                    title: L10n.s("密码错误"),
                    subtitle: L10n.f("请重新输入密码以拖出「%@」。", snapshot.entry.name),
                    isRetry: true
                ) else {
                    throw ArchiveEngineError.cancelled
                }
                pw = entered
            }
        }
    }

    private func expandSelectedEntriesForExtraction(_ entries: [ArchiveEntry]) -> [ArchiveEntry] {
        var seen: Set<String> = []
        var result: [ArchiveEntry] = []
        for entry in entries {
            if entry.isDirectory {
                let prefix = entry.normalizedPath + "/"
                let children = allEntries.filter {
                    $0.normalizedPath == entry.normalizedPath || $0.normalizedPath.hasPrefix(prefix)
                }
                for child in (children.isEmpty ? [entry] : children) where seen.insert(child.path).inserted {
                    result.append(child)
                }
            } else if seen.insert(entry.path).inserted {
                result.append(entry)
            }
        }
        return result
    }

    private func expandSelectedPathsForExtraction(_ entries: [ArchiveEntry]) -> [String] {
        var result: [String] = []
        for entry in entries {
            if entry.isDirectory {
                let prefix = entry.normalizedPath + "/"
                let children = allEntries.filter {
                    $0.normalizedPath == entry.normalizedPath || $0.normalizedPath.hasPrefix(prefix)
                }.map(\.path)
                result.append(contentsOf: children.isEmpty ? [entry.path] : children)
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
            activeTaskCancellable = true
            activeTask = ArchiveTaskProgress(title: L10n.f("正在测试完整性 %@", currentDisplayName), fractionCompleted: -1)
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
                        onProgress: { [weak self] progress in
                            Task { @MainActor [weak self] in
                                self?.activeTask = progress
                            }
                        }
                    )
                    if let pw {
                        sessionPassword = pw
                        if !nestedStack.isEmpty { nestedStack[nestedStack.count - 1].password = pw }
                    }
                    self.integrityReport = report
                    return
                } catch ArchiveEngineError.passwordRequired {
                    activeTask = nil
                    guard let entered = await promptForPassword(
                        title: L10n.s("输入密码以测试完整性"),
                        subtitle: L10n.s("校验加密文件 CRC 需要密码。"),
                        isRetry: false
                    ) else { return }
                    pw = entered
                    activeTask = ArchiveTaskProgress(title: L10n.f("正在测试完整性 %@", currentDisplayName), fractionCompleted: -1)
                } catch ArchiveEngineError.wrongPassword {
                    activeTask = nil
                    guard let entered = await promptForPassword(
                        title: L10n.s("密码错误"),
                        subtitle: L10n.s("请重新输入正确的解压密码。"),
                        isRetry: true
                    ) else { return }
                    pw = entered
                    activeTask = ArchiveTaskProgress(title: L10n.f("正在测试完整性 %@", currentDisplayName), fractionCompleted: -1)
                } catch ArchiveEngineError.cancelled {
                    showToast(L10n.s("已取消完整性测试"))
                    return
                } catch {
                    workspaceErrorMessage = L10n.f("测试失败：%@", error.localizedDescription)
                    return
                }
            }
        }
    }

    // MARK: - Edit Archive (Add / Delete / Rename)

    public func addFilesViaPanel() {
        guard isEditableArchive else {
            showToast(isInsideNestedArchive ? L10n.s("嵌套临时层为只读，请导出后再编辑。") : L10n.s("当前格式或伪装压缩包不支持直接修改，请先剥离伪装头修复。"))
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.s("添加到压缩包")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        addExternalFiles(panel.urls)
    }

    public func addExternalFiles(_ urls: [URL]) {
        guard let archiveURL, isEditableArchive else {
            showToast(L10n.s("当前压缩包为只读状态，无法直接添加文件。"))
            return
        }
        Task {
            let handle = ArchiveTaskHandle()
            activeTaskHandle = handle
            activeTaskCancellable = true
            activeTask = ArchiveTaskProgress(title: L10n.f("正在添加 %d 个文件到压缩包", urls.count), fractionCompleted: -1)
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
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.activeTask = progress
                        }
                    }
                )
                showToast(L10n.f("已添加 %d 个项目", urls.count))
                await reloadCurrentArchive()
            } catch ArchiveEngineError.cancelled {
                showToast(L10n.s("已取消添加"))
            } catch {
                workspaceErrorMessage = L10n.f("添加失败：%@", error.localizedDescription)
            }
        }
    }

    public func deleteSelectedEntries() {
        guard let archiveURL, isEditableArchive, !selectedEntries.isEmpty else { return }
        let targets = expandSelectedPathsForExtraction(selectedEntries)
        let count = selectedEntries.count

        let alert = NSAlert()
        alert.messageText = L10n.f("确定从压缩包中删除选中的 %d 个项目？", count)
        alert.informativeText = L10n.f("此操作将直接修改「%@」，无法撤销。", currentDisplayName)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.s("删除"))
        alert.addButton(withTitle: L10n.s("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task {
            activeTaskCancellable = false
            activeTask = ArchiveTaskProgress(title: L10n.f("正在删除 %d 个项目", count), fractionCompleted: -1)
            defer { activeTask = nil }
            do {
                try await SevenZipEngine.shared.deleteEntries(
                    from: archiveURL,
                    entryPaths: targets,
                    password: sessionPassword
                )
                selectedEntryIDs = []
                showToast(L10n.f("已删除 %d 个项目", count))
                await reloadCurrentArchive()
            } catch {
                workspaceErrorMessage = L10n.f("删除失败：%@", error.localizedDescription)
            }
        }
    }

    public func beginRenameSelectedEntry() {
        guard isEditableArchive, let entry = primarySelectedEntry else { return }
        renamePrompt = RenamePromptState(entry: entry, newName: entry.name)
    }

    public func commitRename(entry: ArchiveEntry, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let archiveURL,
              !trimmed.isEmpty,
              trimmed != entry.name,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            renamePrompt = nil
            return
        }
        let newPath = entry.parentPath.isEmpty ? trimmed : "\(entry.parentPath)/\(trimmed)"
        renamePrompt = nil

        Task {
            activeTaskCancellable = false
            activeTask = ArchiveTaskProgress(title: L10n.f("正在重命名为 %@", trimmed), fractionCompleted: -1)
            defer { activeTask = nil }
            do {
                try await SevenZipEngine.shared.renameEntry(
                    in: archiveURL,
                    oldPath: entry.path,
                    newPath: newPath,
                    password: sessionPassword
                )
                showToast(L10n.f("已重命名为 %@", trimmed))
                await reloadCurrentArchive()
            } catch {
                workspaceErrorMessage = L10n.f("重命名失败：%@", error.localizedDescription)
            }
        }
    }

    // MARK: - Open File Dialog & Drop Handling

    public func openArchiveViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = L10n.s("支持标准压缩包及未改后缀的视频种 / 图种伪装包（.mp4 / .jpg / .png 等）")
        panel.prompt = L10n.s("打开")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await openArchive(url: url) }
    }

    public func openCreateArchiveSheet(with sources: [URL] = []) {
        createInitialSources = sources
        showCreateSheet = true
    }

    public func openRepairSheetViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.s("选择需要修复的压缩包")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openRepairSheetForExternalURL(url)
    }

    public func handleDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            if urls.count == 1, let first = urls.first {
                let isSingleArchive = await Task.detached(priority: .userInitiated) {
                    let resolved = first.resolvingSymlinksInPath()
                    var isDir: ObjCBool = false
                    let exists = FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir)
                    guard exists && !isDir.boolValue else { return false }
                    return SharedConstants.isKnownArchiveURL(first) || PolyglotDetector.detect(url: first) != nil
                }.value
                if isSingleArchive {
                    await openArchive(url: first)
                    return
                }
            }

            if isArchiveOpen && isEditableArchive {
                let alert = NSAlert()
                alert.messageText = L10n.f("如何处理拖入的 %d 个项目？", urls.count)
                alert.informativeText = L10n.s("你可以将它们直接添加到当前压缩包，或打包成新的压缩包。")
                alert.addButton(withTitle: L10n.s("添加到当前压缩包"))
                alert.addButton(withTitle: L10n.s("新建压缩包…"))
                alert.addButton(withTitle: L10n.s("取消"))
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
    }

    // MARK: - Task Cancel & Serialized Password Prompt

    public func cancelActiveTask() {
        activeTaskHandle?.cancel()
    }

    public func promptForPassword(
        title: String,
        subtitle: String,
        isRetry: Bool,
        showSessionReuseOption: Bool = false
    ) async -> String? {
        let req = PendingPasswordRequest(
            title: title,
            subtitle: subtitle,
            isRetry: isRetry,
            showSessionReuseOption: showSessionReuseOption
        )
        return await withCheckedContinuation { continuation in
            if self.passwordContinuation == nil {
                self.passwordContinuation = continuation
                self.passwordRequest = req
            } else {
                self.passwordWaiters.append((request: req, continuation: continuation))
            }
        }
    }

    private func advanceNextPasswordPrompt() {
        guard passwordContinuation == nil, !passwordWaiters.isEmpty else { return }
        let next = passwordWaiters.removeFirst()
        passwordContinuation = next.continuation
        passwordRequest = next.request
    }

    public func submitPassword(_ password: String) {
        let cont = passwordContinuation
        passwordContinuation = nil
        passwordRequest = nil
        cont?.resume(returning: password)
        advanceNextPasswordPrompt()
    }

    public func cancelPasswordPrompt() {
        let cont = passwordContinuation
        passwordContinuation = nil
        passwordRequest = nil
        cont?.resume(returning: nil)
        advanceNextPasswordPrompt()
    }

    public func cancelAllPasswordPrompts() {
        let cont = passwordContinuation
        passwordContinuation = nil
        passwordRequest = nil
        let queued = passwordWaiters
        passwordWaiters.removeAll()
        cont?.resume(returning: nil)
        for item in queued {
            item.continuation.resume(returning: nil)
        }
    }

    public func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastBanner = message
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_400_000_000)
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

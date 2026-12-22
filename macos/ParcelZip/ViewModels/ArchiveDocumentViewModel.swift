import AppKit
import Combine
import Foundation
import SwiftUI

public enum ArchiveSortColumn: String, CaseIterable, Sendable {
    case name
    case size
    case kind
    case ratio
    case modifiedDate
    case method
}

public struct PendingPasswordRequest: Identifiable, Sendable {
    public let id = UUID()
    public let title: String
    public let subtitle: String
    public let isRetry: Bool
    public let showSessionReuseOption: Bool
    let verifyPassword: ArchivePasswordVerifier

    public init(
        title: String, subtitle: String, isRetry: Bool = false, showSessionReuseOption: Bool = false,
        verifyPassword: @escaping ArchivePasswordVerifier
    ) {
        self.title = title
        self.subtitle = subtitle
        self.isRetry = isRetry
        self.showSessionReuseOption = showSessionReuseOption
        self.verifyPassword = verifyPassword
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
    public let suggestedName: String
    public let descendantPaths: [String]
    public let descendantEntries: [ArchiveEntry]
    public let password: String?
    public let codePage: CodePageOption
    public let explicitType: DetectedArchiveType?
    public let skipMacJunk: Bool
    public let isArchiveRoot: Bool
    public let batchID: UUID?

    public init(
        archiveURL: URL,
        entry: ArchiveEntry,
        suggestedName: String,
        descendantPaths: [String],
        descendantEntries: [ArchiveEntry],
        password: String?,
        codePage: CodePageOption,
        explicitType: DetectedArchiveType?,
        skipMacJunk: Bool,
        isArchiveRoot: Bool = false,
        batchID: UUID? = nil
    ) {
        self.archiveURL = archiveURL
        self.entry = entry
        self.suggestedName = suggestedName
        self.descendantPaths = descendantPaths
        self.descendantEntries = descendantEntries
        self.password = password
        self.codePage = codePage
        self.explicitType = explicitType
        self.skipMacJunk = skipMacJunk
        self.isArchiveRoot = isArchiveRoot
        self.batchID = batchID
    }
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
    enum Layout: String { case list, grid, gallery }
    @Published private(set) var layout: Layout = .list
    @Published var allowSolidThumbnails = false
    var canLoadThumbnails: Bool { metadata?.isSolid != true || allowSolidThumbnails }
    @Published var imageScope = 0 {
        didSet {
            cancelDisplayWork()
            displayedSnapshot = nil
            guard !isResettingSearch else { return }
            selectedEntryIDs = selectedEntryIDs.filter { displayedRow(for: $0) != nil }
            selectGalleryDefault()
            refreshPreviewForSelection()
        }
    }
    private func selectGalleryDefault() {
        if layout == .gallery, primarySelectedEntry?.isDirectory != false,
           let entry = displayedEntries.first(where: { !$0.isDirectory }) {
            selectedEntryIDs = [entry.id]
        }
    }

    struct ScrollKey: Hashable {
        let document: UUID
        let archive: URL?
        let directory: String
        let layout: Layout
        let imageScope: Int
        let searching: Bool
    }
    private var browserSession = UUID()
    var scrollOffsets: [ScrollKey: CGFloat] = [:]
    var scrollKey: ScrollKey {
        ScrollKey(document: browserSession, archive: archiveURL, directory: selectedDirectoryPath,
                  layout: layout, imageScope: imageScope, searching: !searchQuery.isEmpty)
    }

    private var directorySelections: [URL: [String: Set<String>]] = [:]
    private var rememberedLayouts: [URL: [String: Layout]] = [:]
    private var listPreview = AppSettings.shared.showPreviewInspectorByDefault

    static func imageDominant(_ entries: [ArchiveEntry]) -> Bool {
        var images = 0, files = 0
        for entry in entries where !entry.isDirectory {
            files += 1
            if entry.isImageFile { images += 1 }
        }
        return files >= 4 && images * 10 >= files * 7
    }

    func chooseLayout(_ mode: Layout, manual: Bool = true) {
        if manual, let archiveURL {
            rememberedLayouts[archiveURL, default: [:]][selectedDirectoryPath] = mode
            UserDefaults.standard.set(mode.rawValue, forKey: "lastLayout")
        }
        if layout == .list { listPreview = isPreviewVisible }
        layout = mode
        if manual { selectGalleryDefault() }
        isPreviewVisible = mode == .list ? listPreview : mode == .grid && UserDefaults.standard.bool(forKey: "gridPreview")
        if manual { refreshPreviewForSelection() }
    }

    func restoreLayout(reset: Bool = false) {
        guard let archiveURL else { return }
        if reset { rememberedLayouts[archiveURL] = nil }
        let prefs = UserDefaults.standard
        let mode: Layout
        if let saved = rememberedLayouts[archiveURL]?[selectedDirectoryPath] { mode = saved }
        else {
            switch prefs.string(forKey: "layoutPolicy") {
            case "list": mode = .list
            case "grid": mode = .grid
            case "last": mode = Layout(rawValue: prefs.string(forKey: "lastLayout") ?? "") ?? .list
            default: mode = Self.imageDominant(displayedEntries) ? .grid : .list
            }
        }
        chooseLayout(mode, manual: false)
        if reset { selectGalleryDefault() }
    }

    func setListPreview(_ visible: Bool) {
        listPreview = visible
        if layout == .list { isPreviewVisible = visible }
    }

    // MARK: - Open Archive State
    @Published public var archiveURL: URL?
    @Published public var metadata: ArchiveMetadata?
    @Published public var allEntries: [ArchiveEntry] = [] {
        didSet {
            displayedSnapshot = nil
            cancelDisplayWork()
            cachedDirectoryIndex = nil
            archiveTotals = nil
            archiveListingID = UUID()
            allowSolidThumbnails = false
        }
    }
    @Published public var rootDirectoryNode: ArchiveDirectoryNode? {
        didSet { directoryIndex = nil }
    }
    private var directoryIndex: [String: ArchiveDirectoryNode]?
    @Published public var selectedDirectoryPath: String = ""
    @Published public var selectedEntryIDs: Set<String> = [] {
        didSet { dragNames = nil }
    }
    private var dragNames: (revision: UUID, byID: [String: String])?
    @Published public var searchQuery: String = "" {
        didSet {
            if !isResettingSearch, oldValue != searchQuery {
                if scheduleDisplayWork(debounce: true) { return }
                selectedEntryIDs = selectedEntryIDs.filter { displayedRow(for: $0) != nil }
                selectGalleryDefault()
                refreshPreviewForSelection()
            }
        }
    }
    @Published public var codePage: CodePageOption = .auto
    @Published public var sortColumn: ArchiveSortColumn = .name {
        didSet { if oldValue != sortColumn { scheduleDisplayWork(debounce: false) } }
    }
    @Published public var sortAscending: Bool = true {
        didSet { if oldValue != sortAscending { scheduleDisplayWork(debounce: false) } }
    }
    @Published public var activeTypeTab: String = "all" {
        didSet {
            if oldValue != activeTypeTab {
                cancelDisplayWork()
                displayedSnapshot = nil
                selectedEntryIDs = selectedEntryIDs.filter { displayedRow(for: $0) != nil }
                selectGalleryDefault()
                refreshPreviewForSelection()
            }
        }
    }
    @Published public var groupByType: Bool = (UserDefaults.standard.object(forKey: "groupByType") as? Bool) ?? true {
        didSet {
            if oldValue != groupByType {
                UserDefaults.standard.set(groupByType, forKey: "groupByType")
                cancelDisplayWork()
                displayedSnapshot = nil
            }
        }
    }
    @Published public var collapsedGroups: Set<ArchiveEntryTypeGroup> = [] {
        didSet {
            if oldValue != collapsedGroups {
                listLayoutRevision = UUID()
            }
        }
    }
    @Published public private(set) var listLayoutRevision = UUID()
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
    private static let autoPreviewAudioLimitBytes: UInt64 = 200 * 1024 * 1024     // 200 MB (uncompressed WAV / AIFF)
    private static let autoPreviewMediaOtherLimitBytes: UInt64 = 50 * 1024 * 1024 // 50 MB
    private static let prefetchImageMaxBytes: UInt64 = 120 * 1024 * 1024          // 120 MB

    private static func autoPreviewLimitBytes(for entry: ArchiveEntry) -> UInt64 {
        if entry.isCameraRAWFile {
            return autoPreviewRAWLimitBytes
        }
        if entry.isImageFile || entry.isTextLikeFile || entry.isPDFFile || entry.isRTFFile || entry.isFontFile || entry.isOfficeDocumentFile {
            return autoPreviewImageTextLimitBytes
        }
        // Ten minutes of CD-quality WAV is about 100 MB, so audio needs more room than other media.
        if entry.isAudioFile { return autoPreviewAudioLimitBytes }
        return autoPreviewMediaOtherLimitBytes
    }

    // MARK: - Task / Progress / Sheets
    @Published public var activeTask: ArchiveTaskProgress?
    @Published public var activeTaskCancellable: Bool = true
    @Published public private(set) var passwordRequest: PendingPasswordRequest?
    @Published public var integrityReport: IntegrityTestReport?
    @Published public var repairTargetRequest: RepairTargetRequest?
    @Published public var showCreateSheet: Bool = false
    @Published public var createInitialSources: [URL] = []
    @Published public var renamePrompt: RenamePromptState?
    @Published public var showCommentSheet: Bool = false
    @Published public var toastBanner: String?

    // Session-only password (strictly in-memory for the active archive frame; NO password manager)
    public private(set) var sessionPassword: String?
    // Exact entry paths keep credentials scoped to their layer, even when archive names repeat.
    private var nestedPasswords: [[Data]: String] = [:]

    private var openGeneration: UInt64 = 0
    private(set) var archiveListingID = UUID()
    @Published private var confirmedSingleNestedListingID: UUID?
    private var isResettingSearch = false
    private var skipMacJunkForDisplay = AppSettings.shared.skipMacJunkOnExtract
    private var junkSettingsObservation: AnyCancellable?
    private var queuedOutput: URL?
    private var queuedFailure: String?
    private var wasCancelled = false
    private var openedArchiveIdentity: FastZipExtractor.IndexIdentity?

    private func preloadedListingIfUnchanged(for url: URL) -> (metadata: ArchiveMetadata, entries: [ArchiveEntry])? {
        guard let meta = metadata,
              let saved = openedArchiveIdentity,
              FastZipExtractor.IndexIdentity.readArchive(at: url) == saved else {
            return nil
        }
        return (meta, allEntries)
    }

    private func enqueueExtraction(_ source: URL, job: @escaping @MainActor (ArchiveDocumentViewModel) async -> Void) {
        let revision = archiveListingID
        let identity = FastZipExtractor.IndexIdentity.readArchive(at: source)
        BrowserTasks.shared.enqueue(owner: self, name: currentDisplayName) { [weak self] in
            guard let self, self.archiveListingID == revision, self.archiveURL == source,
                  let identity, FastZipExtractor.IndexIdentity.readArchive(at: source) == identity else {
                return .failed(L10n.s("文件已改变，请重新打开"))
            }
            guard self.canStartDocumentAction else { return .failed(L10n.s("处理中")) }
            self.queuedOutput = nil
            self.queuedFailure = nil
            self.wasCancelled = false
            await job(self)
            if let url = self.queuedOutput { return .completed(url) }
            if self.wasCancelled { return .cancelled }
            return .failed(self.queuedFailure ?? L10n.s("失败"))
        }
    }

    private var documentOperation: DocumentOperation?
    private var dragPromiseHandles: [UUID: ArchiveTaskHandle] = [:]
    private var dragBatches: [UUID: DragBatchState] = [:]
    private var dragProgressCount: Int = 0

    private final class DragBatchState {
        let id: UUID
        var snapshots: [DragPromiseSnapshot] = []
        var stagingDir: URL?
        var extracted = false
        var terminalError: (any Error)?
        var remaining: Int = 0
        var succeededCount: Int = 0

        init(id: UUID) { self.id = id }

        func cleanupStaging() {
            guard let dir = stagingDir else { return }
            stagingDir = nil
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    private final class DocumentOperation: @unchecked Sendable {
        let handle = ArchiveTaskHandle()
        let cancellable: Bool
        private let lock = NSLock()
        private var generation: UUID?

        init(cancellable: Bool) { self.cancellable = cancellable }

        var progressToken: UUID? { lock.withLock { generation } }

        func setProgressVisible(_ visible: Bool) {
            lock.withLock { generation = visible ? UUID() : nil }
        }
    }
    private var previewTask: Task<Void, Never>?
    private var previewLoadingSpinnerTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var quickLookTask: Task<Void, Never>?
    private var previewScratchDirectory: URL?
    private var passwordContinuation: CheckedContinuation<String?, Never>?
    private var passwordWaiters: [(request: PendingPasswordRequest, continuation: CheckedContinuation<String?, Never>)] = []
    private var toastDismissTask: Task<Void, Never>?
    private struct DisplayOptions: Equatable, Sendable {
        let imageScope: Int
        let directory: String
        let query: String
        let sortColumn: ArchiveSortColumn
        let sortAscending: Bool
        let skipMacJunk: Bool
        let activeTypeTab: String
        let groupByType: Bool
        let locale: Locale
    }

    private struct DisplaySnapshot: Sendable {
        let options: DisplayOptions
        let entries: [ArchiveEntry]
        let nonDirectoryEntries: [ArchiveEntry]
        let images: [ArchiveEntry]
        let rowsByID: [String: Int]
        let typeCounts: [ArchiveEntryTypeGroup: Int]
        let unfilteredCount: Int
        let revision: UUID
    }

    private struct DirectoryIndexKey: Equatable, Sendable {
        let listingID: UUID
        let skipMacJunk: Bool
    }

    private struct DirectoryIndex: Sendable {
        let key: DirectoryIndexKey
        let directFilesByParent: [String: [Int]]
        let foldersByParent: [String: [String: ArchiveEntry]]

        func children(of directory: String, in entries: [ArchiveEntry]) -> [ArchiveEntry] {
            let folders = foldersByParent[directory].map { Array($0.values) } ?? []
            let files = directFilesByParent[directory] ?? []
            return folders + files.map { entries[$0] }
        }
    }

    private var displayedSnapshot: DisplaySnapshot?
    private var cachedDirectoryIndex: DirectoryIndex?
    private struct ArchiveTotals: Sendable {
        var totalSize: UInt64 = 0
        var sizeWithoutJunk: UInt64 = 0
        var hasUnknownSize = false
        var hasUnknownSizeWithoutJunk = false
        var files = 0
        var filesWithoutJunk = 0
        var firstFile: ArchiveEntry?
        var firstFileWithoutJunk: ArchiveEntry?
    }
    private var archiveTotals: ArchiveTotals?

    private var currentArchiveTotals: ArchiveTotals {
        if let archiveTotals { return archiveTotals }
        let totals = Self.computeTotals(allEntries)
        archiveTotals = totals
        return totals
    }

    nonisolated private static func computeTotals(_ entries: [ArchiveEntry]) -> ArchiveTotals {
        var totals = ArchiveTotals()
        for entry in entries where !entry.isDirectory {
            let (sum, overflow) = totals.totalSize.addingReportingOverflow(entry.size)
            totals.totalSize = overflow ? UInt64.max : sum
            totals.hasUnknownSize = totals.hasUnknownSize || entry.uncompressedSize == nil
            totals.files += 1
            if totals.firstFile == nil { totals.firstFile = entry }
            if !Self.isMacJunkPath(entry) {
                let (includedSize, includedOverflow) = totals.sizeWithoutJunk.addingReportingOverflow(entry.size)
                totals.sizeWithoutJunk = includedOverflow ? UInt64.max : includedSize
                totals.hasUnknownSizeWithoutJunk = totals.hasUnknownSizeWithoutJunk || entry.uncompressedSize == nil
                totals.filesWithoutJunk += 1
                if totals.firstFileWithoutJunk == nil { totals.firstFileWithoutJunk = entry }
            }
        }
        return totals
    }

    public init(initialURL: URL? = nil) {
        junkSettingsObservation = AppSettings.shared.$skipMacJunkOnExtract.removeDuplicates().sink { [weak self] skip in
            MainActor.assumeIsolated {
                guard let self, self.skipMacJunkForDisplay != skip else { return }
                self.skipMacJunkForDisplay = skip
                self.rebuildDirectoryTree()
                if !self.selectedDirectoryPath.isEmpty, !self.hasVisibleDirectory(self.selectedDirectoryPath) {
                    self.navigateToDirectory("")
                } else {
                    self.selectedEntryIDs.formIntersection(self.displayedEntries.map(\.id))
                    self.refreshPreviewForSelection()
                }
            }
        }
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

    /// Archive comment of the current layer (ZIP / RAR), if any.
    public var archiveComment: String? { metadata?.comment }

    /// Only plain ZIP archives outside nested scratch layers can have their comment rewritten.
    public var canEditArchiveComment: Bool {
        guard !isInsideNestedArchive else { return false }
        return metadata?.supportsCommentEditing ?? false
    }

    public var explicitArchiveType: DetectedArchiveType? {
        if metadata?.isSplitVolume == true { return nil }
        if let det = metadata?.polyglotDetection, det.payloadOffset > 0 || det.isDisguised {
            return det.archiveType
        }
        return nil
    }

    /// Detects classic single-file nested/disguised archives (e.g. mitsu008.7z containing only 圣诞树.mp4).
    public var singleNestedCandidate: ArchiveEntry? {
        guard let entry = singlePotentialNestedEntry,
              entry.isKnownArchiveFile || confirmedSingleNestedListingID == archiveListingID else { return nil }
        return entry
    }

    private var singlePotentialNestedEntry: ArchiveEntry? {
        let totals = currentArchiveTotals
        let only = skipMacJunkForDisplay ? totals.firstFileWithoutJunk : totals.firstFile
        guard totalFileCount == 1, only?.isPotentiallyNestedArchive == true else { return nil }
        return only
    }

    var singleNestedProbeID: UUID? {
        guard let entry = singlePotentialNestedEntry, !entry.isKnownArchiveFile,
              let size = entry.uncompressedSize, size > 0, size <= Self.autoPreviewLimitBytes(for: entry) else { return nil }
        return archiveListingID
    }

    func confirmSingleNestedCandidate(for listingID: UUID) async {
        guard listingID == singleNestedProbeID, confirmedSingleNestedListingID != listingID,
              let archiveURL, let entry = singlePotentialNestedEntry else { return }
        do {
            let cachedFile = try await PreviewCacheManager.shared.cachedFileURL(
                for: archiveURL, entry: entry, password: sessionPassword,
                codePage: codePage, explicitType: explicitArchiveType
            )
            let isArchive = try await ArchiveProcess.perform { _ in
                PolyglotDetector.detect(url: cachedFile) != nil
            }
            guard isArchive, !Task.isCancelled, listingID == singleNestedProbeID else { return }
            confirmedSingleNestedListingID = listingID
        } catch {
            // The banner is optional. Unreadable or password-protected candidates can still be opened explicitly.
        }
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
        currentDisplaySnapshot.entries
    }

    var displayedEntriesRevision: UUID { currentDisplaySnapshot.revision }

    public var typeGroupCounts: [ArchiveEntryTypeGroup: Int] { currentDisplaySnapshot.typeCounts }
    public var unfilteredDirectoryEntryCount: Int { currentDisplaySnapshot.unfilteredCount }

    public var isGroupedListActive: Bool {
        layout == .list && groupByType && activeTypeTab == "all" && !displayedEntries.isEmpty
    }

    public var listRowItems: [ArchiveListRowItem] {
        let entries = displayedEntries
        guard isGroupedListActive else {
            return entries.map { .entry($0) }
        }
        let counts = typeGroupCounts
        var items: [ArchiveListRowItem] = []
        items.reserveCapacity(entries.count + ArchiveEntryTypeGroup.allCases.count)
        var currentGroup: ArchiveEntryTypeGroup?
        for entry in entries {
            let group = entry.typeGroup
            if group != currentGroup {
                currentGroup = group
                let collapsed = collapsedGroups.contains(group)
                items.append(.groupHeader(group: group, count: counts[group] ?? 0, collapsed: collapsed))
            }
            if !collapsedGroups.contains(group) {
                items.append(.entry(entry))
            }
        }
        return items
    }

    public func toggleGroupCollapsed(_ group: ArchiveEntryTypeGroup) {
        if collapsedGroups.contains(group) {
            collapsedGroups.remove(group)
        } else {
            collapsedGroups.insert(group)
        }
    }

    public func ensureGroupExpanded(for entryID: String) {
        guard isGroupedListActive,
              let idx = displayedRow(for: entryID),
              idx >= 0 && idx < displayedEntries.count else { return }
        let group = displayedEntries[idx].typeGroup
        if collapsedGroups.contains(group) {
            collapsedGroups.remove(group)
        }
    }

    func displayedRow(for id: String) -> Int? { currentDisplaySnapshot.rowsByID[id] }

    private var displayOptions: DisplayOptions {
        DisplayOptions(
            imageScope: imageScope,
            directory: selectedDirectoryPath,
            query: searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            sortColumn: sortColumn,
            sortAscending: sortAscending,
            skipMacJunk: skipMacJunkForDisplay,
            activeTypeTab: activeTypeTab,
            groupByType: groupByType,
            locale: .current
        )
    }

    private var displayWorker: Task<DisplaySnapshot?, Never>?
    private var pendingOptions: DisplayOptions?

    private func cancelDisplayWork() {
        displayWorker?.cancel()
        displayWorker = nil
        pendingOptions = nil
    }

    // Keep rows and their ID map together until the next snapshot is complete.
    // Navigation and small listings stay synchronous for selection restoration.
    @discardableResult
    private func scheduleDisplayWork(debounce: Bool) -> Bool {
        cancelDisplayWork()
        guard allEntries.count >= 4096, let previous = displayedSnapshot else { return false }
        let options = displayOptions
        guard previous.options != options else { return false }
        let source = displaySource(options)
        let listingID = archiveListingID
        pendingOptions = options
        let worker = Task.detached(priority: .userInitiated) { () -> DisplaySnapshot? in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(150)) }
                return try Self.buildSnapshot(source, options: options, check: Task.checkCancellation)
            } catch { return nil }
        }
        displayWorker = worker
        Task { [weak self] in
            guard let snapshot = await worker.value, let self, !worker.isCancelled,
                  listingID == self.archiveListingID, self.pendingOptions == options else { return }
            self.pendingOptions = nil
            self.displayWorker = nil
            guard self.displayOptions == options else { return }
            self.objectWillChange.send()
            self.displayedSnapshot = snapshot
            self.selectedEntryIDs = self.selectedEntryIDs.filter { snapshot.rowsByID[$0] != nil }
            self.selectGalleryDefault()
            self.refreshPreviewForSelection()
        }
        return true
    }

    private var currentDisplaySnapshot: DisplaySnapshot {
        let options = displayOptions
        if let displayedSnapshot, displayedSnapshot.options == options || pendingOptions == options {
            return displayedSnapshot
        }
        cancelDisplayWork()
        let snapshot = Self.buildSnapshot(displaySource(options), options: options, check: {})
        displayedSnapshot = snapshot
        return snapshot
    }

    nonisolated private static func buildSnapshot(
        _ source: [ArchiveEntry], options: DisplayOptions, check: () throws -> Void
    ) rethrows -> DisplaySnapshot {
        let computed = try computeDisplayedEntries(source, options: options, check: check)
        let entries = computed.entries
        var rowsByID: [String: Int] = [:]
        rowsByID.reserveCapacity(entries.count)
        var nonDirectoryEntries: [ArchiveEntry] = []
        var images: [ArchiveEntry] = []
        let allFiles = !entries.contains(where: \.isDirectory)
        for (index, entry) in entries.enumerated() {
            if index.isMultiple(of: 1024) { try check() }
            if rowsByID[entry.id] == nil { rowsByID[entry.id] = index }
            if !entry.isDirectory {
                if !allFiles { nonDirectoryEntries.append(entry) }
                if entry.isImageFile { images.append(entry) }
            }
        }
        return DisplaySnapshot(
            options: options,
            entries: entries,
            nonDirectoryEntries: allFiles ? entries : nonDirectoryEntries,
            images: images,
            rowsByID: rowsByID,
            typeCounts: computed.typeCounts,
            unfilteredCount: computed.unfilteredCount,
            revision: UUID()
        )
    }

    private func directoryIndex(skipMacJunk: Bool) -> DirectoryIndex {
        let key = DirectoryIndexKey(listingID: archiveListingID, skipMacJunk: skipMacJunk)
        if let cachedDirectoryIndex, cachedDirectoryIndex.key == key {
            return cachedDirectoryIndex
        }
        let index = Self.buildDirectoryIndex(allEntries, key: key)
        cachedDirectoryIndex = index
        return index
    }

    nonisolated private static func buildDirectoryIndex(_ entries: [ArchiveEntry], key: DirectoryIndexKey) -> DirectoryIndex {
        var filesByParent: [String: [Int]] = [:]
        var foldersByParent: [String: [String: ArchiveEntry]] = [:]
        for (position, entry) in entries.enumerated() {
            if key.skipMacJunk && Self.isMacJunkPath(entry) { continue }
            if entry.isDirectory {
                foldersByParent[entry.parentPath, default: [:]][entry.normalizedPath] = entry
            } else {
                filesByParent[entry.parentPath, default: []].append(position)
            }
            // Synthesize any ancestor folder chain so implicit directories appear in O(directChildren) lookups.
            var cursor = entry.parentPath
            while !cursor.isEmpty {
                let parent: String
                if let slash = cursor.lastIndex(of: "/") {
                    parent = String(cursor[..<slash])
                } else {
                    parent = ""
                }
                if foldersByParent[parent]?[cursor] != nil { break }
                foldersByParent[parent, default: [:]][cursor] = ArchiveEntry(
                    path: cursor,
                    isDirectory: true,
                    size: 0,
                    packedSize: 0,
                    modifiedDate: entry.modifiedDate,
                    isEncrypted: entry.isEncrypted
                )
                cursor = parent
            }
        }
        return DirectoryIndex(key: key, directFilesByParent: filesByParent, foldersByParent: foldersByParent)
    }

    private func displaySource(_ options: DisplayOptions) -> [ArchiveEntry] {
        if !options.query.isEmpty || options.imageScope == 2 { return allEntries }
        let index = directoryIndex(skipMacJunk: options.skipMacJunk)
        return index.children(of: options.directory, in: allEntries)
    }

    nonisolated private static func computeDisplayedEntries(
        _ source: [ArchiveEntry], options: DisplayOptions, check: () throws -> Void
    ) rethrows -> (entries: [ArchiveEntry], typeCounts: [ArchiveEntryTypeGroup: Int], unfilteredCount: Int) {
        let query = options.query
        let sortColumn = options.sortColumn
        let sortAscending = options.sortAscending
        var base = source
        if !query.isEmpty || options.imageScope != 0 {
            base = try source.filter { entry in
                try check()
                if options.imageScope != 0 && (entry.isDirectory || !entry.isImageFile ||
                    (options.imageScope == 1 && entry.parentPath != options.directory)) { return false }
                if options.skipMacJunk && Self.isMacJunkPath(entry) { return false }
                return query.isEmpty || entry.name.localizedCaseInsensitiveContains(query) ||
                    entry.normalizedPath.localizedCaseInsensitiveContains(query)
            }
        }
        var typeCounts: [ArchiveEntryTypeGroup: Int] = [:]
        for (idx, entry) in base.enumerated() {
            if idx.isMultiple(of: 1024) { try check() }
            typeCounts[entry.typeGroup, default: 0] += 1
        }
        let unfilteredCount = base.count
        var filtered: [ArchiveEntry]
        if options.activeTypeTab != "all", let targetGroup = ArchiveEntryTypeGroup(rawValue: options.activeTypeTab) {
            filtered = base.filter { $0.typeGroup == targetGroup }
            if filtered.isEmpty && !base.isEmpty {
                filtered = base
            }
        } else {
            filtered = base
        }
        let groupPartition = options.groupByType && options.activeTypeTab == "all"
        var comparisons = 0
        try filtered.sort { lhs, rhs in
            comparisons += 1
            if comparisons.isMultiple(of: 1024) { try check() }
            if groupPartition {
                let lg = lhs.typeGroup.sortOrder
                let rg = rhs.typeGroup.sortOrder
                if lg != rg { return lg < rg }
            } else if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            let ordered: ComparisonResult
            switch sortColumn {
            case .name:
                ordered = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if (lhs.uncompressedSize == nil) != (rhs.uncompressedSize == nil) {
                    ordered = lhs.uncompressedSize == nil ? .orderedAscending : .orderedDescending
                } else {
                    ordered = lhs.size == rhs.size ? lhs.name.localizedStandardCompare(rhs.name)
                        : (lhs.size < rhs.size ? .orderedAscending : .orderedDescending)
                }
            case .kind:
                let types = lhs.fileExtension.localizedStandardCompare(rhs.fileExtension)
                ordered = types == .orderedSame ? lhs.name.localizedStandardCompare(rhs.name) : types
            case .ratio:
                // Unknown ratios group together instead of mixing with real 0% values.
                let lr = lhs.compressionRatio ?? -1
                let rr = rhs.compressionRatio ?? -1
                ordered = lr == rr ? lhs.name.localizedStandardCompare(rhs.name)
                    : (lr < rr ? .orderedAscending : .orderedDescending)
            case .modifiedDate:
                let ld = lhs.modifiedDate ?? .distantPast
                let rd = rhs.modifiedDate ?? .distantPast
                ordered = ld == rd ? lhs.name.localizedStandardCompare(rhs.name)
                    : (ld < rd ? .orderedAscending : .orderedDescending)
            case .method:
                let lm = (lhs.method ?? "") + (lhs.isEncrypted ? "1" : "0")
                let rm = (rhs.method ?? "") + (rhs.isEncrypted ? "1" : "0")
                let methods = lm.localizedStandardCompare(rm)
                ordered = methods == .orderedSame ? lhs.name.localizedStandardCompare(rhs.name) : methods
            }
            return sortAscending ? (ordered == .orderedAscending) : (ordered == .orderedDescending)
        }
        return (filtered, typeCounts, unfilteredCount)
    }

    public var imageEntriesInCurrentView: [ArchiveEntry] {
        currentDisplaySnapshot.images
    }

    public var nonDirectoryEntriesInCurrentView: [ArchiveEntry] {
        currentDisplaySnapshot.nonDirectoryEntries
    }

    public var selectedEntries: [ArchiveEntry] {
        guard !selectedEntryIDs.isEmpty else { return [] }
        let snapshot = currentDisplaySnapshot
        return selectedEntryIDs.compactMap { id in snapshot.rowsByID[id].map { snapshot.entries[$0] } }
    }

    public var primarySelectedEntry: ArchiveEntry? {
        if selectedEntryIDs.count == 1, let id = selectedEntryIDs.first {
            let snapshot = currentDisplaySnapshot
            return snapshot.rowsByID[id].map { snapshot.entries[$0] }
        }
        return displayedEntries.first(where: { selectedEntryIDs.contains($0.id) && !$0.isDirectory })
            ?? displayedEntries.first(where: { selectedEntryIDs.contains($0.id) })
    }

    public var totalFileCount: Int {
        let totals = currentArchiveTotals
        return skipMacJunkForDisplay ? totals.filesWithoutJunk : totals.files
    }

    public var totalUncompressedSize: UInt64? {
        let totals = currentArchiveTotals
        if skipMacJunkForDisplay {
            return totals.hasUnknownSizeWithoutJunk ? nil : totals.sizeWithoutJunk
        }
        return totals.hasUnknownSize ? nil : totals.totalSize
    }

    public var selectedTotalSize: UInt64? {
        let entries = selectedEntries
        let folders = Set(entries.lazy.filter(\.isDirectory).map(\.normalizedPath))
        if !folders.isEmpty, directoryIndex == nil, let rootDirectoryNode {
            var index: [String: ArchiveDirectoryNode] = [:]
            var pending = [rootDirectoryNode]
            while let node = pending.popLast() {
                index[node.fullPath] = node
                pending.append(contentsOf: node.children)
            }
            directoryIndex = index
        }
        var total: UInt64 = 0
        for entry in entries {
            // Search may select the folder and any number of its descendants together.
            if !folders.isEmpty {
                var parent = entry.parentPath[...]
                while !parent.isEmpty && !folders.contains(String(parent)) {
                    guard let slash = parent.lastIndex(of: "/") else { parent = ""; break }
                    parent = parent[..<slash]
                }
                if !parent.isEmpty { continue }
            }
            let size: UInt64
            if entry.isDirectory {
                guard let node = directoryIndex?[entry.normalizedPath], !node.hasUnknownSize else { return nil }
                size = node.totalSize
            } else if let known = entry.uncompressedSize {
                size = known
            } else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(size)
            total = overflow ? UInt64.max : sum
        }
        return total
    }

    private var canStartDocumentAction: Bool {
        documentOperation == nil && dragPromiseHandles.isEmpty && !isLoadingArchive
    }

    private func beginDocumentOperation(for url: URL, title: String, cancellable: Bool = true) -> DocumentOperation? {
        guard canStartDocumentAction, archiveURL == url else { return nil }
        let operation = DocumentOperation(cancellable: cancellable)
        documentOperation = operation
        showProgress(title, for: operation)
        return operation
    }

    private func showProgress(_ title: String, for operation: DocumentOperation) {
        operation.setProgressVisible(true)
        activeTaskCancellable = operation.cancellable
        activeTask = ArchiveTaskProgress(title: title, fractionCompleted: -1)
    }

    private func hideProgress(for operation: DocumentOperation) {
        operation.setProgressVisible(false)
        activeTask = nil
    }

    private func finishDocumentOperation(_ operation: DocumentOperation) {
        hideProgress(for: operation)
        documentOperation = nil
    }

    private func reportProgress(for operation: DocumentOperation) -> @Sendable (ArchiveTaskProgress) -> Void {
        { [weak self] progress in
            guard let token = operation.progressToken else { return }
            Task { @MainActor [weak self] in
                guard let self, self.documentOperation === operation,
                      operation.progressToken == token, !operation.handle.isCancelled else { return }
                self.activeTask = progress
            }
        }
    }

    private func promptForTaskPassword(
        _ operation: DocumentOperation, title: String, subtitle: String, isRetry: Bool, resumeTitle: String,
        verifyPassword: @escaping ArchivePasswordVerifier
    ) async -> String? {
        guard !operation.handle.isCancelled else { return nil }
        hideProgress(for: operation)
        guard let password = await promptForPassword(
            title: title, subtitle: subtitle, isRetry: isRetry, verifyPassword: verifyPassword
        ),
              !operation.handle.isCancelled else { return nil }
        showProgress(resumeTitle, for: operation)
        return password
    }

    private func runPasswordProtectedOperation<Value: Sendable>(
        startingPassword: String?, title: String, subtitle: String,
        operation: DocumentOperation? = nil, resumeTitle: String = "",
        startingPasswordIsGuess: Bool = false,
        perform: @escaping @MainActor @Sendable (String?) async throws -> Value
    ) async throws -> (Value, String?) {
        let isRetry: Bool
        do {
            return (try await perform(startingPassword), startingPassword)
        } catch ArchiveEngineError.passwordRequired {
            isRetry = false
        } catch ArchiveEngineError.wrongPassword {
            isRetry = !startingPasswordIsGuess
        }
        return try await runVerifiedPasswordAttempt(perform) { verify in
            if let operation {
                return await promptForTaskPassword(
                    operation, title: title, subtitle: subtitle, isRetry: isRetry,
                    resumeTitle: resumeTitle, verifyPassword: verify
                )
            }
            return await promptForPassword(title: title, subtitle: subtitle, isRetry: isRetry, verifyPassword: verify)
        }
    }

    private var nestedEntryPath: [Data] {
        nestedStack.compactMap(\.sourceEntryPath).map { Data($0.utf8) }
    }

    private func cacheSessionPassword(_ password: String?, for url: URL) {
        guard let password, archiveURL == url else { return }
        let changed = sessionPassword != password
        sessionPassword = password
        if !nestedStack.isEmpty { nestedStack[nestedStack.count - 1].password = password }
        let path = nestedEntryPath
        if !path.isEmpty { nestedPasswords[path] = password }
        if changed && previewNeedsPassword { refreshPreviewForSelection() }
    }

    private func cacheExtractedLayerPasswords(_ passwords: [[Data]: String], for url: URL) {
        guard archiveURL == url else { return }
        let parentPath = nestedEntryPath
        for (path, password) in passwords where !path.isEmpty {
            nestedPasswords[parentPath + path] = password
        }
        cacheSessionPassword(passwords[[]], for: url)
    }

    private func rebuildDirectoryTree() {
        guard archiveURL != nil else { return }
        let entries = SmartExtractService.includedEntries(allEntries, skipMacJunk: skipMacJunkForDisplay)
        rootDirectoryNode = ArchiveDirectoryNode.buildTree(from: entries, rootName: currentDisplayName)
    }

    private func hasVisibleDirectory(_ path: String) -> Bool {
        var node = rootDirectoryNode
        for component in path.split(separator: "/") {
            node = node?.children.first { $0.name == component }
            if node == nil { return false }
        }
        return node != nil
    }

    private func resetSearch() {
        cancelDisplayWork()
        isResettingSearch = true
        if imageScope != 0 { imageScope = 0 }
        searchQuery = ""
        isResettingSearch = false
    }

    // Large initial listings need the same sort and row map as an interactive
    // search. Prepare them before publishing the new document on the main actor.
    private struct InitialDisplay: Sendable {
        let tree: ArchiveDirectoryNode
        let index: DirectoryIndex
        let totals: ArchiveTotals
        let snapshot: DisplaySnapshot
    }

    private func prepareInitialDisplay(_ entries: [ArchiveEntry], name: String) async -> InitialDisplay? {
        guard entries.count >= 4096 else { return nil }
        let skip = skipMacJunkForDisplay
        let column = sortColumn
        let ascending = sortAscending
        let grouped = groupByType
        let worker = Task.detached(priority: .userInitiated) { () -> InitialDisplay? in
            let included = SmartExtractService.includedEntries(entries, skipMacJunk: skip)
            let root = ArchiveDirectoryNode.buildTree(from: included, rootName: name)
            guard !Task.isCancelled else { return nil }
            let directory = root.children.count == 1 && root.directFileCount == 0 ? root.children[0].fullPath : ""
            let options = DisplayOptions(imageScope: 0, directory: directory, query: "", sortColumn: column,
                                         sortAscending: ascending, skipMacJunk: skip, activeTypeTab: "all",
                                         groupByType: grouped, locale: .current)
            let index = Self.buildDirectoryIndex(entries, key: DirectoryIndexKey(listingID: UUID(), skipMacJunk: skip))
            guard let snapshot = try? Self.buildSnapshot(index.children(of: directory, in: entries),
                                                         options: options, check: Task.checkCancellation) else { return nil }
            return InitialDisplay(tree: root, index: index, totals: Self.computeTotals(entries), snapshot: snapshot)
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    // MARK: - Open, Reload & Transactional Nested Stack

    public func openArchive(url: URL, initialPassword: String? = nil) async {
        guard canStartDocumentAction else { return }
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

            let display = await prepareInitialDisplay(entries, name: url.lastPathComponent)
            guard openGeneration == gen else { return }
            if Task.isCancelled { throw ArchiveEngineError.cancelled }

            // Release any scratch directories owned by the previous nested stack before replacing!
            releaseAllScratchFromStack()
            nestedPasswords.removeAll()

            let rootFrame = NestedArchiveFrame(
                displayName: url.lastPathComponent,
                archiveURL: url,
                sourceEntryPath: nil,
                password: resolvedPW,
                isDisguised: meta.polyglotDetection?.isDisguised ?? (meta.payloadOffset > 0),
                isZip64: meta.isZip64,
                formatLabel: meta.archiveType.uppercased()
            )
            rememberedLayouts.removeAll()
            browserSession = UUID()
            scrollOffsets.removeAll()
            directorySelections.removeAll()
            nestedStack = [rootFrame]
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: "recordRecent") {
                let saved = defaults.data(forKey: "recentArchives") ?? Data()
                var recent = (try? JSONDecoder().decode([String].self, from: saved)) ?? []
                recent.removeAll { $0 == url.path }
                recent.insert(url.path, at: 0)
                defaults.set(try? JSONEncoder().encode(Array(recent.prefix(10))), forKey: "recentArchives")
                let savedTimes = defaults.data(forKey: "recentArchiveTimes") ?? Data()
                var times = (try? JSONDecoder().decode([String: Double].self, from: savedTimes)) ?? [:]
                times[url.path] = Date().timeIntervalSince1970
                defaults.set(try? JSONEncoder().encode(times), forKey: "recentArchiveTimes")
            }
            activeTypeTab = "all"
            collapsedGroups.removeAll()
            commitOpenedArchive(url: url, metadata: meta, entries: entries, password: resolvedPW,
                                restoreDirectory: nil, restoreSelection: [], prepared: display)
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
        guard canStartDocumentAction else { return }
        await reloadArchiveListing()
    }

    private func reloadArchiveListing() async {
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
        restoreSelection: Set<String>,
        prepared: InitialDisplay? = nil
    ) {
        self.archiveURL = url
        self.metadata = meta
        self.allEntries = entries
        self.openedArchiveIdentity = FastZipExtractor.IndexIdentity.readArchive(at: url)
        self.sessionPassword = password
        if !nestedStack.isEmpty {
            nestedStack[nestedStack.count - 1].password = password
        }
        resetSearch()
        if let prepared, prepared.index.key.skipMacJunk == skipMacJunkForDisplay {
            rootDirectoryNode = prepared.tree
            archiveListingID = prepared.index.key.listingID
            cachedDirectoryIndex = prepared.index
            archiveTotals = prepared.totals
            displayedSnapshot = prepared.snapshot
        } else {
            rebuildDirectoryTree()
        }
        self.workspaceErrorMessage = nil
        self.loadErrorMessage = nil
        self.previewFileURL = nil
        self.previewEntryID = nil
        self.previewErrorMessage = nil
        self.previewNeedsPassword = false
        self.previewSkippedTooLarge = false
        self.isLightboxPresented = false

        if let restoreDirectory {
            self.selectedDirectoryPath = hasVisibleDirectory(restoreDirectory) ? restoreDirectory : ""
        } else if let root = self.rootDirectoryNode,
                  root.children.count == 1,
                  root.directFileCount == 0 {
            self.selectedDirectoryPath = root.children[0].fullPath
        } else {
            self.selectedDirectoryPath = ""
        }
        restoreLayout()
        self.selectedEntryIDs = restoreSelection
        selectGalleryDefault()
        refreshPreviewForSelection()
    }

    public func setCodePage(_ newCodePage: CodePageOption) {
        guard canStartDocumentAction, codePage != newCodePage else { return }
        codePage = newCodePage
        Task { await reloadCurrentArchive() }
    }

    private func loadWithPasswordLoop(
        url: URL,
        codePage: CodePageOption,
        startingPassword: String?,
        startingPasswordIsGuess: Bool = false
    ) async throws -> (ArchiveMetadata, [ArchiveEntry], String?) {
        let (listing, password) = try await runPasswordProtectedOperation(
            startingPassword: startingPassword,
            title: L10n.s("打开加密压缩包"),
            subtitle: L10n.f("「%@」已加密文件名，请输入密码查看内容。", url.lastPathComponent),
            startingPasswordIsGuess: startingPasswordIsGuess
        ) {
            try await SevenZipEngine.shared.listArchive(at: url, password: $0, codePage: codePage)
        }
        return (listing.metadata, listing.entries, password)
    }

    // MARK: - Selection, Navigation & Nested Drill-Down

    public func updateSelection(_ ids: Set<String>) {
        if ids.count == 1, let singleID = ids.first {
            ensureGroupExpanded(for: singleID)
        }
        selectedEntryIDs = ids
        refreshPreviewForSelection()
    }

    public func navigateToDirectory(_ path: String) {
        if let archiveURL, searchQuery.isEmpty, imageScope == 0 {
            directorySelections[archiveURL, default: [:]][selectedDirectoryPath] = selectedEntryIDs
        }
        resetSearch()
        activeTypeTab = "all"
        collapsedGroups.removeAll()
        selectedDirectoryPath = path
        restoreLayout()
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
        if let archiveURL, let ids = directorySelections[archiveURL]?[path] {
            updateSelection(ids.filter { displayedRow(for: $0) != nil })
        }
        if layout == .gallery { selectGalleryDefault(); refreshPreviewForSelection() }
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
        guard let currentArchiveURL = archiveURL,
              let operation = beginDocumentOperation(for: currentArchiveURL,
                                                     title: L10n.f("正在提取 %@（%@）", entry.name, entry.formattedSize)) else { return }
        defer { finishDocumentOperation(operation) }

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
                scratchDir: scratchDir,
                operation: operation
            )
            let det = try await ArchiveProcess.perform(handle: operation.handle) { _ in
                PolyglotDetector.detect(url: extractedFile)
            }
            try operation.handle.checkCancellation()
            hideProgress(for: operation)
            let isArchive = det != nil || SharedConstants.isKnownArchiveURL(extractedFile)

            if !isArchive {
                if fallbackToQuickLook {
                    releasePreviewScratchDirectory()
                    previewScratchDirectory = ownedScratchDir
                    committedToStack = true
                    QuickLookCoordinator.shared.showPreview(url: extractedFile, title: entry.name)
                } else {
                    showToast(L10n.f("「%@」不是有效的嵌套压缩包", entry.name))
                }
                return
            }

            // Open child archive BEFORE mutating stack!
            openGeneration &+= 1
            let gen = openGeneration
            isLoadingArchive = true
            let layerPath = nestedEntryPath + [Data(entry.path.utf8)]
            let rememberedPassword = nestedPasswords[layerPath]
            let (childMeta, childEntries, childPW) = try await loadWithPasswordLoop(
                url: extractedFile,
                codePage: codePage,
                startingPassword: rememberedPassword ?? sessionPassword,
                startingPasswordIsGuess: rememberedPassword == nil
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
            showToast(L10n.f("已进入第 %d 层：%@", nestedStack.count, entry.name))
        } catch ArchiveEngineError.cancelled {
            isLoadingArchive = false
            showToast(L10n.s("已取消打开内层压缩包"))
        } catch {
            isLoadingArchive = false
            workspaceErrorMessage = L10n.f("无法打开内层压缩包「%@」：%@", entry.name, error.localizedDescription)
        }
    }

    public func navigateToNestedFrame(at index: Int) {
        guard canStartDocumentAction, index >= 0 && index < nestedStack.count - 1 else { return }
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()
        quickLookTask?.cancel()
        let target = nestedStack[index]
        let poppedFrames = Array(nestedStack[(index + 1)...])
        isLoadingArchive = true
        Task {
            openGeneration &+= 1
            let gen = openGeneration
            do {
                let (meta, entries, resolvedPW) = try await loadWithPasswordLoop(
                    url: target.archiveURL,
                    codePage: codePage,
                    startingPassword: target.password
                )
                guard openGeneration == gen else { return }
                nestedStack = Array(nestedStack.prefix(index + 1))
                commitOpenedArchive(
                    url: target.archiveURL,
                    metadata: meta,
                    entries: entries,
                    password: resolvedPW,
                    restoreDirectory: target.savedDirectoryPath,
                    restoreSelection: target.savedSelectedIDs
                )
                for frame in poppedFrames {
                    if let scratch = frame.ownedScratchDirectory {
                        NestedWorkspaceManager.shared.releaseScratchDirectory(scratch)
                    }
                }
                isLoadingArchive = false
            } catch ArchiveEngineError.cancelled {
                if openGeneration == gen { isLoadingArchive = false }
            } catch {
                if openGeneration == gen {
                    isLoadingArchive = false
                    workspaceErrorMessage = L10n.f("返回上一层失败：%@", error.localizedDescription)
                }
            }
        }
    }

    /// One-click Recursive Unpack ("逐层解压全部内容")!
    public func recursiveExtractCurrentArchive() {
        guard let archiveURL, let destinationParent = outermostArchiveParentDirectory else { return }
        enqueueExtraction(archiveURL) { model in
            await model.runRecursive(archiveURL, destinationParent)
        }
    }

    private func runRecursive(_ archiveURL: URL, _ destinationParent: URL) async {
        let title = L10n.f("正在逐层解压 %@", currentDisplayName)
        guard let operation = beginDocumentOperation(for: archiveURL, title: title) else { return }
        defer { finishDocumentOperation(operation) }
        let preloaded = preloadedListingIfUnchanged(for: archiveURL)
        do {
            let report = try await NestedWorkspaceManager.shared.recursiveExtract(
                from: archiveURL,
                destinationParent: destinationParent,
                initialPassword: sessionPassword,
                codePage: codePage,
                skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                conflictPolicy: AppSettings.shared.extractConflictPolicy,
                preloadedListing: preloaded,
                taskHandle: operation.handle,
                passwordProvider: { [weak self] archiveName, isRetry, verifyPassword in
                    await self?.promptForTaskPassword(
                        operation,
                        title: isRetry ? L10n.s("密码错误，请重试") : L10n.s("内层压缩包需要密码"),
                        subtitle: L10n.f("内层压缩包「%@」受密码保护。", archiveName),
                        isRetry: isRetry,
                        resumeTitle: title, verifyPassword: verifyPassword
                    )
                },
                onPasswordsVerified: { [weak self] passwords in
                    if !operation.handle.isCancelled {
                        self?.cacheExtractedLayerPasswords(passwords, for: archiveURL)
                    }
                },
                onProgress: reportProgress(for: operation)
            )
            queuedOutput = report.outputURL
            showToast(L10n.f("逐层解压完成（%d 层 · %d 个文件）：%@", report.layersTraversed.count, report.extractedFileCount, report.outputURL.lastPathComponent))
            if AppSettings.shared.revealInFinderAfterExtract {
                NSWorkspace.shared.activateFileViewerSelecting([report.outputURL])
            }
        } catch ArchiveEngineError.cancelled {
            wasCancelled = true
            showToast(L10n.s("已取消逐层解压"))
        } catch {
            queuedFailure = error.localizedDescription
            workspaceErrorMessage = L10n.f("逐层解压失败：%@", error.localizedDescription)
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
            let title = L10n.f("正在导出 %@", currentDisplayName)
            guard let operation = beginDocumentOperation(for: currentURL, title: title, cancellable: false) else { return }
            defer { finishDocumentOperation(operation) }
            do {
                try await ArchiveProcess.perform(handle: operation.handle) { handle in
                    try SmartExtractService.copyAndReplace(currentURL, at: dest, taskHandle: handle)
                }
                showToast(L10n.f("已导出到：%@", dest.lastPathComponent))
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                workspaceErrorMessage = L10n.f("导出失败：%@", error.localizedDescription)
            }
        }
    }

    public func openRepairSheetForCurrentArchive() {
        guard let url = archiveURL else { return }
        let displayName = currentDisplayName
        let outputDir = outermostArchiveParentDirectory ?? url.deletingLastPathComponent()
        let initialPassword = sessionPassword
        if let existing = metadata?.polyglotDetection {
            repairTargetRequest = RepairTargetRequest(
                sourceURL: url, displayName: displayName, defaultOutputDirectory: outputDir,
                detection: existing, initialPassword: initialPassword
            )
            return
        }
        Task {
            let det = await Task.detached(priority: .userInitiated) {
                PolyglotDetector.detect(url: url)
            }.value
            repairTargetRequest = RepairTargetRequest(
                sourceURL: url, displayName: displayName, defaultOutputDirectory: outputDir,
                detection: det, initialPassword: initialPassword
            )
        }
    }

    public func openRepairSheetForExternalURL(_ url: URL) {
        Task {
            let det = await Task.detached(priority: .userInitiated) {
                PolyglotDetector.detect(url: url)
            }.value
            repairTargetRequest = RepairTargetRequest(
                sourceURL: url,
                displayName: url.lastPathComponent,
                defaultOutputDirectory: url.deletingLastPathComponent(),
                detection: det,
                initialPassword: nil
            )
        }
    }

    public func cleanupAllOwnedScratchDirectories() {
        cancelDisplayWork()
        BrowserTasks.shared.removePending(owner: self)
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()
        quickLookTask?.cancel()
        documentOperation?.handle.cancel()
        for handle in dragPromiseHandles.values { handle.cancel() }
        cancelAllPasswordPrompts()
        nestedPasswords.removeAll()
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

    /// Runs a potentially long operation outside the password sheet, prompting only with a
    /// bounded fast probe (FastZip header check or <= 32 MiB 7z probe) so multi-GB work never
    /// freezes inside "正在验证密码…" without a progress bar.
    private func runLongOperationWithPassword<Value: Sendable>(
        archiveURL: URL,
        targetEntries: [ArchiveEntry],
        startingPassword: String?,
        codePage: CodePageOption,
        explicitType: DetectedArchiveType?,
        listedMetadata: ArchiveMetadata?,
        title: String,
        subtitle: String,
        operation: DocumentOperation? = nil,
        resumeTitle: String = "",
        taskHandle: ArchiveTaskHandle? = nil,
        perform: @escaping @MainActor @Sendable (String?) async throws -> Value
    ) async throws -> (Value, String?) {
        let encryptedFiles = targetEntries.filter { !$0.isDirectory && $0.isEncrypted }
        let smallest = encryptedFiles.min(by: { ($0.size, $0.packedSize ?? 0) < ($1.size, $1.packedSize ?? 0) })
        let targetPathSet: Set<String>? = encryptedFiles.isEmpty ? nil : Set(encryptedFiles.flatMap { [$0.path, $0.normalizedPath] })
        let effectiveHandle = operation?.handle ?? taskHandle

        @MainActor
        func boundedProbe(_ candidate: String?) async throws {
            guard let smallest else { return }
            let fastResult = try await FastZipExtractor.shared.tryVerifyPassword(
                archiveURL: archiveURL,
                password: candidate,
                codePage: codePage,
                skipMacJunk: false,
                listedMetadata: listedMetadata,
                targetEntryPaths: targetPathSet,
                taskHandle: effectiveHandle
            )
            switch fastResult {
            case .verified, .notEncrypted:
                return
            case .passwordRequired:
                throw ArchiveEngineError.passwordRequired
            case .wrongPassword:
                throw ArchiveEngineError.wrongPassword
            case .fallbackToSevenZip:
                guard let candidate, !candidate.isEmpty else {
                    throw ArchiveEngineError.passwordRequired
                }
                // Only run 7zz test inside the prompt when the smallest entry is <= 32 MiB;
                // larger entries close the sheet immediately and validate during real extraction.
                guard smallest.size <= 32 * 1024 * 1024 else { return }
                try await SevenZipEngine.shared.verifyEntryPassword(
                    at: archiveURL, entryPath: smallest.path, password: candidate,
                    codePage: codePage, explicitType: explicitType, taskHandle: effectiveHandle
                )
            }
        }

        var currentPassword = startingPassword
        // Upfront fast pre-check avoids spawning 7zz just to discover passwordRequired/wrongPassword.
        if smallest != nil {
            do {
                try await boundedProbe(currentPassword)
            } catch ArchiveEngineError.passwordRequired {
                let entered: String?
                if let operation {
                    entered = await promptForTaskPassword(
                        operation, title: title, subtitle: subtitle, isRetry: false,
                        resumeTitle: resumeTitle, verifyPassword: { try await boundedProbe($0) }
                    )
                } else {
                    entered = await promptForPassword(
                        title: title, subtitle: subtitle, isRetry: false,
                        verifyPassword: { try await boundedProbe($0) }
                    )
                }
                guard let entered else { throw ArchiveEngineError.cancelled }
                currentPassword = entered
            } catch ArchiveEngineError.wrongPassword {
                let isRetry = !(currentPassword?.isEmpty ?? true)
                let entered: String?
                if let operation {
                    entered = await promptForTaskPassword(
                        operation, title: title, subtitle: subtitle, isRetry: isRetry,
                        resumeTitle: resumeTitle, verifyPassword: { try await boundedProbe($0) }
                    )
                } else {
                    entered = await promptForPassword(
                        title: title, subtitle: subtitle, isRetry: isRetry,
                        verifyPassword: { try await boundedProbe($0) }
                    )
                }
                guard let entered else { throw ArchiveEngineError.cancelled }
                currentPassword = entered
            }
        }

        var hadUnverifiedFallback = false
        while true {
            try effectiveHandle?.checkCancellation()
            do {
                let value = try await perform(currentPassword)
                return (value, currentPassword)
            } catch ArchiveEngineError.passwordRequired {
                let shouldProbe = !hadUnverifiedFallback
                let verifyClosure: ArchivePasswordVerifier = { candidate in
                    guard !candidate.isEmpty else { throw ArchiveEngineError.passwordRequired }
                    if shouldProbe { try await boundedProbe(candidate) }
                }
                let entered: String?
                if let operation {
                    entered = await promptForTaskPassword(
                        operation, title: title, subtitle: subtitle, isRetry: false,
                        resumeTitle: resumeTitle, verifyPassword: verifyClosure
                    )
                } else {
                    entered = await promptForPassword(
                        title: title, subtitle: subtitle, isRetry: false, verifyPassword: verifyClosure
                    )
                }
                guard let entered else { throw ArchiveEngineError.cancelled }
                currentPassword = entered
            } catch ArchiveEngineError.wrongPassword {
                // If perform rejected a password that boundedProbe previously accepted (e.g. >32 MiB 7z
                // or 1-in-256 ZipCrypto false positive), don't re-run the same probe on retry; let the
                // sheet accept any non-empty password and re-run perform outside with live progress.
                hadUnverifiedFallback = true
                let isRetry = !(currentPassword?.isEmpty ?? true)
                let verifyClosure: ArchivePasswordVerifier = { candidate in
                    guard !candidate.isEmpty else { throw ArchiveEngineError.passwordRequired }
                }
                let entered: String?
                if let operation {
                    entered = await promptForTaskPassword(
                        operation, title: title, subtitle: subtitle, isRetry: isRetry,
                        resumeTitle: resumeTitle, verifyPassword: verifyClosure
                    )
                } else {
                    entered = await promptForPassword(
                        title: title, subtitle: subtitle, isRetry: isRetry, verifyPassword: verifyClosure
                    )
                }
                guard let entered else { throw ArchiveEngineError.cancelled }
                currentPassword = entered
            }
        }
    }

    private func extractEntryIntoScratch(
        entry: ArchiveEntry, archiveURL: URL, scratchDir: URL, operation: DocumentOperation
    ) async throws -> URL {
        let title = L10n.f("正在提取 %@", entry.name)
        let codePage = codePage
        let explicitType = explicitArchiveType
        let listedMeta = metadata
        let progress = reportProgress(for: operation)
        let (_, password) = try await runLongOperationWithPassword(
            archiveURL: archiveURL,
            targetEntries: [entry],
            startingPassword: sessionPassword,
            codePage: codePage,
            explicitType: explicitType,
            listedMetadata: listedMeta,
            title: L10n.s("输入压缩包密码"),
            subtitle: L10n.f("提取「%@」需要密码（仅本次会话有效）。", entry.name),
            operation: operation,
            resumeTitle: title
        ) { password in
            // Clear any partial output from a prior wrong-password attempt so provenance marks new files cleanly.
            for leftover in (try? FileManager.default.contentsOfDirectory(at: scratchDir, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: leftover)
            }
            let destinationFile = scratchDir.appendingPathComponent(entry.name, isDirectory: false)
            let usedFast = try await FastZipExtractor.shared.tryExtractSingleFile(
                archiveURL: archiveURL, entryPath: entry.path, normalizedEntryPath: entry.normalizedPath,
                destinationFile: destinationFile, password: password, codePage: codePage,
                listedMetadata: listedMeta, propagateProvenance: true,
                taskHandle: operation.handle, onProgress: progress
            )
            if !usedFast {
                try await SevenZipEngine.shared.extractEntries(
                    from: archiveURL, entries: [entry.path], destination: scratchDir,
                    password: password, codePage: codePage, explicitType: explicitType,
                    skipMacJunk: false, keepDirectoryStructure: false, totalExpectedBytes: entry.size,
                    taskHandle: operation.handle, onProgress: progress
                )
            }
        }
        let extracted = try await ArchiveProcess.perform(handle: operation.handle) { handle in
            try SmartExtractService.validateStagedDirectory(scratchDir, taskHandle: handle)
            let fileManager = FileManager.default
            let candidate = scratchDir.appendingPathComponent(entry.name)
            let extractedFile = fileManager.fileExists(atPath: candidate.path) ? candidate :
                try fileManager.contentsOfDirectory(at: scratchDir, includingPropertiesForKeys: nil).first
            var info = stat()
            guard let extractedFile, lstat(extractedFile.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG else {
                throw ArchiveEngineError.notAnArchive(entry.name)
            }
            return extractedFile
        }
        cacheSessionPassword(password, for: archiveURL)
        return extracted
    }

    // MARK: - Preview, Image Sequence & Adjacent Prefetch

    public func refreshPreviewForSelection(forceLargeFile: Bool = false) {
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        prefetchTask?.cancel()
        releasePreviewScratchDirectory()
        guard (isPreviewVisible || isLightboxPresented || layout == .gallery),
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
                if let self, self.sessionPassword == pw {
                    self.sessionPassword = nil
                    if !self.nestedStack.isEmpty { self.nestedStack[self.nestedStack.count - 1].password = nil }
                    let path = self.nestedEntryPath
                    if self.nestedPasswords[path] == pw { self.nestedPasswords.removeValue(forKey: path) }
                }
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
        guard canLoadThumbnails else { return }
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
        guard canStartDocumentAction else { return }
        previewTask?.cancel()
        previewLoadingSpinnerTask?.cancel()
        previewSkippedTooLarge = false
        previewErrorMessage = nil
        isLoadingPreview = true
        previewTask = Task { [weak self] in
            guard let self, !Task.isCancelled,
                  let operation = self.beginDocumentOperation(for: archiveURL, title: L10n.f("正在提取 %@", entry.name)) else {
                self?.isLoadingPreview = false
                return
            }
            defer { self.finishDocumentOperation(operation) }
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
                let url = try await self.extractEntryIntoScratch(entry: entry, archiveURL: archiveURL,
                                                                 scratchDir: scratchDir, operation: operation)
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
            guard let archiveURL, let entry = primarySelectedEntry else { return }
            let listingID = archiveListingID
            let codePage = codePage
            let explicitType = explicitArchiveType
            guard let pw = await promptForPassword(
                title: L10n.s("输入密码以预览文件"),
                subtitle: L10n.f("「%@」位于加密压缩包内，密码仅在当前窗口会话中生效。", entry.name),
                isRetry: previewErrorMessage != nil,
                verifyPassword: { password in
                    _ = try await PreviewCacheManager.shared.cachedFileURL(
                        for: archiveURL, entry: entry, password: password,
                        codePage: codePage, explicitType: explicitType
                    )
                }
            ), archiveListingID == listingID else { return }
            cacheSessionPassword(pw, for: archiveURL)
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
        let items = nonDirectoryEntriesInCurrentView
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
            if !isPreviewVisible && layout != .gallery {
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

        await quickLook(entry: entry, in: archiveURL)
    }

    private func quickLook(entry: ArchiveEntry, in archiveURL: URL) async {
        // Respect large-file guard on Spacebar too!
        let limit = Self.autoPreviewLimitBytes(for: entry)
        if entry.size > limit {
            showToast(L10n.f("「%@」大小为 %@，请在右侧预览面板中确认提取或打开", entry.name, formatByteCount(entry.size)))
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
        let codePage = codePage
        let explicitType = explicitArchiveType
        let (url, password) = try await runPasswordProtectedOperation(
            startingPassword: sessionPassword,
            title: L10n.s("输入压缩包密码"),
            subtitle: L10n.f("提取「%@」需要密码（仅本次会话有效）。", entry.name)
        ) {
            try await PreviewCacheManager.shared.cachedFileURL(
                for: archiveURL, entry: entry, password: $0, codePage: codePage, explicitType: explicitType
            )
        }
        cacheSessionPassword(password, for: archiveURL)
        return url
    }

    // MARK: - Extraction Actions (Anchored to Outermost Archive Folder!)

    public func smartExtractCurrentArchive() {
        guard let archiveURL else { return }
        enqueueExtraction(archiveURL) { await $0.runExtract(archiveURL: archiveURL, mode: .smart) }
    }

    public func extractHereCurrentArchive() {
        guard let archiveURL else { return }
        enqueueExtraction(archiveURL) { await $0.runExtract(archiveURL: archiveURL, mode: .here) }
    }

    public func extractToNamedFolderCurrentArchive() {
        guard let archiveURL else { return }
        enqueueExtraction(archiveURL) { await $0.runExtract(archiveURL: archiveURL, mode: .toNamedFolder) }
    }

    public func extractToChosenFolder(selectedOnly: Bool) {
        guard let archiveURL else { return }
        let selection = selectedOnly ? selectedEntries : []
        guard !selectedOnly || !selection.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = selectedOnly ? L10n.s("提取选中项到此处") : L10n.s("解压到此处")
        panel.directoryURL = outermostArchiveParentDirectory ?? archiveURL.deletingLastPathComponent()
        let revision = archiveListingID
        guard panel.runModal() == .OK, let dest = panel.url, revision == archiveListingID else { return }
        extract(to: dest, selectedOnly: selectedOnly)
    }

    func extract(to dest: URL, selectedOnly: Bool) {
        guard let archiveURL else { return }
        if selectedOnly {
            let selection = selectedEntries
            guard !selection.isEmpty else { return }
            let entriesToExtract = expandSelectedEntriesForExtraction(selection)
            enqueueExtraction(archiveURL) { await $0.runExtractSelected(archiveURL: archiveURL, entries: entriesToExtract, destination: dest) }
        } else {
            enqueueExtraction(archiveURL) { await $0.runExtract(archiveURL: archiveURL, mode: .toCustom(dest)) }
        }
    }

    private func runExtract(archiveURL: URL, mode: ExtractMode) async {
        let title = L10n.f("正在解压 %@", currentDisplayName)
        guard let operation = beginDocumentOperation(for: archiveURL, title: title) else { return }
        defer { finishDocumentOperation(operation) }

        let destinationParent = outermostArchiveParentDirectory ?? archiveURL.deletingLastPathComponent()
        let initialPW = sessionPassword
        let preloaded = preloadedListingIfUnchanged(for: archiveURL)
        do {
            let report = try await NestedWorkspaceManager.shared.recursiveExtract(
                from: archiveURL,
                destinationParent: destinationParent,
                mode: mode,
                initialPassword: initialPW,
                codePage: codePage,
                skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                conflictPolicy: AppSettings.shared.extractConflictPolicy,
                preloadedListing: preloaded,
                taskHandle: operation.handle,
                passwordProvider: { [weak self] archiveName, isRetry, verifyPassword in
                    await self?.promptForTaskPassword(
                        operation,
                        title: isRetry ? L10n.s("密码错误") : L10n.s("输入解压密码"),
                        subtitle: isRetry
                            ? L10n.f("请重新输入「%@」的解压密码。", archiveName)
                            : L10n.f("「%@」受密码保护。", archiveName),
                        isRetry: isRetry,
                        resumeTitle: L10n.f("正在解压 %@", archiveName),
                        verifyPassword: verifyPassword
                    )
                },
                onPasswordsVerified: { [weak self] passwords in
                    if !operation.handle.isCancelled {
                        self?.cacheExtractedLayerPasswords(passwords, for: archiveURL)
                    }
                },
                onProgress: reportProgress(for: operation)
            )
            queuedOutput = report.outputURL
            if report.layersTraversed.count > 1 {
                showToast(L10n.f("逐层解压完成（%d 层 · %d 个文件）：%@", report.layersTraversed.count, report.extractedFileCount, report.outputURL.lastPathComponent))
            } else {
                showToast(L10n.f("解压完成：%@", report.outputURL.lastPathComponent))
            }
            if AppSettings.shared.revealInFinderAfterExtract {
                NSWorkspace.shared.activateFileViewerSelecting([report.outputURL])
            }
        } catch ArchiveEngineError.cancelled {
            wasCancelled = true
            showToast(L10n.s("已取消解压"))
        } catch {
            queuedFailure = error.localizedDescription
            workspaceErrorMessage = L10n.f("解压失败：%@", error.localizedDescription)
        }
    }

    private func runExtractSelected(archiveURL: URL, entries: [ArchiveEntry], destination: URL) async {
        let title = L10n.f("正在提取 %d 个项目", entries.count)
        guard let operation = beginDocumentOperation(for: archiveURL, title: title) else { return }
        defer { finishDocumentOperation(operation) }

        let codePage = codePage
        let explicitType = explicitArchiveType
        let progress = reportProgress(for: operation)
        let listedMeta = metadata
        do {
            let (_, password) = try await runLongOperationWithPassword(
                archiveURL: archiveURL,
                targetEntries: entries,
                startingPassword: sessionPassword,
                codePage: codePage,
                explicitType: explicitType,
                listedMetadata: listedMeta,
                title: L10n.s("输入解压密码"),
                subtitle: L10n.s("提取选中文件需要密码。"),
                operation: operation,
                resumeTitle: title
            ) { password in
                try await SmartExtractService.shared.extractSelectedEntries(
                    archiveURL: archiveURL, entries: entries, destinationDirectory: destination,
                    password: password, codePage: codePage, explicitType: explicitType,
                    skipMacJunk: AppSettings.shared.skipMacJunkOnExtract,
                    conflictPolicy: AppSettings.shared.extractConflictPolicy,
                    taskHandle: operation.handle, onProgress: progress
                )
            }
            cacheSessionPassword(password, for: archiveURL)
            queuedOutput = destination
            showToast(L10n.f("已提取选中项到 %@", destination.lastPathComponent))
            if AppSettings.shared.revealInFinderAfterExtract {
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            }
        } catch ArchiveEngineError.cancelled {
            wasCancelled = true
            showToast(L10n.s("已取消解压"))
        } catch {
            queuedFailure = error.localizedDescription
            workspaceErrorMessage = L10n.f("解压失败：%@", error.localizedDescription)
        }
    }

    // MARK: - Safe Drag-Out Extraction (Immutable Snapshot + Staged Publish + Encrypted Password Prompt)

    // Finder requests one promise per item. Reserve the original names before disambiguating
    // repeated basenames from search results or the all-images view.
    private func suggestedDragName(for entry: ArchiveEntry) -> String {
        guard selectedEntryIDs.count > 1, selectedEntryIDs.contains(entry.id) else { return entry.name }
        let revision = displayedEntriesRevision
        if dragNames?.revision != revision {
            let items = selectedEntries.sorted { $0.id < $1.id }
            var reserved = Set(items.map { $0.name.lowercased() })
            var next: [String: Int] = [:]
            var names: [String: String] = [:]
            for item in items {
                let key = item.name.lowercased()
                guard var number = next[key] else {
                    next[key] = 2
                    continue
                }
                let name = item.name as NSString
                let suffix = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
                var candidate: String
                repeat {
                    candidate = "\(name.deletingPathExtension) (\(number))\(suffix)"
                    number += 1
                } while !reserved.insert(candidate.lowercased()).inserted
                names[item.id] = candidate
                next[key] = number
            }
            dragNames = (revision, names)
        }
        return dragNames?.byID[entry.id] ?? entry.name
    }

    public func makeDragSnapshot(for entry: ArchiveEntry, batchID: UUID? = nil) -> DragPromiseSnapshot? {
        guard let archiveURL else { return nil }
        let safeName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeName.isEmpty, safeName != ".", safeName != "..", !safeName.contains("/") else { return nil }
        let expandedEntries = entry.isDirectory ? expandSelectedEntriesForExtraction([entry]) : [entry]
        let snapshot = DragPromiseSnapshot(
            archiveURL: archiveURL,
            entry: entry,
            suggestedName: suggestedDragName(for: entry),
            descendantPaths: expandedEntries.map(\.path),
            descendantEntries: expandedEntries,
            password: sessionPassword,
            codePage: codePage,
            explicitType: explicitArchiveType,
            skipMacJunk: skipMacJunkForDisplay,
            isArchiveRoot: false,
            batchID: batchID
        )
        if let batchID {
            registerDragBatchSnapshot(snapshot, batchID: batchID)
        }
        return snapshot
    }

    /// Creates a drag snapshot for any sidebar directory node, including implicit directories and the archive root.
    public func makeDirectoryDragSnapshot(for node: ArchiveDirectoryNode) -> DragPromiseSnapshot? {
        guard let archiveURL else { return nil }
        let normalized = node.fullPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalized.isEmpty {
            let rawStem = archiveURL.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            let folderName = (!rawStem.isEmpty && rawStem != "." && rawStem != ".." && !rawStem.contains("/")) ? rawStem : "Archive"
            let syntheticRoot = ArchiveEntry(
                path: folderName,
                isDirectory: true,
                size: nil,
                packedSize: nil,
                modifiedDate: nil,
                isEncrypted: allEntries.contains(where: \.isEncrypted)
            )
            return DragPromiseSnapshot(
                archiveURL: archiveURL,
                entry: syntheticRoot,
                suggestedName: folderName,
                descendantPaths: allEntries.map(\.path),
                descendantEntries: allEntries,
                password: sessionPassword,
                codePage: codePage,
                explicitType: explicitArchiveType,
                skipMacJunk: skipMacJunkForDisplay,
                isArchiveRoot: true,
                batchID: nil
            )
        }

        let dirEntry: ArchiveEntry
        if let existing = allEntries.first(where: { $0.isDirectory && $0.normalizedPath == normalized }) {
            dirEntry = existing
        } else {
            let prefix = normalized + "/"
            let firstChild = allEntries.first(where: { $0.normalizedPath.hasPrefix(prefix) })
            dirEntry = ArchiveEntry(
                path: normalized,
                isDirectory: true,
                size: nil,
                packedSize: nil,
                modifiedDate: firstChild?.modifiedDate,
                isEncrypted: firstChild?.isEncrypted ?? false
            )
        }
        return makeDragSnapshot(for: dirEntry, batchID: nil)
    }

    public func discardDragBatch(_ batchID: UUID) {
        if let batch = dragBatches.removeValue(forKey: batchID) {
            batch.cleanupStaging()
        }
    }

    private func registerDragBatchSnapshot(_ snapshot: DragPromiseSnapshot, batchID: UUID) {
        // Bound unconsumed drags in case a drag session is cancelled before any promise fires.
        if dragBatches.count >= 16 {
            let staleIDs = dragBatches.values.filter { !$0.extracted }.map(\.id)
            for id in staleIDs where id != batchID {
                dragBatches.removeValue(forKey: id)?.cleanupStaging()
            }
        }
        let batch = dragBatches[batchID] ?? {
            let created = DragBatchState(id: batchID)
            dragBatches[batchID] = created
            return created
        }()
        batch.snapshots.append(snapshot)
        batch.remaining += 1
    }

    private func beginDragProgress(title: String, detail: String?) -> Bool {
        dragProgressCount += 1
        guard documentOperation == nil else { return false }
        activeTaskCancellable = true
        activeTask = ArchiveTaskProgress(title: title, fractionCompleted: -1, currentItem: detail ?? "")
        return true
    }

    private func updateDragProgress(_ progress: ArchiveTaskProgress) {
        guard documentOperation == nil, dragProgressCount > 0 else { return }
        activeTask = ArchiveTaskProgress(
            title: L10n.s("正在拖出提取"),
            fractionCompleted: progress.fractionCompleted,
            currentItem: progress.currentItem,
            bytesPerSecond: progress.bytesPerSecond,
            estimatedRemainingSeconds: progress.estimatedRemainingSeconds
        )
    }

    private func endDragProgress() {
        dragProgressCount = max(0, dragProgressCount - 1)
        if dragProgressCount == 0 && documentOperation == nil {
            activeTask = nil
        }
    }

    public func fulfillDragPromise(snapshot: DragPromiseSnapshot, to destinationFileURL: URL) async throws {
        let safeName = snapshot.entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeName.isEmpty, safeName != ".", safeName != "..", !safeName.contains("/") else {
            throw ArchiveEngineError.unsupportedOperation(L10n.s("检测到非法目录路径，已阻止提取。"))
        }
        // Finder can request several promises from one drag. Keep the archive stable until all of them finish.
        guard documentOperation == nil, !isLoadingArchive else { throw ArchiveEngineError.cancelled }

        let id = UUID()
        let handle = ArchiveTaskHandle()
        dragPromiseHandles[id] = handle
        defer { dragPromiseHandles[id] = nil }

        // Multi-item drag batch: extract all dragged entries in a single 7zz pass so solid archives
        // (7z / rar / tar.gz) are never scanned N times.
        if let batchID = snapshot.batchID,
           let batch = dragBatches[batchID],
           batch.snapshots.count > 1 {
            try await fulfillBatchedDragPromise(snapshot: snapshot, batch: batch, to: destinationFileURL, handle: handle)
            return
        }

        _ = beginDragProgress(title: L10n.s("正在拖出提取"), detail: snapshot.suggestedName)
        defer { endDragProgress() }

        let expectedBytes: UInt64 = snapshot.descendantEntries.reduce(0) { acc, item in
            guard !item.isDirectory, let size = item.uncompressedSize else { return acc }
            let (sum, overflow) = acc.addingReportingOverflow(size)
            return overflow ? UInt64.max : sum
        }
        let progressCallback: @Sendable (ArchiveTaskProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                self?.updateDragProgress(progress)
            }
        }

        let dragListedMeta = (archiveURL == snapshot.archiveURL) ? metadata : nil
        let dragTargets = snapshot.descendantEntries.isEmpty ? [snapshot.entry] : snapshot.descendantEntries
        let ((), password) = try await runLongOperationWithPassword(
            archiveURL: snapshot.archiveURL,
            targetEntries: dragTargets,
            startingPassword: (archiveURL == snapshot.archiveURL ? sessionPassword : nil) ?? snapshot.password,
            codePage: snapshot.codePage,
            explicitType: snapshot.explicitType,
            listedMetadata: dragListedMeta,
            title: L10n.s("输入密码以拖出提取"),
            subtitle: L10n.f("「%@」位于加密压缩包内。", snapshot.entry.name),
            taskHandle: handle
        ) { password in
            let stagingDir = try await ArchiveProcess.perform(handle: handle) { _ in
                guard !SmartExtractService.isSameFile(snapshot.archiveURL, destinationFileURL) else {
                    throw ArchiveEngineError.unsupportedOperation(L10n.s("请选择不同于原压缩包的临时文件位置。"))
                }
                return try ArchiveProcess.makeTemporaryDirectory()
            }
            defer {
                DispatchQueue.global(qos: .utility).async {
                    try? FileManager.default.removeItem(at: stagingDir)
                }
            }

            if snapshot.isArchiveRoot {
                try await SevenZipEngine.shared.extractEntries(
                    from: snapshot.archiveURL,
                    entries: nil,
                    destination: stagingDir,
                    password: password,
                    codePage: snapshot.codePage,
                    explicitType: snapshot.explicitType,
                    skipMacJunk: snapshot.skipMacJunk,
                    keepDirectoryStructure: true,
                    totalExpectedBytes: expectedBytes,
                    taskHandle: handle,
                    onProgress: progressCallback
                )
            } else if snapshot.entry.isDirectory {
                try await SevenZipEngine.shared.extractEntries(
                    from: snapshot.archiveURL,
                    entries: snapshot.descendantPaths,
                    destination: stagingDir,
                    password: password,
                    codePage: snapshot.codePage,
                    explicitType: snapshot.explicitType,
                    skipMacJunk: snapshot.skipMacJunk,
                    keepDirectoryStructure: true,
                    totalExpectedBytes: expectedBytes,
                    taskHandle: handle,
                    onProgress: progressCallback
                )
            } else {
                let stagedFileURL = stagingDir.appendingPathComponent(safeName)
                let usedFast = try await FastZipExtractor.shared.tryExtractSingleFile(
                    archiveURL: snapshot.archiveURL,
                    entryPath: snapshot.entry.path,
                    normalizedEntryPath: snapshot.entry.normalizedPath,
                    destinationFile: stagedFileURL,
                    password: password,
                    codePage: snapshot.codePage,
                    listedMetadata: dragListedMeta,
                    propagateProvenance: true,
                    taskHandle: handle,
                    onProgress: progressCallback
                )
                if !usedFast {
                    try await SevenZipEngine.shared.extractEntries(
                        from: snapshot.archiveURL,
                        entries: [snapshot.entry.path],
                        destination: stagingDir,
                        password: password,
                        codePage: snapshot.codePage,
                        explicitType: snapshot.explicitType,
                        skipMacJunk: false,
                        keepDirectoryStructure: false,
                        totalExpectedBytes: expectedBytes,
                        taskHandle: handle,
                        onProgress: progressCallback
                    )
                    // Rename extracted file to `safeName` when its archive basename differs.
                    try await ArchiveProcess.perform(handle: handle) { handle in
                        try SmartExtractService.validateStagedDirectory(stagingDir, taskHandle: handle)
                        if !FileManager.default.fileExists(atPath: stagedFileURL.path),
                           let extracted = try FileManager.default.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: nil).first {
                            try FileManager.default.moveItem(at: extracted, to: stagedFileURL)
                        }
                    }
                }
            }
            try await ArchiveProcess.perform(handle: handle) { handle in
                let stagedItem: URL
                if snapshot.isArchiveRoot {
                    try SmartExtractService.validateStagedDirectory(stagingDir, taskHandle: handle)
                    if snapshot.skipMacJunk {
                        try SmartExtractService.stripMacJunk(in: stagingDir, taskHandle: handle)
                    }
                    try SmartExtractService.redecodeStagedPathsIfNeeded(
                        in: stagingDir, entries: snapshot.descendantEntries, taskHandle: handle
                    )
                    stagedItem = stagingDir
                } else if snapshot.entry.isDirectory {
                    try SmartExtractService.validateStagedDirectory(stagingDir, taskHandle: handle)
                    if snapshot.skipMacJunk {
                        try SmartExtractService.stripMacJunk(in: stagingDir, taskHandle: handle)
                    }
                    try SmartExtractService.redecodeStagedPathsIfNeeded(
                        in: stagingDir, entries: snapshot.descendantEntries, taskHandle: handle
                    )
                    stagedItem = try SmartExtractService.stagedDirectory(
                        at: snapshot.entry.normalizedPath, in: stagingDir, taskHandle: handle
                    )
                } else {
                    stagedItem = stagingDir.appendingPathComponent(safeName)
                }
                try SmartExtractService.copyAndReplace(stagedItem, at: destinationFileURL, taskHandle: handle)
            }
        }
        cacheSessionPassword(password, for: snapshot.archiveURL)
    }

    private func fulfillBatchedDragPromise(
        snapshot: DragPromiseSnapshot,
        batch: DragBatchState,
        to destinationFileURL: URL,
        handle: ArchiveTaskHandle
    ) async throws {
        let totalCount = batch.snapshots.count
        _ = beginDragProgress(
            title: L10n.s("正在拖出提取"),
            detail: L10n.f("%@ 等 %d 项", batch.snapshots.first?.suggestedName ?? snapshot.suggestedName, totalCount)
        )
        defer {
            endDragProgress()
            batch.remaining -= 1
            if batch.remaining <= 0 {
                batch.cleanupStaging()
                dragBatches.removeValue(forKey: batch.id)
            }
        }

        if let err = batch.terminalError {
            throw err
        }

        if !batch.extracted {
            var seenPaths: Set<String> = []
            var allPaths: [String] = []
            var allBatchEntries: [ArchiveEntry] = []
            var totalBytes: UInt64 = 0
            for item in batch.snapshots {
                for entry in item.descendantEntries {
                    if seenPaths.insert(entry.path).inserted {
                        allPaths.append(entry.path)
                        allBatchEntries.append(entry)
                        if !entry.isDirectory, let size = entry.uncompressedSize {
                            let (sum, overflow) = totalBytes.addingReportingOverflow(size)
                            totalBytes = overflow ? UInt64.max : sum
                        }
                    }
                }
            }

            let batchPaths = allPaths
            let batchEntries = allBatchEntries
            let expectedBytes = totalBytes

            let progressCallback: @Sendable (ArchiveTaskProgress) -> Void = { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.updateDragProgress(progress)
                }
            }

            let batchListedMeta = (archiveURL == snapshot.archiveURL) ? metadata : nil
            do {
                let (stagingDir, password) = try await runLongOperationWithPassword(
                    archiveURL: snapshot.archiveURL,
                    targetEntries: batchEntries,
                    startingPassword: (archiveURL == snapshot.archiveURL ? sessionPassword : nil) ?? snapshot.password,
                    codePage: snapshot.codePage,
                    explicitType: snapshot.explicitType,
                    listedMetadata: batchListedMeta,
                    title: L10n.s("输入密码以拖出提取"),
                    subtitle: L10n.f("「%@」位于加密压缩包内。", snapshot.entry.name),
                    taskHandle: handle
                ) { password in
                    let dir = try await ArchiveProcess.perform(handle: handle) { _ in
                        guard !SmartExtractService.isSameFile(snapshot.archiveURL, destinationFileURL) else {
                            throw ArchiveEngineError.unsupportedOperation(L10n.s("请选择不同于原压缩包的临时文件位置。"))
                        }
                        return try ArchiveProcess.makeTemporaryDirectory()
                    }
                    do {
                        try await SevenZipEngine.shared.extractEntries(
                            from: snapshot.archiveURL,
                            entries: batchPaths,
                            destination: dir,
                            password: password,
                            codePage: snapshot.codePage,
                            explicitType: snapshot.explicitType,
                            skipMacJunk: snapshot.skipMacJunk,
                            keepDirectoryStructure: true,
                            totalExpectedBytes: expectedBytes,
                            taskHandle: handle,
                            onProgress: progressCallback
                        )
                        try await ArchiveProcess.perform(handle: handle) { handle in
                            try SmartExtractService.validateStagedDirectory(dir, taskHandle: handle)
                            if snapshot.skipMacJunk {
                                try SmartExtractService.stripMacJunk(in: dir, taskHandle: handle)
                            }
                            try SmartExtractService.redecodeStagedPathsIfNeeded(
                                in: dir, entries: batchEntries, taskHandle: handle
                            )
                        }
                        return dir
                    } catch {
                        DispatchQueue.global(qos: .utility).async {
                            try? FileManager.default.removeItem(at: dir)
                        }
                        throw error
                    }
                }
                cacheSessionPassword(password, for: snapshot.archiveURL)
                batch.stagingDir = stagingDir
                batch.extracted = true
            } catch {
                batch.terminalError = error
                throw error
            }
        }

        guard let stagingDir = batch.stagingDir else {
            throw ArchiveEngineError.cancelled
        }

        try await ArchiveProcess.perform(handle: handle) { handle in
            guard !SmartExtractService.isSameFile(snapshot.archiveURL, destinationFileURL) else {
                throw ArchiveEngineError.unsupportedOperation(L10n.s("请选择不同于原压缩包的临时文件位置。"))
            }
            let stagedItem: URL
            if snapshot.entry.isDirectory {
                stagedItem = try SmartExtractService.stagedDirectory(
                    at: snapshot.entry.normalizedPath, in: stagingDir, taskHandle: handle
                )
            } else {
                stagedItem = try SmartExtractService.stagedFile(
                    at: snapshot.entry.normalizedPath, in: stagingDir, taskHandle: handle
                )
            }
            try SmartExtractService.copyAndReplace(stagedItem, at: destinationFileURL, taskHandle: handle)
        }
        batch.succeededCount += 1
    }

    private func expandSelectedEntriesForExtraction(_ entries: [ArchiveEntry]) -> [ArchiveEntry] {
        // Scan the listing once even when thousands of folders are selected.
        let folders = Set(entries.lazy.filter(\.isDirectory).map(\.normalizedPath))
        let paths = Set(entries.lazy.filter { !$0.isDirectory }.map(\.path))
        var seen: Set<String> = []
        return (folders.isEmpty ? entries : allEntries).filter { entry in
            if paths.contains(entry.path) || folders.contains(entry.normalizedPath) {
                return seen.insert(entry.path).inserted
            }
            var parent = entry.parentPath[...]
            while !parent.isEmpty {
                if folders.contains(String(parent)) { return seen.insert(entry.path).inserted }
                guard let slash = parent.lastIndex(of: "/") else { break }
                parent = parent[..<slash]
            }
            return false
        }
    }

    private func expandSelectedPathsForExtraction(_ entries: [ArchiveEntry]) -> [String] {
        expandSelectedEntriesForExtraction(entries).map(\.path)
    }

    // MARK: - Integrity Test

    public func testCurrentArchiveIntegrity() {
        guard let archiveURL else { return }
        Task {
            let title = L10n.f("正在测试完整性 %@", currentDisplayName)
            guard let operation = beginDocumentOperation(for: archiveURL, title: title) else { return }
            defer { finishDocumentOperation(operation) }

            let expected = currentArchiveTotals.totalSize
            let explicitType = explicitArchiveType
            let listedMeta = metadata
            let entriesSnapshot = allEntries
            let progress = reportProgress(for: operation)
            do {
                let (report, password) = try await runLongOperationWithPassword(
                    archiveURL: archiveURL,
                    targetEntries: entriesSnapshot,
                    startingPassword: sessionPassword,
                    codePage: codePage,
                    explicitType: explicitType,
                    listedMetadata: listedMeta,
                    title: L10n.s("输入密码以测试完整性"),
                    subtitle: L10n.s("校验加密文件 CRC 需要密码。"),
                    operation: operation,
                    resumeTitle: title
                ) { password in
                    try await SevenZipEngine.shared.testIntegrity(
                        at: archiveURL, password: password, explicitType: explicitType,
                        totalExpectedBytes: expected, taskHandle: operation.handle, onProgress: progress
                    )
                }
                cacheSessionPassword(password, for: archiveURL)
                integrityReport = report
            } catch ArchiveEngineError.cancelled {
                showToast(L10n.s("已取消完整性测试"))
            } catch {
                workspaceErrorMessage = L10n.f("测试失败：%@", error.localizedDescription)
            }
        }
    }

    // MARK: - Edit Archive (Add / Delete / Rename)

    public func addFilesViaPanel() {
        guard isEditableArchive else {
            showToast(isInsideNestedArchive ? L10n.s("嵌套临时层为只读，请导出后再编辑。") : L10n.s("此格式或伪装压缩包不支持直接修改，请先修复为标准压缩包。"))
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
            let title = L10n.f("正在添加 %d 个文件到压缩包", urls.count)
            guard let operation = beginDocumentOperation(for: archiveURL, title: title) else { return }
            defer { finishDocumentOperation(operation) }
            do {
                try await ArchiveWriter.shared.acquire(archiveURL.lastPathComponent, handle: operation.handle)
                defer { ArchiveWriter.shared.release(operation.handle) }
                try await SevenZipEngine.shared.addFiles(
                    to: archiveURL,
                    files: urls,
                    targetSubdirectory: selectedDirectoryPath,
                    password: sessionPassword,
                    taskHandle: operation.handle,
                    onProgress: reportProgress(for: operation)
                )
                showToast(L10n.f("已添加 %d 个项目", urls.count))
                hideProgress(for: operation)
                await reloadArchiveListing()
            } catch ArchiveEngineError.cancelled {
                showToast(L10n.s("已取消添加"))
            } catch {
                workspaceErrorMessage = L10n.f("添加失败：%@", error.localizedDescription)
            }
        }
    }

    public func deleteSelectedEntries() {
        guard let archiveURL, isEditableArchive, !selectedEntries.isEmpty else { return }
        let listingID = archiveListingID
        let targets = expandSelectedPathsForExtraction(selectedEntries)
        let count = selectedEntries.count

        let alert = NSAlert()
        alert.messageText = L10n.f("确定从压缩包中删除选中的 %d 个项目？", count)
        alert.informativeText = L10n.f("此操作将直接修改「%@」，无法撤销。", currentDisplayName)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.s("删除"))
        alert.addButton(withTitle: L10n.s("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard archiveListingID == listingID else { return }

        Task {
            let title = L10n.f("正在删除 %d 个项目", count)
            guard let operation = beginDocumentOperation(for: archiveURL, title: title, cancellable: false) else { return }
            defer { finishDocumentOperation(operation) }
            do {
                try await ArchiveWriter.shared.acquire(archiveURL.lastPathComponent, handle: operation.handle)
                defer { ArchiveWriter.shared.release(operation.handle) }
                try await SevenZipEngine.shared.deleteEntries(
                    from: archiveURL,
                    entryPaths: targets,
                    password: sessionPassword,
                    taskHandle: operation.handle,
                    onProgress: reportProgress(for: operation)
                )
                selectedEntryIDs = []
                showToast(L10n.f("已删除 %d 个项目", count))
                hideProgress(for: operation)
                await reloadArchiveListing()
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
            let title = L10n.f("正在重命名为 %@", trimmed)
            guard let operation = beginDocumentOperation(for: archiveURL, title: title, cancellable: false) else { return }
            defer { finishDocumentOperation(operation) }
            do {
                try await ArchiveWriter.shared.acquire(archiveURL.lastPathComponent, handle: operation.handle)
                defer { ArchiveWriter.shared.release(operation.handle) }
                try await SevenZipEngine.shared.renameEntry(
                    in: archiveURL,
                    oldPath: entry.path,
                    newPath: newPath,
                    password: sessionPassword,
                    taskHandle: operation.handle,
                    onProgress: reportProgress(for: operation)
                )
                showToast(L10n.f("已重命名为 %@", trimmed))
                hideProgress(for: operation)
                await reloadArchiveListing()
            } catch {
                workspaceErrorMessage = L10n.f("重命名失败：%@", error.localizedDescription)
            }
        }
    }

    // MARK: - Archive Comment

    public func openCommentSheet() {
        guard archiveComment != nil || canEditArchiveComment else { return }
        showCommentSheet = true
    }

    public func saveArchiveComment(_ comment: String) {
        guard let archiveURL, canEditArchiveComment else { return }
        let normalized = comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : comment
        showCommentSheet = false
        Task {
            guard let operation = beginDocumentOperation(for: archiveURL, title: L10n.s("正在保存注释"), cancellable: false) else {
                return
            }
            defer { finishDocumentOperation(operation) }
            do {
                try await ArchiveWriter.shared.acquire(archiveURL.lastPathComponent, handle: operation.handle)
                defer { ArchiveWriter.shared.release(operation.handle) }
                try await Task.detached(priority: .userInitiated) {
                    try ArchiveCommentService.writeZipComment(normalized, to: archiveURL)
                }.value
                showToast(normalized.isEmpty ? L10n.s("已删除压缩包注释") : L10n.s("已保存压缩包注释"))
                hideProgress(for: operation)
                await reloadArchiveListing()
            } catch {
                workspaceErrorMessage = L10n.f("保存注释失败：%@", error.localizedDescription)
            }
        }
    }

    // MARK: - Open File Dialog & Drop Handling

    public func openArchiveViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = L10n.s("支持常见压缩格式，也能直接打开嵌在视频或图片中的压缩包")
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
                    return SharedConstants.isKnownArchiveURL(first) || SharedConstants.isKnownArchiveURL(resolved) || PolyglotDetector.detect(url: first) != nil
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
        documentOperation?.handle.cancel()
        for handle in dragPromiseHandles.values {
            handle.cancel()
        }
    }

    public func promptForPassword(
        title: String,
        subtitle: String,
        isRetry: Bool,
        showSessionReuseOption: Bool = false,
        verifyPassword: @escaping ArchivePasswordVerifier
    ) async -> String? {
        let req = PendingPasswordRequest(
            title: title,
            subtitle: subtitle,
            isRetry: isRetry,
            showSessionReuseOption: showSessionReuseOption,
            verifyPassword: verifyPassword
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

    public func submitPassword(_ password: String, for requestID: UUID) async throws {
        guard let request = passwordRequest, request.id == requestID else { return }
        try await request.verifyPassword(password)
        try Task.checkCancellation()
        guard passwordRequest?.id == requestID else { return }
        let cont = passwordContinuation
        passwordContinuation = nil
        passwordRequest = nil
        cont?.resume(returning: password)
        advanceNextPasswordPrompt()
    }

    public func cancelPasswordPrompt(for requestID: UUID) {
        guard passwordRequest?.id == requestID else { return }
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

    func isHiddenMacJunk(_ entry: ArchiveEntry) -> Bool {
        skipMacJunkForDisplay && Self.isMacJunkPath(entry)
    }

    nonisolated private static func isMacJunkPath(_ entry: ArchiveEntry) -> Bool {
        SmartExtractService.isMacJunk(components: SmartExtractService.components(of: entry))
    }
}

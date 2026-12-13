@preconcurrency import AppKit
import CoreServices
import UniformTypeIdentifiers

/// Live status of one format, read back from Launch Services.
public struct AssociationStatusItem: Identifiable, Sendable {
    public let format: ArchiveFormatEntry
    public let state: AssociationState
    public let defaultAppName: String?
    /// False when the default is a ParcelZip copy at another path (old download, moved app).
    public let registrationHealthy: Bool
    public var id: String { format.id }
}

/// Shared file-association model for the onboarding and Settings → File Associations.
/// Uses only public NSWorkspace / Launch Services APIs, acts only on explicit user actions,
/// and reports every result from a fresh read-back.
@MainActor
public final class FileAssociationModel: ObservableObject {
    public enum BannerKind { case success, pending, danger }
    public struct Banner: Equatable {
        public let kind: BannerKind
        public let text: String
    }
    public struct ApplySummary: Sendable {
        public var confirmed: [String] = []
        public var unchanged: [String] = []
        public var pending: [String] = []
        public var cancelled: [String] = []
        public var failed: [(id: String, message: String)] = []
    }

    @Published public private(set) var items: [AssociationStatusItem] = []
    @Published public var selection: Set<String> = []
    @Published public private(set) var isBusy = false
    @Published public private(set) var isLoading = false
    @Published public private(set) var results: [String: AssociationOutcome] = [:]
    @Published public private(set) var failureDetails: [String: String] = [:]
    @Published public private(set) var banner: Banner?

    public let formats: [ArchiveFormatEntry]
    private nonisolated(unsafe) var activationObserver: NSObjectProtocol?

    public init() {
        formats = ArchiveFormatCatalog.formats(infoDictionary: Bundle.main.infoDictionary ?? [:])
    }

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    public var associatedCount: Int { items.filter { $0.state == .associated }.count }
    public var commonIDs: [String] { formats.filter(\.isCommon).map(\.id) }

    /// Re-reads the system whenever the app becomes active (e.g. back from Finder's Get Info).
    public func startObservingActivation() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    public func stopObservingActivation() {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
    }

    public func refresh() {
        isLoading = items.isEmpty
        items = formats.map(Self.query)
        isLoading = false
        reconcilePending()
    }

    /// Disk images are left out: making ParcelZip their default would stop .dmg / .iso from mounting
    /// on double-click. They can still be ticked one by one.
    public func selectAll() { selection = Set(formats.filter { !ArchiveFormatCatalog.diskImageTypes.contains($0.id) }.map(\.id)) }
    public func selectCommon() { selection = Set(commonIDs) }
    public func clearSelection() { selection = [] }

    /// Selected formats that are not already (healthily) associated.
    public var pendingSelection: [String] {
        items.filter { selection.contains($0.id) && !($0.state == .associated && $0.registrationHealthy) }.map(\.id)
    }

    public func label(for id: String) -> String {
        formats.first { $0.id == id }?.label ?? id
    }

    // MARK: Query

    private static func query(_ format: ArchiveFormatEntry) -> AssociationStatusItem {
        guard let type = UTType(format.id) else {
            return AssociationStatusItem(format: format, state: .unknown, defaultAppName: nil, registrationHealthy: true)
        }
        let workspace = NSWorkspace.shared
        let defaultURL = workspace.urlForApplication(toOpen: type)
        let candidates = workspace.urlsForApplications(toOpen: type)
        let ourID = SharedConstants.appBundleID
        let isCandidate = candidates.contains { Bundle(url: $0)?.bundleIdentifier == ourID }
        let defaultID = defaultURL.flatMap { Bundle(url: $0)?.bundleIdentifier }
        let state = AssociationState.resolve(defaultBundleID: defaultID, queryFailed: defaultURL != nil && defaultID == nil,
                                             ourBundleID: ourID, isCandidate: isCandidate)
        var healthy = true
        if state == .associated, let defaultURL {
            healthy = defaultURL.standardizedFileURL.resolvingSymlinksInPath()
                == Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
        }
        let name = defaultURL.map { url -> String in
            let display = FileManager.default.displayName(atPath: url.path)
            return display.hasSuffix(".app") ? String(display.dropLast(4)) : display
        }
        return AssociationStatusItem(format: format, state: state, defaultAppName: name, registrationHealthy: healthy)
    }

    // MARK: Apply

    /// How long one default-app request may wait for the system (and any confirmation prompt) before
    /// the UI stops waiting. The request itself keeps going; a later confirmation shows up on refresh.
    static let requestTimeout: Duration = .seconds(45)

    /// Asks Launch Services to make ParcelZip the default for each selected type (deduplicated by UTType),
    /// then reads each one back. Cancelled, failed and partial results are reported as such.
    @discardableResult
    public func applySelection() async -> ApplySummary {
        var summary = ApplySummary()
        guard !isBusy, !selection.isEmpty else { return summary }
        isBusy = true
        banner = nil
        defer { isBusy = false }

        let appURL = Bundle.main.bundleURL
        var outcomes: [String: AssociationOutcome] = [:]
        var details: [String: String] = [:]
        let before = Dictionary(uniqueKeysWithValues: formats.map(Self.query).map { ($0.id, $0) })

        var systemStoppedAnswering = false
        for format in formats where selection.contains(format.id) {
            if let prior = before[format.id], prior.state == .associated, prior.registrationHealthy {
                outcomes[format.id] = .unchanged
                continue
            }
            guard let type = UTType(format.id) else {
                outcomes[format.id] = .unsupported
                continue
            }
            // macOS may hold the request until the user confirms in a system prompt; once one request
            // goes unanswered, don't queue more prompts behind it.
            if systemStoppedAnswering {
                outcomes[format.id] = .needsUserAction
                continue
            }
            let confirmed: (ArchiveFormatEntry) -> Bool = { entry in
                let q = Self.query(entry)
                return q.state == .associated && q.registrationHealthy
            }
            switch await requestDefaultApplication(appURL: appURL, type: type, timeout: Self.requestTimeout) {
            case .done:
                outcomes[format.id] = confirmed(format) ? .defaultConfirmed : .needsUserAction
            case .timedOut:
                systemStoppedAnswering = true
                outcomes[format.id] = confirmed(format) ? .defaultConfirmed : .needsUserAction
            case .cancelled:
                // The user kept the current app in the system prompt; read back in case it still changed.
                outcomes[format.id] = confirmed(format) ? .defaultConfirmed : .cancelled
            case .failed(_, _, let message):
                outcomes[format.id] = confirmed(format) ? .defaultConfirmed : .failed
                details[format.id] = message
            }
        }

        items = formats.map(Self.query)
        results = outcomes
        failureDetails = details
        for (id, outcome) in outcomes {
            switch outcome {
            case .defaultConfirmed: summary.confirmed.append(id)
            case .unchanged: summary.unchanged.append(id)
            case .needsUserAction: summary.pending.append(id)
            case .cancelled: summary.cancelled.append(id)
            case .failed, .unsupported: summary.failed.append((id, details[id] ?? ""))
            case .registered: break
            }
        }
        banner = Self.banner(for: summary)
        return summary
    }

    private static func banner(for s: ApplySummary) -> Banner {
        if !s.failed.isEmpty {
            return Banner(kind: .danger, text: L10n.f("%d 种格式设置失败，可展开查看原因。", s.failed.count))
        }
        if !s.pending.isEmpty || !s.cancelled.isEmpty {
            return Banner(kind: .pending, text: L10n.f("%d 种格式没有改变。可以在访达中手动设置：选中该类型的文件 → 显示简介 → 打开方式 → 选择 ParcelZip → 全部更改。", s.pending.count + s.cancelled.count))
        }
        return Banner(kind: .success, text: L10n.f("ParcelZip 已是 %d 种所选格式的默认应用。", s.confirmed.count + s.unchanged.count))
    }

    private func reconcilePending() {
        var changed = false
        for item in items where results[item.id] == .needsUserAction || results[item.id] == .cancelled {
            if item.state == .associated {
                results[item.id] = .defaultConfirmed
                changed = true
            }
        }
        if changed, !results.values.contains(where: { $0 == .needsUserAction || $0 == .cancelled || $0 == .failed }) {
            banner = Banner(kind: .success, text: L10n.s("系统已确认全部所选格式。"))
        }
    }

    // MARK: Repair & guidance

    /// Re-registers this app bundle with Launch Services (public API, own bundle only). Does not change defaults.
    public func repairRegistration() {
        let status = LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        refresh()
        banner = status == noErr
            ? Banner(kind: .success, text: L10n.s("已修复 ParcelZip 的注册信息，默认应用未被更改。"))
            : Banner(kind: .danger, text: L10n.f("修复注册信息失败：%@", "OSStatus \(status)"))
    }
}

// MARK: - Default-app request with a timeout (file scope: the system calls back off the main thread)

enum DefaultRequestResult: Sendable {
    case done
    case timedOut
    case cancelled
    case failed(domain: String, code: Int, message: String)
}

/// Resumes exactly once: with the system's answer, or with `.timedOut`.
private final class DefaultRequestResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DefaultRequestResult, Never>?
    init(_ continuation: CheckedContinuation<DefaultRequestResult, Never>) { self.continuation = continuation }
    func resume(_ result: DefaultRequestResult) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: result)
    }
}

func requestDefaultApplication(appURL: URL, type: UTType, timeout: Duration) async -> DefaultRequestResult {
    await withCheckedContinuation { continuation in
        let once = DefaultRequestResumeOnce(continuation)
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
                once.resume(.timedOut)
            } catch {
                // Cancelled once setDefaultApplication finished.
            }
        }
        NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: type) { @Sendable error in
            timeoutTask.cancel()
            if let error {
                let ns = error as NSError
                let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
                if isDefaultAppRequestCancellation(domain: ns.domain, code: ns.code,
                                                   underlyingDomain: underlying?.domain, underlyingCode: underlying?.code) {
                    once.resume(.cancelled)
                } else {
                    once.resume(.failed(domain: ns.domain, code: ns.code, message: ns.localizedDescription))
                }
            } else {
                once.resume(.done)
            }
        }
    }
}

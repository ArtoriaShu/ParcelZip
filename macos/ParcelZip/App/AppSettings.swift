import AppKit
import Combine
import CoreServices

public enum AppThemeMode: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return L10n.s("跟随系统外观")
        case .light: return L10n.s("浅色")
        case .dark: return L10n.s("深色")
        }
    }
}

public enum DoubleClickArchiveAction: String, CaseIterable, Identifiable, Sendable {
    case openUI = "open_ui"
    case smartExtract = "smart_extract"
    case extractToFolder = "extract_to_folder"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openUI: return L10n.s("打开软件界面浏览")
        case .smartExtract: return L10n.s("直接智能解压")
        case .extractToFolder: return L10n.s("直接解压到同名文件夹")
        }
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    @Published public var appLanguage: AppLanguage {
        didSet {
            L10n.setLanguage(appLanguage)
            saveFinderPreferences()
            refreshFinderSyncStatus()
        }
    }
    @Published public var appTheme: AppThemeMode {
        didSet {
            UserDefaults.standard.set(appTheme.rawValue, forKey: "appTheme")
            applyAppearance()
        }
    }
    @Published public var finderMenuStyle: FinderMenuStyle { didSet { saveFinderPreferences() } }
    @Published public var detectDisguisedInFinderMenu: Bool { didSet { saveFinderPreferences() } }
    @Published public var skipMacJunkOnExtract: Bool {
        didSet { UserDefaults.standard.set(skipMacJunkOnExtract, forKey: "skipMacJunkOnExtract") }
    }
    /// What the preview filmstrip lists: the folder's images, or every file like Finder's gallery view.
    @Published public var filmstripContent: FilmstripContent {
        didSet { UserDefaults.standard.set(filmstripContent.rawValue, forKey: "filmstripContent") }
    }
    @Published public var doubleClickArchiveAction: DoubleClickArchiveAction {
        didSet { UserDefaults.standard.set(doubleClickArchiveAction.rawValue, forKey: "doubleClickArchiveAction") }
    }
    @Published public var extractConflictPolicy: ExtractConflictPolicy {
        didSet { UserDefaults.standard.set(extractConflictPolicy.rawValue, forKey: "extractConflictPolicy") }
    }
    @Published public var revealInFinderAfterExtract: Bool {
        didSet { UserDefaults.standard.set(revealInFinderAfterExtract, forKey: "revealInFinderAfterExtract") }
    }
    @Published public var showSidebarByDefault: Bool {
        didSet { UserDefaults.standard.set(showSidebarByDefault, forKey: "showSidebarByDefault") }
    }
    @Published public var showPreviewInspectorByDefault: Bool {
        didSet { UserDefaults.standard.set(showPreviewInspectorByDefault, forKey: "showPreviewInspectorByDefault") }
    }
    @Published public var useLightboxOnSpacebar: Bool {
        didSet { UserDefaults.standard.set(useLightboxOnSpacebar, forKey: "useLightboxOnSpacebar") }
    }
    /// Allowed preview-panel width fractions, shared by Settings and the split views (same range on Windows).
    public nonisolated static let previewFractionRange: ClosedRange<Double> = 0.20...0.76

    @Published public var defaultPreviewWidthFraction: Double {
        didSet {
            let range = Self.previewFractionRange
            let clamped = min(max(defaultPreviewWidthFraction, range.lowerBound), range.upperBound)
            if clamped != defaultPreviewWidthFraction {
                defaultPreviewWidthFraction = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: "defaultPreviewWidthFraction")
        }
    }
    @Published public var finderSyncEnabled = false
    @Published public var finderSyncStatusMessage = ""
    /// True once a pluginkit query finished; until then the Finder extension state is unknown.
    @Published public private(set) var finderSyncStatusKnown = false

    /// First-run onboarding progress (per macOS user, in the app's defaults domain).
    @Published public private(set) var onboardingStatus: OnboardingStatus
    public private(set) var onboardingLastStep: OnboardingStep?

    private var statusRequest = UUID()

    private init() {
        let defaultsDomain = UserDefaults.standard.persistentDomain(
            forName: Bundle.main.bundleIdentifier ?? SharedConstants.appBundleID) ?? [:]
        // Classify before anything in this launch writes defaults or finder_prefs.json: any earlier footprint is an existing user.
        let hasLegacyFootprint = defaultsDomain.keys.contains { !$0.hasPrefix("onboarding") }
            || FileManager.default.fileExists(atPath: SharedConstants.sharedPrefsFileURL.path)
        let storedOnboarding = defaultsDomain["onboardingStatus"] as? String
        let migratedOnboarding = OnboardingPolicy.migrate(stored: storedOnboarding, hasLegacyFootprint: hasLegacyFootprint)
        onboardingStatus = migratedOnboarding
        onboardingLastStep = (defaultsDomain["onboardingLastStep"] as? String).flatMap(OnboardingStep.init(rawValue:))
        if storedOnboarding != migratedOnboarding.rawValue {
            // Persist right away so a quit before onboarding never reclassifies a new user as existing.
            UserDefaults.standard.set(migratedOnboarding.rawValue, forKey: "onboardingStatus")
        }

        let preferences = SharedFinderPreferences.load()
        appLanguage = preferences.appLanguage
        L10n.setLanguage(preferences.appLanguage)
        finderMenuStyle = preferences.menuStyle
        detectDisguisedInFinderMenu = preferences.detectDisguisedArchivesInMenu
        finderSyncStatusMessage = L10n.s("正在检查 Finder 扩展…")
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            "appTheme": "system",
            "doubleClickArchiveAction": DoubleClickArchiveAction.openUI.rawValue,
            "skipMacJunkOnExtract": true,
            "revealInFinderAfterExtract": true,
            "showSidebarByDefault": true,
            "showPreviewInspectorByDefault": true,
            "useLightboxOnSpacebar": false,
            "defaultPreviewWidthFraction": 0.40,
            "recordRecent": true,
            "showRecentOnWelcome": true,
            "groupByType": true,
            "showColExt": true,
            "showColSize": true,
            "showColRatio": true,
            "showColModified": true
        ])
        appTheme = defaults.string(forKey: "appTheme").flatMap(AppThemeMode.init(rawValue:)) ?? .system
        filmstripContent = defaults.string(forKey: "filmstripContent").flatMap(FilmstripContent.init(rawValue:)) ?? .allFiles
        doubleClickArchiveAction = defaults.string(forKey: "doubleClickArchiveAction")
            .flatMap(DoubleClickArchiveAction.init(rawValue:)) ?? .openUI
        skipMacJunkOnExtract = defaults.bool(forKey: "skipMacJunkOnExtract")
        extractConflictPolicy = defaults.string(forKey: "extractConflictPolicy")
            .flatMap(ExtractConflictPolicy.init(rawValue:)) ?? .keepBoth
        revealInFinderAfterExtract = defaults.bool(forKey: "revealInFinderAfterExtract")
        showSidebarByDefault = defaults.bool(forKey: "showSidebarByDefault")
        showPreviewInspectorByDefault = defaults.bool(forKey: "showPreviewInspectorByDefault")
        useLightboxOnSpacebar = defaults.bool(forKey: "useLightboxOnSpacebar")
        var rawFraction = defaults.double(forKey: "defaultPreviewWidthFraction")
        // One-time upgrade of the old 0.26 default to 0.40. Afterwards 0.26 is a deliberate user choice and is kept.
        if !defaults.bool(forKey: "previewFractionMigratedV2") {
            if rawFraction <= 0 || abs(rawFraction - 0.26) < 0.001 { rawFraction = 0.40 }
            defaults.set(rawFraction, forKey: "defaultPreviewWidthFraction")
            defaults.set(true, forKey: "previewFractionMigratedV2")
        } else if rawFraction <= 0 {
            rawFraction = 0.40
        }
        let fractionRange = Self.previewFractionRange
        defaultPreviewWidthFraction = min(max(rawFraction, fractionRange.lowerBound), fractionRange.upperBound)
        applyAppearance()
    }

    public func applyAppearance() {
        let theme = appTheme
        DispatchQueue.main.async {
            let target: NSAppearance? = switch theme {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
            NSApp?.appearance = target
        }
    }

    private func saveFinderPreferences() {
        SharedFinderPreferences(
            menuStyle: finderMenuStyle,
            detectDisguisedArchivesInMenu: detectDisguisedInFinderMenu,
            appLanguage: appLanguage
        ).save()
    }

    private nonisolated static func pluginKit(_ arguments: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    public func refreshFinderSyncStatus() {
        Task { await refreshFinderSyncStatusNow() }
    }

    /// Queries pluginkit and publishes the result; returns once the status is known.
    public func refreshFinderSyncStatusNow() async {
        let request = UUID()
        statusRequest = request
        do {
            let (enabled, message) = await Task.detached(priority: .utility) {
                do {
                    let (code, output) = try Self.pluginKit(["-m", "-v", "-i", SharedConstants.finderSyncBundleID])
                    let lines = output.components(separatedBy: .newlines).filter {
                        $0.contains(SharedConstants.finderSyncBundleID)
                    }.map { $0.trimmingCharacters(in: .whitespaces) }
                    if lines.contains(where: { $0.hasPrefix("+") }) { return (true, L10n.s("Finder 扩展已启用。")) }
                    if lines.contains(where: { $0.hasPrefix("-") }) { return (false, L10n.s("Finder 扩展已停用。")) }
                    if !lines.isEmpty { return (false, L10n.s("Finder 扩展已注册，请在系统设置中确认已启用。")) }
                    return (false, code == 0 ? L10n.s("尚未注册 Finder 扩展。") : L10n.f("无法查询 Finder 扩展状态：%@", output))
                } catch {
                    return (false, L10n.f("无法检查 Finder 扩展：%@", error.localizedDescription))
                }
            }.value
            guard statusRequest == request else { return }
            finderSyncEnabled = enabled
            finderSyncStatusMessage = message
            finderSyncStatusKnown = true
        }
    }

    public func enableFinderSyncExtension() {
        Task { await enableFinderSyncExtensionNow() }
    }

    /// Registers and enables the bundled Finder extension, then re-reads its real state.
    public func enableFinderSyncExtensionNow() async {
        statusRequest = UUID()
        finderSyncStatusMessage = L10n.s("正在启用 Finder 扩展…")
        do {
            await Task.detached(priority: .utility) {
                let bundledPath = Bundle.main.builtInPlugInsURL?
                    .appendingPathComponent("ParcelZipFinderSync.appex").path
                let fallbackPath = "/Applications/ParcelZip.app/Contents/PlugIns/ParcelZipFinderSync.appex"
                let path = (bundledPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }) ?? fallbackPath
                if FileManager.default.fileExists(atPath: path) { _ = try? Self.pluginKit(["-a", path]) }
                _ = try? Self.pluginKit(["-e", "use", "-i", SharedConstants.finderSyncBundleID])
            }.value
            await refreshFinderSyncStatusNow()
        }
    }

    public func openFinderExtensionsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Records onboarding progress. Never changes system state by itself.
    public func updateOnboarding(status: OnboardingStatus, lastStep: OnboardingStep?, draft: Data?) {
        let defaults = UserDefaults.standard
        onboardingStatus = status
        onboardingLastStep = lastStep
        defaults.set(status.rawValue, forKey: "onboardingStatus")
        if let lastStep { defaults.set(lastStep.rawValue, forKey: "onboardingLastStep") }
        else { defaults.removeObject(forKey: "onboardingLastStep") }
        if status == .completed || status == .skipped {
            defaults.set(OnboardingPolicy.currentVersion, forKey: "onboardingVersion")
            defaults.removeObject(forKey: "onboardingDraft")
        } else if let draft {
            defaults.set(draft, forKey: "onboardingDraft")
        }
    }

    public var onboardingDraftData: Data? {
        UserDefaults.standard.data(forKey: "onboardingDraft")
    }
}

/// Preview filmstrip contents (Settings → General, and the preview "…" menu).
public enum FilmstripContent: String, CaseIterable, Sendable {
    /// Only images in the current folder.
    case images
    /// Every file in the current folder (the default): real previews where the system has one (images,
    /// PDF, video…), the first lines of text and code, the type icon otherwise; each with a format badge.
    case allFiles = "all"
}

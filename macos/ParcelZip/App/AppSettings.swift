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
        case .system: return L10n.s("跟随系统")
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
    @Published public var defaultPreviewWidthFraction: Double {
        didSet {
            let clamped = min(max(defaultPreviewWidthFraction, 0.20), 0.72)
            if clamped != defaultPreviewWidthFraction {
                defaultPreviewWidthFraction = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: "defaultPreviewWidthFraction")
        }
    }
    @Published public var finderSyncEnabled = false
    @Published public var finderSyncStatusMessage = ""

    private var statusRequest = UUID()

    private init() {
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
            "defaultPreviewWidthFraction": 0.26
        ])
        appTheme = defaults.string(forKey: "appTheme").flatMap(AppThemeMode.init(rawValue:)) ?? .system
        doubleClickArchiveAction = defaults.string(forKey: "doubleClickArchiveAction")
            .flatMap(DoubleClickArchiveAction.init(rawValue:)) ?? .openUI
        skipMacJunkOnExtract = defaults.bool(forKey: "skipMacJunkOnExtract")
        extractConflictPolicy = defaults.string(forKey: "extractConflictPolicy")
            .flatMap(ExtractConflictPolicy.init(rawValue:)) ?? .keepBoth
        revealInFinderAfterExtract = defaults.bool(forKey: "revealInFinderAfterExtract")
        showSidebarByDefault = defaults.bool(forKey: "showSidebarByDefault")
        showPreviewInspectorByDefault = defaults.bool(forKey: "showPreviewInspectorByDefault")
        useLightboxOnSpacebar = defaults.bool(forKey: "useLightboxOnSpacebar")
        let savedFraction = defaults.double(forKey: "defaultPreviewWidthFraction")
        defaultPreviewWidthFraction = min(max(savedFraction > 0 ? savedFraction : 0.26, 0.20), 0.72)
        applyAppearance()
    }

    public func applyAppearance() {
        let target: NSAppearance? = switch appTheme {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        DispatchQueue.main.async {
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
        let request = UUID()
        statusRequest = request
        Task {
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
        }
    }

    public func enableFinderSyncExtension() {
        statusRequest = UUID()
        finderSyncStatusMessage = L10n.s("正在启用 Finder 扩展…")
        Task {
            await Task.detached(priority: .utility) {
                let bundledPath = Bundle.main.builtInPlugInsURL?
                    .appendingPathComponent("ParcelZipFinderSync.appex").path
                let fallbackPath = "/Applications/ParcelZip.app/Contents/PlugIns/ParcelZipFinderSync.appex"
                let path = (bundledPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }) ?? fallbackPath
                if FileManager.default.fileExists(atPath: path) { _ = try? Self.pluginKit(["-a", path]) }
                _ = try? Self.pluginKit(["-e", "use", "-i", SharedConstants.finderSyncBundleID])
            }.value
            refreshFinderSyncStatus()
        }
    }

    public func openFinderExtensionsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public func registerAsDefaultArchiveHandler() -> String {
        let types = ["public.zip-archive", "org.7-zip.7-zip-archive", "com.rarlab.rar-archive",
                     "public.tar-archive", "org.gnu.gnu-zip-archive", "public.bzip2-archive", "org.tukaani.xz-archive"]
        let failed = types.filter {
            LSSetDefaultRoleHandlerForContentType($0 as CFString, .all, SharedConstants.appBundleID as CFString) != noErr
        }
        if failed.isEmpty { return L10n.s("已将 ParcelZip 设为这 7 种常用压缩格式的默认打开方式。") }
        return L10n.f("已设置 %d 种格式。以下格式设置失败：%@。", types.count - failed.count, failed.joined(separator: L10n.s("、")))
    }
}

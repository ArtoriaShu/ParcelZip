import AppKit
import Combine
import CoreServices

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
    @Published public var finderMenuStyle: FinderMenuStyle { didSet { saveFinderPreferences() } }
    @Published public var detectDisguisedInFinderMenu: Bool { didSet { saveFinderPreferences() } }
    @Published public var skipMacJunkOnExtract: Bool {
        didSet { UserDefaults.standard.set(skipMacJunkOnExtract, forKey: "skipMacJunkOnExtract") }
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
    @Published public var defaultPreviewWidthFraction: Double {
        didSet {
            let clamped = min(max(defaultPreviewWidthFraction, 0.20), 0.60)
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
            "skipMacJunkOnExtract": true,
            "revealInFinderAfterExtract": true,
            "showSidebarByDefault": true,
            "showPreviewInspectorByDefault": true,
            "defaultPreviewWidthFraction": 0.26
        ])
        skipMacJunkOnExtract = defaults.bool(forKey: "skipMacJunkOnExtract")
        extractConflictPolicy = defaults.string(forKey: "extractConflictPolicy")
            .flatMap(ExtractConflictPolicy.init(rawValue:)) ?? .keepBoth
        revealInFinderAfterExtract = defaults.bool(forKey: "revealInFinderAfterExtract")
        showSidebarByDefault = defaults.bool(forKey: "showSidebarByDefault")
        showPreviewInspectorByDefault = defaults.bool(forKey: "showPreviewInspectorByDefault")
        let savedFraction = defaults.double(forKey: "defaultPreviewWidthFraction")
        defaultPreviewWidthFraction = min(max(savedFraction > 0 ? savedFraction : 0.26, 0.20), 0.60)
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

@preconcurrency import AppKit
import Darwin
@preconcurrency import FinderSync

final class FinderSync: FIFinderSync {
    private static let disguisedCandidateExtensions: Set<String> = [
        "", "mp4", "m4v", "mov", "mkv", "avi", "webm", "flv", "wmv", "ts",
        "jpg", "jpeg", "png", "gif", "webp", "bmp", "tif", "tiff", "heic", "heif", "avif",
        "mp3", "flac", "wav", "m4a", "ogg", "aac", "pdf", "bin", "dat",
    ]

    override init() {
        super.init()
        // Monitor parent directories rather than individual mounted volume roots (/Volumes/<Vol>)
        // or the exact Home folder URL. macOS Finder treats any exact URL in `directoryURLs` as a
        // cloud-sync root and replaces its sidebar icon with ParcelZip's app icon.
        //
        // Coverage: /Users covers every home folder (Desktop, Documents, Downloads, iCloud Drive and
        // File Provider folders under ~/Library/CloudStorage) and /Users/Shared; /Volumes covers external
        // drives, disk images and network shares. `/Applications` is deliberately NOT listed: it is a
        // default Finder sidebar item, so registering it would swap its sidebar icon for ParcelZip's, and
        // monitoring "/" would do the same to the startup disk. Archives there can still be opened from
        // the app or via "Open With".
        FIFinderSyncController.default().directoryURLs = [
            URL(fileURLWithPath: "/Users", isDirectory: true),
            URL(fileURLWithPath: "/Volumes", isDirectory: true),
        ]
    }

    private struct Action {
        let title: String
        let kind: FinderCommandAction
        let paths: [String]
    }

    // Finder returns a proxy menu item. Its integer tag identifies the selection
    // captured when this menu was built, even after Finder changes selection.
    private var menuActions: [[Int: Action]] = []
    private var nextTag = 0
    // Avoid repeatedly triggering macOS TCC folder prompts if the user denied access for a protected folder.
    private var deniedProtectedRoots: Set<String> = []

    private func protectedRoot(for url: URL) -> String? {
        let home = SharedConstants.realUserHomeDirectoryURL().standardizedFileURL.path
        let path = url.standardizedFileURL.path
        for folder in ["Downloads", "Desktop", "Documents"] {
            let root = "\(home)/\(folder)"
            if path == root || path.hasPrefix(root + "/") {
                return root
            }
        }
        return nil
    }

    private func canReadWithoutRepeatingTCCDenial(_ url: URL) -> Bool {
        let root = protectedRoot(for: url)
        if let root, deniedProtectedRoots.contains(root) {
            return false
        }
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if fd >= 0 {
            Darwin.close(fd)
            return true
        }
        if let root, errno == EPERM || errno == EACCES {
            deniedProtectedRoots.insert(root)
        }
        return false
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let controller = FIFinderSyncController.default()
        let urls: [URL]
        switch menuKind {
        case .contextualMenuForItems: urls = controller.selectedItemURLs() ?? []
        case .contextualMenuForContainer: urls = controller.targetedURL().map { [$0] } ?? []
        default: return nil
        }
        guard !urls.isEmpty else { return nil }
        let prefs = SharedFinderPreferences.load()
        L10n.setLanguage(prefs.appLanguage)
        let allPaths = urls.map(\.path)
        var archiveURLs: [URL] = []
        var disguised = false
        var probes = 0
        for url in urls {
            guard !url.hasDirectoryPath else { continue }
            if SharedConstants.isKnownArchiveURL(url) {
                archiveURLs.append(url)
                continue
            }
            guard prefs.detectDisguisedArchivesInMenu,
                  probes < 5,
                  Self.disguisedCandidateExtensions.contains(url.pathExtension.lowercased()) else {
                continue
            }
            let resolved = url.resolvingSymlinksInPath()
            if SharedConstants.isKnownArchiveURL(resolved) {
                archiveURLs.append(url)
                continue
            }
            guard canReadWithoutRepeatingTCCDenial(resolved) else { continue }
            probes += 1
            if PolyglotDetector.quickDetect(url: resolved)?.isDisguised == true {
                archiveURLs.append(url)
                disguised = true
            }
        }
        let archives = Self.primaryVolumes(in: archiveURLs).map(\.path)
        let archive: [(String, FinderCommandAction)] = disguised ? [
            (L10n.s("用 ParcelZip 打开"), .open), (L10n.s("智能解压（隐藏压缩包）"), .smartExtract),
            (L10n.s("移除前置数据并修复…"), .repairArchive), (L10n.s("测试隐藏包完整性"), .testIntegrity)
        ] : [
            (L10n.s("用 ParcelZip 打开"), .open),
            (L10n.s("智能解压到此处"), .smartExtract), (L10n.s("解压到当前文件夹"), .extractHere),
            (L10n.s("解压到同名文件夹"), .extractToFolder), (L10n.s("解压到…"), .extractToCustom),
            (L10n.s("测试完整性"), .testIntegrity), (L10n.s("修复压缩包"), .repairArchive)
        ]
        let compression: [(String, FinderCommandAction)] = [
            (L10n.s("压缩为 .zip"), .compressZip), (L10n.s("压缩为 .7z"), .compress7z),
            (L10n.s("无损仅存储打包 (.zip)"), .compressStoreZip), (L10n.s("添加到压缩包…"), .addToArchive)
        ]
        var groups: [[Action]] = []
        if !archives.isEmpty {
            groups.append(archive.map { Action(title: $0.0, kind: $0.1, paths: archives) })
        } else if menuKind == .contextualMenuForItems, urls.count == 1, !urls[0].hasDirectoryPath {
            // Allow opening potential disguised files on demand without reading file bytes while building the menu.
            groups.append([Action(title: L10n.s("用 ParcelZip 打开"), kind: .open, paths: allPaths)])
        }
        if disguised || archiveURLs.count < urls.count {
            groups.append(compression.map { Action(title: $0.0, kind: $0.1, paths: allPaths) })
        }
        let frequent: [FinderCommandAction]
        if archives.isEmpty { frequent = [.compressZip, .addToArchive] }
        else if disguised { frequent = [.smartExtract, .open] }
        else { frequent = [.smartExtract, .extractToFolder, .open] }
        if menuActions.count == 8 { menuActions.removeFirst() }
        menuActions.append([:])
        let menu = NSMenu()
        let submenu = NSMenu()
        if prefs.menuStyle == .flat {
            for action in groups.joined() where frequent.contains(action.kind) { add(action, to: menu) }
            groups = groups.map { $0.filter { !frequent.contains($0.kind) } }.filter { !$0.isEmpty }
        }
        for (index, group) in groups.enumerated() {
            if index > 0 { submenu.addItem(.separator()) }
            for action in group { add(action, to: submenu) }
        }
        let parent = NSMenuItem(title: prefs.menuStyle == .submenu ? "ParcelZip" : L10n.s("更多 ParcelZip 操作"),
                                action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)
        parent.submenu = submenu
        menu.addItem(parent)
        return menu
    }

    private func add(_ action: Action, to menu: NSMenu) {
        let item = NSMenuItem(title: action.title, action: #selector(sendCommand(_:)), keyEquivalent: "")
        item.target = self
        nextTag += 1
        item.tag = nextTag
        menuActions[menuActions.count - 1][nextTag] = action
        menu.addItem(item)
    }

    /// Preserve Finder's selection order, with one command path for each volume set.
    static func primaryVolumes(in urls: [URL]) -> [URL] {
        SharedConstants.primaryVolumes(in: urls)
    }

    @objc private func sendCommand(_ sender: NSMenuItem) {
        guard let action = menuActions.reversed().lazy.compactMap({ $0[sender.tag] }).first else { return }
        let payload = FinderCommandAuthenticator.sign(FinderCommandPayload(action: action.kind, paths: action.paths))
        if let url = payload.toURL() { NSWorkspace.shared.open(url) }
        if let json = payload.toJSONString() {
            DistributedNotificationCenter.default().postNotificationName(SharedConstants.distributedNotificationName,
                object: json, userInfo: nil, deliverImmediately: true)
        }
    }
}

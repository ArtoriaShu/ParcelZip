@preconcurrency import AppKit
@preconcurrency import FinderSync

final class FinderSync: FIFinderSync {
    override init() {
        super.init()
        updateDirectories()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(updateDirectories), name: name, object: nil)
        }
    }

    @objc private func updateDirectories() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                             options: [.skipHiddenVolumes]) ?? []
        var directories: Set<URL> = [SharedConstants.realUserHomeDirectoryURL(), URL(fileURLWithPath: "/Volumes", isDirectory: true)]
        directories.formUnion(volumes.filter { $0.path != "/" })
        FIFinderSyncController.default().directoryURLs = directories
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
        let allPaths = urls.map(\.path)
        var archives: [String] = []
        var disguised = false
        var probes = 0
        for url in urls {
            if SharedConstants.isKnownArchiveURL(url), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
                archives.append(url.path)
            } else if prefs.detectDisguisedArchivesInMenu, probes < 5, !url.hasDirectoryPath {
                probes += 1
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                   PolyglotDetector.quickDetect(url: url)?.isDisguised == true {
                    archives.append(url.path)
                    disguised = true
                }
            }
        }
        let archive: [(String, FinderCommandAction)] = disguised ? [
            ("智能解压（隐藏压缩包）", .smartExtract), ("浏览隐藏内容", .open),
            ("剥离伪装头并修复…", .repairArchive), ("测试隐藏包完整性", .testIntegrity)
        ] : [
            ("智能解压到此处", .smartExtract), ("解压到当前文件夹", .extractHere),
            ("解压到同名文件夹", .extractToFolder), ("解压到…", .extractToCustom),
            ("浏览与预览", .open), ("测试完整性", .testIntegrity), ("修复压缩包", .repairArchive)
        ]
        let compression: [(String, FinderCommandAction)] = [
            ("压缩为 .zip", .compressZip), ("压缩为 .7z", .compress7z),
            ("无损仅存储打包 (.zip)", .compressStoreZip), ("添加到压缩包…", .addToArchive)
        ]
        var groups: [[Action]] = []
        if !archives.isEmpty { groups.append(archive.map { Action(title: $0.0, kind: $0.1, paths: archives) }) }
        if disguised || archives.count < urls.count {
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
        let parent = NSMenuItem(title: prefs.menuStyle == .submenu ? "ParcelZip" : "更多 ParcelZip 操作",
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

    @objc private func sendCommand(_ sender: NSMenuItem) {
        guard let action = menuActions.reversed().lazy.compactMap({ $0[sender.tag] }).first else { return }
        let payload = FinderCommandPayload(action: action.kind, paths: action.paths)
        if let url = payload.toURL() { NSWorkspace.shared.open(url) }
        if let json = payload.toJSONString() {
            DistributedNotificationCenter.default().postNotificationName(SharedConstants.distributedNotificationName,
                object: json, userInfo: nil, deliverImmediately: true)
        }
    }
}

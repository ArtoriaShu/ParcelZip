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
        L10n.setLanguage(prefs.appLanguage)
        let allPaths = urls.map(\.path)
        var archiveURLs: [URL] = []
        var disguised = false
        var probes = 0
        for url in urls {
            let resolved = url.resolvingSymlinksInPath()
            let known = SharedConstants.isKnownArchiveURL(url) || SharedConstants.isKnownArchiveURL(resolved)
            guard known || (prefs.detectDisguisedArchivesInMenu && probes < 5 && !url.hasDirectoryPath),
                  (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if known {
                archiveURLs.append(url)
            } else {
                probes += 1
                if PolyglotDetector.quickDetect(url: resolved)?.isDisguised == true {
                    archiveURLs.append(url)
                    disguised = true
                }
            }
        }
        let archives = Self.primaryVolumes(in: archiveURLs).map(\.path)
        let archive: [(String, FinderCommandAction)] = disguised ? [
            (L10n.s("智能解压（隐藏压缩包）"), .smartExtract), (L10n.s("浏览隐藏内容"), .open),
            (L10n.s("剥离伪装头并修复…"), .repairArchive), (L10n.s("测试隐藏包完整性"), .testIntegrity)
        ] : [
            (L10n.s("智能解压到此处"), .smartExtract), (L10n.s("解压到当前文件夹"), .extractHere),
            (L10n.s("解压到同名文件夹"), .extractToFolder), (L10n.s("解压到…"), .extractToCustom),
            (L10n.s("浏览与预览"), .open), (L10n.s("测试完整性"), .testIntegrity), (L10n.s("修复压缩包"), .repairArchive)
        ]
        let compression: [(String, FinderCommandAction)] = [
            (L10n.s("压缩为 .zip"), .compressZip), (L10n.s("压缩为 .7z"), .compress7z),
            (L10n.s("无损仅存储打包 (.zip)"), .compressStoreZip), (L10n.s("添加到压缩包…"), .addToArchive)
        ]
        var groups: [[Action]] = []
        if !archives.isEmpty { groups.append(archive.map { Action(title: $0.0, kind: $0.1, paths: archives) }) }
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
        let selected = Set(urls)
        var seen: Set<URL> = []
        return urls.compactMap { url in
            let candidates = primaryCandidates(for: url)
            let primary = candidates.first(where: selected.contains)
                ?? candidates.first { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                ?? candidates.first ?? url
            return seen.insert(primary).inserted ? primary : nil
        }
    }

    private static func primaryCandidates(for url: URL) -> [URL] {
        let ext = url.pathExtension
        let lower = ext.lowercased()
        let base = url.deletingPathExtension()
        func decimal(_ digits: Substring) -> Bool {
            !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
        }
        if ext.count == 3, decimal(ext[...]) {
            return [base.appendingPathExtension("001")]
        }
        if ext.count == 3, decimal(ext.dropFirst()), lower.first == "z" || lower.first == "r" {
            let primary = lower.first == "z" ? "zip" : "rar"
            let variants = ext == lower ? [primary, primary.uppercased()] : [primary.uppercased(), primary]
            return variants.map { base.appendingPathExtension($0) }
        }
        let part = base.pathExtension
        if lower == "rar", part.lowercased().hasPrefix("part"), decimal(part.dropFirst(4)) {
            let digits = part.dropFirst(4)
            if digits.drop(while: { $0 == "0" }) == "1" { return [url] }
            // RAR may number its volumes part1/part10 or part01/part10.
            let stem = base.deletingPathExtension()
            return (1...digits.count).reversed().map { width in
                let first = part.prefix(4) + String(repeating: "0", count: width - 1) + "1"
                return stem.appendingPathExtension(String(first)).appendingPathExtension(ext)
            }
        }
        return [url]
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

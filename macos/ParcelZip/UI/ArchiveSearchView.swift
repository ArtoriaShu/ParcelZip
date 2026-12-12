import SwiftUI

struct ArchiveSearchView: View {
    @ObservedObject var model: ArchiveDocumentViewModel
    @Environment(\.dismiss) var dismiss
    @State private var scope = 1
    @State private var query = ""
    @State private var ext = ""
    @State private var minMB = ""
    @State private var since = Date()
    @State private var useDate = false
    @State private var matches: [[String]] = []
    @State private var partial = false
    @State private var ran = false
    @State private var search: Task<Void, Never>?
    @State private var revision: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.s("高级搜索")).font(.headline)
            Group {
                Picker("", selection: $scope) {
                    Text(L10n.s("当前目录")).tag(0)
                    Text(L10n.s("整个压缩包")).tag(1)
                    Text(L10n.s("包含内层包")).tag(2)
                }.pickerStyle(.segmented).labelsHidden()
                HStack {
                    TextField(L10n.s("查找文件名"), text: $query)
                    TextField(L10n.s("扩展名"), text: $ext).frame(width: 100)
                    TextField(L10n.s("最小大小 (MB)"), text: $minMB).frame(width: 160)
                }
                HStack {
                    Toggle(L10n.s("修改于此日期之后"), isOn: $useDate)
                    DatePicker("", selection: $since, displayedComponents: .date).disabled(!useDate)
                }
            }.disabled(search != nil)
            if partial { Text(L10n.s("部分内容未搜索（加密、读取失败或达到限制）")).foregroundStyle(.secondary) }
            List(matches, id: \.self) { hit in
                Button(hit.joined(separator: "  ›  ")) {
                    dismiss()
                    Task { await locate(hit) }
                }.buttonStyle(.link).disabled(search != nil)
            }
            HStack {
                if search != nil { Text(L10n.s("搜索中…")) }
                else if ran { Text(L10n.f("找到 %d 项", matches.count)) }
                Spacer()
                Button(L10n.s("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.s("搜索")) {
                    search = Task { await perform(); search = nil }
                }.keyboardShortcut(.defaultAction).disabled(search != nil || (!minMB.isEmpty && (Double(minMB) ?? -1) < 0))
            }
        }.padding(20).frame(width: 640, height: 490)
        .onDisappear { search?.cancel() }
    }

    private func locate(_ hit: [String]) async {
        guard model.archiveListingID == revision else { return }
        for id in hit.dropLast() {
            guard let entry = model.allEntries.first(where: { $0.id == id }) else { return }
            let depth = model.nestedStack.count
            await model.drillIntoNestedArchive(entry)
            guard model.nestedStack.count == depth + 1 else { return }
        }
        guard let item = model.allEntries.first(where: { $0.id == hit.last }) else { return }
        model.navigateToDirectory(item.parentPath)
        model.updateSelection([item.id])
    }

    private func perform() async {
        guard let url = model.archiveURL else { return }
        revision = model.archiveListingID
        matches = []
        partial = false
        ran = true
        let prefix = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let bytes = (Double(minMB) ?? 0) * 1048576
        let date = Calendar.current.startOfDay(for: since)
        let cp = model.codePage
        let started = Date()
        var left = 256 * 1024 * 1024, count = 0, archives = 0
        var hits: [[String]] = []
        var stack: [(URL, [ArchiveEntry], [String])] = [(url, model.allEntries, [])]
        while let (source, entries, path) = stack.popLast() {
            for entry in entries where !entry.isDirectory {
                count += 1
                if count % 256 == 0 { await Task.yield() }
                guard !Task.isCancelled, model.archiveListingID == revision else { return }
                if count > 150000 || hits.count >= 1000 || Date().timeIntervalSince(started) > 45 {
                    partial = true
                    matches = hits
                    return
                }
                if scope == 0 && entry.parentPath != model.selectedDirectoryPath { continue }
                if AppSettings.shared.skipMacJunkOnExtract && model.isHiddenMacJunk(entry) { continue }
                if (query.isEmpty || entry.normalizedPath.localizedCaseInsensitiveContains(query)),
                   (prefix.isEmpty || entry.fileExtension.lowercased() == prefix),
                   (bytes == 0 || Double(entry.uncompressedSize ?? 0) >= bytes),
                   (!useDate || (entry.modifiedDate ?? .distantPast) >= date) {
                    hits.append(path + [entry.id])
                }
                guard scope == 2, entry.isKnownArchiveFile else { continue }
                guard path.count < 4, archives < 48, let size = entry.uncompressedSize, size <= left,
                      !entry.isEncrypted || (path.isEmpty && model.sessionPassword != nil) else { partial = true; continue }
                archives += 1
                left -= Int(size)
                do {
                    let child = try await PreviewCacheManager.shared.cachedFileURL(for: source, entry: entry,
                        password: path.isEmpty ? model.sessionPassword : nil, codePage: cp,
                        explicitType: path.isEmpty ? model.explicitArchiveType : nil)
                    try Task.checkCancellation()
                    let listing = try await SevenZipEngine.shared.listArchive(at: child, codePage: cp)
                    stack.append((child, listing.entries, path + [entry.id]))
                } catch { partial = true }
            }
        }
        matches = hits
    }
}

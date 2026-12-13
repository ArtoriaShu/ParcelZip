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
    @State private var notice = ""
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
                    DatePicker("", selection: $since, displayedComponents: .date)
                        .labelsHidden()
                        .disabled(!useDate)
                }
            }.disabled(search != nil)
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
            if ran && matches.isEmpty && search == nil {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text(L10n.f("找到 %d 项", 0))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                List(matches, id: \.self) { hit in
                    Button {
                        dismiss()
                        Task { await locate(hit) }
                    } label: {
                        Text(hit.joined(separator: "  ›  "))
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 3)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pzHoverHighlight(cornerRadius: 5)
                    .disabled(search != nil)
                }
            }
            HStack {
                if search != nil { Text(L10n.s("搜索中…")) }
                else if ran { Text(L10n.f("找到 %d 项", matches.count)) }
                Spacer()
                Button(L10n.s("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.s("搜索")) {
                    search = Task { await perform(); search = nil }
                }.keyboardShortcut(.defaultAction).disabled(search != nil || !isMinMBValid)
            }
        }.padding(20).frame(width: 640, height: 490)
        .onDisappear { search?.cancel() }
    }

    private var parsedMinMB: Double? {
        let trimmed = minMB.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let v = Double(normalized), v.isFinite, v >= 0 else { return nil }
        return v
    }

    private var isMinMBValid: Bool {
        parsedMinMB != nil
    }

    private func locate(_ hit: [String]) async {
        guard revision == model.archiveListingID else { return }
        await model.locateSearchHit(hit)
    }

    private func perform() async {
        guard let minVal = parsedMinMB else { return }
        revision = model.archiveListingID
        matches = []
        notice = ""
        ran = true
        let result = await model.findFiles(scope: scope, query: query, ext: ext,
            minMB: minVal, since: useDate ? Calendar.current.startOfDay(for: since) : nil)
        guard !Task.isCancelled, revision == model.archiveListingID else { return }
        matches = result.hits
        notice = result.notice
    }
}

extension ArchiveDocumentViewModel {
    func locateSearchHit(_ hit: [String]) async {
        for id in hit.dropLast() {
            guard let entry = allEntries.first(where: { $0.id == id }) else { return }
            let depth = nestedStack.count
            await drillIntoNestedArchive(entry)
            guard nestedStack.count == depth + 1 else { return }
        }
        guard let item = allEntries.first(where: { $0.id == hit.last }) else { return }
        navigateToDirectory(item.parentPath)
        updateSelection([item.id])
    }

    struct SearchResult {
        var hits: [[String]] = []
        var encrypted = 0, failed = 0, limited = 0
        var timedOut = false
        var partial: Bool { timedOut || encrypted + failed + limited > 0 }
        var notice: String {
            guard partial else { return "" }
            let counts = L10n.f("跳过加密包 %d · 读取失败 %d · 达到限制 %d", encrypted, failed, limited)
            return timedOut ? L10n.s("搜索超时，已保留找到的结果") + "\n" + counts : counts
        }
    }

    func findFiles(scope: Int, query: String, ext: String, minMB: Double, since: Date?,
                   timeout: Duration = .seconds(45)) async -> SearchResult {
        var result = SearchResult()
        guard let url = archiveURL else { return result }
        let revision = archiveListingID
        let handle = ArchiveTaskHandle()
        let timer = Task.detached {
            do { try await Task.sleep(for: timeout) } catch { return }
            handle.cancel()
        }
        let workspace = NestedWorkspaceManager.shared
        var scratch: [URL] = []
        defer {
            timer.cancel()
            scratch.forEach(workspace.releaseScratchDirectory)
        }
        let prefix = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let bytes = minMB * 1048576
        let date = since ?? .distantPast
        let cp = codePage
        let deadline = ContinuousClock.now + timeout
        var left = 256 * 1024 * 1024, count = 0, archives = 0
        var stack: [(URL, [ArchiveEntry], [String])] = [(url, allEntries, [])]
        while let (source, entries, path) = stack.popLast() {
            for entry in entries {
                count += 1
                if count % 256 == 0 { await Task.yield() }
                guard !Task.isCancelled, archiveListingID == revision else { return SearchResult() }
                if handle.isCancelled || ContinuousClock.now >= deadline { result.timedOut = true; return result }
                if count > 150000 || result.hits.count >= 1000 { result.limited += 1; return result }
                if entry.isDirectory { continue }
                if scope == 0 && entry.parentPath != selectedDirectoryPath { continue }
                if isHiddenMacJunk(entry) { continue }
                if (query.isEmpty || entry.normalizedPath.localizedCaseInsensitiveContains(query)),
                   (prefix.isEmpty || entry.fileExtension.lowercased() == prefix),
                   (bytes == 0 || Double(entry.uncompressedSize ?? 0) >= bytes),
                   (entry.modifiedDate ?? .distantPast) >= date {
                    result.hits.append(path + [entry.id])
                }
                guard scope == 2, entry.isKnownArchiveFile else { continue }
                let password = path.isEmpty ? sessionPassword : nil
                if entry.isEncrypted && password == nil { result.encrypted += 1; continue }
                guard path.count < 4, archives < 48, let size = entry.uncompressedSize,
                      size <= left else { result.limited += 1; continue }
                archives += 1
                left -= Int(size)
                do {
                    let dir = try workspace.allocateScratchDirectory(requiredBytes: size)
                    scratch.append(dir)
                    let rawName = entry.name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")
                    let safeChildName = (rawName.isEmpty || rawName == "." || rawName == "..") ? "inner" : rawName
                    let child = try await SevenZipEngine.shared.extractSingleFileToTemp(
                        from: source, entryPath: entry.path, destinationFile: dir.appendingPathComponent(safeChildName),
                        password: password, codePage: cp, explicitType: path.isEmpty ? explicitArchiveType : nil,
                        maxBytes: size, taskHandle: handle)
                    try Task.checkCancellation()
                    let listing = try await SevenZipEngine.shared.listing(at: child, password: nil,
                        codePage: cp, taskHandle: handle)
                    stack.append((child, listing.entries, path + [entry.id]))
                } catch ArchiveEngineError.passwordRequired, ArchiveEngineError.wrongPassword {
                    result.encrypted += 1
                } catch {
                    if Task.isCancelled { return SearchResult() }
                    if handle.isCancelled { result.timedOut = true; return result }
                    result.failed += 1
                }
            }
        }
        return result
    }
}

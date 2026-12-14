import Foundation
import ImageIO

/// Drive the document actions used by the macOS UI, including the real preview cache and 7-Zip.
@main
@MainActor
struct DocumentFlowVerifier {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private let document = ArchiveDocumentViewModel()
    private let directory: URL
    private let expectedJPEG: Data
    private static let imageName = "画像サンプル.jpg"

    static func main() async {
        UserDefaults.standard.setVolatileDomain(
            ["revealInFinderAfterExtract": false], forName: UserDefaults.argumentDomain
        )
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        do {
            let photos = (1...7).map { ArchiveEntry(path: "\($0).jpg", isDirectory: false, size: 1, packedSize: 1, modifiedDate: nil, isEncrypted: false) }
            let docs = (1...4).map { ArchiveEntry(path: "\($0).txt", isDirectory: false, size: 1, packedSize: 1, modifiedDate: nil, isEncrypted: false) }
            guard ArchiveDocumentViewModel.imageDominant(photos + docs.dropLast()),
                  !ArchiveDocumentViewModel.imageDominant(photos + docs),
                  !ArchiveDocumentViewModel.imageDominant(Array(photos.prefix(3))) else {
                throw Failure("Smart layout threshold")
            }
            guard !AppSettings.shared.revealInFinderAfterExtract else {
                throw Failure("Finder reveal must be disabled for these tests")
            }
            let jpeg = try Data(contentsOf: directory.appendingPathComponent("expected.jpg"))
            let verifier = Self(directory: directory, expectedJPEG: jpeg)
            guard StableRelease.components("1.9.9")!.lexicographicallyPrecedes(StableRelease.components("1.10.0")!),
                  StableRelease.components("1.10.0-rc") == nil, StableRelease.components("1..3") == nil else {
                throw Failure("Release version ordering")
            }
            let release = StableRelease(tag_name: "v1.10.0", draft: false, prerelease: false,
                                        assets: [.init(name: "ParcelZip-1.10.0-arm64.dmg")])
            guard try release.match(current: "1.9.9").package?.lastPathComponent == "ParcelZip-1.10.0-arm64.dmg",
                  try release.match(current: "1.10.0").package == nil,
                  try StableRelease(tag_name: "v1.10.0", draft: false, prerelease: false, assets: [])
                      .match(current: "1.0.0").package == nil,
                  (try? StableRelease(tag_name: "v1.10.0", draft: false, prerelease: true, assets: [])
                      .match(current: "1.0.0")) == nil else { throw Failure("Release asset filtering") }
            print("PASS Release ordering, matching, missing package and prerelease")
            let margin: UInt64 = 100 * 1024 * 1024
            let warning = ArchiveEngineError.insufficientDiskSpace(required: 9, available: 87 << 20).localizedDescription
            guard [9, margin, 87 << 20].allSatisfy({ warning.contains(formatByteCount($0)) }),
                  !DiskSpaceInfo(requiredBytes: .max, availableBytes: .max, targetVolumePath: "/").isSufficient,
                  DiskSpaceInfo(requiredBytes: 1, availableBytes: margin + 1, targetVolumePath: "/").isSufficient,
                  !DiskSpaceInfo(requiredBytes: 1, availableBytes: margin, targetVolumePath: "/").isSufficient,
                  formatByteCount(1023) == "1023 B", formatByteCount(1024).hasSuffix(" KB"),
                  formatByteCount(1 << 20).hasSuffix(" MB") else { throw Failure("Size boundaries") }
            let writer = ArchiveWriter.shared
            let first = ArchiveTaskHandle(), second = ArchiveTaskHandle()
            try await writer.acquire("first", handle: first)
            let queued = Task { try await writer.acquire("second", handle: second) }
            await Task.yield()
            second.cancel()
            do {
                try await queued.value
                throw Failure("Writer admitted concurrent task")
            } catch ArchiveEngineError.cancelled {}
            writer.release(first)
            guard writer.pending.isEmpty, writer.active == nil else { throw Failure("Writer cancellation") }
            print("PASS Queued writer cancellation and release")
            try await verifier.checkBrowser()
            try await verifier.checkLargeSearch()
            try await verifier.runPasswordFlows()
            if !CommandLine.arguments.contains("--password-flow-only") {
                try await verifier.checkDestinations()
                try await verifier.checkEditsAndExport()
            }
        } catch {
            FileHandle.standardError.write(Data("Document flow failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private func checkLargeSearch() async throws {
        let browser = ArchiveDocumentViewModel()
        defer { browser.cleanupAllOwnedScratchDirectories() }
        await browser.openArchive(url: directory.appendingPathComponent("large-list.zip"))
        guard browser.selectedDirectoryPath == "root", browser.totalFileCount == 5000,
              browser.displayedEntries.count == 5000, browser.displayedEntries.first?.name == "item-0.txt"
        else { throw Failure("Initial large listing") }
        browser.searchQuery = "item-1"
        browser.searchQuery = "item-499"
        browser.sortAscending = false
        try await wait("latest search and sort") {
            browser.displayedEntries.count == 11 && browser.displayedEntries.first?.name == "item-4999.txt"
        }
        browser.searchQuery = "item-3"
        browser.allEntries = []
        try await Task.sleep(for: .milliseconds(200))
        guard browser.displayedEntries.isEmpty else { throw Failure("Stale search survived document replacement") }
        print("PASS Large search cancellation and sort")
    }

    private func checkBrowser() async throws {
        let browser = ArchiveDocumentViewModel()
        defer { browser.cleanupAllOwnedScratchDirectories() }
        await browser.openArchive(url: directory.appendingPathComponent("browser.zip"))
        guard browser.isArchiveOpen else { throw Failure("Open browser fixture") }
        browser.searchQuery = "sub"
        browser.updateSelection(Set(browser.displayedEntries.map(\.id)))
        guard browser.selectedEntries.count == 2,
              browser.selectedTotalSize == browser.allEntries.first(where: { $0.name == "4.jpg" })?.size else {
            throw Failure("Selected folder and child must count once")
        }
        let destination = directory.appendingPathComponent("selected-browser", isDirectory: true)
        browser.extract(to: destination, selectedOnly: true)
        try await wait("publish selected output") { BrowserTasks.shared.running == nil }
        let file = destination.appendingPathComponent("sub/4.jpg")
        guard try Data(contentsOf: file) == expectedJPEG,
              try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["sub"] else {
            throw Failure("Extract selected output mismatch")
        }
        print("PASS Selected parent and child extracted exactly once into the chosen directory")
        browser.searchQuery = ""
        browser.imageScope = 1
        guard browser.displayedEntries.count == 4 else { throw Failure("Folder images") }
        browser.imageScope = 2
        guard browser.displayedEntries.count == 5 else { throw Failure("Images in subfolders") }
        browser.updateSelection(["0.jpg", "2.jpg"])
        browser.chooseLayout(.gallery, manual: false)
        guard browser.selectedEntryIDs == ["0.jpg", "2.jpg"] else { throw Failure("Gallery lost selection") }
        await browser.locateSearchHit(["sub/4.jpg"])
        guard browser.imageScope == 0, browser.selectedDirectoryPath == "sub",
              browser.primarySelectedEntry?.name == "4.jpg" else { throw Failure("Original folder") }
        browser.navigateToDirectory("")
        browser.imageScope = 0
        let expired = await browser.findFiles(scope: 2, query: "", ext: "", minMB: 0, since: nil, timeout: .zero)
        guard expired.timedOut, expired.hits.isEmpty else { throw Failure("Expired search ran") }
        let shallow = await browser.findFiles(scope: 1, query: "needle", ext: "", minMB: 0, since: nil)
        let deep = await browser.findFiles(scope: 2, query: "needle", ext: ".TXT", minMB: 0, since: nil)
        guard shallow.hits.isEmpty, !deep.partial, deep.hits == [["nested.zip", "images/needle.txt"]] else {
            throw Failure("Nested search results: \(deep)")
        }
        await browser.locateSearchHit(deep.hits[0])
        guard browser.nestedStack.count == 2, browser.primarySelectedEntry?.name == "needle.txt",
              browser.selectedDirectoryPath == "images" else { throw Failure("Nested location") }
        print("PASS Browser image scopes and nested search locate the expected file")

        let dragArchive = directory.appendingPathComponent("drag.zip")
        let flag = "0083;675e1c00;ParcelZipTest;"
        try dragArchive.withUnsafeFileSystemRepresentation { path in
            guard let path, setxattr(path, DownloadProvenance.quarantineAttribute, flag, flag.utf8.count, 0, 0) == 0 else {
                throw Failure("Could not mark drag archive as downloaded")
            }
        }
        await browser.openArchive(url: dragArchive)
        browser.imageScope = 2
        browser.updateSelection(Set(browser.displayedEntries.map(\.id)))
        let promises = browser.selectedEntries.compactMap { browser.makeDragSnapshot(for: $0) }
        guard promises.count == 4, Set(promises.map { $0.suggestedName.lowercased() }).count == 4,
              promises.first(where: { $0.entry.path == "d/photo (2).png" })?.suggestedName == "photo (2).png",
              let renamed = promises.first(where: { $0.suggestedName != $0.entry.name })
        else { throw Failure("Duplicate names in the promised files") }
        browser.updateSelection([renamed.entry.id])
        guard browser.makeDragSnapshot(for: renamed.entry)?.suggestedName == renamed.entry.name else {
            throw Failure("Single-file drag reused an old selection's name")
        }
        for promise in promises {
            let output = destination.appendingPathComponent(promise.suggestedName)
            try await browser.fulfillDragPromise(snapshot: promise, to: output)
            guard try Data(contentsOf: output) == Data(promise.entry.path.utf8) else {
                throw Failure("Drag-out bytes did not match the original path")
            }
            guard DownloadProvenance.quarantineValue(of: output) == Data(flag.utf8) else {
                throw Failure("Drag-out changed the archive's quarantine attribute")
            }
        }
        print("PASS Drag promises keep all same-named images from different folders")

        // Verify batched multi-item drag promise + sidebar implicit/root directory drag
        browser.updateSelection(Set(browser.displayedEntries.map(\.id)))
        let batchDest = directory.appendingPathComponent("drag-batch", isDirectory: true)
        try FileManager.default.createDirectory(at: batchDest, withIntermediateDirectories: true)
        let batchID = UUID()
        let batchSnapshots = browser.selectedEntries.compactMap { browser.makeDragSnapshot(for: $0, batchID: batchID) }
        guard batchSnapshots.count == 4 else { throw Failure("Expected 4 batched drag snapshots") }
        for snap in batchSnapshots {
            let output = batchDest.appendingPathComponent(snap.suggestedName)
            try await browser.fulfillDragPromise(snapshot: snap, to: output)
            guard try Data(contentsOf: output) == Data(snap.entry.path.utf8) else {
                throw Failure("Batched drag-out bytes did not match original entry")
            }
            guard DownloadProvenance.quarantineValue(of: output) == Data(flag.utf8) else {
                throw Failure("Batched drag-out lost quarantine attribute")
            }
        }
        guard let rootNode = browser.rootDirectoryNode,
              let subNode = rootNode.children.first(where: { $0.name == "a" }),
              let subSnap = browser.makeDirectoryDragSnapshot(for: subNode),
              let rootSnap = browser.makeDirectoryDragSnapshot(for: rootNode) else {
            throw Failure("Missing sidebar directory drag snapshots")
        }
        let subOut = batchDest.appendingPathComponent(subSnap.suggestedName)
        try await browser.fulfillDragPromise(snapshot: subSnap, to: subOut)
        guard try Data(contentsOf: subOut.appendingPathComponent("photo.png")) == Data("a/photo.png".utf8) else {
            throw Failure("Sidebar subfolder drag-out did not match content")
        }
        let rootOut = batchDest.appendingPathComponent(rootSnap.suggestedName)
        try await browser.fulfillDragPromise(snapshot: rootSnap, to: rootOut)
        guard try Data(contentsOf: rootOut.appendingPathComponent("b/photo.png")) == Data("b/photo.png".utf8) else {
            throw Failure("Sidebar root drag-out did not match content")
        }
        print("PASS Batched drag-out and sidebar directory drag-out succeeded with provenance")
    }

    private func checkDestinations() async throws {
        let custom = directory.appendingPathComponent("E04/chosen", isDirectory: true)
        let cases: [(String, String, ExtractMode, String)] = [
            ("E01", "single.zip", .smart, "root/"),
            ("E02", "multi.zip", .here, ""),
            ("E03", "multi.zip", .toNamedFolder, "multi/"),
            ("E04", "multi.zip", .toCustom(custom), "chosen/")
        ]
        let fm = FileManager.default
        for (id, name, mode, prefix) in cases {
            let parent = directory.appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            if case .toCustom(let chosen) = mode { try fm.createDirectory(at: chosen, withIntermediateDirectories: true) }
            let archive = directory.appendingPathComponent(name)
            let before = try Data(contentsOf: archive)
            _ = try await SmartExtractService.shared.extract(
                archiveURL: archive, mode: mode, destinationOverrideParent: parent
            )
            var expected = [prefix + "a.txt": Data("alpha".utf8)]
            if name == "multi.zip" { expected[prefix + "sub/b.txt"] = Data("beta".utf8) }
            var actual: [String: Data] = [:]
            for path in try fm.subpathsOfDirectory(atPath: parent.path) {
                let url = parent.appendingPathComponent(path)
                if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    actual[path] = try Data(contentsOf: url)
                }
            }
            guard actual == expected, try Data(contentsOf: archive) == before else {
                throw Failure("Destination mismatch \(id) \(actual.keys)")
            }
            print("PASS \(id) extraction paths and bytes \(actual.keys.sorted()), archive unchanged")
        }
    }

    private func checkEditsAndExport() async throws {
        func source(_ name: String, _ text: String) throws -> URL {
            let url = directory.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            return url
        }
        let archive = directory.appendingPathComponent("edit.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [try source("a.txt", "abc"), try source("b.txt", "b")],
            options: CompressionOptions(outputURL: archive)
        )
        await document.openArchive(url: archive)
        document.addExternalFiles([try source("c.txt", "新内容")])
        try await wait("add a file") { document.allEntries.count == 3 && !document.isLoadingArchive }
        document.sortColumn = .name
        document.sortAscending = true
        document.updateSelection(["a.txt", "b.txt"])
        guard document.selectedEntries.count == 2, document.selectedTotalSize == 4 else { throw Failure("Two-item selection") }
        document.updateSelection(["b.txt"])
        guard document.selectedEntries.map(\.name) == ["b.txt"], document.selectedTotalSize == 1 else {
            throw Failure("Deselection changed the target")
        }
        print("PASS N04 Two files reduced to b.txt, size 4 to 1")
        let ascending = document.displayedEntries.map(\.name)
        document.sortAscending = false
        guard ascending == ["a.txt", "b.txt", "c.txt"], document.displayedEntries.map(\.name) == ascending.reversed(),
              document.primarySelectedEntry?.name == "b.txt" else { throw Failure("Name sort lost selection") }
        print("PASS N02 Name order reversed with b.txt selected")
        document.sortColumn = .size
        document.sortAscending = true
        guard document.displayedEntries.map(\.name) == ["b.txt", "a.txt", "c.txt"] else {
            throw Failure("Size sort did not reflect the added file")
        }
        print("PASS N03 Size order b.txt, a.txt, c.txt")
        document.searchQuery = "C.TXT"
        guard document.displayedEntries.count == 1, let entry = document.displayedEntries.first else {
            throw Failure("Search did not find the added file")
        }
        document.searchQuery = "MISSING"
        guard document.displayedEntries.isEmpty else { throw Failure("Search left stale results") }
        document.searchQuery = "C.TXT"
        print("PASS N06 Exact match followed by empty results")
        let renamed = "新 名称.txt"
        document.commitRename(entry: entry, newName: renamed)
        try await wait("rename a file") { document.allEntries.contains { $0.name == renamed } && !document.isLoadingArchive }
        document.searchQuery = ""
        document.updateSelection(["a.txt", renamed])
        let dragFolder = directory.appendingPathComponent("drag")
        try FileManager.default.createDirectory(at: dragFolder, withIntermediateDirectories: true)
        for item in document.selectedEntries {
            guard let snapshot = document.makeDragSnapshot(for: item) else { throw Failure("Missing drag snapshot") }
            try await document.fulfillDragPromise(snapshot: snapshot, to: dragFolder.appendingPathComponent(item.name))
        }
        guard try Data(contentsOf: dragFolder.appendingPathComponent(renamed)) == Data("新内容".utf8),
              try Data(contentsOf: dragFolder.appendingPathComponent("a.txt")) == Data("abc".utf8) else {
            throw Failure("Drag export changed bytes")
        }
        print("PASS E11 Two drag promises exported matching bytes")
        document.saveArchiveComment("测试 café")
        try await wait("save comment") { document.metadata?.comment == "测试 café" && !document.isLoadingArchive }
        await document.openArchive(url: archive)
        guard document.metadata?.comment == "测试 café",
              Set(document.allEntries.map(\.name)) == ["a.txt", "b.txt", renamed] else {
            throw Failure("Reopening lost changes")
        }
        let peer = ArchiveDocumentViewModel()
        defer { peer.cleanupAllOwnedScratchDirectories() }
        await peer.openArchive(url: directory.appendingPathComponent("browser.zip"))
        document.searchQuery = "b.txt"
        peer.searchQuery = "nested"
        document.searchQuery = "a.txt"
        guard document.displayedEntries.map(\.name) == ["a.txt"],
              peer.displayedEntries.map(\.name) == ["nested.zip"] else { throw Failure("Search leaked across documents") }
        print("PASS N15 Two document searches independent")
        document.searchQuery = ""
        document.testCurrentArchiveIntegrity()
        try await wait("test edited archive") { document.integrityReport != nil }
        guard document.integrityReport?.passed == true else { throw Failure("Edited ZIP failed integrity check") }
        print("PASS Add, sort, search, rename, drag export, save comment, reopen and verify ZIP")
    }

    private func runPasswordFlows() async throws {
        defer { document.cleanupAllOwnedScratchDirectories() }
        document.isPreviewVisible = true

        try await open("same", in: "shared-password")
        try await enterChild(prompt: true)
        try await checkPreview()
        print("PASS Same password: one prompt opens both layers and previews the NFC JPEG")

        try await open("different", in: "extract-selected")
        try await enterChild(prompt: true)
        try await waitForLock()
        document.extractToNamedFolderCurrentArchive()
        try await submit("inner-fixture")
        try await checkExtraction(in: "extract-selected/inner")
        // No re-selection or explicit refresh: extraction must update the already locked inspector.
        try await checkPreview()
        print("PASS Different passwords: extraction unlocks the selected JPEG in place")

        document.navigateToNestedFrame(at: 0)
        try await wait("return to the outer layer") { document.nestedStack.count == 1 && !document.isLoadingArchive }
        try await enterChild(prompt: false)
        try await checkPreview()
        print("PASS Returning to the child reuses its own password")

        try await open("different", in: "extract-first")
        document.extractToNamedFolderCurrentArchive()
        try await submit("outer-fixture")
        try await submit("inner-fixture")
        try await checkExtraction(in: "extract-first/outer")
        try await enterChild(prompt: false)
        try await checkPreview()
        print("PASS Extract first: browsing the two layers requires no extra prompt")

        try await open("different", in: "new-document")
        try await enterChild(prompt: true)
        try await waitForLock()
        print("PASS Another document with the same filenames starts locked")

        document.unlockAndPreviewSelected()
        let first = try await promptID()
        for _ in 0..<2 {
            do {
                try await document.submitPassword("wrong-fixture", for: first)
                throw Failure("Incorrect password was accepted")
            } catch ArchiveEngineError.wrongPassword {}
            guard document.passwordRequest?.id == first, document.previewFileURL == nil else {
                throw Failure("Incorrect password replaced the prompt or revealed a preview")
            }
        }
        document.cancelPasswordPrompt(for: first)
        document.unlockAndPreviewSelected()
        let reopened = try await promptID()
        guard reopened != first else { throw Failure("Cancel left the old request active") }
        try await document.submitPassword("inner-fixture", for: reopened)
        try await wait("apply the accepted password") { !document.previewNeedsPassword }
        try await checkPreview()
        print("PASS Two wrong passwords, cancel, reopen and correct password restore preview")
    }

    private func open(_ variant: String, in folder: String) async throws {
        let parent = directory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let url = parent.appendingPathComponent("outer.mp4")
        try FileManager.default.copyItem(at: directory.appendingPathComponent("\(variant).mp4"), to: url)
        await document.openArchive(url: url)
        guard document.archiveURL == url, document.metadata?.payloadOffset == 16 * 1024 * 1024,
              document.nestedStack.count == 1, document.allEntries.count == 1,
              document.allEntries.first?.isEncrypted == true, document.previewFileURL == nil else {
            throw Failure("Failed to open \(folder)/outer.mp4: \(document.loadErrorMessage ?? "unexpected listing")")
        }
    }

    private func enterChild(prompt: Bool) async throws {
        guard let child = document.allEntries.first, child.name == "inner.zi删除p" else {
            throw Failure("Missing disguised child ZIP")
        }
        document.handleDoubleClick(on: child)
        if prompt { try await submit("outer-fixture") }
        try await wait("enter the child ZIP") { document.nestedStack.count == 2 && !document.isLoadingArchive }
        guard let image = document.allEntries.first, image.isEncrypted, image.isImageFile,
              image.path.utf8.elementsEqual(Self.imageName.utf8) else {
            throw Failure("Child ZIP must contain the encrypted JPEG with its original NFC path")
        }
        document.updateSelection([image.id])
    }

    private func promptID() async throws -> UUID {
        try await wait("show a password prompt", expectingPrompt: true) { document.passwordRequest != nil }
        guard let request = document.passwordRequest else { throw Failure("Password request disappeared") }
        return request.id
    }

    private func submit(_ password: String) async throws {
        let id = try await promptID()
        try await document.submitPassword(password, for: id)
    }

    private func waitForLock() async throws {
        try await wait("lock the encrypted JPEG") { document.previewNeedsPassword }
        guard document.previewFileURL == nil else { throw Failure("Locked selection leaked the previous preview") }
    }

    private func checkExtraction(in folder: String) async throws {
        let file = directory.appendingPathComponent(folder).appendingPathComponent(Self.imageName)
        // Progress also disappears during password entry, before the file is published.
        do {
            try await wait("finish extracting \(folder)") {
                document.activeTask == nil && FileManager.default.fileExists(atPath: file.path)
            }
        } catch {
            let parent = file.deletingLastPathComponent().deletingLastPathComponent()
            let outputs = try FileManager.default.contentsOfDirectory(atPath: parent.path)
            throw Failure("\(error). Found \(outputs.sorted()) in \(parent.lastPathComponent)")
        }
        guard try Data(contentsOf: file) == expectedJPEG else { throw Failure("Extracted JPEG bytes differ") }
    }

    private func checkPreview() async throws {
        try await wait("preview the selected JPEG") {
            document.previewFileURL != nil || document.previewNeedsPassword || document.previewErrorMessage != nil
        }
        guard let url = document.previewFileURL, !document.previewNeedsPassword,
              document.previewEntryID == document.primarySelectedEntry?.id, document.previewErrorMessage == nil else {
            throw Failure(document.previewErrorMessage ?? "JPEG preview still locked")
        }
        guard try Data(contentsOf: url) == expectedJPEG,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            throw Failure("Preview must match the source JPEG and decode in ImageIO")
        }
    }

    private func wait(_ step: String, expectingPrompt: Bool = false, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            if let error = document.workspaceErrorMessage { throw Failure("\(step): \(error)") }
            if !expectingPrompt && document.passwordRequest != nil { throw Failure("\(step): unexpected password prompt") }
            if ready() { return }
            guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting to \(step)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

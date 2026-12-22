import CryptoKit
import Foundation

// Standalone end-to-end verification runner compiled against macos/Shared/*.swift + macos/ParcelZip/Core/*.swift
// Tests:
// 1. Bundled 7zz verification
// 2. Archive creation (ZIP Store, AES-256, 7z -mhe=on, tar.gz) + edit (add/rename/delete)
// 3. SmartExtract (single root + conflict policies + multi-item) & NestedWorkspaceManager recursive unpack
// 4. Disguised image-seed polyglots (JPG+ZIP, PNG+7z) + Mode 1 & Mode 2 repair
// 5. Multi-threaded FastZipExtractor (Deflate, AES-256, ZipCrypto, disguised pre-check)
// 6. Portable shared synthetic corpus (harmless sample, explicit ZIP64, disguised MP4+ZIP64,
//    optional conflict policies, cancellation cleanup, and password fixtures)
// 7. Optional user-supplied real disguised archive sample via PARCELZIP_TEST_DISGUISED_SAMPLE
//
// Also supports `--benchmark <archive-path> <preview-entry-path>` for opt-in perf measurements.

@main
struct ParcelZipVerifier {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if let benchIdx = args.firstIndex(of: "--benchmark") {
                guard benchIdx + 2 < args.count else {
                    throw fail("Usage: verify_parcelzip --benchmark <archivePath> <previewEntryPath>")
                }
                try await runCoreBenchmark(
                    archivePath: args[benchIdx + 1],
                    previewEntryPath: args[benchIdx + 2]
                )
                exit(0)
            }

            try await runAllTests()
            print("\n🎉 ALL PARCELZIP END-TO-END TESTS PASSED!")
            exit(0)
        } catch {
            fputs("\n❌ TEST FAILED: \(error)\n", stderr)
            exit(1)
        }
    }

    static func fail(_ message: String, code: Int = 1) -> NSError {
        NSError(domain: "ParcelZipVerifier", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func assert(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw fail(message)
        }
    }

    /// File-association catalog + state mapping + onboarding migration (pure logic, no system changes).
    static func verifyFileAssociationCatalogAndOnboardingPolicy() throws {
        print("===[0/7] File association catalog & onboarding policy ===")
        let plistURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ParcelZip/Info.plist")
        let data = try Data(contentsOf: plistURL)
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw fail("Info.plist is not a dictionary")
        }
        let formats = ArchiveFormatCatalog.formats(infoDictionary: info)
        let ids = formats.map(\.id)
        try assert(!formats.isEmpty, "catalog must not be empty")
        try assert(Set(ids).count == ids.count, "catalog must not repeat a content type")
        try assert(!ids.contains("public.archive"), "abstract public.archive must never be offered as a default")
        for format in formats {
            try assert(!format.extensions.isEmpty, "\(format.id) has no extensions")
            for ext in format.extensions {
                try assert(SharedConstants.knownArchiveExtensions.contains(ext), "\(format.id) offers .\(ext), which the engine does not open")
            }
        }
        let zip = formats.first { $0.id == "public.zip-archive" }
        try assert(zip?.extensions.contains("zip") == true && zip?.isCommon == true, "ZIP must be listed as a common format")
        try assert(formats.first { $0.id == "com.parcelzip.extended-archive" }?.extensions.contains("zst") == true,
                   "declared custom type must take its extensions from UTImportedTypeDeclarations")
        let common = Set(formats.filter(\.isCommon).map(\.id))
        try assert(common.isSubset(of: Set(ArchiveFormatCatalog.commonTypeIdentifiers)), "common formats must come from the suggested list")
        try assert(common.count == 5, "all 5 suggested common formats are declared in Info.plist (got \(common.count))")
        // A type whose only extension the engine cannot open is dropped instead of shown.
        let filtered = ArchiveFormatCatalog.formats(
            infoDictionary: ["CFBundleDocumentTypes": [["LSItemContentTypes": ["public.zip-archive"]]]],
            supportedExtensions: ["7z"])
        try assert(filtered.isEmpty, "unsupported extensions must be filtered out")
        print("  \(formats.count) manageable content types: \(formats.map(\.label).joined(separator: ", "))")

        let me = "com.parcelzip.app"
        try assert(AssociationState.resolve(defaultBundleID: me, queryFailed: false, ourBundleID: me, isCandidate: true) == .associated, "own default")
        try assert(AssociationState.resolve(defaultBundleID: me, queryFailed: false, ourBundleID: me, isCandidate: false) == .associated, "default wins over registration")
        try assert(AssociationState.resolve(defaultBundleID: "com.apple.archiveutility", queryFailed: false, ourBundleID: me, isCandidate: true) == .otherApp, "other app")
        try assert(AssociationState.resolve(defaultBundleID: "com.apple.archiveutility", queryFailed: false, ourBundleID: me, isCandidate: false) == .notRegistered, "not registered")
        try assert(AssociationState.resolve(defaultBundleID: nil, queryFailed: false, ourBundleID: me, isCandidate: true) == .noDefault, "no default")
        try assert(AssociationState.resolve(defaultBundleID: nil, queryFailed: true, ourBundleID: me, isCandidate: true) == .unknown, "unknown is not 'not associated'")

        try assert(OnboardingPolicy.migrate(stored: nil, hasLegacyFootprint: false) == .notStarted, "fresh profile starts onboarding")
        try assert(OnboardingPolicy.migrate(stored: nil, hasLegacyFootprint: true) == .skipped, "upgrading user is migrated, not re-onboarded")
        try assert(OnboardingPolicy.migrate(stored: "garbage", hasLegacyFootprint: true) == .skipped, "unreadable status falls back safely")
        try assert(OnboardingPolicy.migrate(stored: "in_progress", hasLegacyFootprint: true) == .inProgress, "stored status wins")
        try assert(OnboardingPolicy.migrate(stored: "completed", hasLegacyFootprint: false) == .completed, "completed stays completed")
        try assert(OnboardingPolicy.shouldAutoShow(.notStarted, launchedWithRequest: false), "new user sees onboarding")
        try assert(OnboardingPolicy.shouldAutoShow(.inProgress, launchedWithRequest: false), "interrupted onboarding resumes")
        try assert(!OnboardingPolicy.shouldAutoShow(.notStarted, launchedWithRequest: true), "file/Finder cold start is served first")
        try assert(!OnboardingPolicy.shouldAutoShow(.completed, launchedWithRequest: false), "completed never re-prompts")
        try assert(!OnboardingPolicy.shouldAutoShow(.skipped, launchedWithRequest: false), "skipped never re-prompts")
        // "Keep <current app>" in the system prompt arrives as Cocoa 256 wrapping userCanceledErr (-128).
        try assert(isDefaultAppRequestCancellation(domain: "NSCocoaErrorDomain", code: 256, underlyingDomain: "NSOSStatusErrorDomain", underlyingCode: -128),
                   "keeping the current app in the system prompt is a cancellation, not a failure")
        try assert(isDefaultAppRequestCancellation(domain: "NSCocoaErrorDomain", code: 3072, underlyingDomain: nil, underlyingCode: nil), "NSUserCancelledError")
        try assert(!isDefaultAppRequestCancellation(domain: "NSCocoaErrorDomain", code: 256, underlyingDomain: nil, underlyingCode: nil),
                   "a plain open failure stays a failure")
        try assert(!isDefaultAppRequestCancellation(domain: "NSOSStatusErrorDomain", code: -10814, underlyingDomain: nil, underlyingCode: nil),
                   "Launch Services 'app not found' stays a failure")
        print("  ✓ catalog, association state mapping and onboarding policy")
        try verifyCodeHighlighter()
    }

    /// The macOS highlighter runs the same shared scripts as the Windows WebUI.
    static func verifyCodeHighlighter() throws {
        let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("shared/vendor/highlight")
        let engine = try String(contentsOf: vendor.appendingPathComponent("highlight.min.js"), encoding: .utf8)
        let entry = try String(contentsOf: vendor.appendingPathComponent("parcel-highlight.js"), encoding: .utf8)
        guard let highlighter = CodeHighlighter(engineSource: engine, entrySource: entry) else {
            throw fail("CodeHighlighter could not load the shared highlight.js scripts")
        }
        for (name, expected) in [("a.js", "javascript"), ("b.tsx", "typescript"), ("Program.cs", "csharp"),
                                 ("Info.plist", "xml"), ("Makefile", "makefile"), ("x.h", "c"), ("notes.txt", nil),
                                 ("data.bin", nil)] as [(String, String?)] {
            try assert(highlighter.language(forFileName: name) == expected, "\(name) → \(String(describing: expected))")
        }
        let code = "let s = \"<a & b>\" // note\r\nfunc f() {}"
        guard let result = highlighter.highlight(code, fileName: "x.swift") else { throw fail("swift not highlighted") }
        try assert(result.text == code.replacingOccurrences(of: "\r\n", with: "\n"), "decoded text must equal the source")
        let ns = result.text as NSString
        func role(of word: String) -> CodeTokenRole? {
            let r = ns.range(of: word)
            return result.tokens.first { NSLocationInRange(r.location, $0.range) }?.role
        }
        try assert(role(of: "let") == .keyword, "keyword")
        try assert(role(of: "\"<a & b>\"") == .string, "string with entities")
        try assert(role(of: "// note") == .comment, "comment")
        try assert(role(of: "f()") == .title, "function title")
        try assert(highlighter.highlight("x", fileName: "readme.txt") == nil, "plain text stays plain")
        try assert(highlighter.highlight(String(repeating: "x", count: 300_000), fileName: "a.js") == nil,
                   "files above the shared limit stay plain")
        // Filmstrip "All files": badges and text snapshots follow the shared rules (same as Windows).
        try assert(highlighter.badge(forFileName: "Viewer.swift", isText: true) == FileBadge(label: "SWIFT", colorHex: 0xF05138), "swift badge")
        try assert(highlighter.badge(forFileName: "photo.JPG", isText: false) == FileBadge(label: "JPG", colorHex: nil), "media badge is neutral")
        try assert(highlighter.badge(forFileName: "README", isText: true)?.label == "TXT", "extension-less text gets TXT")
        try assert(highlighter.badge(forFileName: "blob", isText: false) == nil, "unknown extension-less file has no badge")
        try assert(highlighter.badge(forFileName: "x.entitlements", isText: true)?.label == "ENTI", "long extensions are shortened")
        guard let note = highlighter.thumbnailSnapshot(text: "release notes\n", fileName: "notes.txt", side: 50) else {
            throw fail("no text snapshot")
        }
        try assert(note.text == "release\nnotes" && note.fontSize == 9, "a short note is wrapped and set large: \(note.text) @\(note.fontSize)")
        guard let swift = highlighter.thumbnailSnapshot(text: "import SwiftUI\n\nstruct A: View {}\n", fileName: "A.swift", side: 50) else {
            throw fail("no code snapshot")
        }
        try assert(swift.tokens.contains { $0.role == .keyword }, "code snapshot keeps its colours")
        print("  ✓ code highlighting (shared highlight.js entry point, filmstrip badges and snapshots)")
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func runAllTests() async throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("ParcelZipE2E-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }
        // Never touch the real user's staging registry from tests.
        StagingDirectoryRegistry.overrideFileURL = workDir.appendingPathComponent("staging-registry.json")

        try verifyFileAssociationCatalogAndOnboardingPolicy()
        try verifyStagingRegistryAndPreviewSessionCleanup(workDir: workDir)

        print("===[1/7] Verify bundled 7zz engine ===")
        guard let bin = SevenZipEngine.shared.binaryURL else {
            throw fail("7zz binary not found", code: 2)
        }
        print("  7zz path: \(bin.path)")

        // MARK: - Test 2: Create, Edit (Add/Rename/Delete), Encrypt, Store Mode, Tar.gz
        print("\n===[2/7] Create (ZIP Store, AES-256, 7z -mhe, tar.gz) & Edit (add/rename/delete) ===")
        let srcDir = workDir.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let f1 = srcDir.appendingPathComponent("hello.txt")
        let f2 = srcDir.appendingPathComponent("中文测试.txt")
        let dsStore = srcDir.appendingPathComponent(".DS_Store")
        try "Hello ParcelZip!".write(to: f1, atomically: true, encoding: .utf8)
        try "你好，ParcelZip 压缩测试！".write(to: f2, atomically: true, encoding: .utf8)
        try Data([0, 1, 2, 3]).write(to: dsStore)

        let storeZip = workDir.appendingPathComponent("store.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [srcDir],
            options: CompressionOptions(outputURL: storeZip, format: .zip, level: .store, excludeMacJunk: true)
        )
        let (_, storeEntries) = try await SevenZipEngine.shared.listArchive(at: storeZip)
        try assert(!storeEntries.contains(where: { $0.name == ".DS_Store" }), ".DS_Store should be excluded")
        try assert(storeEntries.contains(where: { $0.name == "hello.txt" }), "hello.txt should exist in store.zip")
        print("  store.zip entries: \(storeEntries.count) (mac junk excluded ✓)")

        // Add, Rename, Delete on store.zip
        let extraFile = workDir.appendingPathComponent("extra.txt")
        try "Extra content".write(to: extraFile, atomically: true, encoding: .utf8)
        try await SevenZipEngine.shared.addFiles(to: storeZip, files: [extraFile])
        let (_, afterAdd) = try await SevenZipEngine.shared.listArchive(at: storeZip)
        try assert(afterAdd.contains(where: { $0.name == "extra.txt" }), "extra.txt should be added")

        try await SevenZipEngine.shared.renameEntry(in: storeZip, oldPath: "extra.txt", newPath: "renamed.txt")
        let (_, afterRename) = try await SevenZipEngine.shared.listArchive(at: storeZip)
        try assert(afterRename.contains(where: { $0.name == "renamed.txt" }), "renamed.txt should exist")
        try assert(!afterRename.contains(where: { $0.name == "extra.txt" }), "extra.txt should be gone")

        try await SevenZipEngine.shared.deleteEntries(from: storeZip, entryPaths: ["renamed.txt"])
        let (_, afterDelete) = try await SevenZipEngine.shared.listArchive(at: storeZip)
        try assert(!afterDelete.contains(where: { $0.name == "renamed.txt" }), "renamed.txt should be deleted")
        print("  Add / Rename / Delete on ZIP verified ✓")

        // Encrypted 7z (-mhe=on)
        let enc7z = workDir.appendingPathComponent("secret.7z")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [f1],
            options: CompressionOptions(outputURL: enc7z, format: .sevenZip, level: .normal, password: "pw123", encryptFileNames: true)
        )
        do {
            _ = try await SevenZipEngine.shared.listArchive(at: enc7z, password: nil)
            try assert(false, "Listing header-encrypted 7z without password must fail")
        } catch ArchiveEngineError.passwordRequired, ArchiveEngineError.wrongPassword {
            print("  Header-encrypted 7z password detection verified ✓")
        }
        let (_, enc7zEntries) = try await SevenZipEngine.shared.listArchive(at: enc7z, password: "pw123")
        try assert(enc7zEntries.contains(where: { $0.name == "hello.txt" }), "Unlocked 7z should contain hello.txt")

        // tar.gz
        let tarGz = workDir.appendingPathComponent("bundle.tar.gz")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [f1, f2],
            options: CompressionOptions(outputURL: tarGz, format: .tarGz, level: .normal)
        )
        try assert(fm.fileExists(atPath: tarGz.path), "bundle.tar.gz should exist")
        print("  tar.gz creation verified ✓")

        // MARK: - Test 2.5: Archive comments & self-extracting 7z
        print("\n===[2.5/7] ZIP Archive Comments, Listing Parser Hardening & Self-Extracting 7z ===")
        try await runCommentAndSelfExtractTests(workDir: workDir, sources: [f1, f2])
        try await runPackedSizeTests(workDir: workDir, sevenZipURL: bin)

        // MARK: - Test 3: Smart Extract (single root with keepBoth/skip/overwrite + multi-item)
        print("\n===[3/7] Smart Extract (conflict policies & single root vs multi-item) ===")
        for (filename, expected) in [("inner.zi删除p", "inner"), ("写真.中文", "写真"),
                                     ("bundle.v2.tar.gz", "bundle.v2"), ("分卷.7z.001", "分卷")] {
            let stem = SmartExtractService.shared.cleanArchiveStem(for: workDir.appendingPathComponent(filename))
            try assert(stem == expected, "Expected folder '\(expected)' for '\(filename)', got '\(stem)'")
        }
        let smartOut1 = try await SmartExtractService.shared.extract(archiveURL: storeZip, mode: .smart, conflictPolicy: .keepBoth)
        try assert(smartOut1.lastPathComponent == "src (2)", "Single root archive with existing 'src' and keepBoth should extract as 'src (2)', got \(smartOut1.lastPathComponent)")
        print("  Single-root smart extract (keepBoth collision-safe) -> \(smartOut1.lastPathComponent) ✓")

        let looseZip = workDir.appendingPathComponent("loose_pack.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [f1, f2],
            options: CompressionOptions(outputURL: looseZip, format: .zip, level: .fast)
        )
        let smartOut2 = try await SmartExtractService.shared.extract(archiveURL: looseZip, mode: .smart)
        try assert(smartOut2.lastPathComponent == "loose_pack", "Multi-item archive should create named folder 'loose_pack', got \(smartOut2.lastPathComponent)")
        print("  Multi-item smart extract -> \(smartOut2.lastPathComponent) ✓")

        let conflicts = workDir.appendingPathComponent("multiple-conflicts", isDirectory: true)
        try fm.createDirectory(at: conflicts, withIntermediateDirectories: true)
        let sentinel = conflicts.appendingPathComponent("untouched.txt")
        try Data("sentinel".utf8).write(to: sentinel)
        for source in [f1, f2] {
            try Data("old".utf8).write(to: conflicts.appendingPathComponent(source.lastPathComponent))
        }
        _ = try await SmartExtractService.shared.extract(
            archiveURL: looseZip, mode: .here, destinationOverrideParent: conflicts, conflictPolicy: .overwrite
        )
        for source in [f1, f2] {
            let replacement = conflicts.appendingPathComponent(source.lastPathComponent)
            try assert(try Data(contentsOf: replacement) == Data(contentsOf: source), "Incorrect overwritten file")
        }
        try assert(try Data(contentsOf: sentinel) == Data("sentinel".utf8), "Unrelated file changed")
        try assert(try fm.contentsOfDirectory(atPath: conflicts.path).count == 3, "Leftover staging or backup files")
        print("  Multi-file overwrite preserved unrelated files and cleaned up staging ✓")
        try await runFolderMergeConflictTests(workDir: workDir)

        // MARK: - Test 3.5: NestedWorkspaceManager disk check & Recursive Unpack (.7z -> disguised .jpg ZIP -> files)
        print("\n===[3.5/7] NestedWorkspaceManager & Recursive Unpack ===")
        let spaceCheck = NestedWorkspaceManager.shared.checkDiskSpace(requiredBytes: 1024 * 1024)
        try assert(spaceCheck.isSufficient && spaceCheck.availableBytes > 0, "Disk space check should succeed for 1 MB")
        try assert(NestedWorkspaceManager.availableBytes(important: 0, regular: 8 << 30) == 8 << 30,
                   "A mounted volume reporting zero important capacity should use ordinary free space")
        try assert(NestedWorkspaceManager.availableBytes(important: 42, regular: 99) == 42,
                   "A positive important capacity should take precedence")
        try assert(NestedWorkspaceManager.availableBytes(important: nil, regular: -1) == 0 &&
                   NestedWorkspaceManager.availableBytes(important: 0, regular: 0) == 0,
                   "Unknown or full volumes should not advertise free space")
        let fakeNestedJpg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01]) + Data(repeating: 0xCC, count: 1024) + (try Data(contentsOf: looseZip))
        let innerDisguised = workDir.appendingPathComponent("hidden_layer.jpg")
        try fakeNestedJpg.write(to: innerDisguised)
        let outerMatryoshka = workDir.appendingPathComponent("matryoshka.7z")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [innerDisguised],
            options: CompressionOptions(outputURL: outerMatryoshka, format: .sevenZip, level: .store)
        )
        let recDest = workDir.appendingPathComponent("recursive_out", isDirectory: true)
        try fm.createDirectory(at: recDest, withIntermediateDirectories: true)
        let recReport = try await NestedWorkspaceManager.shared.recursiveExtract(
            from: outerMatryoshka,
            destinationParent: recDest,
            passwordProvider: { _, _, _ in nil }
        )
        try assert(recReport.layersTraversed.count == 2, "Should traverse 2 nested layers, got \(recReport.layersTraversed)")
        try assert(recReport.extractedFileCount == 2, "Should extract 2 inner payload files, got \(recReport.extractedFileCount)")
        print("  Recursive unpack traversed \(recReport.layersTraversed.joined(separator: " -> ")) -> \(recReport.outputURL.lastPathComponent) (\(recReport.extractedFileCount) files) ✓")

        // MARK: - Test 4: Synthetic Image-Seed Polyglots (JPG+ZIP & PNG+7z) + Repair Mode 1 & Mode 2
        print("\n===[4/7] Disguised Image-Seed Polyglots & Two-Mode Repair ===")
        let fakeJpgHeader = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01]) + Data(repeating: 0xAA, count: 4096)
        let looseData = try Data(contentsOf: looseZip)
        let jpgPolyglot = workDir.appendingPathComponent("cover_image.jpg")
        try (fakeJpgHeader + looseData + Data([0xDE, 0xAD, 0xBE, 0xEF])).write(to: jpgPolyglot)

        let t0 = CFAbsoluteTimeGetCurrent()
        let jpgDet = PolyglotDetector.quickDetect(url: jpgPolyglot)
        let dtMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        try assert(jpgDet?.archiveType == .zip, "JPG polyglot must detect ZIP")
        try assert(jpgDet?.payloadOffset == UInt64(fakeJpgHeader.count), "JPG polyglot offset mismatch")
        try assert(jpgDet?.isDisguised == true, "JPG polyglot must be marked disguised")
        print(String(format: "  JPG+ZIP polyglot detected in %.3f ms (offset=%llu, trailing=%llu) ✓", dtMs, jpgDet!.payloadOffset, jpgDet!.trailingGarbageBytes))

        let repairedJpgZip = workDir.appendingPathComponent("cover_repaired.zip")
        let repair1 = try await ArchiveRepairService.shared.stripDisguiseAndRepair(sourceURL: jpgPolyglot, destinationURL: repairedJpgZip)
        try assert(repair1.succeeded, "Mode 1 repair must succeed")
        try assert(repair1.strippedPrefixBytes == UInt64(fakeJpgHeader.count), "Stripped prefix bytes mismatch")
        let repDet = PolyglotDetector.detect(url: repairedJpgZip)
        try assert(repDet?.payloadOffset == 0 && repDet?.isDisguised == false, "Repaired ZIP should be clean standard ZIP at offset 0")
        let repTest = try await SevenZipEngine.shared.testIntegrity(at: repairedJpgZip)
        try assert(repTest.passed, "Repaired ZIP must pass integrity test")
        print("  Mode 1 strip & repair verified (clean ZIP at offset 0, integrity passed ✓)")

        // A ZIP after a video prefix larger than 7-Zip's default scan window must still open.
        let largeMp4 = workDir.appendingPathComponent("long-video-seed.mp4")
        let mp4Header = Data([0, 0, 0, 16, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d, 0, 0, 0, 0])
        let largeZipOffset: UInt64 = 16 * 1024 * 1024
        try mp4Header.write(to: largeMp4)
        do {
            let file = try FileHandle(forWritingTo: largeMp4)
            defer { try? file.close() }
            try file.seek(toOffset: largeZipOffset)
            try file.write(contentsOf: looseData)
        }
        let largeDetection = PolyglotDetector.quickDetect(url: largeMp4)
        try assert(largeDetection?.payloadOffset == largeZipOffset, "MP4 ZIP should be found past the default scan window")
        let (largeMeta, largeEntries) = try await SevenZipEngine.shared.listArchive(at: largeMp4)
        try assert(largeMeta.payloadOffset == largeZipOffset && largeEntries.filter { !$0.isDirectory }.count == 2,
                   "MP4 ZIP with a large prefix should list its payload")
        let largeTest = try await SevenZipEngine.shared.testIntegrity(at: largeMp4, explicitType: .zip)
        try assert(largeTest.passed, "Explicit ZIP reads should also honor the verified MP4 prefix")
        guard let largeEntry = largeEntries.first(where: { !$0.isDirectory }) else {
            throw fail("MP4 ZIP has no preview entry")
        }
        let previewOut = workDir.appendingPathComponent("long-video-preview")
        _ = try await SevenZipEngine.shared.extractSingleFileToTemp(
            from: largeMp4, entryPath: largeEntry.path, destinationFile: previewOut, explicitType: .zip
        )
        let previewData = try Data(contentsOf: previewOut)
        try assert(UInt64(previewData.count) == largeEntry.size, "MP4 ZIP preview payload should match its listing")
        print("  Large MP4 prefix ZIP detected, listed, verified and previewed ✓")

        // PNG + 7z polyglot
        let fakePngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x55, count: 2048)
        let sevenZData = try Data(contentsOf: enc7z)
        let pngPolyglot = workDir.appendingPathComponent("poster.png")
        try (fakePngHeader + sevenZData).write(to: pngPolyglot)
        let pngDet = PolyglotDetector.quickDetect(url: pngPolyglot)
        try assert(pngDet?.archiveType == .sevenZip && pngDet?.payloadOffset == UInt64(fakePngHeader.count), "PNG+7z polyglot must detect 7z")
        print("  PNG+7z polyglot detected (offset=\(pngDet!.payloadOffset)) ✓")

        // Mode 2: Salvage damaged ZIP
        let goodFileA = workDir.appendingPathComponent("intact.txt")
        let badFileB = workDir.appendingPathComponent("corrupt_me.bin")
        try String(repeating: "Intact file content line.\n", count: 200).write(to: goodFileA, atomically: true, encoding: .utf8)
        try Data((0..<8192).map { UInt8($0 % 251) }).write(to: badFileB)
        let damageZip = workDir.appendingPathComponent("damaged.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [goodFileA, badFileB],
            options: CompressionOptions(outputURL: damageZip, format: .zip, level: .store)
        )
        var dmgBytes = try Data(contentsOf: damageZip)
        let corruptIdx = dmgBytes.count / 2
        dmgBytes[corruptIdx] ^= 0xFF
        try dmgBytes.write(to: damageZip)

        let salvageDir = workDir.appendingPathComponent("salvaged", isDirectory: true)
        try fm.createDirectory(at: salvageDir, withIntermediateDirectories: true)
        let dangling = salvageDir.appendingPathComponent("intact.txt")
        try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "missing.txt")
        let repair2 = try await ArchiveRepairService.shared.salvageDamagedArchive(sourceURL: damageZip, destinationDirectory: salvageDir)
        try assert(repair2.salvagedFileCount >= 1, "Mode 2 salvage should recover at least 1 intact file")
        try assert(!repair2.damagedEntries.isEmpty, "Mode 2 salvage should report damaged entry")
        try assert(fm.fileExists(atPath: salvageDir.appendingPathComponent("intact (2).txt").path) &&
                   (try fm.destinationOfSymbolicLink(atPath: dangling.path)) == "missing.txt",
                   "Salvage must treat a dangling link as an occupied name")
        print("  Mode 2 salvage verified (salvaged=\(repair2.salvagedFileCount), damaged=\(repair2.damagedEntries.count)) ✓")

        // MARK: - Test 4.5: Multi-Threaded FastZipExtractor (Deflate, ZipCrypto, WinZip AES-256, Polyglot & Pre-Check)
        print("\n===[4.5/7] Multi-Threaded FastZipExtractor & Instant Password Pre-Check ===")
        let benchSrcDir = workDir.appendingPathComponent("bench_src", isDirectory: true)
        try fm.createDirectory(at: benchSrcDir, withIntermediateDirectories: true)
        var referencePayloads: [String: Data] = [:]
        for i in 0..<32 {
            let name = String(format: "img_%03d.bin", i)
            var bytes = Data(count: 256 * 1024)
            bytes.withUnsafeMutableBytes { ptr in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for j in 0..<(256 * 1024) {
                    base[j] = UInt8((i * 31 + j * 13 + (j >> 8)) & 0xFF)
                }
            }
            try bytes.write(to: benchSrcDir.appendingPathComponent(name))
            referencePayloads[name] = bytes
        }

        // 1) Plain Deflate ZIP via FastZipExtractor
        let plainFastZip = workDir.appendingPathComponent("fast_plain.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [benchSrcDir],
            options: CompressionOptions(outputURL: plainFastZip, format: .zip, level: .normal)
        )
        let plainOutDir = workDir.appendingPathComponent("fast_plain_out", isDirectory: true)
        let tPlain = CFAbsoluteTimeGetCurrent()
        let plainUsedFast = try await FastZipExtractor.shared.tryExtractAll(
            archiveURL: plainFastZip,
            destinationDirectory: plainOutDir,
            password: nil
        )
        let plainSec = CFAbsoluteTimeGetCurrent() - tPlain
        try assert(plainUsedFast, "Standard Deflate ZIP must use FastZipExtractor fast path")
        for (name, expected) in referencePayloads {
            let actual = try Data(contentsOf: plainOutDir.appendingPathComponent("bench_src/\(name)"))
            try assert(actual == expected, "Plain fast ZIP mismatch on \(name)")
        }
        print(String(format: "  Plain Deflate ZIP (32 files, 8 MB): %.1f MB/s (fast path ✓)", 8.0 / max(plainSec, 0.0001)))

        for name in ["img_000.bin", "img_031.bin"] {
            let preview = workDir.appendingPathComponent("preview-\(name)")
            let usedNativePreview = try FastZipExtractor.shared.tryExtractPreview(
                archiveURL: plainFastZip, entryPath: "bench_src/\(name)", destination: preview,
                password: nil, codePage: .auto, explicitType: .zip, maxBytes: 256 * 1024,
                taskHandle: ArchiveTaskHandle()
            )
            let previewBytes = try Data(contentsOf: preview)
            try assert(usedNativePreview && previewBytes == referencePayloads[name], "Native preview must extract the requested ZIP entry")
        }

        // 2) WinZip AES-256 encrypted ZIP (wrong password fast reject + multi-threaded decrypt)
        let aesZip = workDir.appendingPathComponent("fast_aes256.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [benchSrcDir],
            options: CompressionOptions(outputURL: aesZip, format: .zip, level: .normal, password: "AesSecret#2026", useAES256: true)
        )
        let tVerifyBad = CFAbsoluteTimeGetCurrent()
        let badVerify = try await FastZipExtractor.shared.tryVerifyPassword(archiveURL: aesZip, password: "wrong_password")
        let badVerifyMs = (CFAbsoluteTimeGetCurrent() - tVerifyBad) * 1000
        if case .wrongPassword = badVerify {} else {
            try assert(false, "AES-256 wrong password must return .wrongPassword, got \(badVerify)")
        }
        let okVerify = try await FastZipExtractor.shared.tryVerifyPassword(archiveURL: aesZip, password: "AesSecret#2026")
        if case .verified = okVerify {} else {
            try assert(false, "AES-256 right password must return .verified, got \(okVerify)")
        }
        let aesOutDir = workDir.appendingPathComponent("fast_aes_out", isDirectory: true)
        let tAes = CFAbsoluteTimeGetCurrent()
        let aesUsedFast = try await FastZipExtractor.shared.tryExtractAll(
            archiveURL: aesZip,
            destinationDirectory: aesOutDir,
            password: "AesSecret#2026"
        )
        let aesSec = CFAbsoluteTimeGetCurrent() - tAes
        try assert(aesUsedFast, "WinZip AES-256 ZIP must use FastZipExtractor fast path")
        for (name, expected) in referencePayloads {
            let actual = try Data(contentsOf: aesOutDir.appendingPathComponent("bench_src/\(name)"))
            try assert(actual == expected, "AES-256 fast ZIP mismatch on \(name)")
        }
        print(String(format: "  WinZip AES-256 ZIP: bad-pw rejected in %.2f ms | extract %.1f MB/s (32 files verified ✓)",
                     badVerifyMs, 8.0 / max(aesSec, 0.0001)))

        // 3) ZipCrypto encrypted ZIP (wrong password reject + multi-threaded decrypt)
        let zipCryptoZip = workDir.appendingPathComponent("fast_zipcrypto.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [benchSrcDir],
            options: CompressionOptions(outputURL: zipCryptoZip, format: .zip, level: .normal, password: "ZipCryptoPass99", useAES256: false)
        )
        let badZC = try await FastZipExtractor.shared.tryVerifyPassword(archiveURL: zipCryptoZip, password: "nope")
        if case .wrongPassword = badZC {} else {
            try assert(false, "ZipCrypto wrong password must fail, got \(badZC)")
        }
        let zcOutDir = workDir.appendingPathComponent("fast_zc_out", isDirectory: true)
        let zcUsedFast = try await FastZipExtractor.shared.tryExtractAll(
            archiveURL: zipCryptoZip,
            destinationDirectory: zcOutDir,
            password: "ZipCryptoPass99"
        )
        try assert(zcUsedFast, "ZipCrypto ZIP must use FastZipExtractor fast path")
        for (name, expected) in referencePayloads {
            let actual = try Data(contentsOf: zcOutDir.appendingPathComponent("bench_src/\(name)"))
            try assert(actual == expected, "ZipCrypto fast ZIP mismatch on \(name)")
        }
        print("  ZipCrypto ZIP: bad-pw rejected + 32 files multi-threaded extract verified ✓")

        // Use NFC in the ZIP even on filesystems or tools that write decomposed filenames.
        let exactName = "画像サンプル.jpg"
        let asciiName = String(repeating: "q", count: exactName.utf8.count)
        let asciiSource = workDir.appendingPathComponent(asciiName)
        let exactPayload = Data(repeating: 42, count: 4096)
        try exactPayload.write(to: asciiSource)
        let patchableZip = workDir.appendingPathComponent("exact-name.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [asciiSource],
            options: CompressionOptions(outputURL: patchableZip, format: .zip, level: .normal, password: "ExactPathZip", useAES256: false)
        )
        var exactNameBytes = try Data(contentsOf: patchableZip)
        for (headerLength, flagsOffset) in [(30, 6), (46, 8)] {
            guard let nameRange = exactNameBytes.range(of: Data(asciiName.utf8)) else {
                throw ArchiveEngineError.unsupportedOperation("Missing fixture ZIP filename")
            }
            let flagsIndex = nameRange.lowerBound - headerLength + flagsOffset
            let flags = readZIPField(exactNameBytes, at: flagsIndex, as: UInt16.self)
            writeZIPField(flags | 0x0800, in: &exactNameBytes, at: flagsIndex)
            exactNameBytes.replaceSubrange(nameRange, with: exactName.utf8)
        }
        let exactArchive = workDir.appendingPathComponent("exact-name.payload")
        try exactNameBytes.write(to: exactArchive)
        let exactListing = try await SevenZipEngine.shared.listArchive(at: exactArchive, explicitType: .zip)
        try assert(exactListing.entries.first?.path.utf8.elementsEqual(exactName.utf8) == true, "Fixture must contain the exact NFC path")
        try await SevenZipEngine.shared.verifyEntryPassword(
            at: exactArchive, entryPath: exactName, password: "ExactPathZip", explicitType: .zip
        )
        do {
            try await SevenZipEngine.shared.verifyEntryPassword(
                at: exactArchive, entryPath: exactName, password: "wrong", explicitType: .zip
            )
            try assert(false, "Wrong password must be rejected for an exact Unicode entry")
        } catch ArchiveEngineError.wrongPassword {}
        let exactPreview = workDir.appendingPathComponent("exact-name-preview.jpg")
        _ = try await SevenZipEngine.shared.extractSingleFileToTemp(
            from: exactArchive, entryPath: exactName, destinationFile: exactPreview,
            password: "ExactPathZip", explicitType: .zip, maxBytes: UInt64(exactPayload.count)
        )
        try assert(try Data(contentsOf: exactPreview) == exactPayload, "Streamed preview must extract the exact NFC path")
        print("  ZipCrypto preview and verification preserve NFC entry paths ✓")

        // 4) Disguised JPG+AES-256 ZIP polyglot + recursiveExtract pre-check password flow
        let polyAesJpg = workDir.appendingPathComponent("disguised_aes.jpg")
        var polyAesData = Data([0xFF, 0xD8, 0xFF, 0xE0])
        polyAesData.append(Data(repeating: 0xAA, count: 2048))
        polyAesData.append(try Data(contentsOf: aesZip))
        try polyAesData.write(to: polyAesJpg)

        let precheckParent = workDir.appendingPathComponent("precheck_out", isDirectory: true)
        try fm.createDirectory(at: precheckParent, withIntermediateDirectories: true)
        final class PromptCounter: @unchecked Sendable {
            let lock = NSLock()
            var calls: [(name: String, isRetry: Bool)] = []
            private var passwords: [[Data]: String] = [:]

            var verifiedPasswords: [[Data]: String] { lock.withLock { passwords } }

            func recordVerifiedPasswords(_ values: [[Data]: String]) {
                lock.withLock { passwords = values }
            }

            func record(_ name: String, _ retry: Bool) -> Int {
                lock.withLock {
                    calls.append((name, retry))
                    return calls.count
                }
            }
        }
        let promptCounter = PromptCounter()
        let precheckReport = try await NestedWorkspaceManager.shared.recursiveExtract(
            from: polyAesJpg,
            destinationParent: precheckParent,
            initialPassword: nil,
            passwordProvider: { name, retry, verify in
                _ = promptCounter.record(name, retry)
                do {
                    try await verify("wrong_first_try")
                    return nil
                } catch ArchiveEngineError.wrongPassword {
                    do {
                        try await verify("AesSecret#2026")
                        return "AesSecret#2026"
                    } catch { return nil }
                } catch { return nil }
            },
            onPasswordsVerified: { promptCounter.recordVerifiedPasswords($0) }
        )
        try assert(promptCounter.calls.count == 1, "Password retry should stay in the initial prompt")
        try assert(!promptCounter.calls[0].isRetry, "Initial prompt should not start in the retry state")
        try assert(precheckReport.extractedFileCount == 32, "Expected 32 extracted files from disguised AES polyglot")
        try assert(promptCounter.verifiedPasswords == [[]: "AesSecret#2026"], "Successful extraction must report only the verified layer password")
        print("  Disguised JPG+AES256 ZIP pre-check & retry password flow verified ✓")

        // MARK: - Test 5: Portable Shared Synthetic Corpus (ZIP64, harmless sample, conflict, cancel, password)
        print("\n===[5/7] Portable Shared Synthetic Corpus ===")
        try await runSharedCorpusTests(workDir: workDir, sevenZipURL: bin)

        print("\n===[6/7] macOS Regression Tests ===")
        let corpus = try resolveOrGenerateCorpus(workDir: workDir, sevenZipURL: bin)
        try await verifyZIPRegressions(workDir: workDir, corpus: corpus)
        try await verifyBoundedPasswordChecks(workDir: workDir)
        try verifyStagingAndProcessCleanup(workDir: workDir)
        try await verifyRealWorldScenarioRegressions(workDir: workDir)

        // MARK: - Test 6 & 7: Optional User-Supplied Disguised Sample via Env Vars
        try await runOptionalRealSampleTests(workDir: workDir)
    }

    static func readZIPField<T: FixedWidthInteger>(_ data: Data, at offset: Int, as type: T.Type) -> T {
        data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
    }

    static func writeZIPField<T: FixedWidthInteger>(_ value: T, in data: inout Data, at offset: Int) {
        withUnsafeBytes(of: value.littleEndian) {
            data.replaceSubrange(offset..<(offset + $0.count), with: $0)
        }
    }

    static func verifyZIPRegressions(workDir: URL, corpus: URL) async throws {
        let engine = SevenZipEngine.shared
        let fast = FastZipExtractor.shared
        let fm = FileManager.default

        let zip64Bytes = try Data(contentsOf: corpus.appendingPathComponent("zip64-explicit.zip"))
        let end = zip64Bytes.count - 22
        let locator = end - 20
        let zip64Record = Int(readZIPField(zip64Bytes, at: locator + 8, as: UInt64.self))
        let central = Int(readZIPField(zip64Bytes, at: zip64Record + 48, as: UInt64.self))
        let firstNameSize = Int(readZIPField(zip64Bytes, at: central + 28, as: UInt16.self))
        var invalidOffset = zip64Bytes
        writeZIPField(UInt64.max, in: &invalidOffset, at: locator + 8)
        writeZIPField(UInt64.max, in: &invalidOffset, at: zip64Record + 48)
        writeZIPField(UInt64.max, in: &invalidOffset, at: central + 46 + firstNameSize + 4 + 16)
        let disguised = workDir.appendingPathComponent("invalid-offset.jpg")
        let jpgHeader = Data([0xff, 0xd8, 0xff, 0xe0]) + Data(repeating: 0, count: 60)
        try (jpgHeader + invalidOffset).write(to: disguised)
        try assert(PolyglotDetector.detect(url: disguised, maxForwardScanBytes: 0) == nil,
                   "ZIP64 local header offset must be checked without overflowing")
        try assert(PolyglotDetector.detect(url: disguised, maxForwardScanBytes: -1) == nil,
                   "Negative scan limits must disable forward scanning")

        var sentinelDisks = zip64Bytes
        writeZIPField(UInt32.max, in: &sentinelDisks, at: end + 4)
        let sentinelArchive = workDir.appendingPathComponent("zip64-sentinel.zip")
        try sentinelDisks.write(to: sentinelArchive)
        let repair = try await ArchiveRepairService.shared.stripDisguiseAndRepair(
            sourceURL: sentinelArchive, destinationURL: workDir.appendingPathComponent("zip64-repaired.zip")
        )
        try assert(repair.succeeded, "ZIP64 locator must allow legacy EOCD disk sentinels")

        let source = workDir.appendingPathComponent("mode-test.txt")
        let content = Data("Executable ZIP entry".utf8)
        try content.write(to: source)
        let output = workDir.appendingPathComponent("mode-test.zip")
        let options = CompressionOptions(outputURL: output, format: .zip, level: .store)
        _ = try await engine.createArchive(sources: [source], options: options)
        let unchanged = try Data(contentsOf: output)
        let emptySelection = workDir.appendingPathComponent("empty-selection")
        try await engine.extractEntries(from: output, entries: [], destination: emptySelection)
        try assert(!fm.fileExists(atPath: emptySelection.path), "An empty selection must not extract the entire archive")
        let duplicate = try await engine.createArchive(sources: [workDir.appendingPathComponent("extra.txt")], options: options)
        let (_, freshEntries) = try await engine.listArchive(at: duplicate)
        try assert(duplicate != output && freshEntries.map(\.name) == ["extra.txt"] &&
                   (try Data(contentsOf: output)) == unchanged, "Creating at an occupied path must publish a fresh archive")

        let splitOutput = workDir.appendingPathComponent("split.zip")
        let occupiedVolume = splitOutput.appendingPathExtension("001")
        try fm.createSymbolicLink(atPath: occupiedVolume.path, withDestinationPath: "missing-volume")
        let split = try await engine.createArchive(sources: [source], options: CompressionOptions(
            outputURL: splitOutput, format: .zip, level: .store, splitVolumeSizeMB: 1
        ))
        try assert(split.lastPathComponent == "split (2).zip.001" &&
                   (try fm.destinationOfSymbolicLink(atPath: occupiedVolume.path)) == "missing-volume",
                   "Split creation must preserve an occupied volume path")

        var darwin = unchanged
        let directory = try zipDirectoryOffset(in: darwin)
        darwin[directory + 5] = 19
        writeZIPField(UInt32(S_IFREG | 0o755) << 16, in: &darwin, at: directory + 38)
        for ext in ["cbz", "jar", "epub", "apk"] {
            let archive = workDir.appendingPathComponent("container.\(ext)")
            try darwin.write(to: archive)
            let preview = workDir.appendingPathComponent("preview-\(ext)")
            let usedNative = try fast.tryExtractPreview(
                archiveURL: archive, entryPath: source.lastPathComponent, destination: preview, password: nil,
                codePage: .auto, explicitType: nil, maxBytes: 1024, taskHandle: ArchiveTaskHandle()
            )
            try assert(usedNative && (try Data(contentsOf: preview)) == content, "Native preview should work for \(ext)")
            let (_, entries) = try await engine.listArchive(at: archive)
            try assert(entries.map(\.name) == [source.lastPathComponent], "Container listing should work for \(ext)")
        }
        let darwinZIP = workDir.appendingPathComponent("darwin-mode.zip")
        try darwin.write(to: darwinZIP)
        let extracted = workDir.appendingPathComponent("darwin-output")
        let usedNative = try await fast.tryExtractAll(archiveURL: darwinZIP, destinationDirectory: extracted, password: nil)
        let attributes = try fm.attributesOfItem(atPath: extracted.appendingPathComponent(source.lastPathComponent).path)
        try assert(usedNative && (attributes[.posixPermissions] as? NSNumber)?.uint16Value == 0o755,
                   "Native ZIP extraction should preserve Darwin file mode")

        writeZIPField(UInt32(S_IFLNK | 0o777) << 16, in: &darwin, at: directory + 38)
        try darwin.write(to: darwinZIP)
        let handledLink = try await fast.tryExtractAll(
            archiveURL: darwinZIP, destinationDirectory: workDir.appendingPathComponent("darwin-link"), password: nil
        )
        try assert(!handledLink, "Native ZIP extraction should defer Darwin symlinks to 7zz")

        let cancelled = ArchiveTaskHandle()
        cancelled.cancel()
        do {
            _ = try await fast.tryExtractAll(
                archiveURL: darwinZIP, destinationDirectory: extracted, password: nil, taskHandle: cancelled
            )
            throw fail("Cancelled native plan returned to the fallback path")
        } catch ArchiveEngineError.cancelled {}

        let cache = PreviewCacheManager(directory: workDir.appendingPathComponent("regression-cache"))
        guard let modeEntry = try await engine.listArchive(at: output).entries.first else { throw fail("Missing mode test entry") }
        let cached = try await cache.cachedFileURL(for: output, entry: modeEntry, password: nil, codePage: .auto, explicitType: nil)
        cache.clearCache()
        try assert(!fm.fileExists(atPath: cached.path), "Cache clear must retire the old pathname immediately")
        let newPreview = try await cache.cachedFileURL(for: output, entry: modeEntry, password: nil, codePage: .auto, explicitType: nil)
        try assert(try Data(contentsOf: newPreview) == content, "Cache clear must permit republishing previews")

        print("  ZIP64 bounds and repair, clean archive creation, Darwin modes, ZIP containers and cache rotation verified ✓")
    }

    static func zipDirectoryOffset(in data: Data) throws -> Int {
        guard let eocd = data.range(of: Data([0x50, 0x4b, 0x05, 0x06]), options: .backwards) else {
            throw fail("Missing EOCD in test archive")
        }
        return Int(readZIPField(data, at: eocd.lowerBound + 16, as: UInt32.self))
    }

    static func verifyBoundedPasswordChecks(workDir: URL) async throws {
        let large = workDir.appendingPathComponent("large-password-check.bin")
        let password = "ZipCheck2026"
        try Data(repeating: 0x42, count: 18 * 1024 * 1024).write(to: large)
        let fast = FastZipExtractor.shared

        for useAES in [true, false] {
            let archive = workDir.appendingPathComponent(useAES ? "large-aes.zip" : "large-zipcrypto.zip")
            _ = try await SevenZipEngine.shared.createArchive(sources: [large], options: CompressionOptions(
                outputURL: archive, format: .zip, level: useAES ? .store : .normal, password: password, useAES256: useAES
            ))
            let wrong = try await fast.tryVerifyPassword(archiveURL: archive, password: "wrong-password")
            guard case .wrongPassword = wrong else { throw fail("Large ZIP must reject the wrong password") }

            var corrupted = try Data(contentsOf: archive)
            let dir = try zipDirectoryOffset(in: corrupted)
            let nameSize = Int(readZIPField(corrupted, at: 26, as: UInt16.self))
            let extraSize = Int(readZIPField(corrupted, at: 28, as: UInt16.self))
            let packedSize = Int(readZIPField(corrupted, at: dir + 20, as: UInt32.self))
            let dataStart = 30 + nameSize + extraSize
            // Damage the AES tag or a byte near the end of the ZipCrypto payload.
            let corruption = dataStart + packedSize - (useAES ? 1 : 30)
            try assert(corruption > dataStart + 4096, "Expected a payload beyond the verification prefix")
            corrupted[corruption] ^= 0xff
            try corrupted.write(to: archive)
            let headerCheck = try await fast.tryVerifyPassword(archiveURL: archive, password: password)
            guard case .verified = headerCheck else { throw fail("Large ZIP pre-check should only read the header and bounded prefix") }

            let destination = workDir.appendingPathComponent(useAES ? "corrupt-aes-out" : "corrupt-zipcrypto-out")
            do {
                _ = try await fast.tryExtractAll(archiveURL: archive, destinationDirectory: destination, password: password)
                throw fail("Full extraction accepted damaged encrypted data")
            } catch ArchiveEngineError.wrongPassword {}
            try assert(!FileManager.default.fileExists(atPath: destination.appendingPathComponent(large.lastPathComponent).path),
                       "Failed encrypted extraction must leave no output file")
        }

        let empty = workDir.appendingPathComponent("empty-password-check.txt")
        try Data().write(to: empty)
        let emptyZIP = workDir.appendingPathComponent("empty-password-check.zip")
        _ = try await SevenZipEngine.shared.createArchive(sources: [empty], options: CompressionOptions(
            outputURL: emptyZIP, format: .zip, level: .store
        ))
        var missingStream = try Data(contentsOf: emptyZIP)
        let payloadStart = try zipDirectoryOffset(in: missingStream)
        // ZipCrypto under ZipCheck2026 with a zero check byte and two bytes of an incomplete Deflate block.
        let encryptedPrefix: [UInt8] = [0xf7, 0x42, 0xec, 0x28, 0x21, 0xcb, 0xfb, 0xd5, 0xab, 0x05, 0x4d, 0x05, 0xd1, 0x3e]
        missingStream.insert(contentsOf: encryptedPrefix, at: payloadStart)
        let directory = payloadStart + encryptedPrefix.count
        let eocd = missingStream.count - 22
        writeZIPField(UInt32(directory), in: &missingStream, at: eocd + 16)
        writeZIPField(UInt16(20), in: &missingStream, at: 4)
        writeZIPField(UInt16(20), in: &missingStream, at: directory + 6)
        writeZIPField(UInt16(1), in: &missingStream, at: 6)
        writeZIPField(UInt16(1), in: &missingStream, at: directory + 8)
        writeZIPField(UInt16(8), in: &missingStream, at: 8)
        writeZIPField(UInt16(8), in: &missingStream, at: directory + 10)
        writeZIPField(UInt32(encryptedPrefix.count), in: &missingStream, at: 18)
        writeZIPField(UInt32(encryptedPrefix.count), in: &missingStream, at: directory + 20)
        try missingStream.write(to: emptyZIP)
        let verification = try await fast.tryVerifyPassword(archiveURL: emptyZIP, password: password)
        guard case .wrongPassword = verification else { throw fail("An empty Deflate entry still needs a complete stream (\(verification))") }

        let passwordFailure = ArchiveProcessResult(exitCode: 2, stdout: "", stderr: "ERROR: Wrong password")
        do {
            try passwordFailure.checkPassword("")
            throw fail("An empty password must be classified as missing")
        } catch ArchiveEngineError.passwordRequired {}
        print("  Bounded AES and ZipCrypto checks, full-body validation and empty-password handling verified ✓")
    }

    static func verifyStagingAndProcessCleanup(workDir: URL) throws {
        let fm = FileManager.default
        try assert(SmartExtractService.safeUTF8PathComponents(of: "photo//1:1_ratio.jpg") == ["photo", "1:1_ratio.jpg"] &&
                   SmartExtractService.safeUTF8PathComponents(of: "Q: Notes.md") == ["Q: Notes.md"] &&
                   SmartExtractService.safeUTF8PathComponents(of: "Q:/unsafe.txt") == nil &&
                   SmartExtractService.safeUTF8PathComponents(of: "photo//../outside.txt") == nil,
                   "Path validation must handle colons and redundant separators safely")

        let staging = workDir.appendingPathComponent("salvage-staging")
        let group = staging.appendingPathComponent("group")
        try fm.createDirectory(at: group, withIntermediateDirectories: true)
        let outside = workDir.appendingPathComponent("external-file")
        let local = group.appendingPathComponent("local")
        let internalHardLink = group.appendingPathComponent("hard-link")
        let externalHardLink = group.appendingPathComponent("external-hard-link")
        let safeLink = group.appendingPathComponent("safe-link")
        let unsafeLink = group.appendingPathComponent("other-root-link")
        try Data([1]).write(to: outside)
        try Data([2]).write(to: local)
        try fm.linkItem(at: local, to: internalHardLink)
        try fm.linkItem(at: outside, to: externalHardLink)
        try fm.createSymbolicLink(atPath: safeLink.path, withDestinationPath: "local")
        try Data([3]).write(to: staging.appendingPathComponent("other-root"))
        try fm.createSymbolicLink(atPath: unsafeLink.path, withDestinationPath: "../other-root")
        try SmartExtractService.stripUnsafeStagedNodes(in: staging)
        try assert(fm.fileExists(atPath: internalHardLink.path) && fm.fileExists(atPath: safeLink.path) &&
                   !fm.fileExists(atPath: unsafeLink.path) && !fm.fileExists(atPath: externalHardLink.path),
                   "Salvage must retain internal links and remove external hardlinks and cross-root symlinks")
        try SmartExtractService.validateStagedDirectory(staging)

        let target = workDir.appendingPathComponent("drop-target")
        try Data([4]).write(to: target)
        do {
            try SmartExtractService.copyAndReplace(externalHardLink, at: target, taskHandle: ArchiveTaskHandle())
            throw fail("A missing staged item should fail to copy")
        } catch is CocoaError {}
        try assert(try Data(contentsOf: target) == Data([4]), "A failed copy must preserve the existing destination")
        try SmartExtractService.copyAndReplace(local, at: target, taskHandle: ArchiveTaskHandle())
        try assert(try Data(contentsOf: target) == Data([2]), "A completed copy should replace the existing destination")

        let scratch = try NestedWorkspaceManager.shared.allocateScratchDirectory()
        let scratchAlias = workDir.appendingPathComponent("scratch-alias")
        try fm.createSymbolicLink(at: scratchAlias, withDestinationURL: scratch.deletingLastPathComponent())
        NestedWorkspaceManager.shared.releaseScratchDirectory(scratchAlias.appendingPathComponent(scratch.lastPathComponent))
        try assert(!fm.fileExists(atPath: scratch.path), "Release must recognize a symlink alias of the scratch directory")

        let pidFile = workDir.appendingPathComponent("archive-child.pid")
        let closedOutput = try FileHandle(forWritingTo: target)
        try closedOutput.close()
        do {
            _ = try ArchiveProcess.run(
                URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", #"echo "$$" > "$1"; printf '%65536s' ''; exec /bin/sleep 10"#, "pipe-test", pidFile.path],
                handle: ArchiveTaskHandle(), output: closedOutput, maxOutputBytes: 131_072
            )
            throw fail("A closed preview output must fail to write")
        } catch is CocoaError {}
        let pidText = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pid = Int32(pidText), pid > 0 else { throw fail("Missing archive child PID") }
        try assert(kill(pid, 0) == -1 && errno == ESRCH, "Failed preview output must terminate and reap the process")
        print("  Safe staging, atomic copy and replacement, scratch aliases and failed process cleanup verified ✓")
    }

    // MARK: - Shared Synthetic Corpus Tests

    static func resolveOrGenerateCorpus(workDir: URL, sevenZipURL: URL) throws -> URL {
        let fm = FileManager.default
        if let envDir = ProcessInfo.processInfo.environment["PARCELZIP_CORPUS_DIR"], !envDir.isEmpty {
            let url = URL(fileURLWithPath: envDir, isDirectory: true)
            let manifest = url.appendingPathComponent("manifest.json")
            try assert(fm.fileExists(atPath: manifest.path), "PARCELZIP_CORPUS_DIR missing manifest.json at \(manifest.path)")
            return url
        }

        let sourceGenerator = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("shared/tools/generate-test-corpus.py")
        let cwdGenerator = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("shared/tools/generate-test-corpus.py")
        let generator = fm.fileExists(atPath: sourceGenerator.path) ? sourceGenerator : cwdGenerator
        try assert(fm.fileExists(atPath: generator.path), "Could not locate shared/tools/generate-test-corpus.py")

        let outDir = workDir.appendingPathComponent("shared_corpus", isDirectory: true)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.currentDirectoryURL = workDir
        proc.arguments = ["python3", generator.path, "--out", outDir.lastPathComponent, "--7z", sevenZipURL.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw fail("Shared corpus generator failed (exit \(proc.terminationStatus)): \(errText)")
        }
        return outDir
    }

    static func verifyExpectedFiles(
        in directory: URL,
        expectedFiles: [String: [String: Any]]
    ) throws {
        let fm = FileManager.default
        for (relPath, info) in expectedFiles {
            let fileURL = directory.appendingPathComponent(relPath)
            try assert(fm.fileExists(atPath: fileURL.path), "Expected extracted file missing: \(relPath)")
            let data = try Data(contentsOf: fileURL)
            if let expectedSize = info["size"] as? Int {
                try assert(data.count == expectedSize, "Size mismatch for \(relPath): got \(data.count), expected \(expectedSize)")
            }
            if let expectedSha = info["sha256"] as? String {
                let actualSha = sha256Hex(data)
                try assert(actualSha == expectedSha, "SHA-256 mismatch for \(relPath): got \(actualSha), expected \(expectedSha)")
            }
        }
    }

    static func allItems(under root: URL) -> [URL] {
        (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects ?? []).compactMap { $0 as? URL }
    }

    /// Regression: extracting a folder onto an existing folder of the same name must merge, never
    /// replace the whole folder (which would delete files unrelated to the archive).
    static func runFolderMergeConflictTests(workDir: URL) async throws {
        let fm = FileManager.default
        let source = workDir.appendingPathComponent("merge-src", isDirectory: true)
        let project = source.appendingPathComponent("Project", isDirectory: true)
        try fm.createDirectory(at: project.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("archive-a".utf8).write(to: project.appendingPathComponent("a.txt"))
        try Data("archive-new".utf8).write(to: project.appendingPathComponent("new.txt"))
        try Data("archive-deep".utf8).write(to: project.appendingPathComponent("sub/deep.txt"))
        let archive = workDir.appendingPathComponent("merge-project.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [project], options: CompressionOptions(outputURL: archive, format: .zip, level: .fast)
        )

        for policy in [ExtractConflictPolicy.overwrite, .skip] {
            let parent = workDir.appendingPathComponent("merge-\(policy.rawValue)", isDirectory: true)
            let existing = parent.appendingPathComponent("Project", isDirectory: true)
            try fm.createDirectory(at: existing.appendingPathComponent("sub"), withIntermediateDirectories: true)
            try Data("user-a".utf8).write(to: existing.appendingPathComponent("a.txt"))
            try Data("keep-me".utf8).write(to: existing.appendingPathComponent("unrelated-notes.txt"))
            try Data("keep-deep".utf8).write(to: existing.appendingPathComponent("sub/unrelated.txt"))

            _ = try await SmartExtractService.shared.extract(
                archiveURL: archive, mode: .toCustom(parent), conflictPolicy: policy
            )
            let read = { (path: String) in try String(contentsOf: existing.appendingPathComponent(path), encoding: .utf8) }
            try assert(try read("unrelated-notes.txt") == "keep-me", "\(policy): unrelated file must survive merge")
            try assert(try read("sub/unrelated.txt") == "keep-deep", "\(policy): nested unrelated file must survive merge")
            try assert(try read("new.txt") == "archive-new", "\(policy): new archive file must be written")
            try assert(try read("sub/deep.txt") == "archive-deep", "\(policy): nested new archive file must be written")
            let expectedA = policy == .overwrite ? "archive-a" : "user-a"
            try assert(try read("a.txt") == expectedA, "\(policy): a.txt should be \(expectedA)")
            let leftovers = try fm.contentsOfDirectory(atPath: parent.path)
            try assert(leftovers == ["Project"], "\(policy): staging leftovers \(leftovers)")
        }

        // Type conflict: an existing *file* named like an archived folder.
        let typeParent = workDir.appendingPathComponent("merge-typeconflict", isDirectory: true)
        try fm.createDirectory(at: typeParent, withIntermediateDirectories: true)
        let blocker = typeParent.appendingPathComponent("Project")
        try Data("plain-file".utf8).write(to: blocker)
        _ = try await SmartExtractService.shared.extract(archiveURL: archive, mode: .toCustom(typeParent), conflictPolicy: .skip)
        try assert(try String(contentsOf: blocker, encoding: .utf8) == "plain-file", "Skip must keep a conflicting file")
        _ = try await SmartExtractService.shared.extract(archiveURL: archive, mode: .toCustom(typeParent), conflictPolicy: .keepBoth)
        try assert(fm.fileExists(atPath: typeParent.appendingPathComponent("Project (2)/a.txt").path),
                   "KeepBoth must rename a folder that conflicts with a file")
        _ = try await SmartExtractService.shared.extract(archiveURL: archive, mode: .toCustom(typeParent), conflictPolicy: .overwrite)
        var isDirectory: ObjCBool = false
        try assert(fm.fileExists(atPath: blocker.path, isDirectory: &isDirectory) && isDirectory.boolValue,
                   "Overwrite must replace a conflicting file with the archived folder")
        print("  Folder conflicts merge recursively (overwrite / skip keep unrelated files; type conflicts handled) ✓")
    }

    /// m2 / M2: abandoned hidden staging folders and decrypted preview sessions are cleaned up after a crash.
    static func verifyStagingRegistryAndPreviewSessionCleanup(workDir: URL) throws {
        let fm = FileManager.default
        let root = workDir.appendingPathComponent("registry", isDirectory: true)
        let abandoned = root.appendingPathComponent(".ParcelZip-stage-dead", isDirectory: true)
        let foreign = root.appendingPathComponent("Not-Ours", isDirectory: true)
        let live = root.appendingPathComponent(".ParcelZip-repair-live", isDirectory: true)
        for directory in [abandoned, foreign, live] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // PID 0x7FFFFFF0 is never a live process.
        let seeded = """
        [{"path":"\(abandoned.path)","pid":2147483632},{"path":"\(foreign.path)","pid":2147483632}]
        """
        try Data(seeded.utf8).write(to: StagingDirectoryRegistry.fileURL)
        StagingDirectoryRegistry.register(live)
        let removed = StagingDirectoryRegistry.sweepAbandoned()
        try assert(removed.map(\.lastPathComponent) == [abandoned.lastPathComponent], "Unexpected sweep result \(removed)")
        try assert(!fm.fileExists(atPath: abandoned.path), "Abandoned staging folder must be swept")
        try assert(fm.fileExists(atPath: foreign.path), "Folders not named like staging folders must never be swept")
        try assert(fm.fileExists(atPath: live.path), "A live process's staging folder must be kept")
        StagingDirectoryRegistry.unregister(live)
        let left = try JSONDecoder().decode([StagingDirectoryRegistry.Record].self,
                                            from: Data(contentsOf: StagingDirectoryRegistry.fileURL))
        try assert(left.isEmpty, "Registry should be empty after unregistering, got \(left)")

        let cacheRoot = workDir.appendingPathComponent("preview-cache", isDirectory: true)
        let cache = PreviewCacheManager(directory: cacheRoot)
        let stale = cacheRoot.appendingPathComponent("\(PreviewCacheManager.encryptedSessionPrefix)2147483632-old")
        try fm.createDirectory(at: stale, withIntermediateDirectories: true)
        try fm.createDirectory(at: cache.encryptedSessionDirectory, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: cache.encryptedSessionDirectory.appendingPathComponent("plain.txt"))
        cache.sweepStaleEncryptedSessions()
        try assert(!fm.fileExists(atPath: stale.path), "Stale encrypted preview session must be swept")
        try assert(fm.fileExists(atPath: cache.encryptedSessionDirectory.path), "Current session must survive the sweep")
        cache.removeEncryptedSessionPreviews()
        try assert(!fm.fileExists(atPath: cache.encryptedSessionDirectory.path), "Session previews must be removed on quit")
        print("  Staging registry sweep + encrypted preview session cleanup ✓")
    }

    static func runCommentAndSelfExtractTests(workDir: URL, sources: [URL]) async throws {
        let fm = FileManager.default
        let engine = SevenZipEngine.shared

        // 1. Comment written at creation time survives listing, including separator-looking lines that
        //    previously broke `7zz l -slt` parsing ("--" reset the archive properties).
        let tricky = "第一行注释 line1\n--\n----------\nKey = value\n}\nlast line"
        let commented = workDir.appendingPathComponent("commented.zip")
        _ = try await engine.createArchive(
            sources: sources,
            options: CompressionOptions(outputURL: commented, format: .zip, level: .fast, comment: tricky)
        )
        let (commentMeta, commentEntries) = try await engine.listArchive(at: commented)
        try assert(commentMeta.archiveType.lowercased() == "zip", "Commented ZIP should still list as zip")
        try assert(commentEntries.count == sources.count, "Commented ZIP should list \(sources.count) entries, got \(commentEntries.count)")
        try assert(commentMeta.comment == tricky, "Comment round-trip mismatch: \(String(describing: commentMeta.comment))")
        try assert(commentMeta.supportsCommentEditing, "Plain ZIP should support comment editing")
        try assert(try Data(contentsOf: commented).suffix(9) == Data("last line".utf8),
                   "Comment bytes (CRLF, UTF-8) should end the ZIP file")
        print("  ZIP comment written on create + multi-line block parsing (-- / ---------- / Key = ) ✓")

        // 2. Edit and remove in place.
        try ArchiveCommentService.writeZipComment("Edited 注释\nSecond", to: commented)
        let (editedMeta, editedEntries) = try await engine.listArchive(at: commented)
        try assert(editedMeta.comment == "Edited 注释\nSecond", "Edited comment mismatch: \(String(describing: editedMeta.comment))")
        try assert(editedEntries.count == sources.count, "Editing the comment must not touch entries")
        let testReport = try await engine.testIntegrity(at: commented)
        try assert(testReport.passed, "ZIP must pass integrity test after comment edit")
        try ArchiveCommentService.writeZipComment("", to: commented)
        let (clearedMeta, _) = try await engine.listArchive(at: commented)
        try assert(clearedMeta.comment == nil, "Cleared comment should be nil")
        print("  In-place comment edit / remove keeps archive valid (7-Zip test passed) ✓")

        // 3. Legacy GBK comment (no encoding flag) is auto-detected.
        var gbkZip = try Data(contentsOf: commented)
        let gbkText = "这是一个中文注释"
        let gbkBytes = gbkText.data(using: CodePageOption.gbk.stringEncoding!)!
        try assert(gbkZip[gbkZip.count - 2] == 0 && gbkZip[gbkZip.count - 1] == 0, "Expected empty comment length")
        gbkZip[gbkZip.count - 2] = UInt8(gbkBytes.count & 0xFF)
        gbkZip[gbkZip.count - 1] = UInt8(gbkBytes.count >> 8)
        gbkZip.append(gbkBytes)
        let gbkURL = workDir.appendingPathComponent("gbk-comment.zip")
        try gbkZip.write(to: gbkURL)
        let (gbkMeta, gbkEntries) = try await engine.listArchive(at: gbkURL)
        try assert(gbkMeta.comment == gbkText, "GBK comment should auto-decode, got \(String(describing: gbkMeta.comment))")
        try assert(gbkEntries.count == sources.count, "GBK-commented ZIP entries mismatch")
        print("  Legacy GBK ZIP comment auto-detected ✓")

        // 4. Refuse in-place edits when the EOCD is not at end-of-file (trailing data / polyglot tail).
        let trailing = workDir.appendingPathComponent("trailing.zip")
        try (try Data(contentsOf: commented) + Data(repeating: 0x41, count: 32)).write(to: trailing)
        let trailingBefore = try Data(contentsOf: trailing)
        do {
            try ArchiveCommentService.writeZipComment("x", to: trailing)
            try assert(false, "Writing a comment with trailing data must be refused")
        } catch ArchiveEngineError.unsupportedOperation {
            try assert(try Data(contentsOf: trailing) == trailingBefore, "Refused edit must leave the file untouched")
        }
        do {
            _ = try ArchiveCommentService.encodeZipComment(String(repeating: "a", count: ArchiveCommentService.maxZipCommentBytes + 1))
            try assert(false, "Over-long comment must be refused")
        } catch ArchiveEngineError.unsupportedOperation {}
        print("  Unsafe comment edits (trailing data / >64 KB) refused without modifying the file ✓")

        // 5. Self-extracting 7z: official 7z.sfx module + .7z payload, published as .exe.
        guard let sfxModule = engine.sfxModuleURL else { throw fail("Bundled 7z.sfx module not found") }
        let sfxRequested = workDir.appendingPathComponent("installer-payload.7z")
        let sfxURL = try await engine.createArchive(
            sources: sources,
            options: CompressionOptions(outputURL: sfxRequested, format: .sevenZip, level: .normal,
                                        password: "sfx-pw", encryptFileNames: true, selfExtracting: true)
        )
        try assert(sfxURL.lastPathComponent == "installer-payload.exe", "SFX output should be .exe, got \(sfxURL.lastPathComponent)")
        let moduleData = try Data(contentsOf: sfxModule)
        let sfxData = try Data(contentsOf: sfxURL)
        try assert(sfxData.prefix(2) == Data("MZ".utf8), "SFX must start with a PE header")
        try assert(sfxData.prefix(moduleData.count) == moduleData, "SFX must start with the unmodified 7z.sfx module")
        try assert(sfxData[moduleData.count..<(moduleData.count + 6)] == Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]),
                   "7z signature must immediately follow the SFX module")
        let (sfxMeta, sfxEntries) = try await engine.listArchive(at: sfxURL, password: "sfx-pw")
        try assert(sfxMeta.archiveType.lowercased() == "7z", "SFX payload should list as 7z, got \(sfxMeta.archiveType)")
        try assert(sfxEntries.count == sources.count, "SFX should list \(sources.count) entries")
        let sfxOut = workDir.appendingPathComponent("sfx-out", isDirectory: true)
        try await engine.extractEntries(from: sfxURL, entries: nil, destination: sfxOut, password: "sfx-pw")
        for source in sources {
            let extracted = sfxOut.appendingPathComponent(source.lastPathComponent)
            try assert(try Data(contentsOf: extracted) == Data(contentsOf: source), "SFX round-trip mismatch for \(source.lastPathComponent)")
        }
        print("  Self-extracting 7z (.exe = 7z.sfx + AES-256 -mhe payload) builds, lists and extracts ✓")

        // 6. Invalid option combinations fail fast without leaving output behind.
        for (options, label) in [
            (CompressionOptions(outputURL: workDir.appendingPathComponent("bad-sfx.7z"), format: .sevenZip,
                                splitVolumeSizeMB: 1, selfExtracting: true), "SFX + split"),
            (CompressionOptions(outputURL: workDir.appendingPathComponent("bad-comment.zip"), format: .zip,
                                splitVolumeSizeMB: 1, comment: "note"), "comment + split")
        ] {
            do {
                _ = try await engine.createArchive(sources: sources, options: options)
                try assert(false, "\(label) must be rejected")
            } catch ArchiveEngineError.unsupportedOperation {}
        }
        try assert(!fm.fileExists(atPath: workDir.appendingPathComponent("bad-sfx.exe").path), "Rejected SFX must not publish output")
        print("  Unsupported combinations (SFX + split, comment + split) rejected ✓")

        // 7. Passwords travel over stdin, never argv (visible to `ps` / other local processes).
        let secret = "中文密码Ab1😀 ü"
        for transport in [PasswordTransport.forRead(secret), PasswordTransport.forWrite(secret)] {
            try assert(!transport.flags.joined().contains(secret), "Password must not be placed on the command line")
            try assert(transport.stdin?.hasPrefix(secret + "\n") == true, "Password must be sent over stdin")
        }
        try assert(PasswordTransport.forRead(nil).flags == ["-p"], "No password must keep the fail-fast empty -p")
        try assert(PasswordTransport.forWrite(nil).flags.isEmpty, "No password must not encrypt on write")
        try assert(PasswordTransport.forRead("a\nb").stdin == nil, "Multi-line passwords fall back to argv")
        // Oversized single-line passwords are bounded and must never crash the app with SIGPIPE when 7-Zip
        // stops reading stdin early.
        let hugePassword = String(repeating: "密", count: 65_536)
        let boundedTransport = PasswordTransport.forRead(hugePassword)
        try assert((boundedTransport.stdin?.utf8.count ?? 0) <= (PasswordTransport.maxPasswordBytes + 1) * 4,
                   "Oversized passwords must be bounded")
        try assert(!boundedTransport.flags.joined().contains("密"), "Oversized passwords must stay off argv")
        let stdinArchive = workDir.appendingPathComponent("stdin-password.7z")
        _ = try await engine.createArchive(
            sources: sources,
            options: CompressionOptions(outputURL: stdinArchive, format: .sevenZip, password: secret, encryptFileNames: true)
        )
        do {
            _ = try await engine.listArchive(at: stdinArchive, password: "wrong")
            try assert(false, "Wrong stdin password must fail")
        } catch ArchiveEngineError.wrongPassword, ArchiveEngineError.passwordRequired {}
        do {
            _ = try await engine.listArchive(at: stdinArchive, password: hugePassword)
            try assert(false, "A 64K-character wrong password must fail")
        } catch ArchiveEngineError.wrongPassword, ArchiveEngineError.passwordRequired {
        } catch let error as ArchiveEngineError {
            _ = error   // Any engine error is acceptable; the process must simply survive the broken pipe.
        }
        let (_, stdinEntries) = try await engine.listArchive(at: stdinArchive, password: secret)
        try assert(stdinEntries.count == sources.count, "CJK/emoji stdin password must unlock the archive")
        try await engine.addFiles(to: stdinArchive, files: [sources[0]], targetSubdirectory: "copy", password: secret)
        try await engine.renameEntry(in: stdinArchive, oldPath: "copy", newPath: "renamed", password: secret)
        try await engine.deleteEntries(from: stdinArchive, entryPaths: ["renamed"], password: secret)
        let stdinReport = try await engine.testIntegrity(at: stdinArchive, password: secret)
        try assert(stdinReport.passed, "Archive must stay valid after stdin-password add/rename/delete")
        let single = workDir.appendingPathComponent("single-entry.bin")
        _ = try await engine.extractSingleFileToTemp(from: stdinArchive, entryPath: sources[0].lastPathComponent,
                                                     destinationFile: single, password: secret)
        try assert(try Data(contentsOf: single) == Data(contentsOf: sources[0]), "-so extraction must not include prompt text")
        print("  Passwords sent over stdin (never argv): CJK/emoji, wrong-password detection, add/rename/delete, -so ✓")

        // 8. Quarantine (download provenance) propagates to everything extracted from a quarantined archive.
        let quarantined = workDir.appendingPathComponent("downloaded.zip")
        _ = try await engine.createArchive(
            sources: [sources[0].deletingLastPathComponent()],
            options: CompressionOptions(outputURL: quarantined, format: .zip, level: .fast)
        )
        let flag = "0083;675e1c00;Safari;"
        try quarantined.withUnsafeFileSystemRepresentation { path in
            guard let path, setxattr(path, DownloadProvenance.quarantineAttribute, flag, flag.utf8.count, 0, 0) == 0 else {
                throw fail("Unable to set quarantine on test archive")
            }
        }
        let quarantineOut = workDir.appendingPathComponent("quarantine-out", isDirectory: true)
        try fm.createDirectory(at: quarantineOut, withIntermediateDirectories: true)
        let extractedRoot = try await SmartExtractService.shared.extract(
            archiveURL: quarantined, mode: .toCustom(quarantineOut), conflictPolicy: .keepBoth
        )
        var checked = 0
        for item in allItems(under: extractedRoot) {
            let value = DownloadProvenance.quarantineValue(of: item).flatMap { String(data: $0, encoding: .utf8) }
            try assert(value == flag, "Quarantine must propagate to \(item.lastPathComponent), got \(String(describing: value))")
            checked += 1
        }
        try assert(checked >= sources.count, "Expected extracted files to verify quarantine, checked \(checked)")
        let quarantinedPreview = workDir.appendingPathComponent("quarantine-preview.bin")
        _ = try await engine.extractSingleFileToTemp(from: quarantined, entryPath: "src/hello.txt",
                                                     destinationFile: quarantinedPreview, maxBytes: 1 << 20)
        try assert(DownloadProvenance.quarantineValue(of: quarantinedPreview) != nil, "Preview extraction must keep quarantine")
        let cleanParent = workDir.appendingPathComponent("clean-out", isDirectory: true)
        try fm.createDirectory(at: cleanParent, withIntermediateDirectories: true)
        _ = try await SmartExtractService.shared.extract(archiveURL: commented, mode: .toCustom(cleanParent), conflictPolicy: .keepBoth)
        for item in allItems(under: cleanParent) {
            try assert(DownloadProvenance.quarantineValue(of: item) == nil, "Archives without quarantine must not mark \(item.lastPathComponent)")
        }
        print("  com.apple.quarantine propagated to \(checked) extracted items + previews (Gatekeeper stays effective) ✓")
    }

    /// 7-Zip lists a solid block's whole packed size on its first file; that must not become a per-file ratio.
    static func runPackedSizeTests(workDir: URL, sevenZipURL: URL) async throws {
        let fm = FileManager.default
        let root = workDir.appendingPathComponent("packed-sizes", isDirectory: true)
        let source = root.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(String(repeating: "alpha ", count: 40).utf8).write(to: source.appendingPathComponent("a.txt"))
        try Data(String(repeating: "bravo ", count: 400).utf8).write(to: source.appendingPathComponent("b.txt"))
        try Data(String(repeating: "solo ", count: 100).utf8).write(to: source.appendingPathComponent("solo.log"))
        try Data("x".utf8).write(to: source.appendingPathComponent("tiny.bin"))
        try Data().write(to: source.appendingPathComponent("empty.dat"))

        func list(_ name: String, _ arguments: [String], files: [String] = ["a.txt", "b.txt", "solo.log", "tiny.bin", "empty.dat"],
                  password: String? = nil) async throws -> [String: ArchiveEntry] {
            let archive = root.appendingPathComponent(name)
            let process = Process()
            process.executableURL = sevenZipURL
            process.currentDirectoryURL = source
            process.arguments = ["a"] + arguments + [archive.path] + files
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            try assert(process.terminationStatus == 0, "7zz could not create \(name)")
            let entries = try await SevenZipEngine.shared.listArchive(at: archive, password: password).entries
            return Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        }

        let solid = try await list("solid.7z", ["-ms=on"])
        for name in ["a.txt", "b.txt", "solo.log", "tiny.bin"] {
            try assert(solid[name]?.packedSize == nil && solid[name]?.compressionRatio == nil,
                       "\(name) shares a solid block and must have no packed size, got \(String(describing: solid[name]?.packedSize))")
        }
        try assert(solid["empty.dat"]?.packedSize == 0, "An empty file outside any block keeps its real 0")

        // One block per extension: a.txt + b.txt share one, solo.log and tiny.bin are alone in theirs.
        let mixed = try await list("by-extension.7z", ["-ms=e"])
        try assert(mixed["a.txt"]?.packedSize == nil && mixed["b.txt"]?.packedSize == nil, "Shared .txt block must be unknown")
        for name in ["solo.log", "tiny.bin"] {
            try assert((mixed[name]?.packedSize ?? 0) > 0 && mixed[name]?.compressionRatio != nil,
                       "\(name) is alone in its block and keeps its packed size")
        }

        let separate = try await list("non-solid.7z", ["-ms=off"])
        try assert(["a.txt", "b.txt", "solo.log", "tiny.bin"].allSatisfy { separate[$0]?.compressionRatio != nil },
                   "Non-solid 7z keeps every ratio")

        let zip = try await list("plain.zip", ["-tzip"])
        try assert(zip["empty.dat"]?.packedSize == 0 && zip["empty.dat"]?.compressionRatio == nil, "Empty ZIP entry is a real 0")
        try assert(zip["empty.dat"]?.uncompressedSize == 0 && zip["empty.dat"]?.formattedSize == formatByteCount(0),
                   "A known empty ZIP entry keeps its zero size")
        try assert(zip["b.txt"]?.compressionRatio.map { $0 < 1 } == true, "Compressed ZIP entry keeps its ratio")
        let encrypted = try await list("encrypted.zip", ["-tzip", "-ppw", "-mem=AES256"], password: "pw")
        try assert(encrypted["tiny.bin"]?.compressionRatio.map { $0 > 1 } == true, "Ratios above 100% are preserved")
        print("  Per-file packed size: unknown in shared solid blocks, preserved for solitary blocks, non-solid 7z and ZIP ✓")

        let bzip = try await list("a.txt.bz2", ["-tbzip2"], files: ["a.txt"])
        guard bzip.count == 1, let entry = bzip["a.txt"] else { throw fail("bzip2 should list one file") }
        try assert(entry.uncompressedSize == nil && entry.formattedSize == "—" && entry.compressionRatio == nil,
                   "bzip2 does not report an original size or ratio")
        let extracted = try await SevenZipEngine.shared.extractSingleFileToTemp(
            from: root.appendingPathComponent("a.txt.bz2"), entryPath: entry.path,
            destinationFile: root.appendingPathComponent("extracted.txt")
        )
        try assert(try Data(contentsOf: extracted) == Data(contentsOf: source.appendingPathComponent("a.txt")),
                   "bzip2 with an unknown size must extract its full contents")
        print("  bzip2 unknown original size, known empty ZIP size and bzip2 extraction verified ✓")
    }

    static func runSharedCorpusTests(workDir: URL, sevenZipURL: URL) async throws {
        let fm = FileManager.default
        let previewCache = PreviewCacheManager(directory: workDir.appendingPathComponent("shared-preview-cache"))
        let corpusDir = try resolveOrGenerateCorpus(workDir: workDir, sevenZipURL: sevenZipURL)
        let manifestData = try Data(contentsOf: corpusDir.appendingPathComponent("manifest.json"))
        guard let root = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              let fixtures = root["fixtures"] as? [String: Any] else {
            throw fail("Invalid corpus manifest.json structure")
        }

        for name in ["harmless-sample.zip", "zip64-explicit.zip"] {
            let url = corpusDir.appendingPathComponent(name)
            // An explicit type bypasses both the automatic listing and its cache.
            let reference = try await SevenZipEngine.shared.listArchive(at: url, explicitType: .zip)
            let native = try FastZipExtractor.shared.tryList(reference.metadata, handle: ArchiveTaskHandle())
            try assert(native == reference.entries, "Native listing differs from 7-Zip for \(name)")
            let automatic = try await SevenZipEngine.shared.listArchive(at: url)
            try assert(automatic.metadata == reference.metadata && automatic.entries == reference.entries,
                       "Automatic metadata differs from 7-Zip for \(name)")
        }

        // Edge-case timestamps (zero/overflow/duplicate NTFS 0x000a, bit-31 UT 0x5455, invalid DOS time)
        // must fall back to 7-Zip rather than diverging from 7-Zip's listing.
        func writeRawZip(at url: URL, dosDate: UInt16, dosTime: UInt16, extra: [UInt8], gpFlag: UInt16 = 0, method: UInt16 = 0, payload: [UInt8]? = nil) throws {
            let nameBytes = Array("ts.txt".utf8)
            let rawBytes = Array("ok".utf8)
            let dataBytes = payload ?? rawBytes
            let crc: UInt32 = 0x3D653119 // CRC32("ok")
            var out: [UInt8] = []
            func u16(_ v: UInt16) { out += [UInt8(v & 0xFF), UInt8(v >> 8)] }
            func u32(_ v: UInt32) { out += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }
            u32(0x04034B50); u16(20); u16(gpFlag); u16(method); u16(dosTime); u16(dosDate)
            u32(crc); u32(UInt32(dataBytes.count)); u32(UInt32(rawBytes.count))
            u16(UInt16(nameBytes.count)); u16(UInt16(extra.count))
            out += nameBytes + extra + dataBytes
            let cdOffset = UInt32(out.count)
            u32(0x02014B50); u16(0x0014); u16(20); u16(gpFlag); u16(method); u16(dosTime); u16(dosDate)
            u32(crc); u32(UInt32(dataBytes.count)); u32(UInt32(rawBytes.count))
            u16(UInt16(nameBytes.count)); u16(UInt16(extra.count)); u16(0); u16(0); u16(0)
            u32(0x20); u32(0)
            out += nameBytes + extra
            let cdSize = UInt32(out.count) - cdOffset
            u32(0x06054B50); u16(0); u16(0); u16(1); u16(1); u32(cdSize); u32(cdOffset); u16(0)
            try Data(out).write(to: url)
        }
        func ntfsExtra(_ ticks: UInt64) -> [UInt8] {
            var b: [UInt8] = [0x0A, 0x00, 32, 0, 0, 0, 0, 0, 1, 0, 24, 0]
            for s in stride(from: 0, to: 64, by: 8) { b.append(UInt8((ticks >> s) & 0xFF)) }
            b += [UInt8](repeating: 0, count: 16)
            return b
        }
        let validDosDate: UInt16 = (44 << 9) | (5 << 5) | 10
        let tsCases: [(String, UInt16, UInt16, [UInt8])] = [
            ("ts-ntfs-zero.zip", validDosDate, 0, ntfsExtra(0)),
            ("ts-ntfs-max.zip", validDosDate, 0, ntfsExtra(UInt64.max)),
            ("ts-ntfs-dup.zip", validDosDate, 0, ntfsExtra(133_444_736_000_000_000) + ntfsExtra(133_794_736_000_000_000)),
            ("ts-ut-2038.zip", validDosDate, 0, [0x55, 0x54, 5, 0, 1, 0x00, 0x00, 0x00, 0x80]),
            ("ts-dos-hour25.zip", validDosDate, (25 << 11) | (61 << 5), [])
        ]
        for (fileName, dDate, dTime, extra) in tsCases {
            let url = workDir.appendingPathComponent(fileName)
            try writeRawZip(at: url, dosDate: dDate, dosTime: dTime, extra: extra)
            let reference = try await SevenZipEngine.shared.listArchive(at: url, explicitType: .zip)
            let native = try FastZipExtractor.shared.tryList(reference.metadata, handle: ArchiveTaskHandle())
            try assert(native == nil, "Expected native tryList fallback to 7-Zip for \(fileName)")
            let automatic = try await SevenZipEngine.shared.listArchive(at: url)
            try assert(automatic.entries == reference.entries, "Automatic listing differs from 7-Zip for \(fileName)")
        }
        // Deflate tuning flags (Maximum / Fast / Fastest) must stay native and match 7-Zip's Method string.
        let deflatedOk: [UInt8] = [0xCB, 0xCF, 0x06, 0x00] // raw deflate("ok")
        for (flag, expectedMethod) in [(UInt16(2), "Deflate:Maximum"), (UInt16(4), "Deflate:Fast"), (UInt16(6), "Deflate:Fastest")] {
            let url = workDir.appendingPathComponent("deflate-flag-\(flag).zip")
            try writeRawZip(at: url, dosDate: validDosDate, dosTime: 0, extra: [], gpFlag: flag, method: 8, payload: deflatedOk)
            let reference = try await SevenZipEngine.shared.listArchive(at: url, explicitType: .zip)
            let native = try FastZipExtractor.shared.tryList(reference.metadata, handle: ArchiveTaskHandle())
            try assert(native == reference.entries && native?.first?.method == expectedMethod,
                       "Deflate tuning flag \(flag) expected \(expectedMethod), got \(String(describing: native?.first?.method))")
        }
        print("  Native ZIP and ZIP64 listings match 7-Zip field by field (including timestamp edge fallbacks & Deflate levels)")

        // 5.1 Harmless sample (UTF-8/CJK, JPEG/PNG, empty folder, mac junk filtering, preview)
        if let harmless = fixtures["harmless_sample"] as? [String: Any],
           let fileName = harmless["file"] as? String,
           let expectedFiles = harmless["expectedFiles"] as? [String: [String: Any]] {
            let archiveURL = corpusDir.appendingPathComponent(fileName)
            let outDir = workDir.appendingPathComponent("corpus_harmless_out", isDirectory: true)
            let usedFast = try await FastZipExtractor.shared.tryExtractAll(
                archiveURL: archiveURL,
                destinationDirectory: outDir,
                password: nil,
                skipMacJunk: true
            )
            try assert(usedFast, "harmless-sample.zip must extract via FastZipExtractor")
            try verifyExpectedFiles(in: outDir, expectedFiles: expectedFiles)

            if let emptyDirs = harmless["emptyDirs"] as? [String] {
                for dir in emptyDirs {
                    var isDir: ObjCBool = false
                    let exists = fm.fileExists(atPath: outDir.appendingPathComponent(dir).path, isDirectory: &isDir)
                    try assert(exists && isDir.boolValue, "Expected empty dir missing: \(dir)")
                }
            }
            if let junk = harmless["macJunkEntries"] as? [String] {
                for j in junk {
                    try assert(!fm.fileExists(atPath: outDir.appendingPathComponent(j).path), "mac junk should be skipped: \(j)")
                }
            }
            if let previewPath = harmless["previewEntry"] as? String,
               let expectedPreview = expectedFiles[previewPath],
               let expectedSha = expectedPreview["sha256"] as? String {
                let (meta, entries) = try await SevenZipEngine.shared.listArchive(at: archiveURL)
                guard let entry = entries.first(where: { $0.normalizedPath == previewPath }) else {
                    throw fail("Preview entry \(previewPath) not found in \(fileName)")
                }
                let cached = try await previewCache.cachedFileURL(
                    for: archiveURL,
                    entry: entry,
                    password: nil,
                    codePage: .auto,
                    explicitType: meta.polyglotDetection?.archiveType
                )
                let previewData = try Data(contentsOf: cached)
                try assert(sha256Hex(previewData) == expectedSha, "Preview SHA-256 mismatch for \(previewPath)")
            }
            print("  Shared harmless-sample.zip verified (fast path + junk filter + preview ✓)")
        } else {
            throw fail("manifest.json missing harmless_sample")
        }

        // 5.2 Explicit ZIP64 fixture
        if let zip64 = fixtures["zip64_explicit"] as? [String: Any],
           let fileName = zip64["file"] as? String,
           let expectedFiles = zip64["expectedFiles"] as? [String: [String: Any]] {
            let archiveURL = corpusDir.appendingPathComponent(fileName)
            let det = PolyglotDetector.detect(url: archiveURL)
            try assert(det?.archiveType == .zip, "zip64-explicit.zip must detect ZIP")
            try assert(det?.isZip64 == true, "zip64-explicit.zip must be detected as ZIP64")
            try assert(det?.isDisguised == false && det?.payloadOffset == 0, "zip64-explicit.zip must have offset 0")

            let outDir = workDir.appendingPathComponent("corpus_zip64_out", isDirectory: true)
            let usedFast = try await FastZipExtractor.shared.tryExtractAll(
                archiveURL: archiveURL,
                destinationDirectory: outDir,
                password: nil
            )
            try assert(usedFast, "zip64-explicit.zip must extract via FastZipExtractor")
            try verifyExpectedFiles(in: outDir, expectedFiles: expectedFiles)

            let integrity = try await SevenZipEngine.shared.testIntegrity(at: archiveURL)
            try assert(integrity.passed, "zip64-explicit.zip must pass 7zz integrity test")
            print("  Shared zip64-explicit.zip verified (ZIP64 detect + fast extract + integrity ✓)")
        } else {
            throw fail("manifest.json missing zip64_explicit")
        }

        // 5.3 Disguised MP4 + explicit ZIP64 polyglot (portable harmless sample)
        if let disguised = fixtures["disguised_video_zip64"] as? [String: Any],
           let fileName = disguised["file"] as? String,
           let expectedOffset = disguised["payloadOffset"] as? Int,
           let expectedTrailing = disguised["trailingGarbageBytes"] as? Int,
           let expectedFiles = disguised["expectedFiles"] as? [String: [String: Any]] {
            let archiveURL = corpusDir.appendingPathComponent(fileName)
            let det = PolyglotDetector.quickDetect(url: archiveURL)
            try assert(det?.archiveType == .zip, "disguised-video-zip64.mp4 must detect ZIP")
            try assert(det?.isDisguised == true && det?.isZip64 == true, "disguised-video-zip64.mp4 must detect disguised ZIP64")
            try assert(det?.payloadOffset == UInt64(expectedOffset), "disguised-video-zip64.mp4 offset mismatch")
            try assert(det?.trailingGarbageBytes == UInt64(expectedTrailing), "disguised-video-zip64.mp4 trailing mismatch")

            let (meta, entries) = try await SevenZipEngine.shared.listArchive(at: archiveURL)
            if let previewPath = disguised["previewEntry"] as? String,
               let expectedSha = expectedFiles[previewPath]?["sha256"] as? String,
               let entry = entries.first(where: { $0.normalizedPath == previewPath }) {
                let cached = try await previewCache.cachedFileURL(
                    for: archiveURL,
                    entry: entry,
                    password: nil,
                    codePage: .auto,
                    explicitType: meta.polyglotDetection?.archiveType
                )
                try assert(sha256Hex(try Data(contentsOf: cached)) == expectedSha, "Disguised ZIP64 preview SHA-256 mismatch")
            }

            let outDir = workDir.appendingPathComponent("corpus_disguised_out", isDirectory: true)
            let usedFast = try await FastZipExtractor.shared.tryExtractAll(
                archiveURL: archiveURL,
                destinationDirectory: outDir,
                password: nil,
                listedMetadata: meta
            )
            try assert(usedFast, "disguised-video-zip64.mp4 must extract via FastZipExtractor")
            try verifyExpectedFiles(in: outDir, expectedFiles: expectedFiles)

            let repairedURL = workDir.appendingPathComponent("corpus_disguised_repaired.zip")
            let repair = try await ArchiveRepairService.shared.stripDisguiseAndRepair(
                sourceURL: archiveURL,
                destinationURL: repairedURL
            )
            try assert(repair.succeeded, "Disguised ZIP64 Mode 1 repair must succeed")
            try assert(repair.strippedPrefixBytes == UInt64(expectedOffset), "Disguised ZIP64 stripped prefix mismatch")
            let cleanDet = PolyglotDetector.detect(url: repairedURL)
            try assert(cleanDet?.payloadOffset == 0 && cleanDet?.isDisguised == false && cleanDet?.isZip64 == true,
                       "Repaired corpus ZIP64 must be clean ZIP64 at offset 0")
            let repIntegrity = try await SevenZipEngine.shared.testIntegrity(at: repairedURL)
            try assert(repIntegrity.passed, "Repaired corpus ZIP64 must pass integrity")
            print("  Shared disguised-video-zip64.mp4 verified (detect + preview + fast extract + Mode 1 repair ✓)")
        } else {
            throw fail("manifest.json missing disguised_video_zip64")
        }

        // 5.4 Optional conflict fixture (KeepBoth, Skip, Overwrite)
        if let conflict = fixtures["conflict_sample"] as? [String: Any],
           let fileName = conflict["file"] as? String,
           let rootFolder = conflict["singleRootFolder"] as? String {
            let archiveURL = corpusDir.appendingPathComponent(fileName)

            // KeepBoth
            let kbParent = workDir.appendingPathComponent("corpus_conflict_keepboth", isDirectory: true)
            let kbExisting = kbParent.appendingPathComponent(rootFolder, isDirectory: true)
            try fm.createDirectory(at: kbExisting, withIntermediateDirectories: true)
            try "existing-keepboth".write(to: kbExisting.appendingPathComponent("item.txt"), atomically: true, encoding: .utf8)
            let kbOut = try await SmartExtractService.shared.extract(
                archiveURL: archiveURL, mode: .smart, destinationOverrideParent: kbParent, conflictPolicy: .keepBoth
            )
            try assert(kbOut.lastPathComponent == "\(rootFolder) (2)", "KeepBoth should create '\(rootFolder) (2)', got \(kbOut.lastPathComponent)")
            try assert(try String(contentsOf: kbExisting.appendingPathComponent("item.txt"), encoding: .utf8) == "existing-keepboth", "KeepBoth must preserve existing")
            try assert(try String(contentsOf: kbOut.appendingPathComponent("item.txt"), encoding: .utf8) == "archive-conflict-payload-v1\n", "KeepBoth new copy payload mismatch")

            // Skip
            let skipParent = workDir.appendingPathComponent("corpus_conflict_skip", isDirectory: true)
            let skipExisting = skipParent.appendingPathComponent(rootFolder, isDirectory: true)
            try fm.createDirectory(at: skipExisting, withIntermediateDirectories: true)
            try "existing-skip".write(to: skipExisting.appendingPathComponent("item.txt"), atomically: true, encoding: .utf8)
            _ = try await SmartExtractService.shared.extract(
                archiveURL: archiveURL, mode: .smart, destinationOverrideParent: skipParent, conflictPolicy: .skip
            )
            try assert(try String(contentsOf: skipExisting.appendingPathComponent("item.txt"), encoding: .utf8) == "existing-skip", "Skip must leave existing file untouched")

            // Overwrite
            let owParent = workDir.appendingPathComponent("corpus_conflict_overwrite", isDirectory: true)
            let owExisting = owParent.appendingPathComponent(rootFolder, isDirectory: true)
            try fm.createDirectory(at: owExisting, withIntermediateDirectories: true)
            try "existing-overwrite".write(to: owExisting.appendingPathComponent("item.txt"), atomically: true, encoding: .utf8)
            _ = try await SmartExtractService.shared.extract(
                archiveURL: archiveURL, mode: .smart, destinationOverrideParent: owParent, conflictPolicy: .overwrite
            )
            try assert(try String(contentsOf: owExisting.appendingPathComponent("item.txt"), encoding: .utf8) == "archive-conflict-payload-v1\n", "Overwrite must replace existing folder payload")
            print("  Shared conflict-sample.zip verified (KeepBoth / Skip / Overwrite ✓)")
        }

        // 5.5 Optional cancellation fixture
        if let cancel = fixtures["cancel_sample"] as? [String: Any],
           let fileName = cancel["file"] as? String {
            let archiveURL = corpusDir.appendingPathComponent(fileName)
            let cancelOut = workDir.appendingPathComponent("corpus_cancel_out", isDirectory: true)
            let handle = ArchiveTaskHandle()
            do {
                _ = try await FastZipExtractor.shared.tryExtractAll(
                    archiveURL: archiveURL,
                    destinationDirectory: cancelOut,
                    password: nil,
                    taskHandle: handle,
                    onProgress: { _ in handle.cancel() }
                )
                try assert(false, "Cancelled extraction must throw ArchiveEngineError.cancelled")
            } catch ArchiveEngineError.cancelled {
                let remaining = (try? fm.contentsOfDirectory(atPath: cancelOut.path)) ?? []
                try assert(remaining.isEmpty, "Cancelled extraction must leave no partial files, found: \(remaining)")
                print("  Shared cancel-sample.zip verified (cancelled cleanly with zero residue ✓)")
            }
        }

        // 5.6 Optional password fixtures
        if let pwFixtures = fixtures["password_fixtures"] as? [String: [String: Any]] {
            var verifiedNames: [String] = []
            for key in pwFixtures.keys.sorted() {
                guard let spec = pwFixtures[key],
                      let fileName = spec["file"] as? String,
                      let password = spec["password"] as? String,
                      let archiveType = spec["archiveType"] as? String,
                      let expectedFiles = spec["expectedFiles"] as? [String: [String: Any]] else {
                    continue
                }
                let archiveURL = corpusDir.appendingPathComponent(fileName)
                let outDir = workDir.appendingPathComponent("corpus_pw_\(key)", isDirectory: true)

                if archiveType == "zip" {
                    let missingRes = try await FastZipExtractor.shared.tryVerifyPassword(archiveURL: archiveURL, password: nil)
                    if case .passwordRequired = missingRes {} else {
                        try assert(false, "\(fileName) missing password expected .passwordRequired, got \(missingRes)")
                    }
                    let wrongRes = try await FastZipExtractor.shared.tryVerifyPassword(archiveURL: archiveURL, password: "definitely-wrong-password")
                    if case .wrongPassword = wrongRes {} else {
                        try assert(false, "\(fileName) wrong password expected .wrongPassword, got \(wrongRes)")
                    }
                    let okRes = try await FastZipExtractor.shared.tryVerifyPassword(archiveURL: archiveURL, password: password)
                    if case .verified = okRes {} else {
                        try assert(false, "\(fileName) valid password expected .verified, got \(okRes)")
                    }

                    let usedFast = try await FastZipExtractor.shared.tryExtractAll(
                        archiveURL: archiveURL,
                        destinationDirectory: outDir,
                        password: password
                    )
                    try assert(usedFast, "\(fileName) must extract via FastZipExtractor")
                    try verifyExpectedFiles(in: outDir, expectedFiles: expectedFiles)
                } else {
                    do {
                        _ = try await SevenZipEngine.shared.listArchive(at: archiveURL, password: nil)
                        try assert(false, "\(fileName) without password must fail")
                    } catch ArchiveEngineError.passwordRequired, ArchiveEngineError.wrongPassword {}

                    _ = try await SmartExtractService.shared.extract(
                        archiveURL: archiveURL,
                        mode: .here,
                        destinationOverrideParent: outDir,
                        password: password
                    )
                    try verifyExpectedFiles(in: outDir, expectedFiles: expectedFiles)
                }
                verifiedNames.append(fileName)
            }
            print("  Shared password fixtures verified (\(verifiedNames.joined(separator: ", ")) ✓)")
        }
    }

    static func verifyRealWorldScenarioRegressions(workDir: URL) async throws {
        let fm = FileManager.default
        let engine = SevenZipEngine.shared
        let regDir = workDir.appendingPathComponent("rw-regressions", isDirectory: true)
        try fm.createDirectory(at: regDir, withIntermediateDirectories: true)

        func makeRawLegacyZip(at url: URL, entries: [(rawName: Data, payload: Data)]) throws {
            var locals = Data()
            var central = Data()
            var offset: UInt32 = 0
            func appendLE<T: FixedWidthInteger>(_ v: T, to d: inout Data) {
                var le = v.littleEndian
                withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
            }
            func computeCRC32(_ data: Data) -> UInt32 {
                var crc: UInt32 = 0xFFFF_FFFF
                for byte in data {
                    crc ^= UInt32(byte)
                    for _ in 0..<8 {
                        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
                    }
                }
                return ~crc
            }
            for item in entries {
                let crc = computeCRC32(item.payload)
                let len = UInt32(item.payload.count)
                let nlen = UInt16(item.rawName.count)
                let startOffset = offset
                appendLE(UInt32(0x04034B50), to: &locals)
                appendLE(UInt16(20), to: &locals)
                appendLE(UInt16(0), to: &locals) // flag = 0 (no UTF-8 bit)
                appendLE(UInt16(0), to: &locals) // stored
                appendLE(UInt16(0), to: &locals)
                appendLE(UInt16(0x586F), to: &locals)
                appendLE(crc, to: &locals)
                appendLE(len, to: &locals)
                appendLE(len, to: &locals)
                appendLE(nlen, to: &locals)
                appendLE(UInt16(0), to: &locals)
                locals.append(item.rawName)
                locals.append(item.payload)
                offset = UInt32(locals.count)

                appendLE(UInt32(0x02014B50), to: &central)
                appendLE(UInt16(20), to: &central)
                appendLE(UInt16(20), to: &central)
                appendLE(UInt16(0), to: &central) // flag = 0
                appendLE(UInt16(0), to: &central)
                appendLE(UInt16(0), to: &central)
                appendLE(UInt16(0x586F), to: &central)
                appendLE(crc, to: &central)
                appendLE(len, to: &central)
                appendLE(len, to: &central)
                appendLE(nlen, to: &central)
                appendLE(UInt16(0), to: &central)
                appendLE(UInt16(0), to: &central)
                appendLE(UInt16(0), to: &central)
                appendLE(UInt16(0), to: &central)
                appendLE(UInt32(0x20), to: &central)
                appendLE(startOffset, to: &central)
                central.append(item.rawName)
            }
            var eocd = Data()
            appendLE(UInt32(0x06054B50), to: &eocd)
            appendLE(UInt16(0), to: &eocd)
            appendLE(UInt16(0), to: &eocd)
            appendLE(UInt16(entries.count), to: &eocd)
            appendLE(UInt16(entries.count), to: &eocd)
            appendLE(UInt32(central.count), to: &eocd)
            appendLE(UInt32(locals.count), to: &eocd)
            appendLE(UInt16(0), to: &eocd)
            try (locals + central + eocd).write(to: url)
        }

        // 1. Legacy GBK & Shift-JIS ZIP auto-detection + FastZipExtractor
        let gbkEnc = CodePageOption.gbk.stringEncoding!
        let sjisEnc = CodePageOption.shiftJIS.stringEncoding!
        let gbkZip = regDir.appendingPathComponent("legacy_gbk.zip")
        try makeRawLegacyZip(at: gbkZip, entries: [
            ("报告/2024年度总结.txt".data(using: gbkEnc)!, Data("gbk-body".utf8)),
            ("说明文档.txt".data(using: gbkEnc)!, Data("readme".utf8))
        ])
        let (_, gbkEntries) = try await engine.listArchive(at: gbkZip, codePage: .auto)
        try assert(gbkEntries.map(\.normalizedPath).contains("报告/2024年度总结.txt"), "GBK ZIP must auto-decode in listing")
        let gbkOut = regDir.appendingPathComponent("gbk_out", isDirectory: true)
        let usedFastGbk = try await FastZipExtractor.shared.tryExtractAll(archiveURL: gbkZip, destinationDirectory: gbkOut, password: nil, codePage: .auto)
        try assert(usedFastGbk, "GBK ZIP should extract via FastZipExtractor")
        try assert(fm.fileExists(atPath: gbkOut.appendingPathComponent("报告/2024年度总结.txt").path), "GBK decoded file missing on disk")

        let sjisZip = regDir.appendingPathComponent("legacy_sjis.zip")
        try makeRawLegacyZip(at: sjisZip, entries: [
            ("資料/テスト結果.txt".data(using: sjisEnc)!, Data("sjis-body".utf8))
        ])
        let (_, sjisEntries) = try await engine.listArchive(at: sjisZip, codePage: .auto)
        try assert(sjisEntries.map(\.normalizedPath).contains("資料/テスト結果.txt"), "Shift-JIS ZIP must auto-decode in listing")

        // 1b. PolyglotDetector skips forged PK\x05\x06 EOCD markers inside trailing garbage
        let forgedTailFile = regDir.appendingPathComponent("forged_tail.mp4")
        let mp4Prefix = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D,
                              0x00, 0x00, 0x02, 0x00, 0x69, 0x73, 0x6F, 0x6D, 0x6D, 0x70, 0x34, 0x31])
        let realZipData = try Data(contentsOf: gbkZip)
        var fakeTrailing = Data(repeating: 0x20, count: 64)
        fakeTrailing.append(contentsOf: [
            0x50, 0x4B, 0x05, 0x06, // forged EOCD signature
            0x00, 0x00, 0x00, 0x00, // disk numbers
            0x01, 0x00, 0x01, 0x00, // entry counts
            0x30, 0x00, 0x00, 0x00, // bogus CD size (48) pointing into 0x20 padding (not PK\x01\x02)
            0x00, 0x00, 0x00, 0x00, // CD offset
            0x00, 0x00              // comment length
        ])
        try (mp4Prefix + realZipData + fakeTrailing).write(to: forgedTailFile)
        let forgedDet = PolyglotDetector.detect(url: forgedTailFile)
        try assert(forgedDet != nil && forgedDet?.archiveType == .zip && forgedDet?.payloadOffset == UInt64(mp4Prefix.count),
                   "PolyglotDetector must ignore forged PK\\x05\\x06 in trailing bytes and locate the real ZIP")

        // 2. Single-stream tar listing + recursive extraction
        let srcFolder = regDir.appendingPathComponent("proj", isDirectory: true)
        try fm.createDirectory(at: srcFolder, withIntermediateDirectories: true)
        try Data("hello-tar".utf8).write(to: srcFolder.appendingPathComponent("README.txt"))
        for fmt in [OutputArchiveFormat.tarGz, OutputArchiveFormat.tarBz2, OutputArchiveFormat.tarXz] {
            let tarArchive = regDir.appendingPathComponent("pkg.\(fmt.fileExtension)")
            _ = try await engine.createArchive(sources: [srcFolder], options: CompressionOptions(outputURL: tarArchive, format: fmt))
            let (metadata, listed) = try await engine.listArchive(at: tarArchive)
            try assert(listed.count == 1 && listed[0].normalizedPath.hasSuffix(".tar"), "\(fmt.fileExtension) must synthesize inner .tar entry")
            if fmt == .tarGz || fmt == .tarBz2 {
                let fileSize = try tarArchive.resourceValues(forKeys: [.fileSizeKey]).fileSize
                try assert(fileSize.flatMap { UInt64(exactly: $0) } == metadata.physicalSize,
                           "\(fmt.fileExtension) archive size must match the compressed file length")
            }
            let outDir = regDir.appendingPathComponent("out_\(fmt.rawValue)", isDirectory: true)
            let rep = try await NestedWorkspaceManager.shared.recursiveExtract(
                from: tarArchive, destinationParent: outDir, passwordProvider: { _, _, _ in nil }
            )
            try assert(rep.layersTraversed.count == 2, "\(fmt.fileExtension) must penetrate inner .tar")
            try assert(fm.fileExists(atPath: outDir.appendingPathComponent("proj/README.txt").path), "\(fmt.fileExtension) inner file missing")
        }

        // 3. Split .7z.001 volume detection + preview + extract
        let splitSrc = regDir.appendingPathComponent("split_payload.bin")
        var rngBytes = Data(count: 1_300_000)
        rngBytes.withUnsafeMutableBytes { buf in
            for i in 0..<buf.count { buf[i] = UInt8((i &* 131 &+ i / 257) & 0xFF) }
        }
        try rngBytes.write(to: splitSrc)
        let splitArchive = regDir.appendingPathComponent("voltest.7z")
        let splitPrimary = try await engine.createArchive(
            sources: [splitSrc],
            options: CompressionOptions(outputURL: splitArchive, format: .sevenZip, level: .store, splitVolumeSizeMB: 1)
        )
        let (splitMeta, splitEntries) = try await engine.listArchive(at: splitPrimary)
        try assert(splitMeta.isSplitVolume && !splitMeta.isEditable, "Split .7z.001 must set isSplitVolume=true and isEditable=false")
        let splitPreview = try await PreviewCacheManager(directory: regDir.appendingPathComponent("split-cache")).cachedFileURL(
            for: splitPrimary, entry: splitEntries[0], password: nil, codePage: .auto, explicitType: nil
        )
        try assert(try Data(contentsOf: splitPreview) == rngBytes, "Split volume preview must match payload")

        // 4. Fake archive -> ArchiveEngineError.notAnArchive
        let fakeZip = regDir.appendingPathComponent("fake.zip")
        try Data("not a zip archive at all".utf8).write(to: fakeZip)
        do {
            _ = try await engine.listArchive(at: fakeZip)
            try assert(false, "fake.zip must fail")
        } catch ArchiveEngineError.notAnArchive {
            // expected
        }

        // 5. Salvage must not publish CRC-corrupted file onto disk
        let corruptZip = regDir.appendingPathComponent("corrupt_salvage.zip")
        let goodPayload = Data("intact-content-12345".utf8)
        let badPayload = Data("corrupt-me-123456789".utf8)
        try makeRawLegacyZip(at: corruptZip, entries: [
            (Data("good.txt".utf8), goodPayload),
            (Data("bad.txt".utf8), badPayload)
        ])
        var corruptData = try Data(contentsOf: corruptZip)
        if let range = corruptData.range(of: badPayload) {
            corruptData[range.lowerBound] ^= 0xFF
        }
        try corruptData.write(to: corruptZip)
        let salvageOut = regDir.appendingPathComponent("salvage_out", isDirectory: true)
        let salvageRep = try await ArchiveRepairService.shared.salvageDamagedArchive(sourceURL: corruptZip, destinationDirectory: salvageOut)
        try assert(salvageRep.salvagedFileCount == 1, "Expected 1 salvaged file, got \(salvageRep.salvagedFileCount)")
        try assert(fm.fileExists(atPath: salvageOut.appendingPathComponent("good.txt").path), "good.txt must be salvaged")
        try assert(!fm.fileExists(atPath: salvageOut.appendingPathComponent("bad.txt").path), "bad.txt must NOT be published on disk")

        // 6. ZIP creation with non-ASCII password throws friendly unsupportedOperation
        do {
            _ = try await engine.createArchive(
                sources: [srcFolder.appendingPathComponent("README.txt")],
                options: CompressionOptions(outputURL: regDir.appendingPathComponent("unicode_pw.zip"), format: .zip, password: "密码🔑")
            )
            try assert(false, "ZIP creation with non-ASCII password must throw unsupportedOperation")
        } catch ArchiveEngineError.unsupportedOperation {
            // expected
        }

        // 5b. ArchiveRepairService must preserve com.apple.quarantine on Mode 1 (strip) and Mode 2 (salvage)
        let qValue = Data("0083;65f00000;Safari;12345678-1234-1234-1234-1234567890AB".utf8)
        let qDisguised = regDir.appendingPathComponent("quarantined_disguised.jpg")
        let qInnerZip = regDir.appendingPathComponent("q_inner.zip")
        let qSample = regDir.appendingPathComponent("q_sample.txt")
        try "quarantine-check".write(to: qSample, atomically: true, encoding: .utf8)
        _ = try await engine.createArchive(
            sources: [qSample],
            options: CompressionOptions(outputURL: qInnerZip, format: .zip, level: .store)
        )
        var qBlob = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01])
        qBlob.append(try Data(contentsOf: qInnerZip))
        try qBlob.write(to: qDisguised)
        let setQRes = qValue.withUnsafeBytes { buf in
            setxattr(qDisguised.path, "com.apple.quarantine", buf.baseAddress, buf.count, 0, XATTR_NOFOLLOW)
        }
        try assert(setQRes == 0, "Failed to stamp com.apple.quarantine onto test disguised file")
        let qRepaired = regDir.appendingPathComponent("quarantined_repaired.zip")
        let qStripReport = try await ArchiveRepairService.shared.stripDisguiseAndRepair(
            sourceURL: qDisguised,
            destinationURL: qRepaired
        )
        try assert(qStripReport.succeeded, "Quarantined stripDisguiseAndRepair should succeed")
        try assert(DownloadProvenance.quarantineValue(of: qRepaired) != nil, "stripDisguiseAndRepair must preserve com.apple.quarantine")

        // Stamp quarantine onto corruptZip from step 4 and re-salvage into a fresh folder
        let setQCorrupt = qValue.withUnsafeBytes { buf in
            setxattr(corruptZip.path, "com.apple.quarantine", buf.baseAddress, buf.count, 0, XATTR_NOFOLLOW)
        }
        try assert(setQCorrupt == 0, "Failed to stamp com.apple.quarantine onto corruptZip")
        let qSalvageOut = regDir.appendingPathComponent("q_salvage_out", isDirectory: true)
        let qSalvageReport = try await ArchiveRepairService.shared.salvageDamagedArchive(
            sourceURL: corruptZip,
            destinationDirectory: qSalvageOut
        )
        try assert(qSalvageReport.salvagedFileCount == 1, "Quarantined salvage should recover 1 file")
        try assert(
            DownloadProvenance.quarantineValue(of: qSalvageOut.appendingPathComponent("good.txt")) != nil,
            "salvageDamagedArchive must preserve com.apple.quarantine on recovered files"
        )

        // 5c. Long single-line password (> 512 bytes) uses stdin transport and round-trips cleanly
        let longPw = String(repeating: "PzLongSecret9!", count: 50) // 700 ASCII bytes
        let longPw7z = regDir.appendingPathComponent("long_pw.7z")
        _ = try await engine.createArchive(
            sources: [qSample],
            options: CompressionOptions(outputURL: longPw7z, format: .sevenZip, level: .store, password: longPw, encryptFileNames: true)
        )
        let (_, longEntries) = try await engine.listArchive(at: longPw7z, password: longPw)
        try assert(longEntries.contains(where: { $0.name == "q_sample.txt" }), "Long stdin password must list header-encrypted 7z")
        let longExtractDir = regDir.appendingPathComponent("long_pw_out", isDirectory: true)
        let longPublished = try await SmartExtractService.shared.extract(
            archiveURL: longPw7z,
            mode: .smart,
            destinationOverrideParent: longExtractDir,
            password: longPw
        )
        let longExtractedFile = fm.fileExists(atPath: longPublished.appendingPathComponent("q_sample.txt").path)
            ? longPublished.appendingPathComponent("q_sample.txt")
            : longPublished
        try assert(
            try String(contentsOf: longExtractedFile, encoding: .utf8) == "quarantine-check",
            "Long stdin password extraction content mismatch"
        )

        print("  Legacy CJK ZIP, .tar.gz/.tar.bz2/.tar.xz, split .001, NotAnArchive, salvage pruning, quarantine repair & long stdin password verified ✓")
    }

    // MARK: - Optional User-Supplied Real Sample Test (no hardcoded private paths or sizes)

    static func runOptionalRealSampleTests(workDir: URL) async throws {
        let fm = FileManager.default
        let previewCache = PreviewCacheManager(directory: workDir.appendingPathComponent("sample-preview-cache"))
        guard let samplePath = ProcessInfo.processInfo.environment["PARCELZIP_TEST_DISGUISED_SAMPLE"],
              !samplePath.isEmpty else {
            print("\nℹ️ Skipping optional user-supplied disguised sample test (set PARCELZIP_TEST_DISGUISED_SAMPLE to run)")
            return
        }
        let samplePassword = ProcessInfo.processInfo.environment["PARCELZIP_TEST_DISGUISED_PASSWORD"] ?? ""
        let realSample = URL(fileURLWithPath: samplePath)
        guard fm.fileExists(atPath: realSample.path) else {
            print("\n⚠️ Skipping optional disguised sample test (not found at \(realSample.path))")
            return
        }

        let origAttrsBefore = try fm.attributesOfItem(atPath: realSample.path)
        let origSizeBefore = origAttrsBefore[.size] as? UInt64 ?? 0
        let origMtimeBefore = origAttrsBefore[.modificationDate] as? Date
        try assert(origSizeBefore > 0, "Sample file must be non-empty")

        print("\n===[6/7] Optional Disguised Sample Detection, Listing & Preview ===")
        let tQuick1 = CFAbsoluteTimeGetCurrent()
        guard let realDet = PolyglotDetector.quickDetect(url: realSample) else {
            throw fail("Sample \(realSample.lastPathComponent) was not detected as a polyglot archive")
        }
        let quickMs1 = (CFAbsoluteTimeGetCurrent() - tQuick1) * 1000
        try assert(realDet.payloadOffset > 0 && realDet.isDisguised, "Sample must be detected as disguised with payloadOffset > 0")
        print(String(format: "  Sample quickDetect: %.3f ms | type=%@ | offset=%llu | container=%@ | ZIP64=%@ ✓",
                     quickMs1, realDet.archiveType.rawValue, realDet.payloadOffset, realDet.disguiseContainer ?? "nil", realDet.isZip64 ? "YES" : "NO"))

        // Test unrenamed .mp4 symlink (never modifies original!)
        let mp4Symlink = workDir.appendingPathComponent("disguised_unrenamed.mp4")
        try fm.createSymbolicLink(at: mp4Symlink, withDestinationURL: realSample)
        let tQuick2 = CFAbsoluteTimeGetCurrent()
        let mp4Det = PolyglotDetector.quickDetect(url: mp4Symlink)
        let quickMs2 = (CFAbsoluteTimeGetCurrent() - tQuick2) * 1000
        try assert(mp4Det?.archiveType == realDet.archiveType && mp4Det?.payloadOffset == realDet.payloadOffset && mp4Det?.isDisguised == true,
                   "Unrenamed .mp4 symlink must match original detection")
        print(String(format: "  Unrenamed .mp4 symlink quickDetect: %.3f ms | badge=%@ ✓",
                     quickMs2, mp4Det?.statusBadgeText ?? ""))

        let effectivePassword: String? = samplePassword.isEmpty ? nil : samplePassword
        let (meta, realEntries) = try await SevenZipEngine.shared.listArchive(at: mp4Symlink, password: effectivePassword)
        let previewCandidates = realEntries.filter { !$0.isDirectory && $0.size > 0 && $0.size <= 16 * 1024 * 1024 }
        try assert(!realEntries.isEmpty, "Expected entries in sample archive")
        print("  Listed unrenamed .mp4 directly: \(realEntries.count) entries, type=\(meta.archiveType), offset=\(meta.payloadOffset) ✓")

        if let previewTarget = previewCandidates.first(where: { $0.isImageFile }) ?? previewCandidates.first {
            if previewTarget.isEncrypted && effectivePassword == nil {
                print("  Skipping preview extraction (entry is encrypted and PARCELZIP_TEST_DISGUISED_PASSWORD is unset)")
            } else {
                if previewTarget.isEncrypted {
                    do {
                        _ = try await previewCache.cachedFileURL(
                            for: mp4Symlink,
                            entry: previewTarget,
                            password: "wrong_password_\(UUID().uuidString)",
                            codePage: .auto,
                            explicitType: meta.polyglotDetection?.archiveType
                        )
                        try assert(false, "Wrong password must fail")
                    } catch ArchiveEngineError.wrongPassword, ArchiveEngineError.passwordRequired {
                        print("  Wrong password rejection verified ✓")
                    }
                }

                let tPrev = CFAbsoluteTimeGetCurrent()
                let cachedFile = try await previewCache.cachedFileURL(
                    for: mp4Symlink,
                    entry: previewTarget,
                    password: effectivePassword,
                    codePage: .auto,
                    explicitType: meta.polyglotDetection?.archiveType
                )
                let prevMs = (CFAbsoluteTimeGetCurrent() - tPrev) * 1000
                let cachedData = try Data(contentsOf: cachedFile)
                try assert(UInt64(cachedData.count) == previewTarget.size,
                           "Extracted preview size mismatch: \(cachedData.count) vs \(previewTarget.size)")
                print(String(format: "  Single-file preview extract of %@ (%d bytes): %.1f ms ✓",
                             previewTarget.name, cachedData.count, prevMs))
            }
        }

        print("\n===[7/7] Strip Disguise Header on Optional Sample & Verify Original Untouched ===")
        if realDet.archiveType == .zip {
            let repairedOut = workDir.appendingPathComponent("stripped_clean.zip")
            let tRepair = CFAbsoluteTimeGetCurrent()
            let realRepair = try await ArchiveRepairService.shared.stripDisguiseAndRepair(
                sourceURL: mp4Symlink,
                destinationURL: repairedOut
            )
            let repairSec = CFAbsoluteTimeGetCurrent() - tRepair
            try assert(realRepair.succeeded, "Disguised sample repair must succeed")
            try assert(realRepair.strippedPrefixBytes == realDet.payloadOffset,
                       "Stripped prefix bytes (\(realRepair.strippedPrefixBytes)) must match detected offset (\(realDet.payloadOffset))")

            let cleanDet = PolyglotDetector.detect(url: repairedOut)
            try assert(cleanDet?.payloadOffset == 0 && cleanDet?.isDisguised == false,
                       "Repaired archive must be a clean standard archive at offset 0")
            if realDet.isZip64 {
                try assert(cleanDet?.isZip64 == true, "Repaired ZIP64 archive must preserve ZIP64 structure")
            }
            let (cleanMeta, cleanEntries) = try await SevenZipEngine.shared.listArchive(at: repairedOut, password: effectivePassword)
            try assert(cleanMeta.payloadOffset == 0 && cleanEntries.count == realEntries.count,
                       "Repaired archive must open cleanly at offset 0 with all \(realEntries.count) entries")
            print(String(format: "  Stripped %llu prefix bytes in %.2f s -> clean archive (offset=0, %d entries) ✓",
                         realRepair.strippedPrefixBytes, repairSec, cleanEntries.count))
        } else {
            print("  Skipping ZIP strip-repair verification (detected archive type: \(realDet.archiveType.rawValue))")
        }

        let origAttrsAfter = try fm.attributesOfItem(atPath: realSample.path)
        let origSizeAfter = origAttrsAfter[.size] as? UInt64 ?? 0
        let origMtimeAfter = origAttrsAfter[.modificationDate] as? Date
        try assert(origSizeAfter == origSizeBefore, "Original file size changed (\(origSizeBefore) -> \(origSizeAfter))")
        try assert(origMtimeAfter == origMtimeBefore, "Original file modification date changed")
        print("  Verified original sample '\(realSample.lastPathComponent)' untouched (\(origSizeAfter) bytes) ✓")
    }

    // MARK: - Opt-in Core Benchmark Mode (invoked by run-perf-benchmark.py / run-perf-benchmark.sh)

    static func runCoreBenchmark(archivePath: String, previewEntryPath: String) async throws {
        let fm = FileManager.default
        let archiveURL = URL(fileURLWithPath: archivePath)
        try assert(fm.fileExists(atPath: archiveURL.path), "Benchmark archive not found: \(archivePath)")

        let workDir = fm.temporaryDirectory.appendingPathComponent("ParcelZipBench-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // 1. Polyglot quickDetect
        let tDetect0 = CFAbsoluteTimeGetCurrent()
        let det = PolyglotDetector.quickDetect(url: archiveURL)
        let detectMs = (CFAbsoluteTimeGetCurrent() - tDetect0) * 1000.0

        // 2. Listing via SevenZipEngine
        let tList0 = CFAbsoluteTimeGetCurrent()
        let (meta, entries) = try await SevenZipEngine.shared.listArchive(at: archiveURL)
        let listMs = (CFAbsoluteTimeGetCurrent() - tList0) * 1000.0

        guard let previewEntry = entries.first(where: { $0.normalizedPath == previewEntryPath }) else {
            throw fail("Benchmark preview entry not found: \(previewEntryPath)")
        }

        // 3. Cold single-entry preview extraction in an isolated cache.
        let previewCache = PreviewCacheManager(directory: workDir.appendingPathComponent("preview-cache"))
        let tPrevCold0 = CFAbsoluteTimeGetCurrent()
        let coldURL = try await previewCache.cachedFileURL(
            for: archiveURL,
            entry: previewEntry,
            password: nil,
            codePage: .auto,
            explicitType: meta.polyglotDetection?.archiveType
        )
        let previewColdMs = (CFAbsoluteTimeGetCurrent() - tPrevCold0) * 1000.0
        let coldBytes = (try? Data(contentsOf: coldURL).count) ?? 0

        let tHit0 = CFAbsoluteTimeGetCurrent()
        let cacheHit = previewCache.existingCachedFileURL(
            for: archiveURL, entry: previewEntry, password: nil, codePage: .auto,
            explicitType: meta.polyglotDetection?.archiveType
        )
        let previewCacheHitMs = (CFAbsoluteTimeGetCurrent() - tHit0) * 1000.0
        try assert(cacheHit == coldURL, "Expected a hit in the isolated preview cache")

        // 4. Warm single-entry preview extraction (different entry after index is warm, or cache hit cleared on disk)
        let secondCandidate: ArchiveEntry
        if let alternate = entries.last(where: { !$0.isDirectory && $0.normalizedPath != previewEntryPath && $0.size > 0 }) {
            secondCandidate = alternate
        } else {
            secondCandidate = previewEntry
        }
        let tPrevWarm0 = CFAbsoluteTimeGetCurrent()
        let warmURL = try await previewCache.cachedFileURL(
            for: archiveURL,
            entry: secondCandidate,
            password: nil,
            codePage: .auto,
            explicitType: meta.polyglotDetection?.archiveType
        )
        let previewWarmMs = (CFAbsoluteTimeGetCurrent() - tPrevWarm0) * 1000.0
        let warmBytes = (try? Data(contentsOf: warmURL).count) ?? 0

        // 5. Full archive extraction via FastZipExtractor
        let extractOut = workDir.appendingPathComponent("extract_out", isDirectory: true)
        let tExt0 = CFAbsoluteTimeGetCurrent()
        let usedFast = try await FastZipExtractor.shared.tryExtractAll(
            archiveURL: archiveURL,
            destinationDirectory: extractOut,
            password: nil,
            listedMetadata: meta
        )
        let extractMs = (CFAbsoluteTimeGetCurrent() - tExt0) * 1000.0

        let smartOut = workDir.appendingPathComponent("smart_out", isDirectory: true)
        let tSmart0 = CFAbsoluteTimeGetCurrent()
        let published = try await SmartExtractService.shared.extract(
            archiveURL: archiveURL, mode: .smart, destinationOverrideParent: smartOut
        )
        let smartExtractMs = (CFAbsoluteTimeGetCurrent() - tSmart0) * 1000.0
        try assert(fm.fileExists(atPath: published.path), "Smart extraction did not publish its output")

        let report: [String: Any] = [
            "archivePath": archiveURL.path,
            "entryCount": entries.count,
            "isZip64": det?.isZip64 ?? false,
            "isDisguised": det?.isDisguised ?? false,
            "quickDetectMs": detectMs,
            "listArchiveMs": listMs,
            "previewColdMs": previewColdMs,
            "previewColdBytes": coldBytes,
            "previewCacheHitMs": previewCacheHitMs,
            "previewWarmIndexMs": previewWarmMs,
            "previewWarmBytes": warmBytes,
            "fastExtractMs": extractMs,
            "smartExtractMs": smartExtractMs,
            "usedFastPath": usedFast
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        if let jsonString = String(data: jsonData, encoding: .utf8) {
            print(jsonString)
        }
    }
}

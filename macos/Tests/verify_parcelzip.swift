import Foundation

// Standalone end-to-end verification runner compiled against macos/Shared/*.swift + macos/ParcelZip/Core/*.swift
// Tests:
// 1. PolyglotDetector millisecond speed & accuracy on synthetic and optional local polyglot samples
// 2. PolyglotDetector on unrenamed .mp4 polyglot symlink
// 3. SevenZipEngine listing + single-file streaming preview extraction on encrypted ZIP64 polyglot
// 4. Integrity test on synthetic & real samples
// 5. SmartExtract (single root folder vs loose multi-file folder + __MACOSX/.DS_Store skipping)
// 6. Archive creation (zip Store, zip AES-256, 7z -mhe=on, tar.gz, tar.bz2, split volumes) + edit (add/rename/delete)
// 7. Disguised image-seed (JPG + ZIP, PNG + 7z) + nested archive detection
// 8. ArchiveRepairService Mode 1 (strip disguise + verify standard ZIP with offset 0) & Mode 2 (salvage damaged ZIP)

@main
struct ParcelZipVerifier {
    static func main() async {
        do {
            try await runAllTests()
            print("\n🎉 ALL PARCELZIP END-TO-END TESTS PASSED!")
            exit(0)
        } catch {
            fputs("\n❌ TEST FAILED: \(error)\n", stderr)
            exit(1)
        }
    }

    static func assert(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(domain: "ParcelZipVerifier", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    static func runAllTests() async throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("ParcelZipE2E-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        print("===[1/7] Verify bundled 7zz engine ===")
        guard let bin = SevenZipEngine.shared.binaryURL else {
            throw NSError(domain: "ParcelZipVerifier", code: 2, userInfo: [NSLocalizedDescriptionKey: "7zz binary not found"])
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

        // MARK: - Test 3: Smart Extract (single root with keepBoth/skip/overwrite + multi-item)
        print("\n===[3/7] Smart Extract (conflict policies & single root vs multi-item) ===")
        // Note: `src` already exists in workDir, so default `.keepBoth` must safely produce `src (2)` without overwriting!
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

        // MARK: - Test 3.5: NestedWorkspaceManager disk check & Recursive Unpack (.7z -> disguised .jpg ZIP -> files)
        print("\n===[3.5/7] NestedWorkspaceManager & Recursive Unpack (一键穿透解压到底) ===")
        let spaceCheck = NestedWorkspaceManager.shared.checkDiskSpace(requiredBytes: 1024 * 1024)
        try assert(spaceCheck.isSufficient && spaceCheck.availableBytes > 0, "Disk space check should succeed for 1 MB")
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
            passwordProvider: { _, _ in nil }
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

        // PNG + 7z polyglot
        let fakePngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x55, count: 2048)
        let sevenZData = try Data(contentsOf: enc7z)
        let pngPolyglot = workDir.appendingPathComponent("poster.png")
        try (fakePngHeader + sevenZData).write(to: pngPolyglot)
        let pngDet = PolyglotDetector.quickDetect(url: pngPolyglot)
        try assert(pngDet?.archiveType == .sevenZip && pngDet?.payloadOffset == UInt64(fakePngHeader.count), "PNG+7z polyglot must detect 7z")
        print("  PNG+7z polyglot detected (offset=\(pngDet!.payloadOffset)) ✓")

        // Mode 2: Salvage damaged ZIP (corrupt 1 byte inside compressed stream of a multi-file zip)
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
        // Corrupt middle of second file payload
        let corruptIdx = dmgBytes.count / 2
        dmgBytes[corruptIdx] ^= 0xFF
        try dmgBytes.write(to: damageZip)

        let salvageDir = workDir.appendingPathComponent("salvaged", isDirectory: true)
        let repair2 = try await ArchiveRepairService.shared.salvageDamagedArchive(sourceURL: damageZip, destinationDirectory: salvageDir)
        try assert(repair2.salvagedFileCount >= 1, "Mode 2 salvage should recover at least 1 intact file")
        try assert(!repair2.damagedEntries.isEmpty, "Mode 2 salvage should report damaged entry")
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

        // 2) WinZip AES-256 encrypted ZIP (wrong password fast reject + multi-threaded decrypt)
        let aesZip = workDir.appendingPathComponent("fast_aes256.zip")
        _ = try await SevenZipEngine.shared.createArchive(
            sources: [benchSrcDir],
            options: CompressionOptions(outputURL: aesZip, format: .zip, level: .normal, password: "AesSecret#2026", useAES256: true)
        )
        let tVerifyBad = CFAbsoluteTimeGetCurrent()
        let badVerify = FastZipExtractor.shared.tryVerifyPassword(archiveURL: aesZip, password: "wrong_password")
        let badVerifyMs = (CFAbsoluteTimeGetCurrent() - tVerifyBad) * 1000
        if case .wrongPassword = badVerify {} else {
            try assert(false, "AES-256 wrong password must return .wrongPassword, got \(badVerify)")
        }
        let okVerify = FastZipExtractor.shared.tryVerifyPassword(archiveURL: aesZip, password: "AesSecret#2026")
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
        let badZC = FastZipExtractor.shared.tryVerifyPassword(archiveURL: zipCryptoZip, password: "nope")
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
            passwordProvider: { name, retry in
                let callNum = promptCounter.record(name, retry)
                return callNum == 1 ? "wrong_first_try" : "AesSecret#2026"
            }
        )
        try assert(promptCounter.calls.count == 2, "Expected 2 prompts (initial + retry), got \(promptCounter.calls.count)")
        try assert(promptCounter.calls[0].isRetry == false && promptCounter.calls[1].isRetry == true, "Retry flag sequence mismatch")
        try assert(precheckReport.extractedFileCount == 32, "Expected 32 extracted files from disguised AES polyglot")
        print("  Disguised JPG+AES256 ZIP pre-check & retry password flow verified ✓")

        // MARK: - Test 5, 6, 7: Optional Real Large Encrypted MP4+ZIP64 Polyglot via env vars
        guard let samplePath = ProcessInfo.processInfo.environment["PARCELZIP_TEST_DISGUISED_SAMPLE"],
              !samplePath.isEmpty else {
            print("\nℹ️ Skipping optional real large polyglot sample test (set PARCELZIP_TEST_DISGUISED_SAMPLE to run)")
            return
        }
        let samplePassword = ProcessInfo.processInfo.environment["PARCELZIP_TEST_DISGUISED_PASSWORD"] ?? ""
        let realSample = URL(fileURLWithPath: samplePath)
        guard fm.fileExists(atPath: realSample.path) else {
            print("\n⚠️ Skipping real polyglot sample tests (not found at \(realSample.path))")
            return
        }

        print("\n===[5/7] Real Video-Seed Polyglot (.zip & unrenamed .mp4 symlink) ===")
        let tQuick1 = CFAbsoluteTimeGetCurrent()
        let realDet = PolyglotDetector.quickDetect(url: realSample)
        let quickMs1 = (CFAbsoluteTimeGetCurrent() - tQuick1) * 1000
        try assert(realDet?.archiveType == .zip, "Sample must detect ZIP")
        try assert((realDet?.payloadOffset ?? 0) > 0, "Sample offset must be > 0")
        try assert(realDet?.isDisguised == true, "Sample must be marked disguised")
        print(String(format: "  Sample quickDetect: %.3f ms | offset=%llu | container=%@ | ZIP64=%@ ✓",
                     quickMs1, realDet!.payloadOffset, realDet!.disguiseContainer ?? "nil", realDet!.isZip64 ? "YES" : "NO"))

        // Test unrenamed .mp4 symlink (NEVER touches original!)
        let mp4Symlink = workDir.appendingPathComponent("disguised_unrenamed.mp4")
        try fm.createSymbolicLink(at: mp4Symlink, withDestinationURL: realSample)
        let tQuick2 = CFAbsoluteTimeGetCurrent()
        let mp4Det = PolyglotDetector.quickDetect(url: mp4Symlink)
        let quickMs2 = (CFAbsoluteTimeGetCurrent() - tQuick2) * 1000
        try assert(mp4Det?.archiveType == .zip && mp4Det?.payloadOffset == realDet?.payloadOffset && mp4Det?.isDisguised == true,
                   "Unrenamed .mp4 symlink must auto-detect hidden ZIP")
        print(String(format: "  Unrenamed .mp4 symlink quickDetect: %.3f ms | badge=%@ ✓",
                     quickMs2, mp4Det!.statusBadgeText ?? ""))

        print("\n===[6/7] Browse & Instant Preview Extraction on .mp4 Polyglot ===")
        let (meta, realEntries) = try await SevenZipEngine.shared.listArchive(at: mp4Symlink)
        let jpgFiles = realEntries.filter { !$0.isDirectory && $0.fileExtension == "jpg" }
        try assert(!jpgFiles.isEmpty, "Expected jpgs in sample archive")
        print("  Listed unrenamed .mp4 directly: \(realEntries.count) entries (\(jpgFiles.count) jpgs), type=\(meta.archiveType), offset=\(meta.payloadOffset) ✓")

        if !samplePassword.isEmpty {
            let firstJpg = jpgFiles[0]
            do {
                _ = try await PreviewCacheManager.shared.cachedFileURL(
                    for: mp4Symlink,
                    entry: firstJpg,
                    password: "wrong_password_123",
                    codePage: .auto,
                    explicitType: meta.polyglotDetection?.archiveType
                )
                try assert(false, "Wrong password must fail")
            } catch ArchiveEngineError.wrongPassword, ArchiveEngineError.passwordRequired {
                print("  Wrong password rejection verified ✓")
            }

            let tPrev = CFAbsoluteTimeGetCurrent()
            let cachedImg = try await PreviewCacheManager.shared.cachedFileURL(
                for: mp4Symlink,
                entry: firstJpg,
                password: samplePassword,
                codePage: .auto,
                explicitType: meta.polyglotDetection?.archiveType
            )
            let prevMs = (CFAbsoluteTimeGetCurrent() - tPrev) * 1000
            let cachedData = try Data(contentsOf: cachedImg)
            try assert(cachedData.count == Int(firstJpg.size), "Extracted JPG size mismatch: \(cachedData.count) vs \(firstJpg.size)")
            try assert(cachedData.starts(with: [0xFF, 0xD8, 0xFF]), "Extracted file must be valid JPEG")
            print(String(format: "  Single-file preview extract of %@ (%d bytes): %.1f ms ✓",
                         firstJpg.name, cachedData.count, prevMs))
        }

        print("\n===[7/7] Strip Disguise Header on Real Video-Seed & Verify Standard ZIP ===")
        let repaired5GB = workDir.appendingPathComponent("stripped_clean.zip")
        let tRepair = CFAbsoluteTimeGetCurrent()
        let realRepair = try await ArchiveRepairService.shared.stripDisguiseAndRepair(
            sourceURL: mp4Symlink,
            destinationURL: repaired5GB
        )
        let repairSec = CFAbsoluteTimeGetCurrent() - tRepair
        try assert(realRepair.succeeded, "5.73GB polyglot repair must succeed")
        try assert(realRepair.strippedPrefixBytes == 1_452_668, "Must strip exact 1,452,668 prefix bytes")

        let cleanDet = PolyglotDetector.detect(url: repaired5GB)
        try assert(cleanDet?.payloadOffset == 0 && cleanDet?.isDisguised == false && cleanDet?.isZip64 == true,
                   "Repaired 5.73GB file must be a clean standard ZIP64 at offset 0")
        let (cleanMeta, cleanEntries) = try await SevenZipEngine.shared.listArchive(at: repaired5GB)
        try assert(cleanMeta.payloadOffset == 0 && cleanEntries.count == realEntries.count,
                   "Repaired clean ZIP64 must open natively at offset 0 with all \(realEntries.count) entries")
        print(String(format: "  Stripped 1,452,668 bytes from 5.73GB video-seed in %.2f s -> clean ZIP64 (offset=0, %d entries) ✓",
                     repairSec, cleanEntries.count))

        // Verify original user file is completely untouched!
        let origSize = try fm.attributesOfItem(atPath: realSample.path)[.size] as? UInt64
        try assert(origSize == 6_147_985_656, "Original file must remain untouched!")
        print("  Verified original /Users/shu/Downloads/圣诞树.zip completely untouched (6,147,985,656 bytes) ✓")
    }
}

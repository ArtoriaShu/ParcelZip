import AppKit
import Foundation
import ImageIO
import SwiftUI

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
            try verifier.checkPreviewDecoders()
            try await verifier.checkMainstreamPreviews()
            try await verifier.checkQuickLookTeardown()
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

    // MARK: Mainstream preview formats

    private static func littleEndian(_ value: Int, bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    /// Icon bitmap filled with RGB (200, 30, 60) whose AND mask hides the upper half.
    private static func dib(_ size: Int, bits: Int, alpha: UInt8 = 255) -> [UInt8] {
        let rowBytes = (size * bits + 31) / 32 * 4, maskRow = (size + 31) / 32 * 4
        var data = littleEndian(40, bytes: 4) + littleEndian(size, bytes: 4) + littleEndian(size * 2, bytes: 4)
            + littleEndian(1, bytes: 2) + littleEndian(bits, bytes: 2) + [UInt8](repeating: 0, count: 24)
        if bits <= 8 { data += [0, 0, 0, 0] + (1..<(1 << bits)).flatMap { _ in [60, 30, 200, 0] as [UInt8] } }
        let pixel: [UInt8]
        switch bits {
        case 32: pixel = [60, 30, 200, alpha]
        case 24: pixel = [60, 30, 200]
        case 16: pixel = littleEndian(25 << 10 | 4 << 5 | 7, bytes: 2)
        default: pixel = [bits == 8 ? 1 : bits == 4 ? 0x11 : 0xFF]
        }
        let row = Array((0..<rowBytes).map { pixel[$0 % pixel.count] })
        for _ in 0..<size { data += row }
        for y in 0..<size { data += [UInt8](repeating: y < size / 2 ? 0 : 0xFF, count: maskRow) }
        return data
    }

    private static func icon(type: Int = 1, _ entries: [(size: Int, bits: Int, data: [UInt8])]) -> [UInt8] {
        var file = littleEndian(0, bytes: 2) + littleEndian(type, bytes: 2) + littleEndian(entries.count, bytes: 2)
        var offset = 6 + 16 * entries.count
        for entry in entries {
            file += [UInt8(truncatingIfNeeded: entry.size), UInt8(truncatingIfNeeded: entry.size), 0, 0, 1, 0]
                + littleEndian(entry.bits, bytes: 2) + littleEndian(entry.data.count, bytes: 4) + littleEndian(offset, bytes: 4)
            offset += entry.data.count
        }
        return file + entries.flatMap(\.data)
    }

    private static func bitmap(_ size: Int) -> NSBitmapImageRep {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    }

    private static func wav(format: Int = 1, payload: [UInt8]) -> [UInt8] {
        Array("RIFF".utf8) + littleEndian(36 + payload.count, bytes: 4) + Array("WAVEfmt ".utf8) + littleEndian(16, bytes: 4)
            + littleEndian(format, bytes: 2) + littleEndian(1, bytes: 2) + littleEndian(8000, bytes: 4) + littleEndian(16000, bytes: 4)
            + littleEndian(2, bytes: 2) + littleEndian(16, bytes: 2) + Array("data".utf8) + littleEndian(payload.count, bytes: 4) + payload
    }

    private func checkPreviewDecoders() throws {
        func rgba(_ image: CGImage) -> [UInt8] { image.dataProvider?.data.map { [UInt8]($0 as Data) } ?? [] }
        for bits in [1, 4, 8, 16, 24, 32] {
            // Alpha 0 everywhere is how old tools wrote 32-bit icons: the mask decides, not an invisible picture.
            guard let image = PreviewImageDecoder.decodeIcon(Self.icon([(32, bits, Self.dib(32, bits: bits, alpha: 0))])) else {
                throw Failure("\(bits)-bit icon did not decode")
            }
            let pixels = rgba(image), last = pixels.count - 4
            guard image.width == 32, image.height == 32, pixels[3] == 0, pixels[last + 3] == 255,
                  abs(Int(pixels[last]) - 200) < 10, abs(Int(pixels[last + 1]) - 30) < 10, abs(Int(pixels[last + 2]) - 60) < 10 else {
                throw Failure("\(bits)-bit icon colours or mask")
            }
        }
        let mixed = Self.icon([(48, 32, [UInt8](repeating: 0, count: 60)), (32, 4, Self.dib(32, bits: 4)), (32, 32, Self.dib(32, bits: 32))])
        guard let best = PreviewImageDecoder.decodeIcon(mixed), best.width == 32, rgba(best)[3] == 255,
              PreviewImageDecoder.decodeIcon([0, 0, 1, 0]) == nil,
              PreviewImageDecoder.decodeIcon(Self.icon([(32, 32, [UInt8](repeating: 0, count: 60))])) == nil else {
            throw Failure("Icon entry choice and damaged entries")
        }

        let qoi = Array("qoif".utf8) + [0, 0, 0, 2, 0, 0, 0, 1, 4, 0, 0xFF, 10, 20, 30, 40, 0xC0, 0, 0, 0, 0, 0, 0, 0, 1]
        var pcx = [UInt8](repeating: 0, count: 128)
        (pcx[0], pcx[1], pcx[2], pcx[3], pcx[8], pcx[65], pcx[66]) = (0x0A, 5, 1, 8, 1, 3, 2)
        guard PreviewImageDecoder.decodeQOI(qoi).map(rgba) == [10, 20, 30, 40, 10, 20, 30, 40],
              PreviewImageDecoder.decodePCX(pcx + [0xC2, 9, 0xC2, 8, 0xC2, 7]).map(rgba) == [9, 8, 7, 255, 9, 8, 7, 255],
              let xbm = PreviewImageDecoder.decodeXBM("#define a_width 8\n#define a_height 1\nstatic char a_bits[] = { 0x01 };").map(rgba),
              xbm[0] == 0, xbm[4] == 255 else { throw Failure("QOI, PCX and XBM decoding") }

        let cut = Array(Array("纯文本".utf8).prefix(8))
        let utf32be: [UInt8] = [0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x41]
        // 46-byte truncated WAV: 12-byte RIFF/WAVE + 24-byte JUNK + 8-byte fmt header + 2-byte fmt tag (must not trap!)
        let truncatedWav = Data(
            Array("RIFF".utf8) + Self.littleEndian(38, bytes: 4) + Array("WAVEJUNK".utf8)
            + Self.littleEndian(16, bytes: 4) + [UInt8](repeating: 0, count: 16)
            + Array("fmt ".utf8) + Self.littleEndian(2, bytes: 4) + [0x55, 0x00]
        )
        let hugeSvgURL = directory.appendingPathComponent("extreme.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="1e20" height="1e20"><rect width="1e20" height="1e20" fill="red"/></svg>"#.utf8).write(to: hugeSvgURL)
        defer { try? FileManager.default.removeItem(at: hugeSvgURL) }
        let hugeSvgDecoded = PreviewInspectorView.decodeDisplayImage(at: hugeSvgURL, maxPixelSize: 1024, isRAW: false, checkAnimated: false)
        if case .staticImage(let cg, let origSize, _, _) = hugeSvgDecoded {
            guard origSize.width.isFinite, origSize.height.isFinite, origSize.width <= 1_000_000, origSize.height <= 1_000_000,
                  cg.width * cg.height <= 16_777_216 else {
                throw Failure("Extreme SVG dimensions were not bounded safely")
            }
        }
        guard PreviewTextSniffer.isLikelyText(Array("纯文本 plain\n".utf8), truncated: false),
              PreviewTextSniffer.isLikelyText(utf32be, truncated: false),
              PreviewTextSniffer.isLikelyText(cut, truncated: true), !PreviewTextSniffer.isLikelyText(cut, truncated: false),
              !PreviewTextSniffer.isLikelyText([0x41, 0, 0x42], truncated: false), !PreviewTextSniffer.isLikelyText([], truncated: false),
              PreviewMediaSupport.mp3Payload(inWAV: Data(Self.wav(format: 0x55, payload: [1, 2, 3, 4]))) == 44..<48,
              PreviewMediaSupport.mp3Payload(inWAV: truncatedWav) == nil,
              PreviewMediaSupport.mp3Payload(inWAV: Data(Self.wav(payload: [1, 2, 3, 4]))) == nil else {
            throw Failure("Text sniffing and MP3-in-WAV detection")
        }

        func entry(_ name: String) -> ArchiveEntry {
            ArchiveEntry(path: name, isDirectory: false, size: 1, packedSize: 1, modifiedDate: nil, isEncrypted: false)
        }
        let routes: [(String, (ArchiveEntry) -> Bool)] = [
            ("ico cur icns png jpg jpeg jfif gif webp apng svg svgz bmp dib tif tiff heic heif avif psd tga jxl jp2 qoi pcx cr2 nef dng", \.isImageFile),
            ("wav mp3 m4a aac flac ogg opus aiff aif wma caf mid midi amr", \.isAudioFile),
            ("mp4 mov m4v mkv avi webm flv wmv ts mpg 3gp", \.isVideoFile),
            ("docx docm doc xlsx xlsm xls pptx ppsx ppt odt ods odp pages numbers key", \.isOfficeDocumentFile),
            ("txt log md json xml yaml toml csv tsv srt vtt ass html py ipynb lock geojson", \.isTextLikeFile),
            ("ttf otf ttc woff woff2", \.isFontFile),
        ]
        for (extensions, matches) in routes {
            for ext in extensions.split(separator: " ") where !matches(entry("a.\(ext)")) { throw Failure(".\(ext) has no preview route") }
        }
        for name in [".env", ".gitignore", "README", "Dockerfile"] where !entry(name).isTextLikeFile { throw Failure("\(name) must preview as text") }
        print("PASS Icon, QOI, PCX, XBM decoding, content sniffing and preview routing")
    }

    /// Real files through the archive, the preview cache and the decoders the inspector, lightbox and thumbnails share.
    private func checkMainstreamPreviews() async throws {
        let source = directory.appendingPathComponent("formats", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let png = Self.bitmap(256).representation(using: .png, properties: [:])!
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="64" height="32"><rect width="64" height="32" fill="red"/></svg>"#
        var odd = Self.icon(type: 0, [(32, 32, Self.dib(32, bits: 32))])
        odd[0] = 1
        let images: [(name: String, data: Data, size: CGSize)] = [
            ("multi.ico", Data(Self.icon([(16, 32, Self.dib(16, bits: 32)), (48, 32, Self.dib(48, bits: 32)), (0, 32, [UInt8](png))])), CGSize(width: 256, height: 256)),
            ("bitmap.ico", Data(Self.icon([(16, 32, Self.dib(16, bits: 32)), (48, 24, Self.dib(48, bits: 24))])), CGSize(width: 48, height: 48)),
            ("sixteen.ico", Data(Self.icon([(32, 16, Self.dib(32, bits: 16))])), CGSize(width: 32, height: 32)),
            ("header.ico", Data(odd), CGSize(width: 32, height: 32)),
            ("renamed-png.ico", png, CGSize(width: 256, height: 256)),
            ("renamed-svg.ico", Data(svg.utf8), CGSize(width: 64, height: 32)),
            ("arrow.cur", Data(Self.icon(type: 2, [(32, 32, Self.dib(32, bits: 32))])), CGSize(width: 32, height: 32)),
            ("art.svg", Data(svg.utf8), CGSize(width: 64, height: 32)),
            ("a.png", png, CGSize(width: 256, height: 256)),
            ("a.tiff", Self.bitmap(20).representation(using: .tiff, properties: [:])!, CGSize(width: 20, height: 20)),
            ("a.bmp", Self.bitmap(20).representation(using: .bmp, properties: [:])!, CGSize(width: 20, height: 20)),
            ("a.gif", Self.bitmap(20).representation(using: .gif, properties: [:])!, CGSize(width: 20, height: 20)),
            ("a.jpg", Self.bitmap(20).representation(using: .jpeg, properties: [:])!, CGSize(width: 20, height: 20)),
        ]
        for image in images { try image.data.write(to: source.appendingPathComponent(image.name)) }
        let tone = (0..<8000).flatMap { Self.littleEndian(Int(sin(Double($0) / 3) * 8000), bytes: 2) }
        try Data(Self.wav(payload: tone)).write(to: source.appendingPathComponent("tone.wav"))
        try Data(Self.wav(format: 0x7777, payload: tone)).write(to: source.appendingPathComponent("unknown-codec.wav"))
        try Process.run(URL(fileURLWithPath: "/usr/bin/gzip"), arguments: ["-k", source.appendingPathComponent("art.svg").path]).waitUntilExit()
        try FileManager.default.moveItem(at: source.appendingPathComponent("art.svg.gz"), to: source.appendingPathComponent("packed.svgz"))

        let archive = directory.appendingPathComponent("formats.zip")
        try Process.run(URL(fileURLWithPath: "/usr/bin/zip"), arguments: ["-qrj", archive.path, source.path]).waitUntilExit()
        let browser = ArchiveDocumentViewModel()
        defer { browser.cleanupAllOwnedScratchDirectories() }
        await browser.openArchive(url: archive)
        browser.isPreviewVisible = true

        func preview(_ name: String) async throws -> (ArchiveEntry, URL) {
            guard let entry = browser.allEntries.first(where: { $0.name == name }) else { throw Failure("\(name) is not listed") }
            browser.updateSelection([entry.id])
            try await wait("preview \(name)") {
                browser.previewErrorMessage != nil || (browser.previewEntryID == entry.id && browser.previewFileURL != nil)
            }
            if let error = browser.previewErrorMessage { throw Failure("\(name): \(error)") }
            return (entry, browser.previewFileURL!)
        }
        for image in images + [("packed.svgz", Data(), CGSize(width: 64, height: 32))] {
            let (entry, url) = try await preview(image.name)
            guard entry.isImageFile, let decoded = PreviewInspectorView.decodeAndCacheDisplayImage(
                at: url, maxPixelSize: 2200, isRAW: false, checkAnimated: entry.isAnimatedImageCandidate),
                  decoded.image != nil, decoded.originalPixelSize == image.size else { throw Failure("\(image.name) has no preview") }
            guard let thumbnail = FilmstripThumbnailCache.decodeThumbnail(at: url, maxPixelSize: 64),
                  max(thumbnail.size.width, thumbnail.size.height) <= 64 else { throw Failure("\(image.name) has no thumbnail") }
        }
        guard case .native = await PreviewMediaSource.resolve(try await preview("tone.wav").1) else { throw Failure("WAV must be playable") }
        guard await PreviewMediaSource.resolve(try await preview("unknown-codec.wav").1) == nil else {
            throw Failure("A WAV without a codec must reach the fallback card")
        }
        print("PASS Icons, vector art, bitmaps and WAV preview from an archive")
    }

    /// Leaving a Quick Look preview used to abort the app when SwiftUI removed the view from its window first.
    private func checkQuickLookTeardown() async throws {
        _ = NSApplication.shared
        let file = directory.appendingPathComponent("teardown.bin")
        try Data((0...255).map { UInt8($0) }).write(to: file)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 200), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(InlineQuickLookView(url: file)))
        window.contentView = host
        window.orderBack(nil)
        for _ in 0..<3 {
            host.rootView = AnyView(InlineQuickLookView(url: file).id(UUID()))
            try await Task.sleep(for: .milliseconds(60))
            host.rootView = AnyView(Text("next"))
            try await Task.sleep(for: .milliseconds(60))
        }
        window.close()
        print("PASS Quick Look teardown")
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

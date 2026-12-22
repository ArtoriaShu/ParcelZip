import AppKit
import Compression
import Foundation
import ImageIO

/// An image decoded without ImageIO's container support. Immutable after creation.
struct PreviewDecodedImage: @unchecked Sendable {
    let cgImage: CGImage
    /// Size of the picture in the file, which may exceed `cgImage` when it was scaled down.
    let pixelSize: CGSize
}

/// Decoders for mainstream images that ImageIO rejects or draws wrongly: ICO / CUR (16-bit entries,
/// ignored AND masks, all-zero alpha, damaged headers), SVG / SVGZ, QOI, PCX and XBM.
/// Formats are recognised by content, so a mislabelled file (an SVG named favicon.ico) still previews.
enum PreviewImageDecoder {
    private static let maxFileBytes = 64 * 1024 * 1024
    private static let maxPixels = 64_000_000

    static func decode(at url: URL, maxPixelSize: Int) -> PreviewDecodedImage? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 1024)) ?? Data())
        let ext = url.pathExtension.lowercased()
        guard let kind = sniff(head, fileExtension: ext),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxFileBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        let full: CGImage?
        switch kind {
        case .svg: return decodeSVG(data, maxPixelSize: maxPixelSize)
        case .svgz: return gunzip(data, limit: 16 * 1024 * 1024).flatMap { decodeSVG($0, maxPixelSize: maxPixelSize) }
        case .icon: full = decodeIcon([UInt8](data))
        case .qoi: full = decodeQOI([UInt8](data))
        case .pcx: full = decodePCX([UInt8](data))
        case .xbm: full = decodeXBM(String(decoding: data, as: UTF8.self))
        }
        guard let full else { return nil }
        return PreviewDecodedImage(cgImage: scaled(full, maxPixelSize: maxPixelSize),
                                   pixelSize: CGSize(width: full.width, height: full.height))
    }

    // MARK: Recognition

    private enum Kind { case icon, svg, svgz, qoi, pcx, xbm }

    private static func sniff(_ head: [UInt8], fileExtension ext: String) -> Kind? {
        guard head.count >= 4 else { return nil }
        if head.starts(with: Array("qoif".utf8)) { return .qoi }
        if ext == "svgz" || ext == "svg", head[0] == 0x1F, head[1] == 0x8B { return .svgz }
        if head[0] == 0x0A, head[1] <= 5, head[2] <= 1, ext == "pcx" { return .pcx }
        // A strict signature for any name; real .ico files with sloppy reserved / type words by extension.
        let isIconSignature = head[0] == 0 && head[1] == 0 && (head[2] == 1 || head[2] == 2) && head[3] == 0
        if ext == "ico" || ext == "cur" {
            if isIconSignature || (head[1] == 0 && head[2] <= 2 && head[3] == 0) { return .icon }
        }
        let text = String(decoding: head, as: UTF8.self)
        if text.contains("<svg") || text.contains(":svg ") { return .svg }
        if ext == "svg", text.contains("<?xml") || text.contains("<!--") { return .svg }
        if ext == "xbm", text.contains("#define") { return .xbm }
        return nil
    }

    // MARK: ICO / CUR

    private struct IconEntry {
        let range: Range<Int>
        let width: Int
        let height: Int
        let bitsPerPixel: Int
        let isPNG: Bool
    }

    /// Decodes the largest, then deepest, entry; damaged entries fall through to the next best one.
    static func decodeIcon(_ bytes: [UInt8]) -> CGImage? {
        guard bytes.count >= 22 else { return nil }
        let count = min(u16(bytes, 4), (bytes.count - 6) / 16)
        var entries: [IconEntry] = []
        for index in 0..<count {
            let base = 6 + index * 16
            let offset = u32(bytes, base + 12)
            let declared = u32(bytes, base + 8)
            guard offset >= 6 + 16, offset < bytes.count else { continue }
            // Some writers leave the size at zero or past the end of the file.
            let end = declared > 0 ? min(bytes.count, offset + declared) : bytes.count
            guard end - offset >= 24 else { continue }
            if bytes[offset] == 0x89, bytes[offset + 1] == 0x50, bytes[offset + 2] == 0x4E, bytes[offset + 3] == 0x47 {
                entries.append(IconEntry(range: offset..<end, width: u32be(bytes, offset + 16), height: u32be(bytes, offset + 20),
                                         bitsPerPixel: 32, isPNG: true))
            } else {
                let header = u32(bytes, offset)
                guard header == 12 || (header >= 40 && header <= 256), offset + header < end else { continue }
                let width = header == 12 ? u16(bytes, offset + 4) : Int(i32(bytes, offset + 4))
                let rawHeight = header == 12 ? u16(bytes, offset + 6) : abs(Int(i32(bytes, offset + 8)))
                let bits = header == 12 ? u16(bytes, offset + 10) : u16(bytes, offset + 14)
                // The DIB height covers the colour and mask bitmaps, except in files that forgot to double it.
                let listed = bytes[base + 1] == 0 ? 256 : Int(bytes[base + 1])
                let height = rawHeight == listed && rawHeight == width ? rawHeight : rawHeight / 2
                guard width > 0, height > 0, width <= 4096, height <= 4096 else { continue }
                entries.append(IconEntry(range: offset..<end, width: width, height: height, bitsPerPixel: bits, isPNG: false))
            }
        }
        entries.sort {
            let lhs = $0.width.multipliedReportingOverflow(by: $0.height).partialValue
            let rhs = $1.width.multipliedReportingOverflow(by: $1.height).partialValue
            return lhs != rhs ? lhs > rhs : $0.bitsPerPixel > $1.bitsPerPixel
        }
        for entry in entries {
            if entry.isPNG {
                guard entry.width > 0, entry.height > 0, entry.width <= 16384, entry.height <= 16384,
                      let source = CGImageSourceCreateWithData(Data(bytes[entry.range]) as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
                return image
            }
            if let image = decodeIconBitmap(bytes, entry: entry) { return image }
        }
        return nil
    }

    private static func decodeIconBitmap(_ bytes: [UInt8], entry: IconEntry) -> CGImage? {
        let start = entry.range.lowerBound, end = entry.range.upperBound
        let header = u32(bytes, start)
        let width = entry.width, height = entry.height, bits = entry.bitsPerPixel
        guard [1, 4, 8, 16, 24, 32].contains(bits) else { return nil }
        let compression = header >= 40 ? u32(bytes, start + 16) : 0
        guard compression == 0 || (compression == 3 && (bits == 16 || bits == 32)) else { return nil }
        let topDown = header >= 40 && i32(bytes, start + 8) < 0

        var position = start + header
        var masks = bits == 16 ? [0x7C00, 0x03E0, 0x001F] : [0xFF0000, 0x00FF00, 0x0000FF]
        if compression == 3 {
            let maskStart = start + 40 // V4 / V5 headers hold the masks at the same place
            guard maskStart + 12 <= end else { return nil }
            masks = (0..<3).map { u32(bytes, maskStart + $0 * 4) }
            if header == 40 { position += 12 }
        }
        let paletteStart = position
        let paletteStride = header == 12 ? 3 : 4
        var paletteCount = 0
        if bits <= 8 {
            let used = header >= 40 ? u32(bytes, start + 32) : 0
            paletteCount = used > 0 && used <= 1 << bits ? used : 1 << bits
            position += paletteCount * paletteStride
        }
        let rowBytes = (width * bits + 31) / 32 * 4
        let maskRowBytes = (width + 31) / 32 * 4
        guard position + rowBytes * height <= end else { return nil }
        let maskStart = position + rowBytes * height
        let hasMask = maskStart + maskRowBytes * height <= end

        func channel(_ value: Int, _ mask: Int) -> UInt8 {
            guard mask > 0 else { return 0 }
            let shift = mask.trailingZeroBitCount
            return UInt8(clamping: ((value & mask) >> shift) * 255 / (mask >> shift))
        }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var hasAlpha = false
        for y in 0..<height {
            let row = position + (topDown ? y : height - 1 - y) * rowBytes
            for x in 0..<width {
                let out = (y * width + x) * 4
                switch bits {
                case 32 where compression == 0:
                    let p = row + x * 4
                    rgba[out] = bytes[p + 2]; rgba[out + 1] = bytes[p + 1]; rgba[out + 2] = bytes[p]
                    rgba[out + 3] = bytes[p + 3]
                    if bytes[p + 3] != 0 { hasAlpha = true }
                case 24:
                    let p = row + x * 3
                    rgba[out] = bytes[p + 2]; rgba[out + 1] = bytes[p + 1]; rgba[out + 2] = bytes[p]
                case 16, 32:
                    let value = bits == 16 ? u16(bytes, row + x * 2) : u32(bytes, row + x * 4)
                    for c in 0..<3 { rgba[out + c] = channel(value, masks[c]) }
                default:
                    let packed = Int(bytes[row + x * bits / 8])
                    let index = (packed >> (8 - bits - (x * bits) % 8)) & ((1 << bits) - 1)
                    guard index < paletteCount else { continue }
                    let p = paletteStart + index * paletteStride
                    rgba[out] = bytes[p + 2]; rgba[out + 1] = bytes[p + 1]; rgba[out + 2] = bytes[p]
                }
            }
        }
        if !hasAlpha {
            var visible = false
            for y in 0..<height {
                let row = maskStart + (topDown ? y : height - 1 - y) * maskRowBytes
                for x in 0..<width {
                    let transparent = hasMask && bytes[row + x / 8] >> (7 - x % 8) & 1 == 1
                    rgba[(y * width + x) * 4 + 3] = transparent ? 0 : 255
                    if !transparent { visible = true }
                }
            }
            if !visible {
                // Pure "invert the screen" cursors (the classic I-beam) have no opaque pixel: draw them in black.
                for p in stride(from: 0, to: rgba.count, by: 4) where rgba[p] | rgba[p + 1] | rgba[p + 2] != 0 {
                    rgba[p] = 0; rgba[p + 1] = 0; rgba[p + 2] = 0; rgba[p + 3] = 255
                }
            }
        }
        return makeImage(rgba, width: width, height: height)
    }

    // MARK: QOI

    static func decodeQOI(_ bytes: [UInt8]) -> CGImage? {
        guard bytes.count >= 22 else { return nil }
        let width = u32be(bytes, 4), height = u32be(bytes, 8)
        guard validSize(width, height) else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var seen = [(UInt8, UInt8, UInt8, UInt8)](repeating: (0, 0, 0, 0), count: 64)
        var px: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 255)
        var position = 14, run = 0
        for out in stride(from: 0, to: rgba.count, by: 4) {
            if run > 0 {
                run -= 1
            } else {
                guard position < bytes.count else { return nil }
                let tag = bytes[position]
                position += 1
                if tag >= 0xFE {
                    let length = tag == 0xFF ? 4 : 3
                    guard position + length <= bytes.count else { return nil }
                    px.0 = bytes[position]; px.1 = bytes[position + 1]; px.2 = bytes[position + 2]
                    if length == 4 { px.3 = bytes[position + 3] }
                    position += length
                } else if tag >> 6 == 0 {
                    px = seen[Int(tag)]
                } else if tag >> 6 == 1 {
                    px.0 = px.0 &+ (tag >> 4 & 3) &- 2
                    px.1 = px.1 &+ (tag >> 2 & 3) &- 2
                    px.2 = px.2 &+ (tag & 3) &- 2
                } else if tag >> 6 == 2 {
                    guard position < bytes.count else { return nil }
                    let next = bytes[position]
                    position += 1
                    let green = (tag & 0x3F) &- 32
                    px.0 = px.0 &+ green &- 8 &+ (next >> 4)
                    px.1 = px.1 &+ green
                    px.2 = px.2 &+ green &- 8 &+ (next & 0x0F)
                } else {
                    run = Int(tag & 0x3F)
                }
                seen[(Int(px.0) * 3 + Int(px.1) * 5 + Int(px.2) * 7 + Int(px.3) * 11) % 64] = px
            }
            rgba[out] = px.0; rgba[out + 1] = px.1; rgba[out + 2] = px.2; rgba[out + 3] = px.3
        }
        return makeImage(rgba, width: width, height: height)
    }

    // MARK: PCX

    static func decodePCX(_ bytes: [UInt8]) -> CGImage? {
        guard bytes.count > 128 else { return nil }
        let bits = Int(bytes[3]), planes = Int(bytes[65]), rowBytes = u16(bytes, 66)
        let width = u16(bytes, 8) - u16(bytes, 4) + 1, height = u16(bytes, 10) - u16(bytes, 6) + 1
        guard validSize(width, height), (bits == 8 && (planes == 1 || planes == 3 || planes == 4)) || (bits == 1 && (1...4).contains(planes)),
              rowBytes * 8 >= width * bits, rowBytes * planes * height <= maxPixels * 4 else { return nil }
        let lineBytes = rowBytes * planes
        var raw = [UInt8](repeating: 0, count: lineBytes * height)
        var position = 128, out = 0
        while out < raw.count, position < bytes.count {
            var value = bytes[position], count = 1
            position += 1
            if bytes[2] == 1, value >= 0xC0 {
                guard position < bytes.count else { break }
                count = Int(value & 0x3F)
                value = bytes[position]
                position += 1
            }
            for _ in 0..<min(count, raw.count - out) { raw[out] = value; out += 1 }
        }
        guard out == raw.count else { return nil }
        let palette = bytes.count >= 128 + 769 && bytes[bytes.count - 769] == 0x0C ? bytes.count - 768 : nil
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4, line = y * lineBytes
                if bits == 8, planes >= 3 {
                    for c in 0..<3 { rgba[p + c] = raw[line + c * rowBytes + x] }
                } else if bits == 8 {
                    let index = Int(raw[line + x])
                    for c in 0..<3 { rgba[p + c] = palette.map { bytes[$0 + index * 3 + c] } ?? UInt8(index) }
                } else {
                    var index = 0
                    for plane in 0..<planes where raw[line + plane * rowBytes + x / 8] >> (7 - x % 8) & 1 == 1 { index |= 1 << plane }
                    for c in 0..<3 { rgba[p + c] = planes == 1 ? UInt8(index * 255) : bytes[16 + index * 3 + c] }
                }
            }
        }
        return makeImage(rgba, width: width, height: height)
    }

    // MARK: XBM

    static func decodeXBM(_ text: String) -> CGImage? {
        guard let open = text.firstIndex(of: "{") else { return nil }
        let header = text[..<open]
        func dimension(_ suffix: String) -> Int? {
            for line in header.prefix(8192).split(whereSeparator: \.isNewline).prefix(64) {
                let words = line.split(whereSeparator: \.isWhitespace)
                if words.count >= 3, words[0] == "#define", words[1].hasSuffix(suffix) { return Int(words[2]) }
            }
            return nil
        }
        guard let width = dimension("width"), let height = dimension("height"), validSize(width, height) else { return nil }
        let isX10 = header.prefix(8192).contains("short")
        let unit = isX10 ? 2 : 1
        let rowBytes = (width + unit * 8 - 1) / (unit * 8) * unit
        let needed = rowBytes * height
        var raw: [UInt8] = []
        raw.reserveCapacity(needed)
        let body = text[text.index(after: open)...].utf8
        var i = body.startIndex
        while i < body.endIndex && raw.count < needed {
            let c = body[i]
            if c == 0x7D { break } // '}'
            if c == 0x2C || c == 0x3B || c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                i = body.index(after: i)
                continue
            }
            let start = i
            while i < body.endIndex {
                let ch = body[i]
                if ch == 0x2C || ch == 0x7D || ch == 0x3B || ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D { break }
                i = body.index(after: i)
            }
            guard let token = String(bytes: body[start..<i], encoding: .utf8) else { return nil }
            let value: Int?
            if token.hasPrefix("0x") || token.hasPrefix("0X") {
                value = Int(token.dropFirst(2), radix: 16)
            } else {
                value = Int(token)
            }
            guard let value else { return nil }
            raw.append(UInt8(truncatingIfNeeded: value))
            if isX10 { raw.append(UInt8(truncatingIfNeeded: value >> 8)) }
        }
        guard raw.count >= needed else { return nil }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width where raw[y * rowBytes + x / 8] >> (x % 8) & 1 == 1 {
                let p = (y * width + x) * 4
                rgba[p] = 0; rgba[p + 1] = 0; rgba[p + 2] = 0
            }
        }
        return makeImage(rgba, width: width, height: height)
    }

    // MARK: SVG

    private static let maxSVGPixels = 16_777_216 // 4096 x 4096 (64 MiB RGBA cap)

    private static func decodeSVG(_ data: Data, maxPixelSize: Int) -> PreviewDecodedImage? {
        guard maxPixelSize > 0,
              let image = NSImage(data: data), image.isValid,
              image.size.width > 0, image.size.height > 0,
              image.size.width.isFinite, image.size.height.isFinite else { return nil }
        let longest = max(image.size.width, image.size.height)
        guard longest > 0, longest.isFinite else { return nil }
        // Vector art is drawn at the preview's own resolution, capped to a safe pixel-area budget.
        let cappedMax = min(maxPixelSize, 8192)
        var ratio = CGFloat(cappedMax) / longest
        var w = (image.size.width * ratio).rounded()
        var h = (image.size.height * ratio).rounded()
        if !w.isFinite || !h.isFinite || w <= 0 || h <= 0 { return nil }
        if w * h > CGFloat(maxSVGPixels) {
            let areaScale = (CGFloat(maxSVGPixels) / (w * h)).squareRoot()
            ratio *= areaScale
            w = (image.size.width * ratio).rounded()
            h = (image.size.height * ratio).rounded()
        }
        let width = max(1, min(cappedMax, Int(w)))
        let height = max(1, min(cappedMax, Int(h)))
        guard width * height <= maxSVGPixels, let context = rgbaContext(width: width, height: height) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        // Reject/sanitize absurd intrinsic sizes (e.g. 1e20) so UI Int conversions can never trap.
        let reportedSize = (image.size.width <= 1_000_000 && image.size.height <= 1_000_000)
            ? image.size
            : CGSize(width: width, height: height)
        return context.makeImage().map { PreviewDecodedImage(cgImage: $0, pixelSize: reportedSize) }
    }

    /// Bounded gunzip: output past `limit` (a decompression bomb) is refused.
    static func gunzip(_ data: Data, limit: Int) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var position = 10
        if flags & 4 != 0 { position += 2 + u16(bytes, position) }
        for flag: UInt8 in [8, 16] where flags & flag != 0 {
            guard position < bytes.count, let end = bytes[position...].firstIndex(of: 0) else { return nil }
            position = end + 1
        }
        if flags & 2 != 0 { position += 2 }
        guard position < bytes.count - 8 else { return nil }
        // The trailer states the size; it only sizes the buffer, the decoder enforces the bound.
        let expected = u32(bytes, bytes.count - 4)
        guard expected > 0, expected <= limit else { return nil }
        var output = [UInt8](repeating: 0, count: expected + 1)
        let written = bytes[position...].withUnsafeBufferPointer { source in
            compression_decode_buffer(&output, output.count, source.baseAddress!, source.count, nil, COMPRESSION_ZLIB)
        }
        return written == expected ? Data(output[..<written]) : nil
    }

    // MARK: Helpers

    private static func validSize(_ width: Int, _ height: Int) -> Bool {
        width > 0 && height > 0 && width <= 32768 && height <= 32768 && width * height <= maxPixels
    }

    private static func rgbaContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func makeImage(_ rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func scaled(_ image: CGImage, maxPixelSize: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxPixelSize, maxPixelSize > 0 else { return image }
        let width = max(1, image.width * maxPixelSize / longest), height = max(1, image.height * maxPixelSize / longest)
        guard let context = rgbaContext(width: width, height: height) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> Int {
        i + 2 <= b.count ? Int(b[i]) | Int(b[i + 1]) << 8 : 0
    }
    private static func u32(_ b: [UInt8], _ i: Int) -> Int { u16(b, i) | u16(b, i + 2) << 16 }
    private static func i32(_ b: [UInt8], _ i: Int) -> Int32 { Int32(truncatingIfNeeded: u32(b, i)) }
    private static func u32be(_ b: [UInt8], _ i: Int) -> Int {
        i + 4 <= b.count ? Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) : 0
    }
}

/// Decides whether a file with an unknown name is readable text, so it previews as text instead of a generic icon.
enum PreviewTextSniffer {
    static func isLikelyText(at url: URL, maxBytes: Int = 8192) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        return isLikelyText([UInt8](data), truncated: data.count == maxBytes)
    }

    /// Strict on purpose: valid UTF-8 without control characters, or a UTF-16 / UTF-32 byte order mark.
    static func isLikelyText(_ bytes: [UInt8], truncated: Bool) -> Bool {
        guard !bytes.isEmpty else { return false }
        if bytes.count >= 4,
           bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) || bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return true
        }
        let allowed: Set<UInt8> = [0x09, 0x0A, 0x0C, 0x0D, 0x1B]
        guard !bytes.contains(where: { ($0 < 0x20 && !allowed.contains($0)) || $0 == 0x7F }) else { return false }
        // A cut in the middle of a character may leave up to three stray bytes at the end.
        for drop in 0...(truncated ? 3 : 0) where bytes.count > drop {
            if String(bytes: bytes.dropLast(drop), encoding: .utf8) != nil { return true }
        }
        return false
    }
}

/// WAV files are containers. AVFoundation refuses MP3 inside one, although it plays the same data on its own.
enum PreviewMediaSupport {
    /// Writes the MP3 stream of an MP3-in-WAV file next to it and returns that file; nil for every other file.
    static func unwrappedMP3(fromWAV url: URL) -> URL? {
        guard url.pathExtension.lowercased() == "wav", let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let range = mp3Payload(inWAV: data) else { return nil }
        let output = url.deletingPathExtension().appendingPathExtension("unwrapped.mp3")
        if (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) == range.count { return output }
        guard (try? data.subdata(in: range).write(to: output, options: .atomic)) != nil else { return nil }
        return output
    }

    static func mp3Payload(inWAV data: Data) -> Range<Int>? {
        func u16(_ i: Int) -> Int {
            Int(data[data.startIndex + i]) | Int(data[data.startIndex + i + 1]) << 8
        }
        func u32(_ i: Int) -> Int {
            (0..<4).reduce(0) { $0 | Int(data[data.startIndex + i + $1]) << ($1 * 8) }
        }
        func tag(_ i: Int) -> String { String(decoding: data[(data.startIndex + i)..<(data.startIndex + i + 4)], as: UTF8.self) }
        guard data.count > 44, tag(0) == "RIFF", tag(8) == "WAVE" else { return nil }
        var position = 12, isMP3 = false
        while position + 8 <= data.count {
            let size = u32(position + 4), body = position + 8
            switch tag(position) {
            case "fmt ":
                guard size >= 2, body + 2 <= data.count else { return nil }
                isMP3 = u16(body) == 0x55
                if !isMP3 { return nil }
            case "data":
                guard size > 0, body < data.count else { return nil }
                let end = body + min(size, data.count - body)
                return isMP3 && end > body ? body..<end : nil
            default: break
            }
            let padded = size + (size & 1)
            guard padded >= 0, padded <= data.count - body else { break }
            position = body + padded
        }
        return nil
    }
}

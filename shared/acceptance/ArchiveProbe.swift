import Foundation

// Use the same engine and recursive extraction entry point as the document window.
@main
struct ArchiveProbe {
    static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    private static func peakBytes() throws -> Int {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw CocoaError(.fileReadUnknown) }
        return usage.ru_maxrss
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "benchmark-list" {
            let start = ProcessInfo.processInfo.systemUptime
            let (_, entries) = try await SevenZipEngine.shared.listArchive(at: URL(fileURLWithPath: args[2]))
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            print("\(entries.count) \(ms) \(try peakBytes())")
            return
        }
        guard args.count == 7, let format = OutputArchiveFormat(rawValue: args[4]),
              let level = Int(args[5]).flatMap(CompressionLevel.init(rawValue:)) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let folder = URL(fileURLWithPath: args[2], isDirectory: true)
        let archive = URL(fileURLWithPath: args[3])
        let feature = args[6]
        let password = ["aes", "classic", "data", "header"].contains(feature) ? "fixture-2026" : nil
        let engine = SevenZipEngine.shared
        if args[1] == "create" {
            let options = CompressionOptions(
                outputURL: archive, format: format, level: level, password: password,
                encryptFileNames: feature == "header", useAES256: feature != "classic",
                splitVolumeSizeMB: feature == "split" ? 1 : nil,
                selfExtracting: feature == "sfx", comment: feature == "comment" ? "测试 café" : nil
            )
            _ = try await engine.createArchive(sources: [folder], options: options)
        } else {
            if feature == "header" {
                do {
                    _ = try await engine.listArchive(at: archive)
                    throw CocoaError(.fileReadCorruptFile)
                } catch ArchiveEngineError.passwordRequired, ArchiveEngineError.wrongPassword {
                    // An encrypted header must prevent listing without the fixture password.
                }
            } else if feature == "data" {
                let listing = try await engine.listArchive(at: archive)
                guard listing.entries.contains(where: { $0.name == "画像サンプル.txt" }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            let (info, entries) = try await engine.listArchive(at: archive, password: password)
            guard !entries.isEmpty,
                  password == nil || entries.contains(where: { !$0.isDirectory && $0.isEncrypted }),
                  feature != "comment" || info.comment == "测试 café",
                  feature != "split" || info.isSplitVolume else {
                throw CocoaError(.fileReadCorruptFile)
            }
            _ = try await NestedWorkspaceManager.shared.recursiveExtract(
                from: archive, destinationParent: folder, initialPassword: password,
                passwordProvider: { _, _, _ in nil }
            )
            if args[1] == "benchmark-extract" { print(try peakBytes()) }
        }
    }
}

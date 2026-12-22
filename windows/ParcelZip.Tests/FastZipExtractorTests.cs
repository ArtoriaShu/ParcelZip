using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using Xunit;
using ZipCompressionLevel = System.IO.Compression.CompressionLevel;

namespace ParcelZip.Tests;

public sealed class FastZipExtractorTests : IDisposable
{
    private const string Password = "fast-zip-fixture";
    private readonly string _workDir = Path.Combine(Path.GetTempPath(), $"PzFastZip_{Guid.NewGuid():N}");

    public FastZipExtractorTests() => Directory.CreateDirectory(_workDir);

    public void Dispose() => WindowsPathSanitizer.SafeDeleteDirectory(_workDir);

    [Fact]
    public async Task DuplicateNamesFallBackWithoutShadowingRealSuffixes()
    {
        var path = Path.Combine(_workDir, "duplicates.zip");
        using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
        {
            foreach (var name in new[] { "a", "a", "a#2" }) zip.CreateEntry(name);
        }
        var (metadata, entries) = await SevenZipEngine.Shared.ListArchiveAsync(path);
        Assert.Null(FastZipExtractor.Shared.TryList(metadata, new ArchiveTaskHandle()));
        Assert.Equal(new[] { "a", "a#3", "a#2" }, entries.Select(e => e.Id));
    }

    [Fact]
    public async Task EdgeCaseTimestampsFallBackToSevenZipListing()
    {
        static byte[] BuildNtfsExtra(ulong ticks)
        {
            var buf = new byte[36];
            BinaryPrimitives.WriteUInt16LittleEndian(buf.AsSpan(0), 0x000A);
            BinaryPrimitives.WriteUInt16LittleEndian(buf.AsSpan(2), 32);
            BinaryPrimitives.WriteUInt16LittleEndian(buf.AsSpan(8), 1);
            BinaryPrimitives.WriteUInt16LittleEndian(buf.AsSpan(10), 24);
            BinaryPrimitives.WriteUInt64LittleEndian(buf.AsSpan(12), ticks);
            return buf;
        }

        static void WriteRawZip(string path, ushort dosDate, ushort dosTime, byte[] extra)
        {
            var name = "ts.txt"u8.ToArray();
            var data = "ok"u8.ToArray();
            const uint crc = 0x3D653119U;
            using var ms = new MemoryStream();
            using var bw = new BinaryWriter(ms);
            bw.Write(0x04034B50U); bw.Write((ushort)20); bw.Write((ushort)0); bw.Write((ushort)0);
            bw.Write(dosTime); bw.Write(dosDate); bw.Write(crc);
            bw.Write((uint)data.Length); bw.Write((uint)data.Length);
            bw.Write((ushort)name.Length); bw.Write((ushort)extra.Length);
            bw.Write(name); bw.Write(extra); bw.Write(data);
            uint cdOffset = (uint)ms.Position;
            bw.Write(0x02014B50U); bw.Write((ushort)0x0014); bw.Write((ushort)20); bw.Write((ushort)0); bw.Write((ushort)0);
            bw.Write(dosTime); bw.Write(dosDate); bw.Write(crc);
            bw.Write((uint)data.Length); bw.Write((uint)data.Length);
            bw.Write((ushort)name.Length); bw.Write((ushort)extra.Length);
            bw.Write((ushort)0); bw.Write((ushort)0); bw.Write((ushort)0);
            bw.Write(0x20U); bw.Write(0U);
            bw.Write(name); bw.Write(extra);
            uint cdSize = (uint)ms.Position - cdOffset;
            bw.Write(0x06054B50U); bw.Write((ushort)0); bw.Write((ushort)0);
            bw.Write((ushort)1); bw.Write((ushort)1); bw.Write(cdSize); bw.Write(cdOffset); bw.Write((ushort)0);
            File.WriteAllBytes(path, ms.ToArray());
        }

        const ushort validDosDate = (44 << 9) | (5 << 5) | 10;
        var dupNtfs = BuildNtfsExtra(133_444_736_000_000_000UL).Concat(BuildNtfsExtra(133_794_736_000_000_000UL)).ToArray();
        var cases = new (string Name, ushort DosDate, ushort DosTime, byte[] Extra)[]
        {
            ("ts-ntfs-zero.zip", validDosDate, 0, BuildNtfsExtra(0)),
            ("ts-ntfs-max.zip", validDosDate, 0, BuildNtfsExtra(ulong.MaxValue)),
            ("ts-ntfs-dup.zip", validDosDate, 0, dupNtfs),
            ("ts-ut-2038.zip", validDosDate, 0, [0x55, 0x54, 5, 0, 1, 0x00, 0x00, 0x00, 0x80]),
            ("ts-dos-feb30.zip", (44 << 9) | (2 << 5) | 30, 0, []),
            ("ts-dos-hour25.zip", validDosDate, (25 << 11) | (61 << 5), [])
        };

        foreach (var (name, dosDate, dosTime, extra) in cases)
        {
            var path = Path.Combine(_workDir, name);
            WriteRawZip(path, dosDate, dosTime, extra);
            var (refMeta, refEntries) = await SevenZipEngine.Shared.ListArchiveAsync(path, explicitType: DetectedArchiveType.Zip);
            Assert.Null(FastZipExtractor.Shared.TryList(refMeta, new ArchiveTaskHandle()));
            var (_, autoEntries) = await SevenZipEngine.Shared.ListArchiveAsync(path);
            Assert.Equal(refEntries.Count, autoEntries.Count);
            Assert.Equal(refEntries[0].ModifiedDate, autoEntries[0].ModifiedDate);
        }

        // Deflate tuning flags (Fastest / SmallestSize / Optimal) stay on the native listing path and match 7-Zip's Method string.
        var levelsZip = Path.Combine(_workDir, "deflate-levels.zip");
        using (var z = ZipFile.Open(levelsZip, ZipArchiveMode.Create))
        {
            foreach (var (entryName, level) in new[]
            {
                ("fast.txt", ZipCompressionLevel.Fastest),
                ("small.txt", ZipCompressionLevel.SmallestSize),
                ("opt.txt", ZipCompressionLevel.Optimal)
            })
            {
                using var s = z.CreateEntry(entryName, level).Open();
                s.Write("repeated content for deflate level parity check "u8);
            }
        }
        var (lvlRefMeta, lvlRefEntries) = await SevenZipEngine.Shared.ListArchiveAsync(levelsZip, explicitType: DetectedArchiveType.Zip);
        var lvlNative = FastZipExtractor.Shared.TryList(lvlRefMeta, new ArchiveTaskHandle());
        Assert.NotNull(lvlNative);
        Assert.Equal(lvlRefEntries.Select(e => e.Method), lvlNative.Select(e => e.Method));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(7)]
    [InlineData(8)]
    [InlineData(15)]
    [InlineData(16)]
    [InlineData(63)]
    [InlineData(64)]
    [InlineData(65)]
    [InlineData(1024)]
    [InlineData(1027)]
    public void UpdatesCrcAcrossUnalignedAndSplitBuffers(int length)
    {
        var bytes = new byte[length + 3];
        new Random(765).NextBytes(bytes);
        var data = bytes.AsSpan(3);
        uint expected = uint.MaxValue;
        foreach (byte value in data)
        {
            expected ^= value;
            for (int bit = 0; bit < 8; bit++)
                expected = (expected >> 1) ^ ((expected & 1) != 0 ? 0xEDB88320u : 0);
        }

        Assert.Equal(expected, FastZipExtractor.UpdateCrc(uint.MaxValue, data));
        int split = length / 3;
        uint first = FastZipExtractor.UpdateCrc(uint.MaxValue, data[..split]);
        Assert.Equal(expected, FastZipExtractor.UpdateCrc(first, data[split..]));
    }

    [Theory]
    [InlineData(ZipCompressionLevel.NoCompression)]
    [InlineData(ZipCompressionLevel.Optimal)]
    public async Task ExtractsManyFilesWithProgressAndMacJunkFiltering(ZipCompressionLevel level)
    {
        var path = Path.Combine(_workDir, "many.zip");
        var modified = new DateTimeOffset(2024, 7, 8, 9, 10, 12, TimeZoneInfo.Local.GetUtcOffset(new DateTime(2024, 7, 8)));
        var content = new string('a', 32_000);
        using (var archive = ZipFile.Open(path, ZipArchiveMode.Create))
        {
            archive.CreateEntry("empty-folder/");
            for (int i = 0; i < 57; i++)
            {
                var entry = archive.CreateEntry($"目录/entry-{i:D2}.txt", level);
                entry.LastWriteTime = modified;
                using var writer = new StreamWriter(entry.Open(), new UTF8Encoding(false));
                writer.Write($"{i}:{content}");
            }
            archive.CreateEntry("__MACOSX/ignored.txt");
            archive.CreateEntry("目录/.DS_Store");
            archive.CreateEntry("目录/._entry-00.txt");
        }

        var destination = Path.Combine(_workDir, "extracted");
        var progress = new List<ArchiveTaskProgress>();
        Assert.True(await ExtractAsync(path, destination, onProgress: progress.Add));

        Assert.True(Directory.Exists(Path.Combine(destination, "empty-folder")));
        Assert.Equal(57, Directory.GetFiles(destination, "*", SearchOption.AllDirectories).Length);
        for (int i = 0; i < 57; i++)
        {
            var file = Path.Combine(destination, "目录", $"entry-{i:D2}.txt");
            Assert.Equal($"{i}:{content}", File.ReadAllText(file));
            Assert.Equal(modified.UtcDateTime, File.GetLastWriteTimeUtc(file));
        }
        Assert.Equal(0, progress[0].FractionCompleted);
        Assert.Equal(1, progress[^1].FractionCompleted);
        Assert.True(progress[^1].BytesPerSecond > 0);
        Assert.Equal(progress.OrderBy(p => p.FractionCompleted), progress);
    }

    [Theory]
    [InlineData(false, false)]
    [InlineData(false, true)]
    [InlineData(true, false)]
    [InlineData(true, true)]
    public async Task ExtractsStandardAndZip64WithRelativeOffsets(bool zip64, bool disguised)
    {
        var path = Path.Combine(_workDir, disguised ? "appended.jpg" : "offsets.zip");
        using (var output = File.Create(path))
        using (var writer = new BinaryWriter(output))
        {
            if (disguised)
            {
                writer.Write(new byte[] { 0xFF, 0xD8, 0xFF, 0xE0 });
                writer.Write(new byte[997]);
            }
            WriteEmptyFileZip(writer, zip64);
        }

        var destination = Path.Combine(_workDir, "extracted");
        Assert.True(await ExtractAsync(path, destination));
        var empty = new FileInfo(Path.Combine(destination, "empty.txt"));
        Assert.True(empty.Exists);
        Assert.Equal(0, empty.Length);
        Assert.Equal(DateTime.UnixEpoch.AddSeconds(1_700_000_000), empty.LastWriteTimeUtc);
    }

    [Theory]
    [InlineData("method")]
    [InlineData("invalid-encoding")]
    [InlineData("split")]
    [InlineData("strong-encryption")]
    [InlineData("unix-link")]
    [InlineData("local-header")]
    [InlineData("duplicate-name")]
    public async Task IneligibleArchiveLeavesDestinationUntouched(string problem)
    {
        var path = Path.Combine(_workDir, "ineligible.zip");
        using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
        {
            zip.CreateEntry("valid.txt");
            zip.CreateEntry(problem == "duplicate-name" ? "VALID.TXT" : "other.txt");
        }

        var bytes = File.ReadAllBytes(path);
        int end = bytes.Length - 22;
        int firstCentral = (int)Read32(bytes, end + 16);
        int secondCentral = firstCentral + 46 + Read16(bytes, firstCentral + 28)
            + Read16(bytes, firstCentral + 30) + Read16(bytes, firstCentral + 32);
        int secondLocal = (int)Read32(bytes, secondCentral + 42);
        switch (problem)
        {
            case "method": Write16(bytes, secondCentral + 10, 9); break;
            case "invalid-encoding":
                Write16(bytes, secondCentral + 8, 0);
                bytes[secondCentral + 46] = 0xE9;
                break;
            case "split": Write16(bytes, end + 4, 1); break;
            case "strong-encryption": Write16(bytes, secondCentral + 8, 0x41); break;
            case "unix-link": Write32(bytes, secondCentral + 38, 0xA0000000); break;
            case "local-header": bytes[secondLocal] = 0; break;
        }
        File.WriteAllBytes(path, bytes);

        var destination = Path.Combine(_workDir, "out");
        var codePage = problem == "invalid-encoding" ? CodePageOption.Utf8 : CodePageOption.Auto;
        Assert.False(await ExtractAsync(path, destination, codePage: codePage));
        Assert.False(Directory.Exists(destination));
    }

    [Theory]
    [InlineData("../outside.txt")]
    [InlineData("/outside.txt")]
    [InlineData("C:/outside.txt")]
    [InlineData("file.txt:stream")]
    public async Task RejectsUnsafePathsBeforeCreatingDestination(string unsafeName)
    {
        var path = Path.Combine(_workDir, "unsafe.zip");
        using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
        {
            zip.CreateEntry("valid.txt");
            zip.CreateEntry(unsafeName);
        }

        var destination = Path.Combine(_workDir, "out");
        var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => ExtractAsync(path, destination));
        Assert.Equal(ArchiveEngineErrorKind.UnsupportedOperation, error.Kind);
        Assert.False(Directory.Exists(destination));
    }

    [Fact]
    public async Task CrcFailureRollsBackExtractedFiles()
    {
        var path = Path.Combine(_workDir, "crc.zip");
        using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
        {
            using (var stream = zip.CreateEntry("bad.txt", ZipCompressionLevel.NoCompression).Open()) stream.WriteByte(42);
            zip.CreateEntry("subdir/good.txt");
        }

        var bytes = File.ReadAllBytes(path);
        bytes[LocalDataOffset(bytes, 0)] ^= 1;
        File.WriteAllBytes(path, bytes);

        var destination = Path.Combine(_workDir, "out");
        var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => ExtractAsync(path, destination));
        Assert.Equal(ArchiveEngineErrorKind.CommandFailed, error.Kind);
        Assert.False(Directory.Exists(destination));
    }

    [Fact]
    public async Task ExistingOutputFileSurvivesParallelExtractionFailure()
    {
        var path = Path.Combine(_workDir, "collision.zip");
        using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
        {
            using (var other = zip.CreateEntry("other.bin").Open()) other.Write(new byte[512 * 1024]);
            using (var conflict = zip.CreateEntry("existing.txt").Open()) conflict.WriteByte(42);
        }

        var destination = Directory.CreateDirectory(Path.Combine(_workDir, "out")).FullName;
        var existing = Path.Combine(destination, "existing.txt");
        File.WriteAllText(existing, "original");

        await Assert.ThrowsAsync<IOException>(() => ExtractAsync(path, destination));
        Assert.Equal("original", File.ReadAllText(existing));
        Assert.False(File.Exists(Path.Combine(destination, "other.bin")));
    }

    [Fact]
    public async Task RejectsDeflateStreamWithoutAFinalBlockEvenWhenCrcMatches()
    {
        var path = Path.Combine(_workDir, "truncated.zip");
        using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
        {
            using var stream = zip.CreateEntry("bad.txt", ZipCompressionLevel.Optimal).Open();
            stream.WriteByte(42);
        }

        var bytes = File.ReadAllBytes(path);
        int data = LocalDataOffset(bytes, 0);
        Assert.Equal(8, Read16(bytes, 8));
        Assert.Equal(1, bytes[data] & 1);
        bytes[data] &= 0xFE;
        File.WriteAllBytes(path, bytes);

        var destination = Path.Combine(_workDir, "out");
        var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => ExtractAsync(path, destination));
        Assert.Equal(ArchiveEngineErrorKind.CommandFailed, error.Kind);
        Assert.False(Directory.Exists(destination));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ExtractsMultiChunkZipCryptoOrAes256DeflateAndChecksPasswords(bool aes)
    {
        var path = Path.Combine(_workDir, "secret.zip");
        var source = Path.Combine(_workDir, "secret.bin");
        var content = new byte[1024 * 1024 + 65];
        new Random(832).NextBytes(content);
        for (int i = 0; i < content.Length; i += 2) content[i] = 0;
        File.WriteAllBytes(source, content);
        await CreateEncryptedAsync(path, [source], aes);
        var archive = File.ReadAllBytes(path);
        int packedLength = (int)Read32(archive, 18);
        int encryptionOverhead = aes ? 28 : 12;
        Assert.InRange(packedLength - encryptionOverhead, 512 * 1024 + 1, content.Length - 1);

        Assert.Equal(FastZipVerifyResult.PasswordRequired, await VerifyAsync(path, null));
        Assert.Equal(FastZipVerifyResult.WrongPassword, await VerifyAsync(path, "incorrect"));
        Assert.Equal(FastZipVerifyResult.Verified, await VerifyAsync(path, Password));

        var destination = Path.Combine(_workDir, "out");
        var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => ExtractAsync(path, destination, "incorrect"));
        Assert.Equal(ArchiveEngineErrorKind.WrongPassword, error.Kind);
        Assert.False(Directory.Exists(destination));
        Assert.True(await ExtractAsync(path, destination, Password));
        Assert.Equal(content, File.ReadAllBytes(Path.Combine(destination, "secret.bin")));

        var preview = Path.Combine(_workDir, "preview.bin");
        Assert.True(FastZipExtractor.Shared.TryExtractPreview(path, "secret.bin", preview, Password,
            CodePageOption.Auto, null, (ulong)content.Length, new ArchiveTaskHandle()));
        Assert.Equal(content, File.ReadAllBytes(preview));

        if (aes)
        {
            archive[LocalDataOffset(archive, 0) + packedLength - 1] ^= 1;
            File.WriteAllBytes(path, archive);
            var tamperedDestination = Path.Combine(_workDir, "tampered");
            error = await Assert.ThrowsAsync<ArchiveEngineException>(() => ExtractAsync(path, tamperedDestination, Password));
            Assert.Equal(ArchiveEngineErrorKind.WrongPassword, error.Kind);
            Assert.False(Directory.Exists(tamperedDestination));
        }
    }

    [Theory]
    [InlineData("UEsDBDMAAQBjAM8BiF0AAAAAKQAAABUAAAAHAAsAYWVzLnR4dAGZBwACAEFFAQAAEginsS+3IPXILS0yhKNWnlzKvngc4PbyDjKby/wM+El/FKzbs2NhcC9QSwECPwMzAAEAYwDPAYhdAAAAACkAAAAVAAAABwAvAAAAAAAAACCApIEAAAAAYWVzLnR4dAoAIAAAAAAAAQAYAF0eJADTht0BAAAAAAAAAAAAAAAAAAAAAAGZBwACAEFFAQAAUEsFBgAAAAABAAEAZAAAAFkAAAAAAA==", true)]
    [InlineData("UEsDBDMAAQBjAM8BiF0AAAAALQAAABUAAAAHAAsAYWVzLnR4dAGZBwACAEFFAgAA1AkkCTQwEFC4IDKpx8fGz9cU1TLjuck+73LFzst1Pfpw9QYJSuJrzLg69CIMUEsBAj8DMwABAGMAzwGIXQAAAAAtAAAAFQAAAAcALwAAAAAAAAAggKSBAAAAAGFlcy50eHQKACAAAAAAAAEAGABdHiQA04bdAQAAAAAAAAAAAAAAAAAAAAABmQcAAgBBRQIAAFBLBQYAAAAAAQABAGQAAABdAAAAAAA=", false)]
    public async Task ExtractsAes128AndAes192AndValidatesAe1Crc(string fixture, bool ae1)
    {
        // Stored AES-128 and AES-192 ZIPs generated with 7-Zip and the fixture password.
        var archive = Convert.FromBase64String(fixture);
        int central = (int)Read32(archive, archive.Length - 6);
        if (ae1)
        {
            // AE-1 uses the same ciphertext and MAC, with version 1 and an additional CRC.
            Write16(archive, 30 + Read16(archive, 26) + 4, 1);
            Write16(archive, central + 46 + Read16(archive, central + 28) + 36 + 4, 1);
            Write32(archive, 14, 0xF4A14293);
            Write32(archive, central + 16, 0xF4A14293);
        }

        var path = Path.Combine(_workDir, "aes.zip");
        File.WriteAllBytes(path, archive);
        var destination = Path.Combine(_workDir, "out");
        Assert.Equal(FastZipVerifyResult.Verified, await VerifyAsync(path, Password));
        Assert.True(await ExtractAsync(path, destination, Password));
        Assert.Equal("AES interoperability\n", File.ReadAllText(Path.Combine(destination, "aes.txt")));

        if (ae1)
        {
            archive[14] ^= 1;
            archive[central + 16] ^= 1;
        }
        else
        {
            // Flip the final MAC byte. The two-byte password verifier is unchanged.
            archive[central - 1] ^= 1;
        }
        File.WriteAllBytes(path, archive);
        Assert.Equal(FastZipVerifyResult.WrongPassword, await VerifyAsync(path, Password));
    }

    [Fact]
    public async Task ChecksZipCryptoDescriptorAndCrc()
    {
        // Info-ZIP uses data descriptors for encryption even when the output is seekable.
        const string fixture = "UEsDBAoACQAAAA4CiF13Fq8BIQAAABUAAAAPABwAdHJhZGl0aW9uYWwudHh0VVQJAAOrkhdrq5IXa3V4CwABBPUBAAAEAAAAAK080F4xiBqra16PsAk/TYLlLriOaSGggQevO8Bod1pB6VBLBwh3Fq8BIQAAABUAAABQSwECHgMKAAkAAAAOAohddxavASEAAAAVAAAADwAYAAAAAAAAAAAApIEAAAAAdHJhZGl0aW9uYWwudHh0VVQFAAOrkhdrdXgLAAEE9QEAAAQAAAAAUEsFBgAAAAABAAEAVQAAAHoAAAAAAA==";
        var archive = Convert.FromBase64String(fixture);
        int central = (int)Read32(archive, archive.Length - 6);
        Assert.True((Read16(archive, 6) & 8) != 0);
        var path = Path.Combine(_workDir, "descriptor.zip");
        File.WriteAllBytes(path, archive);

        Assert.Equal(FastZipVerifyResult.Verified, await VerifyAsync(path, Password));
        var destination = Path.Combine(_workDir, "out");
        Assert.True(await ExtractAsync(path, destination, Password));
        Assert.Equal("ZipCrypto descriptor\n", File.ReadAllText(Path.Combine(destination, "traditional.txt")));

        int encryptedData = LocalDataOffset(archive, 0) + 12;
        Assert.True(encryptedData < central);
        archive[encryptedData] ^= 1;
        File.WriteAllBytes(path, archive);
        Assert.Equal(FastZipVerifyResult.WrongPassword, await VerifyAsync(path, Password));
    }

    [Fact]
    public async Task SmartExtractPromptsBeforeStagingAndVerifiersOnlyReadTheSmallestEncryptedFile()
    {
        var path = Path.Combine(_workDir, "secret.zip");
        var large = Path.Combine(_workDir, "large.txt");
        var tiny = Path.Combine(_workDir, "@small[1].txt");
        File.WriteAllText(large, new string('a', 200_000));
        File.WriteAllText(tiny, "small");
        await CreateEncryptedAsync(path, [large, tiny], aes: true);

        var destination = Path.Combine(_workDir, "out");
        var progress = new List<ArchiveTaskProgress>();
        var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => SmartExtractService.Shared.ExtractAsync(
            path, ExtractMode.Here, destinationOverrideParent: destination, onProgress: progress.Add));
        Assert.Equal(ArchiveEngineErrorKind.PasswordRequired, error.Kind);
        Assert.False(Directory.Exists(destination));
        Assert.Empty(progress);

        var bytes = File.ReadAllBytes(path);
        int end = bytes.Length - 22;
        int central = (int)Read32(bytes, end + 16);
        for (int i = 0; i < 2; i++)
        {
            int nameLength = Read16(bytes, central + 28);
            if (Encoding.ASCII.GetString(bytes, central + 46, nameLength) == "large.txt")
            {
                int local = (int)Read32(bytes, central + 42);
                int packedLength = (int)Read32(bytes, central + 20);
                bytes[LocalDataOffset(bytes, local) + packedLength - 1] ^= 1;
                break;
            }
            central += 46 + nameLength + Read16(bytes, central + 30) + Read16(bytes, central + 32);
        }
        File.WriteAllBytes(path, bytes);

        Assert.Equal(FastZipVerifyResult.Verified, await VerifyAsync(path, Password));
        Assert.Equal(FastZipVerifyResult.WrongPassword, await VerifyAsync(path, "incorrect"));
        Assert.Equal(FastZipVerifyResult.Verified, await VerifyAsync(path, Password, CodePageOption.Utf8));

        await SevenZipEngine.Shared.VerifyEntryPasswordAsync(
            path, Path.GetFileName(tiny), Password, CodePageOption.Utf8, null, null, default);
        var wrong = await Assert.ThrowsAsync<ArchiveEngineException>(() => SevenZipEngine.Shared.VerifyEntryPasswordAsync(
            path, Path.GetFileName(tiny), "incorrect", CodePageOption.Utf8, null, null, default));
        Assert.Equal(ArchiveEngineErrorKind.WrongPassword, wrong.Kind);
        var damaged = await Assert.ThrowsAsync<ArchiveEngineException>(() => ExtractAsync(path, destination, Password));
        Assert.Equal(ArchiveEngineErrorKind.WrongPassword, damaged.Kind);
        Assert.False(Directory.Exists(destination));
    }

    [Theory]
    [InlineData(CodePageOption.Auto)]
    [InlineData(CodePageOption.Utf8)]
    public async Task NestedExtractionVerifiesAndRetriesBeforeReportingExtractionProgress(CodePageOption codePage)
    {
        var path = Path.Combine(_workDir, "nested.zip");
        var source = Path.Combine(_workDir, "secret.txt");
        File.WriteAllText(source, "resolved password");
        await CreateEncryptedAsync(path, [source], aes: true);

        var destination = Path.Combine(_workDir, "out");
        var progress = new List<ArchiveTaskProgress>();
        var retries = new List<bool>();
        var result = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
            path, destination, async (name, retry, verify) =>
            {
                Assert.Equal("nested.zip", name);
                Assert.False(Directory.Exists(destination));
                Assert.Empty(progress);
                retries.Add(retry);
                var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => verify("incorrect", default));
                Assert.Equal(ArchiveEngineErrorKind.WrongPassword, error.Kind);
                Assert.Empty(progress);
                await verify(Password, default);
                return Password;
            }, codePage: codePage, onProgress: progress.Add, mode: ExtractMode.Here);

        Assert.Equal(new[] { false }, retries);
        Assert.Equal(1, result.ExtractedFileCount);
        Assert.Equal("resolved password", File.ReadAllText(Path.Combine(destination, "secret.txt")));
        Assert.Equal(0, progress[0].FractionCompleted);
        Assert.Equal(1, progress[^1].FractionCompleted);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task SmartExtractUsesTheArchiveSelectedByTheListing(bool sevenZip)
    {
        var first = Path.Combine(_workDir, sevenZip ? "first.7z" : "first.zip");
        var source = Path.Combine(_workDir, "first.txt");
        File.WriteAllText(source, "first archive");
        await SevenZipEngine.Shared.CreateArchiveAsync([source], new CompressionOptions
        {
            OutputPath = first,
            Format = sevenZip ? OutputArchiveFormat.SevenZip : OutputArchiveFormat.Zip
        });

        var tail = Path.Combine(_workDir, "tail.zip");
        using (var zip = ZipFile.Open(tail, ZipArchiveMode.Create)) zip.CreateEntry("tail.txt");
        using (var output = new FileStream(first, FileMode.Append)) output.Write(File.ReadAllBytes(tail));

        var destination = Path.Combine(_workDir, "out");
        await SmartExtractService.Shared.ExtractAsync(first, ExtractMode.Here, destinationOverrideParent: destination);
        Assert.Equal("first archive", File.ReadAllText(Path.Combine(destination, "first.txt")));
        Assert.False(File.Exists(Path.Combine(destination, "tail.txt")));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task CancellationLeavesNoPayload(bool cancelViaToken)
    {
        var path = Path.Combine(_workDir, "cancel.zip");
        using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
        {
            for (int i = 0; i < 8; i++)
            {
                var entry = zip.CreateEntry($"chunk_{i}.bin", ZipCompressionLevel.NoCompression);
                using var stream = entry.Open();
                stream.Write(new byte[128 * 1024]);
            }
        }

        var destination = Path.Combine(_workDir, "out");
        var handle = new ArchiveTaskHandle();
        using var cancellation = new CancellationTokenSource();
        bool cancelledMidRun = false;
        var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => FastZipExtractor.Shared.TryExtractAllAsync(
            path, destination, null, CodePageOption.Auto, true, 0, handle,
            p =>
            {
                if (p.FractionCompleted == 0)
                {
                    Thread.Sleep(60); // advance past 50ms throttle so first chunk emits mid-extraction progress
                }
                else if (p.FractionCompleted < 1.0)
                {
                    cancelledMidRun = true;
                    if (cancelViaToken) cancellation.Cancel();
                    else handle.Cancel();
                }
            }, cancellation.Token));
        Assert.True(cancelledMidRun);
        Assert.Equal(ArchiveEngineErrorKind.Cancelled, error.Kind);
        Assert.False(Directory.Exists(destination));
    }

    [Fact]
    public void NativeSingleFilePreviewMatchesBackslashSubdirectoryPaths()
    {
        var path = Path.Combine(_workDir, "nested-preview.zip");
        WritePreviewZip(path, "photos/sub/hello.txt", "FAST-BACKSLASH-HIT");
        var outFile = Path.Combine(_workDir, "hit.txt");
        var handle = new ArchiveTaskHandle();

        // Simulate Windows 7z.exe `l -slt` backslash separator output
        bool hit = FastZipExtractor.Shared.TryExtractPreview(
            path, @"photos\sub\hello.txt", outFile,
            password: null, codePage: CodePageOption.Auto,
            explicitType: null, maxBytes: 1024, handle: handle);

        Assert.True(hit);
        Assert.Equal("FAST-BACKSLASH-HIT", File.ReadAllText(outFile));
    }

    [Fact]
    public async Task NativeSingleFilePreviewUsesTheCurrentZipEvenAfterSameSizeReplacement()
    {
        var path = Path.Combine(_workDir, "view.zip");
        WritePreviewZip(path, "first.txt", "ONE");
        var timestamp = File.GetLastWriteTimeUtc(path);
        var initialSize = new FileInfo(path).Length;
        var first = Path.Combine(_workDir, "first-preview.txt");
        await SevenZipEngine.Shared.ExtractSingleFileToTempAsync(path, "first.txt", first, maxOutputBytes: 3);
        Assert.Equal("ONE", File.ReadAllText(first));

        var replacement = Path.Combine(_workDir, "replacement.zip");
        WritePreviewZip(replacement, "later.txt", "TWO");
        Assert.Equal(initialSize, new FileInfo(replacement).Length);
        File.SetLastWriteTimeUtc(replacement, timestamp);
        File.Move(replacement, path, overwrite: true);

        var later = Path.Combine(_workDir, "later-preview.txt");
        await SevenZipEngine.Shared.ExtractSingleFileToTempAsync(path, "later.txt", later, maxOutputBytes: 3);
        Assert.Equal("TWO", File.ReadAllText(later));
    }

    [Fact]
    public async Task LegacyGbkAndShiftJisZipUseFastExtractionAndDeferNativeListing()
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        var gbk = Encoding.GetEncoding(936);
        var sjis = Encoding.GetEncoding(932);

        var gbkPath = Path.Combine(_workDir, "legacy_gbk.zip");
        WriteRawLegacyZip(gbkPath, [
            (gbk.GetBytes("报告/2024年度总结.txt"), "gbk-body"u8.ToArray()),
            (gbk.GetBytes("说明文档.txt"), "readme"u8.ToArray())
        ]);
        var gbkMeta = new ArchiveMetadata(gbkPath, "zip", (ulong)new FileInfo(gbkPath).Length, 0);
        Assert.Null(FastZipExtractor.Shared.TryList(gbkMeta, new ArchiveTaskHandle()));

        var gbkOut = Path.Combine(_workDir, "gbk_out");
        Assert.True(await ExtractAsync(gbkPath, gbkOut, codePage: CodePageOption.Auto));
        Assert.Equal("gbk-body", File.ReadAllText(Path.Combine(gbkOut, "报告", "2024年度总结.txt")));
        Assert.Equal("readme", File.ReadAllText(Path.Combine(gbkOut, "说明文档.txt")));

        var sjisPath = Path.Combine(_workDir, "legacy_sjis.zip");
        WriteRawLegacyZip(sjisPath, [
            (sjis.GetBytes("資料/テスト結果.txt"), "sjis-body"u8.ToArray())
        ]);
        var sjisAutoOut = Path.Combine(_workDir, "sjis_auto_out");
        Assert.True(await ExtractAsync(sjisPath, sjisAutoOut, codePage: CodePageOption.Auto));
        Assert.Equal("sjis-body", File.ReadAllText(Path.Combine(sjisAutoOut, "資料", "テスト結果.txt")));

        var sjisExplicitOut = Path.Combine(_workDir, "sjis_explicit_out");
        Assert.True(await ExtractAsync(sjisPath, sjisExplicitOut, codePage: CodePageOption.ShiftJis));
        Assert.Equal("sjis-body", File.ReadAllText(Path.Combine(sjisExplicitOut, "資料", "テスト結果.txt")));
    }

    private static void WriteRawLegacyZip(string path, IReadOnlyList<(byte[] NameBytes, byte[] Content)> entries)
    {
        using var localStream = new MemoryStream();
        using var localWriter = new BinaryWriter(localStream);
        using var centralStream = new MemoryStream();
        using var centralWriter = new BinaryWriter(centralStream);

        foreach (var (nameBytes, content) in entries)
        {
            uint localOffset = (uint)localStream.Position;
            uint crc = ~FastZipExtractor.UpdateCrc(uint.MaxValue, content);

            localWriter.Write(0x04034B50u);
            localWriter.Write((ushort)20);
            localWriter.Write((ushort)0); // non-UTF8 legacy flag
            localWriter.Write((ushort)0); // Store
            localWriter.Write(0u);
            localWriter.Write(crc);
            localWriter.Write((uint)content.Length);
            localWriter.Write((uint)content.Length);
            localWriter.Write((ushort)nameBytes.Length);
            localWriter.Write((ushort)0);
            localWriter.Write(nameBytes);
            localWriter.Write(content);

            centralWriter.Write(0x02014B50u);
            centralWriter.Write((ushort)20);
            centralWriter.Write((ushort)20);
            centralWriter.Write((ushort)0);
            centralWriter.Write((ushort)0);
            centralWriter.Write(0u);
            centralWriter.Write(crc);
            centralWriter.Write((uint)content.Length);
            centralWriter.Write((uint)content.Length);
            centralWriter.Write((ushort)nameBytes.Length);
            centralWriter.Write((ushort)0);
            centralWriter.Write((ushort)0);
            centralWriter.Write((ushort)0);
            centralWriter.Write((ushort)0);
            centralWriter.Write(0u);
            centralWriter.Write(localOffset);
            centralWriter.Write(nameBytes);
        }

        using var file = File.Create(path);
        using var output = new BinaryWriter(file);
        var locals = localStream.ToArray();
        var centrals = centralStream.ToArray();
        output.Write(locals);
        output.Write(centrals);
        output.Write(0x06054B50u);
        output.Write((ushort)0);
        output.Write((ushort)0);
        output.Write((ushort)entries.Count);
        output.Write((ushort)entries.Count);
        output.Write((uint)centrals.Length);
        output.Write((uint)locals.Length);
        output.Write((ushort)0);
    }

    private static void WritePreviewZip(string path, string entryName, string text)
    {
        using var zip = ZipFile.Open(path, ZipArchiveMode.Create);
        using var content = zip.CreateEntry(entryName, ZipCompressionLevel.NoCompression).Open();
        content.Write(Encoding.ASCII.GetBytes(text));
    }

    private static Task<bool> ExtractAsync(
        string path, string destination, string? password = null, CodePageOption codePage = CodePageOption.Auto,
        Action<ArchiveTaskProgress>? onProgress = null) =>
        FastZipExtractor.Shared.TryExtractAllAsync(path, destination, password, codePage, true, 0, null, onProgress, default);

    private static Task<FastZipVerifyResult> VerifyAsync(string path, string? password, CodePageOption codePage = CodePageOption.Auto) =>
        FastZipExtractor.Shared.TryVerifyPasswordAsync(path, password, codePage, true, default);

    private static Task<string> CreateEncryptedAsync(string path, IReadOnlyList<string> sources, bool aes) =>
        SevenZipEngine.Shared.CreateArchiveAsync(sources, new CompressionOptions
        {
            OutputPath = path,
            Format = OutputArchiveFormat.Zip,
            Password = Password,
            UseAes256 = aes
        });

    private static int LocalDataOffset(byte[] zip, int local) => local + 30 + Read16(zip, local + 26) + Read16(zip, local + 28);
    private static ushort Read16(byte[] data, int offset) => BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(offset));
    private static uint Read32(byte[] data, int offset) => BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(offset));
    private static void Write16(byte[] data, int offset, ushort value) => BinaryPrimitives.WriteUInt16LittleEndian(data.AsSpan(offset), value);
    private static void Write32(byte[] data, int offset, uint value) => BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(offset), value);

    private static void WriteEmptyFileZip(BinaryWriter output, bool zip64)
    {
        long start = output.BaseStream.Position;
        var name = "empty.txt"u8;
        ushort version = (ushort)(zip64 ? 45 : 20);
        uint size = zip64 ? uint.MaxValue : 0;
        output.Write(0x04034B50u);
        output.Write(version);
        output.Write((ushort)0); // flags
        output.Write((ushort)0); // Store
        output.Write(0u); // DOS time and date
        output.Write(0u); // CRC
        output.Write(size);
        output.Write(size);
        output.Write((ushort)name.Length);
        output.Write((ushort)(zip64 ? 20 : 0));
        output.Write(name);
        if (zip64)
        {
            output.Write((ushort)0x0001);
            output.Write((ushort)16);
            output.Write(0UL); // size
            output.Write(0UL); // compressed size
        }

        long centralStart = output.BaseStream.Position - start;
        output.Write(0x02014B50u);
        output.Write(version); // version made by
        output.Write(version);
        output.Write((ushort)0);
        output.Write((ushort)0);
        output.Write(0u);
        output.Write(0u);
        output.Write(size);
        output.Write(size);
        output.Write((ushort)name.Length);
        output.Write((ushort)(zip64 ? 37 : 9));
        output.Write((ushort)0); // comment length
        output.Write((ushort)0); // disk
        output.Write((ushort)0); // internal attributes
        output.Write(0u); // external attributes
        output.Write(size); // local header offset
        output.Write(name);
        if (zip64)
        {
            output.Write((ushort)0x0001);
            output.Write((ushort)24);
            output.Write(0UL);
            output.Write(0UL);
            output.Write(0UL);
        }
        output.Write((ushort)0x5455);
        output.Write((ushort)5);
        output.Write((byte)1);
        output.Write(1_700_000_000);

        long centralEnd = output.BaseStream.Position - start;
        long centralSize = centralEnd - centralStart;
        if (zip64)
        {
            output.Write(0x06064B50u);
            output.Write(52UL); // 44 fixed bytes and an 8-byte extensible sector
            output.Write(version);
            output.Write(version);
            output.Write(0u);
            output.Write(0u);
            output.Write(1UL);
            output.Write(1UL);
            output.Write((ulong)centralSize);
            output.Write((ulong)centralStart);
            output.Write(0UL);
            output.Write(0x07064B50u);
            output.Write(0u);
            output.Write((ulong)centralEnd);
            output.Write(1u);
        }

        output.Write(0x06054B50u);
        output.Write(0u);
        output.Write(zip64 ? ushort.MaxValue : (ushort)1);
        output.Write(zip64 ? ushort.MaxValue : (ushort)1);
        output.Write(zip64 ? uint.MaxValue : (uint)centralSize);
        output.Write(zip64 ? uint.MaxValue : (uint)centralStart);
        output.Write((ushort)0);
    }
}

using ParcelZip.Core.Models;
using ParcelZip.Core.Services;

if (args is ["benchmark-list", var path])
{
    var start = System.Diagnostics.Stopwatch.StartNew();
    var result = await SevenZipEngine.Shared.ListArchiveAsync(path);
    start.Stop();
    using var process = System.Diagnostics.Process.GetCurrentProcess();
    Console.WriteLine(FormattableString.Invariant($"{result.Entries.Count} {start.Elapsed.TotalMilliseconds} {process.PeakWorkingSet64}"));
    return;
}

var folder = args[1];
var archive = args[2];
var format = OutputArchiveFormatExtensions.All.Single(f => f.FileExtension() == args[3]);
var feature = args[5];
var password = feature is "aes" or "classic" or "data" or "header" ? "fixture-2026" : null;
var engine = SevenZipEngine.Shared;
if (args[0] == "create")
{
    await engine.CreateArchiveAsync([folder], new CompressionOptions
    {
        OutputPath = archive, Format = format, Level = (CompressionLevel)int.Parse(args[4]),
        Password = password, EncryptFileNames = feature == "header", UseAes256 = feature != "classic",
        SplitVolumeSizeMB = feature == "split" ? 1 : null, SelfExtracting = feature == "sfx",
        Comment = feature == "comment" ? "测试 café" : null
    });
}
else
{
    if (feature == "header")
    {
        try
        {
            await engine.ListArchiveAsync(archive);
            throw new InvalidDataException("Encrypted filenames visible without a password");
        }
        catch (ArchiveEngineException error) when (ArchivePasswordAttempt.IsPasswordError(error)) { }
    }
    else if (feature == "data")
    {
        var (_, names) = await engine.ListArchiveAsync(archive);
        if (!names.Any(e => e.Name.Normalize() == "画像サンプル.txt"))
            throw new InvalidDataException("Data-only encryption hid the filename");
    }
    var (info, entries) = await engine.ListArchiveAsync(archive, password);
    if (entries.Count == 0 ||
        (password != null && !entries.Any(e => !e.IsDirectory && e.IsEncrypted)) ||
        (feature == "comment" && info.Comment != "测试 café") ||
        (feature == "split" && !info.IsSplitVolume))
        throw new InvalidDataException("Unexpected archive metadata");
    await NestedWorkspaceManager.Shared.RecursiveExtractAsync(archive, folder,
        passwordProvider: (_, _, _) => Task.FromResult<string?>(null), initialPassword: password);
    if (args[0] == "benchmark-extract")
    {
        using var current = System.Diagnostics.Process.GetCurrentProcess();
        Console.WriteLine(current.PeakWorkingSet64);
    }
}

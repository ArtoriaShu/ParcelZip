using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;

namespace ParcelZip.Core.Services;

/// <summary>One archive format ParcelZip can be the default app for (one Windows file extension).</summary>
public sealed record ArchiveFormatInfo(string Id, string Extension, string Label, bool IsCommon)
{
    /// <summary>Localized format name, e.g. "ZIP archive". Resolved on every call so it follows the UI language.</summary>
    public string Description => ArchiveFormatCatalog.Describe(Extension);
}

/// <summary>Effective default-app state of one format, as read back from the system.</summary>
public enum AssociationState
{
    /// <summary>The system confirms ParcelZip is the effective default app.</summary>
    Associated,
    /// <summary>Another app is the effective default.</summary>
    OtherApp,
    /// <summary>ParcelZip has not registered itself as a candidate handler for this format yet.</summary>
    NotRegistered,
    /// <summary>The system has no default app for this format.</summary>
    NoDefault,
    /// <summary>The system could not be queried reliably. Not the same as "not associated".</summary>
    Unknown
}

/// <summary>Per-format outcome of an association operation.</summary>
public enum AssociationOutcome
{
    Registered,
    DefaultConfirmed,
    NeedsUserAction,
    Unchanged,
    Unsupported,
    Failed
}

/// <summary>Result of asking the system who opens a file extension.</summary>
public enum AssociationQueryKind
{
    Found,
    NoAssociation,
    Failed
}

public static class AssociationStateExtensions
{
    public static string WireValue(this AssociationState state) => state switch
    {
        AssociationState.Associated => "associated",
        AssociationState.OtherApp => "other_app",
        AssociationState.NotRegistered => "not_registered",
        AssociationState.NoDefault => "no_default",
        _ => "unknown"
    };

    public static string WireValue(this AssociationOutcome outcome) => outcome switch
    {
        AssociationOutcome.Registered => "registered",
        AssociationOutcome.DefaultConfirmed => "default_confirmed",
        AssociationOutcome.NeedsUserAction => "needs_user_action",
        AssociationOutcome.Unchanged => "unchanged",
        AssociationOutcome.Unsupported => "unsupported",
        _ => "failed"
    };

    /// <summary>
    /// Maps a system read-back to a state. Being the effective default wins over everything;
    /// a missing own registration is reported before any other app, since the user cannot pick
    /// ParcelZip in Windows Settings until it is registered.
    /// </summary>
    public static AssociationState Resolve(AssociationQueryKind query, bool isParcelZip, bool registered) => query switch
    {
        AssociationQueryKind.Found when isParcelZip => AssociationState.Associated,
        _ when !registered => AssociationState.NotRegistered,
        AssociationQueryKind.Found => AssociationState.OtherApp,
        AssociationQueryKind.NoAssociation => AssociationState.NoDefault,
        _ => AssociationState.Unknown
    };
}

/// <summary>
/// The formats the file-association UI manages. Generated from <see cref="SharedConstants.DefaultAssociatedExtensions"/>
/// (the list the app has always registered) and filtered by <see cref="SharedConstants.KnownArchiveExtensions"/>
/// (what the engine opens), so there is no second, diverging hard-coded format list.
/// </summary>
public static class ArchiveFormatCatalog
{
    /// <summary>Suggested formats for new users, intersected with what is actually supported.</summary>
    public static readonly IReadOnlyList<string> CommonExtensions = [".zip", ".7z", ".rar", ".tar", ".gz"];

    public static IReadOnlyList<ArchiveFormatInfo> Formats { get; } = Build();

    private static List<ArchiveFormatInfo> Build()
    {
        var list = new List<ArchiveFormatInfo>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var raw in SharedConstants.DefaultAssociatedExtensions)
        {
            var ext = raw.StartsWith('.') ? raw.ToLowerInvariant() : "." + raw.ToLowerInvariant();
            if (!SharedConstants.KnownArchiveExtensions.Contains(ext.TrimStart('.')) || !seen.Add(ext)) continue;
            list.Add(new ArchiveFormatInfo(
                Id: ext.TrimStart('.'),
                Extension: ext,
                Label: ext.TrimStart('.').ToUpperInvariant(),
                IsCommon: CommonExtensions.Contains(ext, StringComparer.OrdinalIgnoreCase)));
        }
        return list;
    }

    public static ArchiveFormatInfo? Find(string idOrExtension)
    {
        var id = idOrExtension.Trim().TrimStart('.');
        return Formats.FirstOrDefault(f => string.Equals(f.Id, id, StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>Resolves a user selection to catalog formats, dropping unknown ids and duplicates.</summary>
    public static List<ArchiveFormatInfo> Resolve(IEnumerable<string> ids)
    {
        var result = new List<ArchiveFormatInfo>();
        foreach (var id in ids)
        {
            if (Find(id) is { } format && !result.Contains(format)) result.Add(format);
        }
        return result;
    }

    internal static string Describe(string extension) => extension.ToLowerInvariant() switch
    {
        ".zip" or ".zipx" => L10n.F("%@ 压缩包", "ZIP"),
        ".7z" => L10n.F("%@ 压缩包", "7-Zip"),
        ".rar" => L10n.F("%@ 压缩包", "RAR"),
        ".tar" => L10n.S("TAR 归档"),
        ".gz" => L10n.F("%@ 压缩文件", "Gzip"),
        ".bz2" => L10n.F("%@ 压缩文件", "Bzip2"),
        ".xz" => L10n.F("%@ 压缩文件", "XZ"),
        ".zst" => L10n.F("%@ 压缩文件", "Zstandard"),
        ".tgz" => L10n.F("%@ 压缩的 TAR 归档", "Gzip"),
        ".tbz2" => L10n.F("%@ 压缩的 TAR 归档", "Bzip2"),
        ".txz" => L10n.F("%@ 压缩的 TAR 归档", "XZ"),
        ".tzst" => L10n.F("%@ 压缩的 TAR 归档", "Zstandard"),
        ".cbz" => L10n.F("漫画压缩包（%@）", "ZIP"),
        ".cbr" => L10n.F("漫画压缩包（%@）", "RAR"),
        ".cb7" => L10n.F("漫画压缩包（%@）", "7-Zip"),
        ".cbt" => L10n.F("漫画压缩包（%@）", "TAR"),
        ".iso" => L10n.S("光盘映像"),
        ".cab" => L10n.F("%@ 压缩包", "Cabinet"),
        ".lzh" => L10n.F("%@ 压缩包", "LZH"),
        ".arj" => L10n.F("%@ 压缩包", "ARJ"),
        ".wim" => L10n.S("Windows 映像"),
        _ => L10n.F("%@ 压缩包", extension.TrimStart('.').ToUpperInvariant())
    };
}

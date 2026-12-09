using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;
using Microsoft.Win32;
using ParcelZip.Core.Localization;

namespace ParcelZip.Core.Services;

public sealed record AssociationStatusItem(
    ArchiveFormatInfo Format,
    AssociationState State,
    string? DefaultAppName,
    bool Registered,
    bool RegistrationHealthy);

public sealed record AssociationOperationItem(string FormatId, AssociationOutcome Outcome, string? Detail = null);

public sealed record AssociationRequestResult(
    IReadOnlyList<AssociationOperationItem> Items,
    bool OpenedSystemSettings,
    IReadOnlyList<AssociationStatusItem> Status);

public sealed record FileAssociationCapabilities(
    bool CanRequestDefaults,
    bool RequiresSystemConfirmation,
    bool SupportsAppDefaultsPage,
    string RegistrationScope);

/// <summary>
/// Per-user (HKCU) file-association management for the unpackaged desktop app.
/// Registers ParcelZip as a candidate handler, reads the effective default back through the Shell
/// (AssocQueryString honours UserChoice), and hands formats another app holds to Windows Settings.
/// It never writes UserChoice, never touches other apps' registrations and never runs on its own:
/// every call comes from an explicit user action.
/// </summary>
[SupportedOSPlatform("windows")]
public static class FileAssociationService
{
    public const string ProgId = "ParcelZip.Archive";
    public const string RegisteredApplicationName = "ParcelZip";
    private const string CapabilitiesPath = @"Software\ParcelZip\Capabilities";
    private const string ClassesRoot = @"Software\Classes\";
    private const string ApplicationsKeyName = "ParcelZip.exe";
    /// <summary>Per-user defaults another app had set (no UserChoice) before the user picked ParcelZip; restored on uninstall.</summary>
    private const string PreviousDefaultsPath = @"Software\ParcelZip\PreviousDefaults";

    private const int ShcneAssocChanged = 0x08000000;
    private const uint ShcnfIdList = 0x0000;
    private const uint AssocfNoTruncate = 0x00000020;
    private const int AssocStrExecutable = 2;
    private const int AssocStrFriendlyAppName = 4;
    private const int AssocStrProgId = 20;
    private const int HResultNoAssociation = unchecked((int)0x80070483);

    [DllImport("shell32.dll")]
    private static extern void SHChangeNotify(int wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2);

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode, EntryPoint = "AssocQueryStringW")]
    private static extern int AssocQueryString(uint flags, int str, string pszAssoc, string? pszExtra, StringBuilder? pszOut, ref uint pcchOut);

    public static IReadOnlyList<ArchiveFormatInfo> GetSupportedFormats() => ArchiveFormatCatalog.Formats;

    public static FileAssociationCapabilities GetCapabilities() => new(
        CanRequestDefaults: true,
        // Since Windows 8 a format another app holds through UserChoice can only be switched by the user.
        RequiresSystemConfirmation: true,
        // The app-specific Default Apps page (registeredAppUser=) exists on Windows 11.
        SupportsAppDefaultsPage: Environment.OSVersion.Version.Build >= 22000,
        RegistrationScope: "user");

    // ---------------------------------------------------------------- query

    public static IReadOnlyList<AssociationStatusItem> QueryAssociations(string exePath, IEnumerable<ArchiveFormatInfo>? formats = null)
    {
        var fullExe = SafeFullPath(exePath);
        bool progIdHealthy = IsProgIdCommandHealthy(fullExe);
        var list = new List<AssociationStatusItem>();
        foreach (var format in formats ?? ArchiveFormatCatalog.Formats)
        {
            list.Add(QueryOne(format, fullExe, progIdHealthy));
        }
        return list;
    }

    private static AssociationStatusItem QueryOne(ArchiveFormatInfo format, string fullExe, bool progIdHealthy)
    {
        var ext = format.Extension;
        var (kind, progId) = Query(AssocStrProgId, ext);
        string? appName = null;
        string? executable = null;
        if (kind == AssociationQueryKind.Found)
        {
            appName = Query(AssocStrFriendlyAppName, ext).Value;
            executable = Query(AssocStrExecutable, ext).Value;
            // With no app chosen, the Shell resolves to the "Pick an app" (OpenWith.exe) prompt: that is no default.
            if (IsOpenWithPrompt(executable))
            {
                kind = AssociationQueryKind.NoAssociation;
                appName = null;
                executable = null;
            }
        }

        bool viaProgId = string.Equals(progId, ProgId, StringComparison.OrdinalIgnoreCase)
            || string.Equals(progId, $@"Applications\{ApplicationsKeyName}", StringComparison.OrdinalIgnoreCase);
        bool viaExecutable = !string.IsNullOrEmpty(executable)
            && string.Equals(SafeFullPath(executable), fullExe, StringComparison.OrdinalIgnoreCase);
        bool isParcelZip = viaProgId || viaExecutable;

        bool registered = IsRegisteredCandidate(ext);
        var state = AssociationStateExtensions.Resolve(kind, isParcelZip, registered);
        // ParcelZip is the default but its command points elsewhere (moved portable copy, old install): needs repair.
        bool healthy = !viaProgId || (progIdHealthy && (executable is null || viaExecutable));
        if (state == AssociationState.Associated) appName = "ParcelZip";
        return new AssociationStatusItem(format, state, appName, registered, healthy);
    }

    public static bool IsOpenWithPrompt(string? executable) =>
        !string.IsNullOrWhiteSpace(executable)
        && string.Equals(Path.GetFileName(executable.Trim().Trim('"')), "OpenWith.exe", StringComparison.OrdinalIgnoreCase);

    private static (AssociationQueryKind Kind, string? Value) Query(int what, string ext)
    {
        try
        {
            uint len = 1024;
            var sb = new StringBuilder((int)len);
            int hr = AssocQueryString(AssocfNoTruncate, what, ext, null, sb, ref len);
            if (hr == 0)
            {
                var value = sb.ToString();
                return string.IsNullOrWhiteSpace(value) ? (AssociationQueryKind.NoAssociation, null) : (AssociationQueryKind.Found, value);
            }
            return hr == HResultNoAssociation ? (AssociationQueryKind.NoAssociation, null) : (AssociationQueryKind.Failed, null);
        }
        catch
        {
            return (AssociationQueryKind.Failed, null);
        }
    }

    private static bool IsRegisteredCandidate(string ext)
    {
        try
        {
            using var prog = Registry.CurrentUser.OpenSubKey($@"{ClassesRoot}{ProgId}\shell\open\command");
            if (prog?.GetValue(null) is not string) return false;
            using var owp = Registry.CurrentUser.OpenSubKey($@"{ClassesRoot}{ext}\OpenWithProgids");
            if (owp is null || !owp.GetValueNames().Contains(ProgId, StringComparer.OrdinalIgnoreCase)) return false;
            using var caps = Registry.CurrentUser.OpenSubKey($@"{CapabilitiesPath}\FileAssociations");
            return string.Equals(caps?.GetValue(ext) as string, ProgId, StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    private static bool IsProgIdCommandHealthy(string fullExe)
    {
        try
        {
            using var cmd = Registry.CurrentUser.OpenSubKey($@"{ClassesRoot}{ProgId}\shell\open\command");
            if (cmd?.GetValue(null) is not string command) return true; // not registered: nothing to repair
            var target = ExtractExecutable(command);
            return target is not null
                && File.Exists(target)
                && string.Equals(SafeFullPath(target), fullExe, StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    /// <summary>Returns the executable of a registry command line such as <c>"C:\x\ParcelZip.exe" "%1"</c>.</summary>
    public static string? ExtractExecutable(string command)
    {
        var trimmed = command.Trim();
        if (trimmed.Length == 0) return null;
        if (trimmed[0] == '"')
        {
            int end = trimmed.IndexOf('"', 1);
            return end > 1 ? trimmed[1..end] : null;
        }
        int space = trimmed.IndexOf(' ');
        return space > 0 ? trimmed[..space] : trimmed;
    }

    // ---------------------------------------------------------------- registration

    /// <summary>
    /// Registers ParcelZip as a candidate handler for every supported format (ProgID, Open With,
    /// Capabilities and RegisteredApplications). Idempotent; never changes which app is the default.
    /// </summary>
    public static IReadOnlyList<AssociationOperationItem> EnsureRegistration(string exePath)
    {
        var fullExe = SafeFullPath(exePath);
        var formats = ArchiveFormatCatalog.Formats;
        try
        {
            var iconSpec = $"\"{fullExe}\",0";
            var openCommand = $"\"{fullExe}\" \"%1\"";

            using (var progKey = Registry.CurrentUser.CreateSubKey($"{ClassesRoot}{ProgId}"))
            {
                progKey.SetValue(null, "ParcelZip Archive");
                using var iconKey = progKey.CreateSubKey("DefaultIcon");
                iconKey.SetValue(null, iconSpec);
                using var cmdKey = progKey.CreateSubKey(@"shell\open\command");
                cmdKey.SetValue(null, openCommand);
            }

            using (var appKey = Registry.CurrentUser.CreateSubKey($@"{ClassesRoot}Applications\{ApplicationsKeyName}"))
            {
                appKey.SetValue("FriendlyAppName", "ParcelZip");
                using var cmdKey = appKey.CreateSubKey(@"shell\open\command");
                cmdKey.SetValue(null, openCommand);
                using var supportedKey = appKey.CreateSubKey("SupportedTypes");
                foreach (var f in formats) supportedKey.SetValue(f.Extension, string.Empty);
            }

            using (var capKey = Registry.CurrentUser.CreateSubKey(CapabilitiesPath))
            {
                capKey.SetValue("ApplicationName", "ParcelZip");
                capKey.SetValue("ApplicationDescription", "Fast native archive manager for Windows");
                capKey.SetValue("ApplicationIcon", iconSpec);
                using var assocKey = capKey.CreateSubKey("FileAssociations");
                foreach (var f in formats) assocKey.SetValue(f.Extension, ProgId);
            }
            using (var regApps = Registry.CurrentUser.CreateSubKey(@"Software\RegisteredApplications"))
            {
                regApps.SetValue(RegisteredApplicationName, CapabilitiesPath);
            }

            foreach (var f in formats)
            {
                // Add ourselves next to other apps' candidates; never remove theirs.
                using var owp = Registry.CurrentUser.CreateSubKey($@"{ClassesRoot}{f.Extension}\OpenWithProgids");
                owp.SetValue(ProgId, Array.Empty<byte>(), RegistryValueKind.None);
            }

            NotifyShell();
            return formats.Select(f => new AssociationOperationItem(f.Id, AssociationOutcome.Registered)).ToList();
        }
        catch (Exception ex)
        {
            return formats.Select(f => new AssociationOperationItem(f.Id, AssociationOutcome.Failed, ex.Message)).ToList();
        }
    }

    /// <summary>
    /// Makes ParcelZip the default for the selected formats where Windows allows an app to do so
    /// (no user choice recorded yet), and reports every format another app holds through UserChoice
    /// as <see cref="AssociationOutcome.NeedsUserAction"/>. Every result comes from a read-back.
    /// </summary>
    public static AssociationRequestResult RequestDefaultAssociations(IEnumerable<string> formatIds, string exePath, bool openSettingsWhenNeeded)
    {
        var fullExe = SafeFullPath(exePath);
        var selected = ArchiveFormatCatalog.Resolve(formatIds);
        var items = new List<AssociationOperationItem>();
        if (selected.Count == 0)
        {
            return new AssociationRequestResult(items, false, QueryAssociations(fullExe));
        }

        var registration = EnsureRegistration(fullExe);
        if (registration.Any(r => r.Outcome == AssociationOutcome.Failed))
        {
            var reason = registration.First(r => r.Outcome == AssociationOutcome.Failed).Detail;
            items.AddRange(selected.Select(f => new AssociationOperationItem(f.Id, AssociationOutcome.Failed, reason)));
            return new AssociationRequestResult(items, false, QueryAssociations(fullExe));
        }

        var before = QueryAssociations(fullExe, selected).ToDictionary(s => s.Format.Id, StringComparer.OrdinalIgnoreCase);
        var wrote = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var failures = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var format in selected)
        {
            var prior = before[format.Id];
            if (prior.State == AssociationState.Associated) continue;
            if (HasForeignUserChoice(format.Extension)) continue;
            try
            {
                using var extKey = Registry.CurrentUser.CreateSubKey($"{ClassesRoot}{format.Extension}");
                if (extKey.GetValue(null) is string previous && !string.IsNullOrWhiteSpace(previous) && !IsOwnProgId(previous))
                {
                    // Keep the other app's per-user default so uninstall can put it back.
                    using var backup = Registry.CurrentUser.CreateSubKey(PreviousDefaultsPath);
                    if (backup.GetValue(format.Extension) is null) backup.SetValue(format.Extension, previous);
                }
                extKey.SetValue(null, ProgId);
                wrote.Add(format.Id);
            }
            catch (Exception ex)
            {
                failures[format.Id] = ex.Message;
            }
        }
        if (wrote.Count > 0) NotifyShell();

        var after = QueryAssociations(fullExe, selected).ToDictionary(s => s.Format.Id, StringComparer.OrdinalIgnoreCase);
        foreach (var format in selected)
        {
            var prior = before[format.Id];
            var now = after[format.Id];
            if (failures.TryGetValue(format.Id, out var error))
            {
                items.Add(new AssociationOperationItem(format.Id, AssociationOutcome.Failed, error));
            }
            else if (now.State == AssociationState.Associated)
            {
                items.Add(new AssociationOperationItem(format.Id,
                    prior.State == AssociationState.Associated ? AssociationOutcome.Unchanged : AssociationOutcome.DefaultConfirmed));
            }
            else if (now.State == AssociationState.Unknown)
            {
                items.Add(new AssociationOperationItem(format.Id, AssociationOutcome.Failed, L10n.S("无法读取系统当前的默认应用。")));
            }
            else
            {
                items.Add(new AssociationOperationItem(format.Id, AssociationOutcome.NeedsUserAction, now.DefaultAppName));
            }
        }

        bool opened = false;
        if (openSettingsWhenNeeded && items.Any(i => i.Outcome == AssociationOutcome.NeedsUserAction))
        {
            opened = OpenSystemAssociationSettings();
        }
        return new AssociationRequestResult(items, opened, QueryAssociations(fullExe));
    }

    private static bool IsOwnProgId(string progId) =>
        string.Equals(progId, ProgId, StringComparison.OrdinalIgnoreCase)
        || string.Equals(progId, $@"Applications\{ApplicationsKeyName}", StringComparison.OrdinalIgnoreCase);

    /// <summary>A user choice recorded for another app (hash-protected; only Windows Settings may change it).</summary>
    private static bool HasForeignUserChoice(string ext)
    {
        const string root = @"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\";
        // UserChoice keeps ProgId as a value; newer builds' UserChoiceLatest may keep it in a ProgId subkey.
        foreach (var path in new[] { "UserChoice", "UserChoiceLatest", @"UserChoiceLatest\ProgId" })
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(root + ext + "\\" + path);
                if (key?.GetValue("ProgId") is string progId && !string.IsNullOrWhiteSpace(progId) && !IsOwnProgId(progId))
                {
                    return true;
                }
            }
            catch { }
        }
        return false;
    }

    /// <summary>
    /// Rewrites ParcelZip's own registrations with the current executable path (after the app moved
    /// or was updated). Never changes which app is the default and never touches other apps' keys.
    /// </summary>
    public static IReadOnlyList<AssociationOperationItem> RepairRegistration(string exePath)
    {
        var fullExe = SafeFullPath(exePath);
        var items = EnsureRegistration(fullExe).ToList();
        RepairClassicMenuCommands(fullExe);
        return items;
    }

    /// <summary>Points existing classic Explorer menu verbs at the current executable, if they are registered.</summary>
    public static bool RepairClassicMenuCommands(string exePath)
    {
        var fullExe = SafeFullPath(exePath);
        bool changed = false;
        foreach (var root in new[] { $@"{ClassesRoot}*\shell\ParcelZip\shell", $@"{ClassesRoot}Directory\shell\ParcelZip\shell" })
        {
            try
            {
                using var verbs = Registry.CurrentUser.OpenSubKey(root, writable: false);
                if (verbs is null) continue;
                foreach (var verb in verbs.GetSubKeyNames())
                {
                    using var cmd = Registry.CurrentUser.OpenSubKey($@"{root}\{verb}\command", writable: true);
                    if (cmd?.GetValue(null) is not string command) continue;
                    var target = ExtractExecutable(command);
                    if (target is null || string.Equals(SafeFullPath(target), fullExe, StringComparison.OrdinalIgnoreCase)) continue;
                    var rest = command.Trim();
                    rest = rest.StartsWith('"') ? rest[(rest.IndexOf('"', 1) + 1)..] : rest[target.Length..];
                    cmd.SetValue(null, $"\"{fullExe}\"{rest}");
                    changed = true;
                }
                using var parent = Registry.CurrentUser.OpenSubKey(root[..^"\\shell".Length], writable: true);
                if (parent?.GetValue("Icon") is string) parent.SetValue("Icon", $"\"{fullExe}\",0");
            }
            catch { }
        }
        if (changed) NotifyShell();
        return changed;
    }

    /// <summary>
    /// Opens Windows Settings at ParcelZip's own Default Apps page where supported, else the Default Apps list.
    /// </summary>
    public static bool OpenSystemAssociationSettings()
    {
        var uris = GetCapabilities().SupportsAppDefaultsPage
            ? new[] { $"ms-settings:defaultapps?registeredAppUser={Uri.EscapeDataString(RegisteredApplicationName)}", "ms-settings:defaultapps" }
            : new[] { "ms-settings:defaultapps" };
        foreach (var uri in uris)
        {
            try
            {
                Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true });
                return true;
            }
            catch { }
        }
        return false;
    }

    /// <summary>
    /// Uninstall cleanup: removes only what ParcelZip owns. Extension root keys, other apps' Open With
    /// entries and the user's recorded choices stay untouched; an extension whose per-user default
    /// still names our ProgID gets that value cleared so it falls back to the system default.
    /// </summary>
    public static void RemoveOwnedRegistrations()
    {
        var previousDefaults = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            using var backup = Registry.CurrentUser.OpenSubKey(PreviousDefaultsPath);
            foreach (var name in backup?.GetValueNames() ?? [])
            {
                if (backup!.GetValue(name) is string value && !string.IsNullOrWhiteSpace(value)) previousDefaults[name] = value;
            }
        }
        catch { }

        foreach (var f in ArchiveFormatCatalog.Formats)
        {
            try
            {
                using var owp = Registry.CurrentUser.OpenSubKey($@"{ClassesRoot}{f.Extension}\OpenWithProgids", writable: true);
                owp?.DeleteValue(ProgId, throwOnMissingValue: false);
            }
            catch { }
            try
            {
                using var ext = Registry.CurrentUser.OpenSubKey($"{ClassesRoot}{f.Extension}", writable: true);
                if (ext?.GetValue(null) is string current && string.Equals(current, ProgId, StringComparison.OrdinalIgnoreCase))
                {
                    // Put back the per-user default another app had, if that app is still registered; else fall back to the system default.
                    if (previousDefaults.TryGetValue(f.Extension, out var previous) && ProgIdExists(previous))
                    {
                        ext.SetValue(null, previous);
                    }
                    else
                    {
                        ext.DeleteValue(string.Empty, throwOnMissingValue: false);
                    }
                }
            }
            catch { }
        }
        try { Registry.CurrentUser.DeleteSubKeyTree($"{ClassesRoot}{ProgId}", throwOnMissingSubKey: false); } catch { }
        try { Registry.CurrentUser.DeleteSubKeyTree($@"{ClassesRoot}Applications\{ApplicationsKeyName}", throwOnMissingSubKey: false); } catch { }
        try { Registry.CurrentUser.DeleteSubKeyTree(@"Software\ParcelZip", throwOnMissingSubKey: false); } catch { }
        try
        {
            using var regApps = Registry.CurrentUser.OpenSubKey(@"Software\RegisteredApplications", writable: true);
            regApps?.DeleteValue(RegisteredApplicationName, throwOnMissingValue: false);
        }
        catch { }
        NotifyShell();
    }

    private static bool ProgIdExists(string progId)
    {
        try
        {
            using var user = Registry.CurrentUser.OpenSubKey(ClassesRoot + progId);
            if (user is not null) return true;
            using var machine = Registry.ClassesRoot.OpenSubKey(progId);
            return machine is not null;
        }
        catch
        {
            return false;
        }
    }

    private static void NotifyShell()
    {
        try { SHChangeNotify(ShcneAssocChanged, ShcnfIdList, IntPtr.Zero, IntPtr.Zero); } catch { }
    }

    private static string SafeFullPath(string path)
    {
        try { return Path.GetFullPath(path.Trim().Trim('"')); }
        catch { return path; }
    }
}

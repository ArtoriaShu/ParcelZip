using System.Text.Json;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Services;

namespace ParcelZip.App;

/// <summary>
/// Bridge methods shared by the first-run onboarding and the Settings pages: file associations,
/// Explorer menu state and onboarding progress. The WebUI never touches the registry itself.
/// </summary>
public sealed partial class WebBridge
{
    private static string CurrentExecutablePath =>
        Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "ParcelZip.exe");

    private async Task<(bool Handled, object? Result)> TryDispatchIntegrationAsync(string method, JsonElement p)
    {
        switch (method)
        {
            case "assocQuery":
                return (true, await Task.Run(() => BuildAssociationDto(
                    FileAssociationService.QueryAssociations(CurrentExecutablePath))));

            case "assocApply":
            {
                var ids = GetStringArray(p, "formatIds");
                bool openSettings = GetBool(p, "openSettings", fallback: true);
                var result = await Task.Run(() =>
                    FileAssociationService.RequestDefaultAssociations(ids, CurrentExecutablePath, openSettings));
                return (true, new
                {
                    results = result.Items.Select(BuildOutcomeDto).ToList(),
                    openedSystemSettings = result.OpenedSystemSettings,
                    association = BuildAssociationDto(result.Status)
                });
            }

            case "assocRepair":
            {
                var items = await Task.Run(() => FileAssociationService.RepairRegistration(CurrentExecutablePath));
                var status = await Task.Run(() => FileAssociationService.QueryAssociations(CurrentExecutablePath));
                bool failed = items.Any(i => i.Outcome == AssociationOutcome.Failed);
                return (true, new
                {
                    success = !failed,
                    message = failed
                        ? L10n.F("修复注册信息失败：%@", items.First(i => i.Outcome == AssociationOutcome.Failed).Detail ?? string.Empty)
                        : L10n.S("已修复 ParcelZip 的注册信息，默认应用未被更改。"),
                    association = BuildAssociationDto(status)
                });
            }

            case "assocOpenSettings":
                return (true, new { opened = FileAssociationService.OpenSystemAssociationSettings() });

            case "integrationState":
                return (true, await BuildIntegrationDtoAsync());

            case "onboardingSave":
            {
                var status = OnboardingPolicy.ParseStatus(GetString(p, "status")) ?? OnboardingStatus.InProgress;
                OnboardingDraft? draft = null;
                if (p.ValueKind == JsonValueKind.Object && p.TryGetProperty("draft", out var d) && d.ValueKind == JsonValueKind.Object)
                {
                    draft = d.Deserialize<OnboardingDraft>(JsonOptions);
                }
                AppSettingsStore.Shared.UpdateOnboarding(status, GetString(p, "lastStep"), draft);
                return (true, BuildOnboardingDto(shouldShow: false));
            }

            case "onboardingState":
                return (true, BuildOnboardingDto(shouldShow: false));

            default:
                return (false, null);
        }
    }

    /// <summary>Onboarding info for <c>init</c>; auto-show is granted to the first window of a normal launch only.</summary>
    private static object BuildOnboardingLaunchDto()
    {
        var snapshot = AppSettingsStore.Shared.Onboarding;
        bool show = OnboardingPolicy.ShouldAutoShow(snapshot.Status, launchedWithRequest: false)
            && OnboardingLaunchGate.TryConsume();
        return BuildOnboardingDto(show);
    }

    private static object BuildOnboardingDto(bool shouldShow)
    {
        var s = AppSettingsStore.Shared.Onboarding;
        return new
        {
            status = s.Status.WireValue(),
            version = s.Version,
            lastStep = s.LastStep,
            draft = s.Draft,
            shouldShow,
            platform = "windows"
        };
    }

    private static object BuildAssociationDto(IReadOnlyList<AssociationStatusItem> status)
    {
        var caps = FileAssociationService.GetCapabilities();
        return new
        {
            capabilities = new
            {
                canRequestDefaults = caps.CanRequestDefaults,
                requiresSystemConfirmation = caps.RequiresSystemConfirmation,
                supportsAppDefaultsPage = caps.SupportsAppDefaultsPage,
                registrationScope = caps.RegistrationScope
            },
            associatedCount = status.Count(s => s.State == AssociationState.Associated),
            total = status.Count,
            commonIds = ArchiveFormatCatalog.Formats.Where(f => f.IsCommon).Select(f => f.Id).ToList(),
            formats = status.Select(s => new
            {
                id = s.Format.Id,
                label = s.Format.Label,
                extensions = new[] { s.Format.Extension },
                description = s.Format.Description,
                isCommon = s.Format.IsCommon,
                state = s.State.WireValue(),
                defaultApp = s.DefaultAppName,
                registered = s.Registered,
                healthy = s.RegistrationHealthy
            }).ToList()
        };
    }

    private static object BuildOutcomeDto(AssociationOperationItem item) => new
    {
        id = item.FormatId,
        outcome = item.Outcome.WireValue(),
        detail = item.Detail
    };

    private static async Task<object> BuildIntegrationDtoAsync()
    {
        var status = await ShellIntegrationService.GetStatusAsync();
        // "modern" = the SparsePackage IExplorerCommand is registered (Win11 top-level menu, always one "ParcelZip"
        // submenu); "classic" = HKCU shell verbs (submenu or flat). Enabling modern removes the classic verbs, so the
        // two never coexist. Only classic honours menuStyle; the WebUI disables "flat" while mode === "modern".
        string mode = !status.IsEnabled ? "none" : status.IsModern ? "modern" : "classic";
        bool isWin11 = Environment.OSVersion.Version.Build >= 22000;
        var style = AppSettingsStore.Shared.ExplorerMenuStyle == ExplorerMenuStyle.Flat ? "flat" : "submenu";
        return new
        {
            explorer = new
            {
                isEnabled = status.IsEnabled,
                mode,
                statusMessage = status.StatusMessage,
                modernAvailable = status.SparsePackageAvailable,
                isWindows11 = isWin11,
                menuStyle = style,
                // The style that is actually in effect (modern ignores a saved "flat" preference).
                effectiveMenuStyle = mode == "modern" ? "submenu" : style,
                menuStyleConfigurable = mode != "modern"
            }
        };
    }
}

/// <summary>
/// Grants the onboarding auto-show to exactly one window, and only when the process started without
/// a file, Explorer command or forwarded request. Any request arriving first cancels it for this launch.
/// </summary>
internal static class OnboardingLaunchGate
{
    private const int Undecided = 0, Eligible = 1, Closed = 2;
    private static int _state = Undecided;

    public static void MarkNormalLaunch() => Interlocked.CompareExchange(ref _state, Eligible, Undecided);

    public static void Close() => Interlocked.Exchange(ref _state, Closed);

    public static bool TryConsume() => Interlocked.CompareExchange(ref _state, Closed, Eligible) == Eligible;
}

namespace ParcelZip.Core.Services;

/// <summary>First-run onboarding progress, stored per OS user in settings.json.</summary>
public enum OnboardingStatus
{
    NotStarted,
    InProgress,
    Completed,
    Skipped
}

/// <summary>
/// Choices made inside the onboarding that are not applied yet. A draft is only a memory of the
/// user's picks so an interrupted onboarding can resume; it never means a setting took effect.
/// </summary>
public sealed class OnboardingDraft
{
    public List<string>? AssociationSelection { get; set; }
    public bool? EnableExplorerMenu { get; set; }
    public string? ExplorerMenuStyle { get; set; }
    public string? Theme { get; set; }
    public string? DoubleClickArchiveAction { get; set; }
}

public sealed record OnboardingSnapshot(OnboardingStatus Status, int Version, string? LastStep, OnboardingDraft? Draft);

public static class OnboardingPolicy
{
    /// <summary>Bump only when the onboarding gains content existing users must see; completed users are never re-prompted.</summary>
    public const int CurrentVersion = 1;

    public static readonly IReadOnlyList<string> StepIds = ["welcome", "associations", "integration", "preferences", "done"];

    public static string WireValue(this OnboardingStatus status) => status switch
    {
        OnboardingStatus.InProgress => "in_progress",
        OnboardingStatus.Completed => "completed",
        OnboardingStatus.Skipped => "skipped",
        _ => "not_started"
    };

    public static OnboardingStatus? ParseStatus(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "not_started" => OnboardingStatus.NotStarted,
        "in_progress" => OnboardingStatus.InProgress,
        "completed" => OnboardingStatus.Completed,
        "skipped" => OnboardingStatus.Skipped,
        _ => null
    };

    /// <summary>
    /// Decides the status of a settings file that has no (or an unreadable) onboarding status.
    /// Anyone with any earlier ParcelZip footprint is an existing user and is migrated to
    /// <see cref="OnboardingStatus.Skipped"/>; only a profile with no trace at all is new.
    /// A missing field alone never makes someone a new user.
    /// </summary>
    public static OnboardingStatus Migrate(string? storedStatus, bool settingsFileExisted, bool hasLegacyFootprint)
    {
        if (ParseStatus(storedStatus) is { } parsed) return parsed;
        return settingsFileExisted || hasLegacyFootprint ? OnboardingStatus.Skipped : OnboardingStatus.NotStarted;
    }

    /// <summary>
    /// Auto-show only on a normal launch (no file, Explorer command or other request to serve first)
    /// and only while the onboarding was never finished or skipped.
    /// </summary>
    public static bool ShouldAutoShow(OnboardingStatus status, bool launchedWithRequest) =>
        !launchedWithRequest && status is OnboardingStatus.NotStarted or OnboardingStatus.InProgress;

    public static string? NormalizeStep(string? step) =>
        step is not null && StepIds.Contains(step) ? step : null;
}

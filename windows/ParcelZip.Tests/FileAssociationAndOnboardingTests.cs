using ParcelZip.Core.Constants;
using ParcelZip.Core.Services;
using Xunit;

namespace ParcelZip.Tests;

public sealed class FileAssociationAndOnboardingTests
{
    [Fact]
    public void Catalog_OnlyOffersEngineSupportedFormats_WithoutDuplicates()
    {
        var formats = ArchiveFormatCatalog.Formats;
        Assert.NotEmpty(formats);
        Assert.Equal(formats.Count, formats.Select(f => f.Id).Distinct(StringComparer.OrdinalIgnoreCase).Count());
        foreach (var f in formats)
        {
            Assert.StartsWith(".", f.Extension);
            Assert.Contains(f.Id, SharedConstants.KnownArchiveExtensions);
            Assert.False(string.IsNullOrWhiteSpace(f.Description));
        }
        // Generated from the list the app always registered, not a second hand-written list.
        Assert.Equal(
            SharedConstants.DefaultAssociatedExtensions.Select(e => e.ToLowerInvariant()).Distinct(),
            formats.Select(f => f.Extension));
    }

    [Fact]
    public void Catalog_CommonFormats_AreTheSuggestedIntersection()
    {
        var common = ArchiveFormatCatalog.Formats.Where(f => f.IsCommon).Select(f => f.Id).ToHashSet();
        Assert.Equal(new HashSet<string> { "zip", "7z", "rar", "tar", "gz" }, common);
    }

    [Fact]
    public void Catalog_Resolve_DropsUnknownIdsAndDuplicates()
    {
        var resolved = ArchiveFormatCatalog.Resolve(["zip", ".ZIP", "nope", "7z", "exe"]);
        Assert.Equal(["zip", "7z"], resolved.Select(f => f.Id).ToArray());
    }

    [Theory]
    [InlineData(AssociationQueryKind.Found, true, true, AssociationState.Associated)]
    [InlineData(AssociationQueryKind.Found, true, false, AssociationState.Associated)]
    [InlineData(AssociationQueryKind.Found, false, true, AssociationState.OtherApp)]
    [InlineData(AssociationQueryKind.Found, false, false, AssociationState.NotRegistered)]
    [InlineData(AssociationQueryKind.NoAssociation, false, true, AssociationState.NoDefault)]
    [InlineData(AssociationQueryKind.Failed, false, true, AssociationState.Unknown)]
    [InlineData(AssociationQueryKind.Failed, false, false, AssociationState.NotRegistered)]
    public void AssociationState_IsResolvedFromSystemReadBack(AssociationQueryKind query, bool isParcelZip, bool registered, AssociationState expected)
    {
        Assert.Equal(expected, AssociationStateExtensions.Resolve(query, isParcelZip, registered));
    }

    [Fact]
    public void AssociationWireValues_AreStable()
    {
        Assert.Equal("associated", AssociationState.Associated.WireValue());
        Assert.Equal("other_app", AssociationState.OtherApp.WireValue());
        Assert.Equal("not_registered", AssociationState.NotRegistered.WireValue());
        Assert.Equal("no_default", AssociationState.NoDefault.WireValue());
        Assert.Equal("unknown", AssociationState.Unknown.WireValue());
        Assert.Equal("needs_user_action", AssociationOutcome.NeedsUserAction.WireValue());
        Assert.Equal("default_confirmed", AssociationOutcome.DefaultConfirmed.WireValue());
    }

    [Theory]
    [InlineData("\"C:\\Program Files\\ParcelZip\\ParcelZip.exe\" \"%1\"", "C:\\Program Files\\ParcelZip\\ParcelZip.exe")]
    [InlineData("\"D:\\工具\\Parcel Zip\\ParcelZip.exe\" --command open \"%1\"", "D:\\工具\\Parcel Zip\\ParcelZip.exe")]
    [InlineData("C:\\Tools\\ParcelZip.exe \"%1\"", "C:\\Tools\\ParcelZip.exe")]
    [InlineData("C:\\Tools\\ParcelZip.exe", "C:\\Tools\\ParcelZip.exe")]
    [InlineData("   ", null)]
    public void ExtractExecutable_HandlesQuotesSpacesAndUnicode(string command, string? expected)
    {
        Assert.Equal(expected, FileAssociationService.ExtractExecutable(command));
    }

    [Theory]
    [InlineData(@"C:\Windows\System32\OpenWith.exe", true)]
    [InlineData("\"C:\\WINDOWS\\system32\\openwith.EXE\"", true)]
    [InlineData(@"C:\Program Files\Bandizip\Bandizip.exe", false)]
    [InlineData(null, false)]
    public void PickAnAppPrompt_IsNotTreatedAsADefaultApp(string? executable, bool expected)
    {
        Assert.Equal(expected, FileAssociationService.IsOpenWithPrompt(executable));
    }

    [Theory]
    [InlineData(null, false, false, OnboardingStatus.NotStarted)]
    [InlineData(null, true, false, OnboardingStatus.Skipped)]
    [InlineData(null, false, true, OnboardingStatus.Skipped)]
    [InlineData("garbage", true, true, OnboardingStatus.Skipped)]
    [InlineData("in_progress", true, true, OnboardingStatus.InProgress)]
    [InlineData("completed", false, false, OnboardingStatus.Completed)]
    [InlineData("skipped", false, false, OnboardingStatus.Skipped)]
    [InlineData("not_started", true, true, OnboardingStatus.NotStarted)]
    public void Onboarding_MigratesExistingUsersInsteadOfReOnboarding(string? stored, bool settingsFileExisted, bool legacyFootprint, OnboardingStatus expected)
    {
        Assert.Equal(expected, OnboardingPolicy.Migrate(stored, settingsFileExisted, legacyFootprint));
    }

    [Theory]
    [InlineData(OnboardingStatus.NotStarted, false, true)]
    [InlineData(OnboardingStatus.InProgress, false, true)]
    [InlineData(OnboardingStatus.NotStarted, true, false)]
    [InlineData(OnboardingStatus.InProgress, true, false)]
    [InlineData(OnboardingStatus.Completed, false, false)]
    [InlineData(OnboardingStatus.Skipped, false, false)]
    public void Onboarding_AutoShowsOnlyOnNormalLaunchWhileUnfinished(OnboardingStatus status, bool launchedWithRequest, bool expected)
    {
        Assert.Equal(expected, OnboardingPolicy.ShouldAutoShow(status, launchedWithRequest));
    }

    [Fact]
    public void Onboarding_StatusRoundTripsAndStepsAreValidated()
    {
        foreach (var status in Enum.GetValues<OnboardingStatus>())
        {
            Assert.Equal(status, OnboardingPolicy.ParseStatus(status.WireValue()));
        }
        Assert.Equal("associations", OnboardingPolicy.NormalizeStep("associations"));
        Assert.Null(OnboardingPolicy.NormalizeStep("../../evil"));
        Assert.Null(OnboardingPolicy.NormalizeStep(null));
    }

    /// <summary>Read-only query against the real Windows Shell: every format gets a state, nothing is written.</summary>
    [Fact]
    public void QueryAssociations_ReadsRealSystemStateWithoutWriting()
    {
        if (!OperatingSystem.IsWindows()) return;
        var exe = Path.Combine(AppContext.BaseDirectory, "ParcelZip.exe");
        var status = FileAssociationService.QueryAssociations(exe);
        Assert.Equal(ArchiveFormatCatalog.Formats.Count, status.Count);
        Assert.All(status, s => Assert.True(Enum.IsDefined(s.State)));
        // .zip always has an effective handler on desktop Windows (Explorer's compressed folders at least).
        var zip = status.First(s => s.Format.Id == "zip");
        Assert.NotEqual(AssociationState.Unknown, zip.State);
    }
}

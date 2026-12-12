using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;

namespace ParcelZip.App;

public sealed partial class WebBridge
{
    // Host windows share the same WinForms UI thread. Remove closed windows immediately.
    private static readonly HashSet<WebBridge> OpenBridges = [];
    private readonly List<ExtractionJob> _jobs = [];
    private readonly CancellationTokenSource _windowClosing = new();

    private sealed class ExtractionJob
    {
        public Guid Id { get; } = Guid.NewGuid();
        public required string Name { get; init; }
        public required Func<Task<string?>> Run { get; init; }
        public CancellationTokenSource Stop { get; } = new();
        public string State { get; set; } = "queued";
        public string? Output { get; set; }
        public string? Error { get; set; }
    }

    private async Task EnqueueExtractionAsync(Func<Task<string?>> run)
    {
        var frame = _vm.CurrentFrame;
        if (frame == null) return;
        var metadata = _vm.Metadata;
        var file = new FileInfo(frame.ArchivePath);
        var size = file.Length;
        var modified = file.LastWriteTimeUtc;
        var job = new ExtractionJob
        {
            Name = frame.DisplayName,
            Run = () =>
            {
                file.Refresh();
                if (!ReferenceEquals(frame, _vm.CurrentFrame) || !ReferenceEquals(metadata, _vm.Metadata) ||
                    !file.Exists || file.Length != size || file.LastWriteTimeUtc != modified)
                    throw new IOException(L10n.S("文件已改变，请重新打开"));
                return run();
            }
        };
        await RunQueuedJobAsync(job);
    }

    private async Task RunQueuedJobAsync(ExtractionJob job)
    {
        _jobs.Insert(0, job);
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(_windowClosing.Token, job.Stop.Token);
        try
        {
            using (await ArchiveWriter.AcquireAsync(token: linked.Token))
            {
                linked.Token.ThrowIfCancellationRequested();
                job.State = "running";
                _vm.LastExtractionCancelled = false;
                job.Output = await job.Run();
                job.State = job.Output != null ? "done" :
                    _vm.LastExtractionCancelled || linked.IsCancellationRequested ? "cancelled" : "failed";
            }
        }
        catch (OperationCanceledException) { job.State = "cancelled"; }
        catch (Exception ex) { job.Error = ex.Message; job.State = "failed"; _vm.ShowToast(ex.Message); }
        finally
        {
            job.Stop.Dispose();
            foreach (var old in _jobs.Where(j => j.State is not ("queued" or "running")).Skip(30).ToArray())
                _jobs.Remove(old);
        }
    }

    private sealed record JobSummary(Guid Id, string Name, string State, string? Output,
        string? Error, double? Fraction, bool CanRetry);

    private static readonly List<ExternalJob> External = [];

    // Shell operations and creation sheets can outlive a specific WebView. Retain
    // only their display information, never the command, source paths or password.
    internal sealed class ExternalJob : IDisposable
    {
        internal readonly Guid Id = Guid.NewGuid();
        internal readonly string Name;
        internal string State = "queued";
        internal string? Output;
        internal ArchiveTaskHandle? Handle;
        internal volatile ArchiveTaskProgress? Progress;

        internal ExternalJob(string name, ArchiveTaskHandle handle)
        {
            Name = name;
            Handle = handle;
            lock (External) External.Insert(0, this);
        }

        internal void Complete(string path)
        {
            Output = path;
            State = "done";
        }

        public void Dispose()
        {
            lock (External)
            {
                if (State is "queued" or "running" or "password")
                    State = Handle?.IsCancelled == true ? "cancelled" : "failed";
                Handle = null;
                Progress = null;
                foreach (var stale in External.Where(j => j.Handle == null).Skip(30).ToArray())
                    External.Remove(stale);
            }
        }
    }

    private object BrowserJobs()
    {
        var rows = OpenBridges.SelectMany(bridge => bridge._jobs.Select(job => new JobSummary(
            job.Id, job.Name,
            job.State == "running" && !bridge._pendingPasswords.IsEmpty ? "password" : job.State,
            job.Output, job.Error, job.State == "running" ? bridge._vm.ActiveTask?.FractionCompleted : null,
            job.State == "failed"))).ToList();
        lock (External)
            rows.AddRange(External.Select(j => new JobSummary(j.Id, j.Name, j.State, j.Output,
                null, j.Progress?.FractionCompleted, false)));
        return rows.OrderBy(row => row.State is "queued" or "running" or "password" ? 0 : 1).ToArray();
    }

    private string? _chosenDirectory;

    private async Task<object> SpaceSummaryAsync()
    {
        var directory = _chosenDirectory ?? Path.GetDirectoryName(_vm.ArchiveStack.FirstOrDefault()?.ArchivePath) ?? "";
        var size = _vm.IncludedSize;
        var recursive = _vm.CanQuickRecursiveUnpack;
        return await Task.Run(() =>
        {
            var workspace = NestedWorkspaceManager.Shared;
            var destination = workspace.CheckDiskSpace(size ?? 0, directory);
            var scratch = workspace.CheckDiskSpace(recursive ? size ?? 0 : 0);
            return (object)new {
                directory, recursive,
                insufficient = size > 0 && !(recursive ? scratch : destination).IsSufficient,
                temporaryEstimate = recursive ? size.HasValue ? "≥ " + ByteCountFormatter.Format(size.Value) : "—" : "0 B",
                size = size.HasValue ? ByteCountFormatter.Format(size.Value) : "—",
                available = directory.Length == 0 ? "—" : ByteCountFormatter.Format(destination.AvailableBytes),
                temporary = ByteCountFormatter.Format(scratch.AvailableBytes)
            };
        });
    }
}

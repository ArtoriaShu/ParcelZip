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

    private object BrowserJobs() => OpenBridges.SelectMany(bridge => bridge._jobs.Select(job => new
    {
        job.Id, job.Name, job.Output, job.Error,
        State = job.State == "running" && !bridge._pendingPasswords.IsEmpty ? "password" : job.State,
        Fraction = job.State == "running" ? bridge._vm.ActiveTask?.FractionCompleted : null
    })).ToArray();

    private async Task<object> SpaceSummaryAsync()
    {
        var directory = Path.GetDirectoryName(_vm.ArchiveStack.FirstOrDefault()?.ArchivePath) ?? "";
        var size = _vm.LogicalSize;
        return await Task.Run(() =>
        {
            var workspace = NestedWorkspaceManager.Shared;
            return (object)new {
                directory,
                size = size.HasValue ? ByteCountFormatter.Format(size.Value) : "—",
                available = directory.Length == 0 ? "—" : ByteCountFormatter.Format(workspace.CheckDiskSpace(0, directory).AvailableBytes),
                temporary = ByteCountFormatter.Format(workspace.CheckDiskSpace(0).AvailableBytes)
            };
        });
    }
}

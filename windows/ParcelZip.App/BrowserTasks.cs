using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;

namespace ParcelZip.App;

public sealed partial class WebBridge
{
    // Only one queued extraction writes at a time across windows of this process.
    private static readonly SemaphoreSlim ExtractionLane = new(1, 1);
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
            await ExtractionLane.WaitAsync(linked.Token);
            try
            {
                linked.Token.ThrowIfCancellationRequested();
                job.State = "running";
                _vm.LastExtractionCancelled = false;
                job.Output = await job.Run();
                job.State = job.Output != null ? "done" :
                    _vm.LastExtractionCancelled || linked.IsCancellationRequested ? "cancelled" : "failed";
            }
            finally { ExtractionLane.Release(); }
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

    private object BrowserJobs() => _jobs.Select(j => new { j.Id, j.Name, j.State, j.Error, j.Output }).ToArray();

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

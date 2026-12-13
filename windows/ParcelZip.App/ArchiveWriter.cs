using ParcelZip.Core.Constants;
using ParcelZip.Core.Services;

namespace ParcelZip.App;

/// A process-wide async queue with a per-user file lease for separate shell launches.
internal sealed class ArchiveWriter : IDisposable
{
    private static readonly SemaphoreSlim Lane = new(1, 1);
    private readonly FileStream _lease;
    private int _disposed;
    private ArchiveWriter(FileStream lease) => _lease = lease;

    public static async Task<ArchiveWriter> AcquireAsync(ArchiveTaskHandle? handle = null,
        CancellationToken token = default)
    {
        using var waiting = CancellationTokenSource.CreateLinkedTokenSource(token);
        var turn = Lane.WaitAsync(waiting.Token);
        while (!turn.IsCompleted)
        {
            if (handle?.IsCancelled == true) waiting.Cancel();
            await Task.WhenAny(turn, Task.Delay(80));
        }
        try { await turn; }
        catch (OperationCanceledException) { handle?.CheckCancellation(); throw; }
        try
        {
            var directory = SharedConstants.SharedConfigDirectory;
            Directory.CreateDirectory(directory);
            var path = Path.Combine(directory, "writer.lock");
            while (true)
            {
                handle?.CheckCancellation();
                token.ThrowIfCancellationRequested();
                try
                {
                    return new ArchiveWriter(new FileStream(path, FileMode.OpenOrCreate,
                        FileAccess.ReadWrite, FileShare.None));
                }
                catch (IOException ex) when ((ex.HResult & 0xffff) == 32)
                {
                    await Task.Delay(80, token);
                }
            }
        }
        catch
        {
            Lane.Release();
            throw;
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        try { _lease.Dispose(); }
        finally { Lane.Release(); }
    }
}

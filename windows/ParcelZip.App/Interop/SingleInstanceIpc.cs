using System.IO.Pipes;
using System.Text;
using ParcelZip.Core.Constants;

namespace ParcelZip.App.Interop;

/// <summary>
/// Named-pipe single-instance IPC bridge so Explorer context menu commands and double-clicked archives
/// forward cleanly to an already-running ParcelZip instance.
/// </summary>
public sealed class SingleInstanceIpc : IDisposable
{
    private readonly CancellationTokenSource _cts = new();
    private Task? _listenTask;
    private int _disposed;

    public event Action<ExplorerCommandPayload>? CommandReceived;

    public static bool TryForwardToRunningInstance(ExplorerCommandPayload payload, int timeoutMs = 450)
    {
        try
        {
            using var client = new NamedPipeClientStream(
                ".",
                SharedConstants.NamedPipeName,
                PipeDirection.Out,
                PipeOptions.CurrentUserOnly);
            client.Connect(timeoutMs);
            // Pass on any activation rights from Explorer before the running instance handles the command.
            Win32InteropHelper.GrantForegroundToPipeServer(client.SafePipeHandle);
            var bytes = Encoding.UTF8.GetBytes(payload.ToJson());
            client.Write(bytes, 0, bytes.Length);
            client.Flush();
            return true;
        }
        catch
        {
            return false;
        }
    }

    public void StartListening()
    {
        _listenTask = Task.Run(ListenLoopAsync);
    }

    private async Task ListenLoopAsync()
    {
        var token = _cts.Token;
        while (!token.IsCancellationRequested)
        {
            NamedPipeServerStream? server = null;
            try
            {
                server = new NamedPipeServerStream(
                    SharedConstants.NamedPipeName,
                    PipeDirection.In,
                    NamedPipeServerStream.MaxAllowedServerInstances,
                    PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);

                await server.WaitForConnectionAsync(token).ConfigureAwait(false);
                // Hand off the connected client so rapid Explorer commands never hit ERROR_PIPE_BUSY
                // and a slow/stalled client's 5s timeout can never terminate the accept loop.
                var connected = server;
                server = null;
                _ = Task.Run(() => ReadClientAsync(connected, token), CancellationToken.None);
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested)
            {
                break;
            }
            catch (OperationCanceledException)
            {
                continue;
            }
            catch (ObjectDisposedException)
            {
                break;
            }
            catch
            {
                try { await Task.Delay(150, token).ConfigureAwait(false); }
                catch (OperationCanceledException) { break; }
            }
            finally
            {
                if (server is not null)
                {
                    try { await server.DisposeAsync().ConfigureAwait(false); } catch { }
                }
            }
        }
    }

    private async Task ReadClientAsync(NamedPipeServerStream server, CancellationToken shutdownToken)
    {
        try
        {
            await using (server.ConfigureAwait(false))
            {
                using var readCts = CancellationTokenSource.CreateLinkedTokenSource(shutdownToken);
                readCts.CancelAfter(TimeSpan.FromSeconds(5));
                using var reader = new StreamReader(server, Encoding.UTF8, leaveOpen: true);
                var sb = new StringBuilder();
                var buf = new char[4096];
                int total = 0;
                const int maxChars = 4 * 1024 * 1024;
                while (total < maxChars)
                {
                    int n = await reader.ReadAsync(buf.AsMemory(0, buf.Length), readCts.Token).ConfigureAwait(false);
                    if (n <= 0) break;
                    sb.Append(buf, 0, n);
                    total += n;
                }
                var json = sb.ToString();
                if (!string.IsNullOrWhiteSpace(json) && ExplorerCommandPayload.FromJson(json) is { } payload)
                {
                    CommandReceived?.Invoke(payload);
                }
            }
        }
        catch
        {
            // Ignore malformed, timed-out, or aborted client payloads without affecting the listener.
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        try { _cts.Cancel(); } catch { }
        try { _listenTask?.Wait(250); } catch { }
        try { _cts.Dispose(); } catch { }
    }
}

using System.IO.Pipes;
using System.Text;
using ParcelZip.Core.Constants;

namespace ParcelZip.App.Interop;

/// <summary>
/// Named-pipe single-instance IPC bridge so Explorer context menu commands and double-clicked archives
/// forward cleanly to an already-running ParcelZip instance.
/// </summary>
/// <remarks>
/// Wire protocol (v1, backward compatible): the client writes one UTF-8 JSON payload terminated by <c>'\n'</c>
/// (JSON never contains a raw newline) and then reads the server reply. The server answers with
/// <see cref="AckLine"/> only after the command was accepted into the UI queue, so a client that sees no ACK
/// (primary exiting, pipe torn down, timeout) knows the request was NOT taken and must fall back. Legacy clients
/// that write the JSON and close without a terminator are still parsed at EOF; their ACK write simply fails.
/// </remarks>
public sealed class SingleInstanceIpc : IDisposable
{
    public const string AckLine = "OK";
    private const byte Terminator = (byte)'\n';
    private const int MaxPayloadBytes = 4 * 1024 * 1024;

    private readonly CancellationTokenSource _cts = new();
    private Task? _listenTask;
    private int _disposed;

    /// <summary>
    /// Accepts a received command. Returns <c>true</c> once the command is queued for handling (the client is then
    /// acknowledged) or <c>false</c> when this instance can no longer take it (the client must fall back).
    /// </summary>
    public Func<ExplorerCommandPayload, bool>? CommandHandler { get; set; }

    public static bool TryForwardToRunningInstance(ExplorerCommandPayload payload, int timeoutMs = 450, int ackTimeoutMs = 2500)
    {
        try
        {
            using var client = new NamedPipeClientStream(
                ".",
                SharedConstants.NamedPipeName,
                PipeDirection.InOut,
                PipeOptions.CurrentUserOnly | PipeOptions.Asynchronous);
            client.Connect(timeoutMs);
            // Pass on any activation rights from Explorer before the running instance handles the command.
            Win32InteropHelper.GrantForegroundToPipeServer(client.SafePipeHandle);
            var bytes = Encoding.UTF8.GetBytes(payload.ToJson() + "\n");
            client.Write(bytes, 0, bytes.Length);
            client.Flush();

            // Only an explicit ACK counts as delivered: a primary that is tearing down drops the pipe without one.
            var ack = new byte[16];
            int read = 0;
            using var ackCts = new CancellationTokenSource(ackTimeoutMs);
            while (read < ack.Length)
            {
                int n = client.ReadAsync(ack.AsMemory(read), ackCts.Token).AsTask().GetAwaiter().GetResult();
                if (n <= 0) break;
                read += n;
                if (Array.IndexOf(ack, Terminator, 0, read) >= 0) break;
            }
            var reply = Encoding.ASCII.GetString(ack, 0, read).Trim();
            return string.Equals(reply, AckLine, StringComparison.Ordinal);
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
                    PipeDirection.InOut,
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
                using var buffer = new MemoryStream();
                var chunk = new byte[4096];
                bool terminated = false;
                while (buffer.Length < MaxPayloadBytes)
                {
                    int n = await server.ReadAsync(chunk.AsMemory(0, chunk.Length), readCts.Token).ConfigureAwait(false);
                    if (n <= 0) break;
                    int nl = Array.IndexOf(chunk, Terminator, 0, n);
                    buffer.Write(chunk, 0, nl >= 0 ? nl : n);
                    if (nl >= 0)
                    {
                        terminated = true;
                        break;
                    }
                }
                var json = Encoding.UTF8.GetString(buffer.GetBuffer(), 0, (int)buffer.Length);
                if (string.IsNullOrWhiteSpace(json) || ExplorerCommandPayload.FromJson(json) is not { } payload) return;
                if (shutdownToken.IsCancellationRequested) return;
                if (CommandHandler?.Invoke(payload) != true) return;

                // Legacy clients close right after writing; the ACK is only meaningful for framed clients.
                if (!terminated || !server.IsConnected) return;
                var ack = Encoding.ASCII.GetBytes(AckLine + "\n");
                await server.WriteAsync(ack, readCts.Token).ConfigureAwait(false);
                await server.FlushAsync(readCts.Token).ConfigureAwait(false);
                try { server.WaitForPipeDrain(); } catch { }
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

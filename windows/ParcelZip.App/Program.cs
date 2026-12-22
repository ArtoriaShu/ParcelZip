using ParcelZip.App.Interop;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;

namespace ParcelZip.App;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();

        if (args.Any(a => string.Equals(a, "--uninstall-cleanup", StringComparison.OrdinalIgnoreCase)))
        {
            _ = ShellIntegrationService.DisableExplorerContextMenuAsync().GetAwaiter().GetResult();
            // First: it reads the saved previous defaults under Software\ParcelZip before that key is removed.
            FileAssociationService.RemoveOwnedRegistrations();
            ShellIntegrationService.UnregisterFileAssociationsPerUser();
            PreviewCacheManager.Shared.ClearCache();
            NestedWorkspaceManager.Shared.ClearInactiveScratchDirectories();
            WindowsPathSanitizer.SafeDeleteDirectory(Path.Combine(SharedConstants.SharedConfigDirectory, "WebView2Data"));
            WindowsPathSanitizer.SafeDeleteDirectory(Path.Combine(Path.GetTempPath(), "ParcelZip", "type-icons"));
            return;
        }

        // Explorer path lists (%TEMP%\pz-cmd-*.txt) stay on disk until this launch's request is safely owned by
        // some instance: deleted after an acknowledged forward or once this process becomes the primary.
        var deferredListFiles = new List<string>();
        var initialCommand = ExplorerCommandPayload.FromCommandLineArgs(args, deferredListFiles);
        var forwardPayload = initialCommand ?? new ExplorerCommandPayload(ExplorerCommandAction.Open, Array.Empty<string>());

        void DeleteDeferredListFiles()
        {
            foreach (var f in deferredListFiles) ExplorerCommandPayload.DeleteOwnedTempListFile(f);
            deferredListFiles.Clear();
        }

        using var instanceMutex = new Mutex(
            initiallyOwned: true,
            name: @"Local\ParcelZip.SingleInstance.Mutex.v1",
            createdNew: out bool isPrimary);

        if (!isPrimary)
        {
            // The primary may be in its exit window: it stops acknowledging, releases the mutex and quits. Every
            // failed (un-ACKed) forward therefore also tries to take the mutex over and serve the request itself.
            for (int attempt = 0; attempt < 6 && !isPrimary; attempt++)
            {
                if (SingleInstanceIpc.TryForwardToRunningInstance(forwardPayload, timeoutMs: 350))
                {
                    DeleteDeferredListFiles();
                    return;
                }
                isPrimary = TryAcquireInstanceMutex(instanceMutex, 0);
                if (!isPrimary) Thread.Sleep(120);
            }
            // Last chance: a primary that is still tearing down releases the mutex within moments.
            if (!isPrimary) isPrimary = TryAcquireInstanceMutex(instanceMutex, 1500);
            if (!isPrimary)
            {
                // Keep the path list on disk (the stale-temp sweep removes it after 24 h) rather than lose it silently.
                return;
            }
        }

        DeleteDeferredListFiles();
        _ = AppSettingsStore.Shared;

        Task.Run(() => NestedWorkspaceManager.Shared.SweepAbandonedWorkspacesOnLaunch());
        Task.Run(StaleTempFileSweeper.SweepOnLaunch);

        bool mutexReleased = false;
        void ReleaseMutexEarly()
        {
            if (mutexReleased) return;
            mutexReleased = true;
            try { instanceMutex.ReleaseMutex(); } catch { }
        }

        try
        {
            Application.Run(new ParcelZipAppContext(initialCommand, ReleaseMutexEarly));
        }
        finally
        {
            ReleaseMutexEarly();
        }
    }

    private static bool TryAcquireInstanceMutex(Mutex mutex, int timeoutMs)
    {
        try
        {
            return mutex.WaitOne(timeoutMs);
        }
        catch (AbandonedMutexException)
        {
            // The previous primary died without releasing it; ownership was still transferred to us.
            return true;
        }
        catch
        {
            return false;
        }
    }
}

/// <summary>
/// Removes ParcelZip temp leftovers (Explorer path lists, 7-Zip list files, stdin password files) that a crash or
/// forced shutdown left behind. Only files untouched for more than 24 hours are removed, so live launches are never hit.
/// </summary>
internal static class StaleTempFileSweeper
{
    private static readonly string[] Patterns = ["pz-cmd-*.txt", "pz-list-*.txt", "pz-stdin-*"];

    public static void SweepOnLaunch()
    {
        try
        {
            var tempDir = Path.GetTempPath();
            var cutoff = DateTime.UtcNow - TimeSpan.FromHours(24);
            foreach (var pattern in Patterns)
            {
                IEnumerable<string> files;
                try { files = Directory.EnumerateFiles(tempDir, pattern, SearchOption.TopDirectoryOnly); }
                catch { continue; }
                foreach (var file in files)
                {
                    try
                    {
                        var info = new FileInfo(file);
                        if ((info.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                        if (info.LastWriteTimeUtc < cutoff) info.Delete();
                    }
                    catch { }
                }
            }
        }
        catch { }
    }
}

public sealed class ParcelZipAppContext : ApplicationContext
{
    public static ParcelZipAppContext Instance { get; private set; } = null!;

    private readonly List<HostWindow> _windows = new();
    private readonly SingleInstanceIpc _ipc = new();
    private readonly Control _marshalControl = new();
    private readonly Action? _onReleaseInstanceMutex;
    private bool _userOpenedWindow;
    private int _activeHeadlessOps;
    private CancellationTokenSource? _headlessExitCts;
    private volatile bool _isShuttingDown;
    // Guards the handoff between the pipe thread accepting a command and the UI thread deciding to exit:
    // once a command is counted here it was ACKed to its sender and must run, so exit is called off.
    private readonly object _ipcGate = new();
    private int _pendingIpcCommands;

    public ParcelZipAppContext(ExplorerCommandPayload? initialCommand, Action? onReleaseInstanceMutex = null)
    {
        Instance = this;
        _onReleaseInstanceMutex = onReleaseInstanceMutex;
        // Force creation of a hidden message-only HWND on the WinForms STA thread so IPC and async
        // continuations can safely marshal onto the UI thread even during headless direct-extract runs.
        _ = _marshalControl.Handle;

        _ipc.CommandHandler = AcceptIpcCommand;
        _ipc.StartListening();

        if (TryStartHeadlessDirectExtract(initialCommand))
        {
            return;
        }

        _userOpenedWindow = true;
        // Onboarding may only appear on a normal launch; a cold start from a file or Explorer command serves that request first.
        if (initialCommand is null) OnboardingLaunchGate.MarkNormalLaunch();
        else OnboardingLaunchGate.Close();
        var first = CreateNewWindow();
        first.Show();

        if (initialCommand is not null)
        {
            _ = DispatchCommandSafelyAsync(first, initialCommand);
        }
    }

    /// <summary>Runs <paramref name="action"/> on the UI thread. Returns false when it could not be scheduled.</summary>
    private bool MarshalToUi(Action action)
    {
        if (_isShuttingDown || _marshalControl.IsDisposed || !_marshalControl.IsHandleCreated) return false;
        try
        {
            if (_marshalControl.InvokeRequired) _marshalControl.BeginInvoke(action);
            else action();
            return true;
        }
        catch
        {
            return false;
        }
    }

    /// <summary>
    /// Pipe-thread entry for forwarded commands. Returning true makes the IPC layer ACK the sender, so a command is
    /// only accepted when it is guaranteed to reach <see cref="HandleIncomingIpcCommand"/>; during shutdown it is
    /// refused and the sender takes over the instance mutex instead.
    /// </summary>
    private bool AcceptIpcCommand(ExplorerCommandPayload payload)
    {
        lock (_ipcGate)
        {
            if (_isShuttingDown || _marshalControl.IsDisposed || !_marshalControl.IsHandleCreated) return false;
            _pendingIpcCommands++;
        }
        void Run()
        {
            lock (_ipcGate) _pendingIpcCommands--;
            HandleIncomingIpcCommand(payload);
        }
        try
        {
            _marshalControl.BeginInvoke((Action)Run);
            return true;
        }
        catch
        {
            lock (_ipcGate) _pendingIpcCommands--;
            return false;
        }
    }

    private static ExtractMode? ResolveDirectExtractMode(DoubleClickArchiveAction action) => action switch
    {
        DoubleClickArchiveAction.SmartExtract => ExtractMode.Smart,
        DoubleClickArchiveAction.ExtractToFolder => ExtractMode.ToNamedFolder,
        _ => null
    };

    private static (List<string> Archives, List<string> Sources) ClassifyDirectOpenPaths(IReadOnlyList<string> paths)
    {
        var rawArchives = new List<string>();
        var sources = new List<string>();
        foreach (var p in paths)
        {
            if (File.Exists(p) && (SharedConstants.IsKnownArchivePath(p) || PolyglotDetector.QuickDetect(p) is not null))
            {
                rawArchives.Add(p);
            }
            else if (File.Exists(p) || Directory.Exists(p))
            {
                sources.Add(p);
            }
        }
        return (SharedConstants.PrimaryVolumes(rawArchives).ToList(), sources);
    }

    private bool TryStartHeadlessDirectExtract(ExplorerCommandPayload? payload)
    {
        if (payload is null || payload.Paths.Count == 0)
            return false;

        if (payload is { Action: ExplorerCommandAction.Open, IsDirectFileOpen: true })
        {
            if (ResolveDirectExtractMode(AppSettingsStore.Shared.DoubleClickArchiveAction) is not { } directMode)
                return false;
            var (archives, sources) = ClassifyDirectOpenPaths(payload.Paths);
            if (archives.Count == 0 || sources.Count > 0)
                return false;
            _ = RunHeadlessDirectExtractAsync(archives, directMode);
            return true;
        }

        ExtractMode? shellExtractMode = payload.Action switch
        {
            ExplorerCommandAction.SmartExtract => ExtractMode.Smart,
            ExplorerCommandAction.ExtractHere => ExtractMode.Here,
            ExplorerCommandAction.ExtractToFolder => ExtractMode.ToNamedFolder,
            _ => null
        };
        if (shellExtractMode is not null)
        {
            var archives = SharedConstants.PrimaryVolumes(payload.Paths).ToList();
            if (archives.Count == 0) return false;
            _ = RunHeadlessDirectExtractAsync(archives, shellExtractMode);
            return true;
        }

        return false;
    }

    private void HandleIncomingIpcCommand(ExplorerCommandPayload payload)
    {
        _headlessExitCts?.Cancel();
        // A request that arrives before the first window booted cancels this launch's onboarding; one that
        // arrives while onboarding is open pauses it (progress is kept) so the file is never blocked.
        // A bare relaunch (no paths) only brings the window forward and leaves onboarding alone.
        if (payload.Paths.Count > 0)
        {
            OnboardingLaunchGate.Close();
            foreach (var w in _windows) w.Bridge.PushEvent("onboardingSuspend", null);
        }

        // Double-click direct extract & Explorer quick extract always run via the compact floating HUD
        // instead of popping up or hijacking the full 1280×760 main workspace window.
        if (TryStartHeadlessDirectExtract(payload))
        {
            return;
        }

        _userOpenedWindow = true;
        var primary = GetOrCreatePrimaryWindow();
        // Open activates the window selected for the archive. A bare relaunch still activates the current one.
        if (payload.Action != ExplorerCommandAction.Open || payload.Paths.Count == 0)
        {
            Win32InteropHelper.BringToForeground(primary);
        }
        _ = DispatchCommandSafelyAsync(primary, payload);
    }

    private async Task DispatchCommandSafelyAsync(HostWindow host, ExplorerCommandPayload payload)
    {
        try
        {
            await host.ReadyTask;
            if (!host.IsDisposed)
            {
                await HandleExplorerCommandAsync(host, payload);
            }
        }
        catch (Exception ex)
        {
            if (!host.IsDisposed) host.Bridge.PushToast(ex.Message);
        }
    }

    private void ShutdownAndExit()
    {
        lock (_ipcGate)
        {
            if (_isShuttingDown) return;
            // An acknowledged command is still queued behind this call: stay alive and let it run. Its window or
            // headless job re-evaluates exit when it finishes (FormClosed / ScheduleHeadlessIdleExit).
            if (_pendingIpcCommands > 0) return;
            _isShuttingDown = true;
        }
        _headlessExitCts?.Cancel();
        _headlessExitCts?.Dispose();
        _ipc.Dispose();
        _onReleaseInstanceMutex?.Invoke();
        if (!_marshalControl.IsDisposed) _marshalControl.Dispose();
        PreviewCacheManager.Shared.ClearCache();
        NestedWorkspaceManager.Shared.ReleaseAllScratchDirectories();
        ExitThread();
    }

    private void ScheduleHeadlessIdleExit()
    {
        var previous = _headlessExitCts;
        previous?.Cancel();
        previous?.Dispose();
        var cts = new CancellationTokenSource();
        var token = cts.Token;
        _headlessExitCts = cts;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(350, token);
                MarshalToUi(() =>
                {
                    if (!token.IsCancellationRequested && _activeHeadlessOps == 0 && _windows.Count == 0 && !_userOpenedWindow)
                    {
                        ShutdownAndExit();
                    }
                });
            }
            catch (OperationCanceledException) { }
        });
    }

    public HostWindow CreateNewWindow()
    {
        var w = new HostWindow();
        _windows.Add(w);
        w.FormClosed += (_, _) =>
        {
            _windows.Remove(w);
            if (_windows.Count == 0 && _activeHeadlessOps == 0)
            {
                ShutdownAndExit();
            }
        };
        return w;
    }

    public async Task OpenInNewWindowAsync(string archivePath)
    {
        _userOpenedWindow = true;
        var w = CreateNewWindow();
        w.Show();
        Win32InteropHelper.BringToForeground(w);
        try
        {
            await w.ReadyTask;
            if (!w.IsDisposed)
            {
                await w.ViewModel.OpenArchiveAsync(archivePath);
            }
        }
        catch (OperationCanceledException) { }
    }

    private HostWindow GetOrCreatePrimaryWindow()
    {
        if (_windows.Count > 0) return _windows[^1];
        var w = CreateNewWindow();
        w.Show();
        return w;
    }

    public async Task HandleExplorerCommandAsync(HostWindow host, ExplorerCommandPayload payload)
    {
        if (payload.Paths.Count == 0) return;

        switch (payload.Action)
        {
            case ExplorerCommandAction.Open:
            {
                if (payload.IsDirectFileOpen)
                {
                    var (archives, sources) = ClassifyDirectOpenPaths(payload.Paths);
                    if (archives.Count > 0)
                    {
                        if (ResolveDirectExtractMode(AppSettingsStore.Shared.DoubleClickArchiveAction) is { } directMode)
                        {
                            await RunBatchExtractAsync(host, archives, directMode, bringToFrontOnPrompt: true);
                        }
                        else
                        {
                            await OpenArchivesInWindowsAsync(host, archives);
                        }
                    }
                    if (sources.Count > 0)
                    {
                        Win32InteropHelper.BringToForeground(host);
                        host.Bridge.OpenCreateDialog(sources);
                    }
                    break;
                }

                var explicitArchives = SharedConstants.PrimaryVolumes(payload.Paths);
                await OpenArchivesInWindowsAsync(host, explicitArchives);
                break;
            }
            case ExplorerCommandAction.SmartExtract:
                await RunBatchExtractAsync(host, SharedConstants.PrimaryVolumes(payload.Paths), ExtractMode.Smart);
                break;
            case ExplorerCommandAction.ExtractHere:
                await RunBatchExtractAsync(host, SharedConstants.PrimaryVolumes(payload.Paths), ExtractMode.Here);
                break;
            case ExplorerCommandAction.ExtractToFolder:
                await RunBatchExtractAsync(host, SharedConstants.PrimaryVolumes(payload.Paths), ExtractMode.ToNamedFolder);
                break;
            case ExplorerCommandAction.ExtractToCustom:
            {
                var dir = Win32InteropHelper.PickFolder(host, title: L10n.S("选择解压目标文件夹"));
                if (!string.IsNullOrEmpty(dir))
                    await RunBatchExtractAsync(host, SharedConstants.PrimaryVolumes(payload.Paths), ExtractMode.ToCustom(dir));
                break;
            }
            case ExplorerCommandAction.TestIntegrity:
                await RunBatchIntegrityTestAsync(host, SharedConstants.PrimaryVolumes(payload.Paths));
                break;
            case ExplorerCommandAction.RepairArchive:
            {
                var firstArchive = SharedConstants.PrimaryVolumes(payload.Paths).FirstOrDefault();
                if (!string.IsNullOrEmpty(firstArchive)) host.Bridge.OpenRepairDialog(firstArchive);
                break;
            }
            case ExplorerCommandAction.CompressZip:
                await QuickCompressAsync(host, payload.Paths, OutputArchiveFormat.Zip, CompressionLevel.Normal);
                break;
            case ExplorerCommandAction.Compress7z:
                await QuickCompressAsync(host, payload.Paths, OutputArchiveFormat.SevenZip, CompressionLevel.Normal);
                break;
            case ExplorerCommandAction.CompressStoreZip:
                await QuickCompressAsync(host, payload.Paths, OutputArchiveFormat.Zip, CompressionLevel.Store);
                break;
            case ExplorerCommandAction.AddToArchive:
                host.Bridge.OpenCreateDialog(payload.Paths);
                break;
        }
    }

    private async Task OpenArchivesInWindowsAsync(HostWindow host, IReadOnlyList<string> archives)
    {
        bool first = true;
        foreach (var path in archives)
        {
            if (first && !host.ViewModel.IsArchiveOpen)
            {
                Win32InteropHelper.BringToForeground(host);
                await host.ViewModel.OpenArchiveAsync(path);
                first = false;
            }
            else
            {
                await OpenInNewWindowAsync(path);
            }
        }
    }

    private async Task RunHeadlessDirectExtractAsync(IReadOnlyList<string> archives, ExtractMode mode)
    {
        _headlessExitCts?.Cancel();
        _activeHeadlessOps++;
        CompactExtractHudForm? hud = null;
        bool hudClosed = false;
        ArchiveTaskProgress? latestProgress = null;
        var taskHandle = new ArchiveTaskHandle();
        var results = new List<BatchItemResult>();
        string? sessionPassword = null;
        using var slowRevealCts = new CancellationTokenSource();

        void EnsureHudVisible(CancellationToken revealGuard = default)
        {
            MarshalToUi(() =>
            {
                if (hudClosed || revealGuard.IsCancellationRequested) return;
                if (hud is null || hud.IsDisposed)
                {
                    var initialTitle = latestProgress?.Title ?? L10n.S("正在解压");
                    var initialItem = latestProgress?.CurrentItem ?? Path.GetFileName(archives[0]);
                    hud = new CompactExtractHudForm(initialTitle, initialItem, () => taskHandle.Cancel());
                    hud.Show();
                    if (latestProgress is not null) hud.UpdateProgress(latestProgress);
                }
            });
        }

        void CloseHudOnUi()
        {
            MarshalToUi(() =>
            {
                hudClosed = true;
                hud?.CloseCleanly();
                hud = null;
            });
        }

        Task<PasswordPromptResponse> PromptCompactPasswordAsync(
            string title, string subtitle, bool isRetry, bool showRemember, bool showSkip,
            Func<string, CancellationToken, Task> verify)
        {
            var tcs = new TaskCompletionSource<PasswordPromptResponse>(TaskCreationOptions.RunContinuationsAsynchronously);
            bool scheduled = MarshalToUi(() =>
            {
                try
                {
                    using var dlg = new CompactPasswordDialog(title, subtitle, isRetry, showRemember, showSkip, verify);
                    tcs.TrySetResult(dlg.ShowAndGetResult());
                }
                catch (Exception ex)
                {
                    tcs.TrySetException(ex);
                }
            });
            // The UI thread is gone (irreversible exit): never leave the extraction awaiting a prompt forever.
            if (!scheduled) tcs.TrySetCanceled();
            return tcs.Task;
        }

        Task ShowCompactResultsAsync(string title, IReadOnlyList<BatchItemResult> items)
        {
            var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            bool scheduled = MarshalToUi(() =>
            {
                try
                {
                    using var dlg = new CompactBatchResultsDialog(title, items);
                    dlg.ShowDialog();
                }
                finally
                {
                    tcs.TrySetResult();
                }
            });
            if (!scheduled) tcs.TrySetCanceled();
            return tcs.Task;
        }

        // Tiny archives (<250ms) extract silently with zero popup; larger archives show the sleek 440px mini HUD.
        var revealToken = slowRevealCts.Token;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(250, revealToken);
                if (!revealToken.IsCancellationRequested)
                {
                    EnsureHudVisible(revealToken);
                }
            }
            catch (OperationCanceledException) { }
        });

        try
        {
            for (int i = 0; i < archives.Count; i++)
            {
                var archivePath = archives[i];
                int remaining = archives.Count - i;
                var destinationParent = mode.Kind == ExtractModeKind.ToCustom && !string.IsNullOrEmpty(mode.CustomDirectory)
                    ? mode.CustomDirectory!
                    : (Path.GetDirectoryName(Path.GetFullPath(archivePath)) ?? Environment.CurrentDirectory);
                bool userSkipped = false;

                using var job = new WebBridge.ExternalJob(Path.GetFileName(archivePath), taskHandle);
                try
                {
                    using var writer = await ArchiveWriter.AcquireAsync(taskHandle);
                    job.State = "running";
                    var report = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
                        archivePath,
                        destinationParent,
                        passwordProvider: async (layerName, isRetry, verify) =>
                        {
                            job.State = "password";
                            var subtitle = remaining > 1
                                ? L10n.F("正在处理「%@」（本批还剩 %d 个）", layerName, remaining)
                                : L10n.F("正在处理「%@」", layerName);
                            PasswordPromptResponse res;
                            try
                            {
                                res = await PromptCompactPasswordAsync(
                                    isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                                    subtitle, isRetry, archives.Count > 1, remaining > 1, verify);
                            }
                            catch (OperationCanceledException)
                            {
                                return null; // Prompt could not be shown (app exiting): treat as a user cancel.
                            }
                            if (res.Cancelled)
                            {
                                return null;
                            }
                            if (res.Skipped)
                            {
                                userSkipped = true;
                                return null;
                            }
                            job.State = "running";
                            if (res.RememberForSession) sessionPassword = res.Password;
                            return res.Password;
                        },
                        initialPassword: sessionPassword,
                        skipMacJunk: AppSettingsStore.Shared.SkipMacJunkOnExtract,
                        conflictPolicy: AppSettingsStore.Shared.ExtractConflictPolicy,
                        taskHandle: taskHandle,
                        onProgress: prog =>
                        {
                            job.Progress = prog;
                            latestProgress = prog;
                            var currentHud = hud;
                            if (currentHud is { IsDisposed: false }) currentHud.UpdateProgress(prog);
                        },
                        mode: mode);

                    job.Complete(report.OutputPath);
                    var summary = report.LayersTraversed.Count > 1
                        ? L10n.F("逐层解压完成（%d 层 · %d 个文件）：%@", report.LayersTraversed.Count, report.ExtractedFileCount, Path.GetFileName(report.OutputPath))
                        : L10n.F("已解压至「%@」", Path.GetFileName(report.OutputPath));
                    results.Add(new BatchItemResult(archivePath, true, summary, OutputPath: report.OutputPath));
                }
                catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
                {
                    job.State = userSkipped ? "skipped" : "cancelled";
                    if (userSkipped)
                    {
                        results.Add(new BatchItemResult(archivePath, false, L10n.S("已跳过"), Skipped: true));
                    }
                    else
                    {
                        results.Add(new BatchItemResult(archivePath, false, L10n.S("已取消"), Skipped: true));
                        goto HeadlessFinished;
                    }
                }
                catch (Exception ex)
                {
                    results.Add(new BatchItemResult(archivePath, false, L10n.S("解压失败"), ErrorMessage: ex.Message));
                }
            }

        HeadlessFinished:
            slowRevealCts.Cancel();
            CloseHudOnUi();

            var succeededOutputs = results.Where(r => r.Succeeded && !string.IsNullOrEmpty(r.OutputPath)).Select(r => r.OutputPath!).ToList();
            if (succeededOutputs.Count > 0 && AppSettingsStore.Shared.RevealInExplorerAfterExtract)
            {
                ShellIntegrationService.RevealInExplorer(succeededOutputs[0]);
            }

            bool hasFailure = results.Any(r => !r.Succeeded && !r.Skipped);
            if (hasFailure || results.Count > 1 && results.Any(r => !r.Succeeded))
            {
                try { await ShowCompactResultsAsync(L10n.S("批量解压结果"), results); }
                catch (OperationCanceledException) { }
            }
        }
        finally
        {
            slowRevealCts.Cancel();
            CloseHudOnUi();
            MarshalToUi(() =>
            {
                _activeHeadlessOps = Math.Max(0, _activeHeadlessOps - 1);
                if (_activeHeadlessOps == 0 && _windows.Count == 0 && !_userOpenedWindow)
                {
                    ScheduleHeadlessIdleExit();
                }
            });
        }
    }

    private static async Task RunBatchExtractAsync(HostWindow host, IReadOnlyList<string> archives, ExtractMode mode, bool bringToFrontOnPrompt = false)
    {
        var results = new List<BatchItemResult>();
        string? sessionPassword = null;
        var batchHandle = new ArchiveTaskHandle();
        int batchFinished = 0;
        if (!host.IsDisposed) host.Bridge.RegisterExternalTaskHandle(batchHandle);

        try
        {
            for (int i = 0; i < archives.Count; i++)
            {
                var archivePath = archives[i];
                int remaining = archives.Count - i;
                var destinationParent = mode.Kind == ExtractModeKind.ToCustom && !string.IsNullOrEmpty(mode.CustomDirectory)
                    ? mode.CustomDirectory!
                    : (Path.GetDirectoryName(Path.GetFullPath(archivePath)) ?? Environment.CurrentDirectory);
                bool userSkipped = false;

                using var job = new WebBridge.ExternalJob(Path.GetFileName(archivePath), batchHandle);
                try
                {
                    if (!host.IsDisposed)
                        host.Bridge.PushProgress(new ArchiveTaskProgress(L10n.S("排队中"), -1, Path.GetFileName(archivePath)));
                    using var writer = await ArchiveWriter.AcquireAsync(batchHandle);
                    job.State = "running";
                    var report = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
                        archivePath,
                        destinationParent,
                        passwordProvider: async (layerName, isRetry, verify) =>
                        {
                            if (bringToFrontOnPrompt && !host.IsDisposed) Win32InteropHelper.BringToForeground(host);
                            job.State = "password";
                            var subtitle = remaining > 1
                                ? L10n.F("正在处理「%@」（本批还剩 %d 个）", layerName, remaining)
                                : L10n.F("正在处理「%@」", layerName);
                            var res = await host.Bridge.RequestPasswordAsync(
                                isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                                subtitle, isRetry, archives.Count > 1, remaining > 1, verify);
                            if (res.Cancelled) return null;
                            if (res.Skipped)
                            {
                                userSkipped = true;
                                return null;
                            }
                            job.State = "running";
                            if (res.RememberForSession) sessionPassword = res.Password;
                            return res.Password;
                        },
                        initialPassword: sessionPassword,
                        skipMacJunk: AppSettingsStore.Shared.SkipMacJunkOnExtract,
                        conflictPolicy: AppSettingsStore.Shared.ExtractConflictPolicy,
                        taskHandle: batchHandle,
                        onProgress: prog =>
                        {
                            job.Progress = prog;
                            if (Volatile.Read(ref batchFinished) == 0 && !host.IsDisposed) host.Bridge.PushProgress(prog);
                        },
                        mode: mode);

                    job.Complete(report.OutputPath);
                    var summary = report.LayersTraversed.Count > 1
                        ? L10n.F("逐层解压完成（%d 层 · %d 个文件）：%@", report.LayersTraversed.Count, report.ExtractedFileCount, Path.GetFileName(report.OutputPath))
                        : L10n.F("已解压至「%@」", Path.GetFileName(report.OutputPath));
                    results.Add(new BatchItemResult(archivePath, true, summary, OutputPath: report.OutputPath));
                }
                catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
                {
                    job.State = userSkipped ? "skipped" : "cancelled";
                    if (userSkipped)
                    {
                        results.Add(new BatchItemResult(archivePath, false, L10n.S("已跳过"), Skipped: true));
                    }
                    else
                    {
                        results.Add(new BatchItemResult(archivePath, false, L10n.S("已取消"), Skipped: true));
                        goto Finished;
                    }
                }
                catch (Exception ex)
                {
                    results.Add(new BatchItemResult(archivePath, false, L10n.S("解压失败"), ErrorMessage: ex.Message));
                }
            }
        }
        finally
        {
            Interlocked.Exchange(ref batchFinished, 1);
            if (!host.IsDisposed)
            {
                host.Bridge.UnregisterExternalTaskHandle(batchHandle);
                host.Bridge.PushProgress(null);
            }
        }

    Finished:
        if (results.Count == 1 && results[0].Skipped)
        {
            return;
        }
        if (results.Count == 1 && results[0].Succeeded && results[0].OutputPath is { } singleOut)
        {
            if (!host.IsDisposed) host.Bridge.PushToast(results[0].Summary);
            if (AppSettingsStore.Shared.RevealInExplorerAfterExtract)
                ShellIntegrationService.RevealInExplorer(singleOut);
        }
        else if (results.Count > 0 && !host.IsDisposed)
        {
            if (bringToFrontOnPrompt) Win32InteropHelper.BringToForeground(host);
            host.Bridge.ShowBatchResults(L10n.S("批量解压结果"), results);
        }
    }

    private static async Task RunBatchIntegrityTestAsync(HostWindow host, IReadOnlyList<string> archives)
    {
        var results = new List<BatchItemResult>();
        string? sessionPassword = null;
        var batchHandle = new ArchiveTaskHandle();
        int batchFinished = 0;
        if (!host.IsDisposed) host.Bridge.RegisterExternalTaskHandle(batchHandle);

        try
        {
            for (int i = 0; i < archives.Count; i++)
            {
                var archive = archives[i];
                var fileName = Path.GetFileName(archive);
                int remaining = archives.Count - i;
                var skipped = false;
                using var job = new WebBridge.ExternalJob(fileName, batchHandle);
                job.State = "running";
                try
                {
                    string? currentPassword = sessionPassword;
                    bool isRetry = false;
                    IntegrityTestReport? report = null;
                    while (report is null)
                    {
                        batchHandle.CheckCancellation();
                        if (!host.IsDisposed)
                            host.Bridge.PushProgress(new ArchiveTaskProgress(L10n.S("正在验证压缩包"), -1, fileName));
                        try
                        {
                            report = await SevenZipEngine.Shared.TestIntegrityAsync(
                                archive, currentPassword, taskHandle: batchHandle,
                                onProgress: prog =>
                                {
                                    job.Progress = prog;
                                    if (Volatile.Read(ref batchFinished) == 0 && !host.IsDisposed)
                                        host.Bridge.PushProgress(prog);
                                });
                        }
                        catch (ArchiveEngineException ex) when (ArchivePasswordAttempt.IsPasswordError(ex))
                        {
                            isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword && !string.IsNullOrEmpty(currentPassword);
                        }

                        if (report is null)
                        {
                            job.State = "password";
                            var subtitle = remaining > 1
                                ? L10n.F("正在处理「%@」（本批还剩 %d 个）", fileName, remaining)
                                : L10n.F("正在处理「%@」", fileName);
                            var response = await host.Bridge.RequestPasswordAsync(
                                isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                                subtitle, isRetry, archives.Count > 1, remaining > 1,
                                async (candidate, token) =>
                                {
                                    if (string.IsNullOrEmpty(candidate))
                                        throw ArchiveEngineException.PasswordRequired();
                                    var fast = await FastZipExtractor.Shared.TryVerifyPasswordAsync(
                                        archive, candidate, CodePageOption.Auto, skipMacJunk: false, batchHandle, token, null);
                                    if (fast == FastZipVerifyResult.WrongPassword)
                                        throw ArchiveEngineException.WrongPassword();
                                });
                            skipped = response.Skipped;
                            if (response.Cancelled || response.Skipped)
                                throw ArchiveEngineException.Cancelled();
                            job.State = "running";
                            currentPassword = response.Password;
                            if (response.RememberForSession) sessionPassword = response.Password;
                        }
                    }

                    job.Complete(archive);
                    results.Add(new BatchItemResult(
                        archive, report.Passed,
                        report.Passed
                            ? L10n.F("校验通过（%d 个文件，耗时 %.2f 秒）", report.TestedFilesCount, report.DurationSeconds)
                            : string.Join("; ", report.Errors)));
                }
                catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
                {
                    job.State = skipped ? "skipped" : "cancelled";
                    results.Add(new BatchItemResult(archive, false, skipped ? L10n.S("已跳过") : L10n.S("已取消"), Skipped: true));
                    if (!skipped) break;
                }
                catch (Exception ex)
                {
                    results.Add(new BatchItemResult(archive, false, L10n.S("校验失败"), ErrorMessage: ex.Message));
                }
            }
        }
        finally
        {
            Interlocked.Exchange(ref batchFinished, 1);
            if (!host.IsDisposed)
            {
                host.Bridge.UnregisterExternalTaskHandle(batchHandle);
                host.Bridge.PushProgress(null);
            }
        }

        if (!host.IsDisposed) host.Bridge.ShowBatchResults(L10n.S("完整性校验结果"), results);
    }

    private static async Task QuickCompressAsync(HostWindow host, IReadOnlyList<string> paths, OutputArchiveFormat fmt, CompressionLevel level)
    {
        var rawFirst = Path.GetFullPath(paths[0]);
        var first = rawFirst.Length > 3 ? rawFirst.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) : rawFirst;
        var parent = Path.GetDirectoryName(first) ?? Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
        var stem = paths.Count == 1
            ? (Directory.Exists(first) ? (Path.GetFileName(first) is { Length: > 0 } fn ? fn : "Archive") : Path.GetFileNameWithoutExtension(first))
            : (Path.GetFileName(parent) is { Length: > 0 } pName ? pName : "Archive");
        if (string.IsNullOrWhiteSpace(stem)) stem = "Archive";
        var outPath = Path.Combine(parent, $"{WindowsPathSanitizer.SanitizeSegment(stem)}.{fmt.FileExtension()}");
        var handle = new ArchiveTaskHandle();
        using var job = new WebBridge.ExternalJob(Path.GetFileName(outPath), handle);
        host.Bridge.RegisterExternalTaskHandle(handle);
        try
        {
            host.Bridge.PushProgress(new ArchiveTaskProgress(L10n.S("排队中"), -1, stem));
            using var writer = await ArchiveWriter.AcquireAsync(handle);
            job.State = "running";
            int n = 2;
            while (File.Exists(outPath) || Directory.Exists(outPath))
                outPath = Path.Combine(parent, $"{WindowsPathSanitizer.SanitizeSegment(stem)} ({n++}).{fmt.FileExtension()}");
            var created = await SevenZipEngine.Shared.CreateArchiveAsync(paths, new CompressionOptions
            {
                OutputPath = outPath, Format = fmt, Level = level, ExcludeMacJunk = AppSettingsStore.Shared.SkipMacJunkOnExtract
            }, taskHandle: handle, onProgress: progress => { job.Progress = progress; host.Bridge.PushProgress(progress); });
            job.Complete(created);
            if (!host.IsDisposed)
            {
                host.Bridge.PushToast(L10n.F("已创建压缩包：%@", Path.GetFileName(created)));
            }
            if (AppSettingsStore.Shared.RevealInExplorerAfterExtract) ShellIntegrationService.RevealInExplorer(created);
        }
        catch (Exception ex)
        {
            if (!host.IsDisposed) host.Bridge.PushToast(ex.Message);
        }
        finally
        {
            host.Bridge.UnregisterExternalTaskHandle(handle);
            if (!host.IsDisposed) host.Bridge.PushProgress(null);
        }
    }
}

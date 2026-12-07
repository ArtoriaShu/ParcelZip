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
            ShellIntegrationService.UnregisterFileAssociationsPerUser();
            PreviewCacheManager.Shared.ClearCache();
            NestedWorkspaceManager.Shared.ClearInactiveScratchDirectories();
            return;
        }

        var initialCommand = ExplorerCommandPayload.FromCommandLineArgs(args);
        var forwardPayload = initialCommand ?? new ExplorerCommandPayload(ExplorerCommandAction.Open, Array.Empty<string>());
        if (SingleInstanceIpc.TryForwardToRunningInstance(forwardPayload))
        {
            return;
        }

        _ = AppSettingsStore.Shared;
        if (!string.IsNullOrEmpty(Environment.ProcessPath))
        {
            AppSettingsStore.Shared.EnsureExecutablePathSynced(Environment.ProcessPath);
        }

        Task.Run(() => NestedWorkspaceManager.Shared.SweepAbandonedWorkspacesOnLaunch());

        Application.Run(new ParcelZipAppContext(initialCommand));
    }
}

public sealed class ParcelZipAppContext : ApplicationContext
{
    public static ParcelZipAppContext Instance { get; private set; } = null!;

    private readonly List<HostWindow> _windows = new();
    private readonly SingleInstanceIpc _ipc = new();
    private readonly SynchronizationContext? _uiSyncContext;

    public ParcelZipAppContext(ExplorerCommandPayload? initialCommand)
    {
        Instance = this;
        var first = CreateNewWindow();
        first.Show();
        _uiSyncContext = SynchronizationContext.Current;

        _ipc.CommandReceived += payload =>
        {
            void Dispatch()
            {
                var host = GetOrCreatePrimaryWindow();
                Win32InteropHelper.BringToForeground(host);
                _ = DispatchCommandSafelyAsync(host, payload);
            }

            if (_uiSyncContext is not null)
            {
                _uiSyncContext.Post(_ => Dispatch(), null);
            }
            else if (_windows.FirstOrDefault(w => !w.IsDisposed && w.IsHandleCreated) is { } anyHost)
            {
                try { anyHost.BeginInvoke((Action)Dispatch); } catch { }
            }
        };
        _ipc.StartListening();

        if (initialCommand is not null)
        {
            _ = DispatchCommandSafelyAsync(first, initialCommand);
        }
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

    public HostWindow CreateNewWindow()
    {
        var w = new HostWindow();
        _windows.Add(w);
        w.FormClosed += (_, _) =>
        {
            _windows.Remove(w);
            if (_windows.Count == 0)
            {
                _ipc.Dispose();
                PreviewCacheManager.Shared.ClearCache();
                NestedWorkspaceManager.Shared.ReleaseAllScratchDirectories();
                ExitThread();
            }
        };
        return w;
    }

    public async Task OpenInNewWindowAsync(string archivePath)
    {
        var w = CreateNewWindow();
        w.Show();
        await w.ReadyTask;
        await w.ViewModel.OpenArchiveAsync(archivePath);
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
                var archives = SharedConstants.PrimaryVolumes(payload.Paths);
                bool first = true;
                foreach (var path in archives)
                {
                    if (first && !host.ViewModel.IsArchiveOpen)
                    {
                        await host.ViewModel.OpenArchiveAsync(path);
                        first = false;
                    }
                    else
                    {
                        await OpenInNewWindowAsync(path);
                    }
                }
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
                var dir = Win32InteropHelper.PickFolder(host);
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

    private static async Task RunBatchExtractAsync(HostWindow host, IReadOnlyList<string> archives, ExtractMode mode)
    {
        var results = new List<BatchItemResult>();
        string? sessionPassword = null;

        for (int i = 0; i < archives.Count; i++)
        {
            var archivePath = archives[i];
            int remaining = archives.Count - i;
            string? pwd = sessionPassword;

            while (true)
            {
                try
                {
                    var outPath = await SmartExtractService.Shared.ExtractAsync(
                        archivePath, mode, password: pwd,
                        skipMacJunk: AppSettingsStore.Shared.SkipMacJunkOnExtract,
                        conflictPolicy: AppSettingsStore.Shared.ExtractConflictPolicy);
                    results.Add(new BatchItemResult(archivePath, true, L10n.F("已解压至「%@」", Path.GetFileName(outPath)), OutputPath: outPath));
                    break;
                }
                catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
                {
                    bool isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword;
                    var subtitle = remaining > 1
                        ? L10n.F("正在处理「%@」（本批还剩 %d 个）", Path.GetFileName(archivePath), remaining)
                        : L10n.F("正在处理「%@」", Path.GetFileName(archivePath));
                    var res = await host.Bridge.RequestPasswordAsync(
                        isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                        subtitle, isRetry, archives.Count > 1, remaining > 1);
                    if (res.Cancelled)
                    {
                        results.Add(new BatchItemResult(archivePath, false, L10n.S("已取消"), Skipped: true));
                        goto Finished;
                    }
                    if (res.Skipped)
                    {
                        results.Add(new BatchItemResult(archivePath, false, L10n.S("已跳过"), Skipped: true));
                        break;
                    }
                    pwd = res.Password;
                    if (res.RememberForSession) sessionPassword = res.Password;
                }
                catch (Exception ex)
                {
                    results.Add(new BatchItemResult(archivePath, false, L10n.S("解压失败"), ErrorMessage: ex.Message));
                    break;
                }
            }
        }

    Finished:
        if (results.Count == 1 && results[0].Succeeded && results[0].OutputPath is { } singleOut)
        {
            host.Bridge.PushToast(results[0].Summary);
            if (AppSettingsStore.Shared.RevealInExplorerAfterExtract)
                ShellIntegrationService.RevealInExplorer(singleOut);
        }
        else if (results.Count > 0)
        {
            host.Bridge.ShowBatchResults(L10n.S("批量解压结果"), results);
        }
    }

    private static async Task RunBatchIntegrityTestAsync(HostWindow host, IReadOnlyList<string> archives)
    {
        var results = new List<BatchItemResult>();
        string? sessionPassword = null;

        for (int i = 0; i < archives.Count; i++)
        {
            var archive = archives[i];
            int remaining = archives.Count - i;
            string? pwd = sessionPassword;
            while (true)
            {
                try
                {
                    var rep = await SevenZipEngine.Shared.TestIntegrityAsync(archive, password: pwd);
                    results.Add(new BatchItemResult(
                        archive, rep.Passed,
                        rep.Passed
                            ? L10n.F("校验通过（%d 个文件，耗时 %.2f 秒）", rep.TestedFilesCount, rep.DurationSeconds)
                            : string.Join("; ", rep.Errors)));
                    break;
                }
                catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
                {
                    bool isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword;
                    var subtitle = remaining > 1
                        ? L10n.F("正在处理「%@」（本批还剩 %d 个）", Path.GetFileName(archive), remaining)
                        : L10n.F("正在处理「%@」", Path.GetFileName(archive));
                    var res = await host.Bridge.RequestPasswordAsync(
                        isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                        subtitle, isRetry, archives.Count > 1, remaining > 1);
                    if (res.Cancelled)
                    {
                        results.Add(new BatchItemResult(archive, false, L10n.S("已取消"), Skipped: true));
                        goto DoneTest;
                    }
                    if (res.Skipped)
                    {
                        results.Add(new BatchItemResult(archive, false, L10n.S("已跳过"), Skipped: true));
                        break;
                    }
                    pwd = res.Password;
                    if (res.RememberForSession) sessionPassword = res.Password;
                }
                catch (Exception ex)
                {
                    results.Add(new BatchItemResult(archive, false, L10n.S("校验失败"), ErrorMessage: ex.Message));
                    break;
                }
            }
        }

    DoneTest:
        host.Bridge.ShowBatchResults(L10n.S("完整性校验结果"), results);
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
        int n = 2;
        while (File.Exists(outPath) || Directory.Exists(outPath))
            outPath = Path.Combine(parent, $"{WindowsPathSanitizer.SanitizeSegment(stem)} ({n++}).{fmt.FileExtension()}");

        try
        {
            var created = await SevenZipEngine.Shared.CreateArchiveAsync(paths, new CompressionOptions
            {
                OutputPath = outPath, Format = fmt, Level = level, ExcludeMacJunk = AppSettingsStore.Shared.SkipMacJunkOnExtract
            });
            host.Bridge.PushToast(L10n.F("已创建压缩包：%@", Path.GetFileName(created)));
            if (AppSettingsStore.Shared.RevealInExplorerAfterExtract) ShellIntegrationService.RevealInExplorer(created);
        }
        catch (Exception ex)
        {
            host.Bridge.PushToast(ex.Message);
        }
    }
}

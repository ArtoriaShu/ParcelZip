using System.Collections.Concurrent;
using System.ComponentModel;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using ParcelZip.App.Interop;
using ParcelZip.App.ViewModels;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using DropAction = ParcelZip.App.ViewModels.ArchiveDocumentViewModel.DropAction;

namespace ParcelZip.App;

public sealed record PasswordPromptResponse(string Password, bool RememberForSession, bool Skipped, bool Cancelled);

public sealed partial class WebBridge : IDisposable
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true
    };

    private readonly HostWindow _window;
    private readonly WebView2 _webView;
    private readonly ArchiveDocumentViewModel _vm;
    private CoreWebView2? _core;

    private sealed record PendingPasswordPrompt(
        TaskCompletionSource<PasswordPromptResponse> Completion,
        Func<string, CancellationToken, Task> Verify,
        CancellationTokenSource VerificationCancellation)
    {
        public Task? ActiveVerification { get; set; }
    }

    private readonly ConcurrentDictionary<string, PendingPasswordPrompt> _pendingPasswords = new();
    private (string Id, TaskCompletionSource<DropAction> Reply)? _pendingDrop;
    private ArchiveTaskHandle? _modalTaskHandle;
    private readonly object _externalTasksLock = new();
    private readonly HashSet<ArchiveTaskHandle> _externalTaskHandles = new();
    private volatile bool _isDraggingOut;
    private long _progressGen;
    private ArchiveDirectoryNode? _sentDirectoryTree;
    private long _sentEntriesRevision = -1;
    private string? _pagedListingId;
    private const int ListingPageSize = 256;
    private CancellationTokenSource? _foregroundPreviewCts;
    private CancellationTokenSource? _officeSheetCts;
    private CancellationTokenSource? _adjacentPrefetchCts;
    private bool _solidThumbnails;
    private long _listingGeneration;
    private CancellationTokenSource? _searchCts;
    private CancellationTokenSource? _thumbnailBatchCts;

    public event Action? FrontendReady;

    internal void RegisterExternalTaskHandle(ArchiveTaskHandle handle)
    {
        lock (_externalTasksLock) _externalTaskHandles.Add(handle);
    }

    internal void UnregisterExternalTaskHandle(ArchiveTaskHandle handle)
    {
        lock (_externalTasksLock) _externalTaskHandles.Remove(handle);
    }

    private void CancelExternalTaskHandles()
    {
        ArchiveTaskHandle[] handles;
        lock (_externalTasksLock) handles = _externalTaskHandles.ToArray();
        foreach (var handle in handles) handle.Cancel();
    }

    public WebBridge(HostWindow window, WebView2 webView, ArchiveDocumentViewModel vm)
    {
        _window = window;
        _webView = webView;
        _vm = vm;
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);

        _vm.PasswordPromptHandler = async (title, subtitle, isRetry, verify, token) =>
        {
            var resp = await RequestPasswordAsync(
                title, subtitle, isRetry, showSessionReuseOption: false, showSkipButton: false, verify, token);
            return resp is { Cancelled: false, Skipped: false } ? resp.Password : null;
        };

        _vm.PropertyChanged += OnViewModelPropertyChanged;
        _vm.ArchiveStateChanged += OnArchiveStateChanged;
        OpenBridges.Add(this);
        L10n.LanguageChanged += OnLanguageChanged;
    }

    public void Attach(CoreWebView2 core)
    {
        _core = core;
        _core.WebMessageReceived += OnWebMessageReceived;
    }

    public async Task<PasswordPromptResponse> RequestPasswordAsync(
        string title, string subtitle, bool isRetry, bool showSessionReuseOption, bool showSkipButton,
        Func<string, CancellationToken, Task> verifyPassword, CancellationToken cancellationToken = default)
    {
        if (_core is null || _window.IsDisposed)
        {
            return new PasswordPromptResponse(string.Empty, false, false, true);
        }

        var reqId = Guid.NewGuid().ToString("N");
        var tcs = new TaskCompletionSource<PasswordPromptResponse>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var verification = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        _pendingPasswords[reqId] = new PendingPasswordPrompt(tcs, verifyPassword, verification);

        PushEvent("openDialog", new
        {
            dialog = "password",
            payload = new { requestId = reqId, title, subtitle, isRetry, showSessionReuseOption, showSkipButton }
        });
        try { return await tcs.Task.WaitAsync(cancellationToken); }
        finally
        {
            if (_pendingPasswords.TryRemove(reqId, out _))
                PushEvent("closePasswordDialog", new { requestId = reqId });
        }
    }

    private async Task<object> SubmitPasswordAsync(JsonElement p)
    {
        var requestId = GetString(p, "requestId") ?? string.Empty;
        if (!_pendingPasswords.TryGetValue(requestId, out var request)) return new { status = "cancelled" };

        var response = new PasswordPromptResponse(
            GetString(p, "password") ?? string.Empty,
            GetBool(p, "rememberForSession"), GetBool(p, "skipped"), GetBool(p, "cancelled"));

        if (!response.Cancelled && !response.Skipped)
        {
            if (request.ActiveVerification is { IsCompleted: false }) return new { status = "verifying" };
            try
            {
                var token = request.VerificationCancellation.Token;
                request.ActiveVerification = request.Verify(response.Password, token);
                await request.ActiveVerification;
                token.ThrowIfCancellationRequested();
            }
            catch (ObjectDisposedException)
            {
                return new { status = "cancelled" };
            }
            catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
            {
                return new { status = "retry" };
            }
            catch (Exception ex) when (ex is OperationCanceledException or ArchiveEngineException { Kind: ArchiveEngineErrorKind.Cancelled })
            {
                response = new PasswordPromptResponse(string.Empty, false, false, true);
            }
            catch (Exception ex) { return new { status = "error", message = ex.Message }; }
        }

        if (!_pendingPasswords.TryRemove(requestId, out _)) return new { status = "cancelled" };
        if (response.Cancelled || response.Skipped)
        {
            try { request.VerificationCancellation.Cancel(); } catch (ObjectDisposedException) { }
            if (request.ActiveVerification is { } pending)
            {
                try { await pending; }
                catch (Exception) { } // This request was cancelled, so its failure is no longer shown.
            }
        }
        request.Completion.TrySetResult(response);
        return new { status = response.Cancelled || response.Skipped ? "cancelled" : "accepted" };
    }

    public void OpenCreateDialog(IReadOnlyList<string> initialSources)
    {
        var list = initialSources.Where(p => File.Exists(p) || Directory.Exists(p)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var defaultDir = list.Count > 0
            ? (Path.GetDirectoryName(Path.GetFullPath(list[0])) ?? Environment.GetFolderPath(Environment.SpecialFolder.Desktop))
            : Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
        var defaultName = list.Count == 1
            ? Path.GetFileNameWithoutExtension(list[0].TrimEnd(Path.DirectorySeparatorChar))
            : L10n.S("新建压缩包");
        if (string.IsNullOrWhiteSpace(defaultName)) defaultName = "Archive";

        PushEvent("openDialog", new
        {
            dialog = "create",
            payload = new
            {
                sources = list,
                initialSources = list,
                defaultDir,
                defaultOutputDir = defaultDir,
                defaultName
            }
        });
    }

    public void OpenRepairDialog(string sourcePath)
    {
        PushEvent("openDialog", new
        {
            dialog = "repair",
            payload = BuildRepairDefaults(sourcePath)
        });
    }

    public void ShowBatchResults(string title, IReadOnlyList<BatchItemResult> results)
    {
        var items = results.Select(r => new
        {
            archivePath = r.ArchivePath,
            fileName = Path.GetFileName(r.ArchivePath),
            succeeded = r.Succeeded,
            skipped = r.Skipped,
            outputPath = r.OutputPath,
            summary = r.Summary,
            errorMessage = r.ErrorMessage
        }).ToList();

        PushEvent("openDialog", new
        {
            dialog = "batchResults",
            payload = new { title, items, results = items }
        });
    }

    public void PushWindowMaximized(bool maximized) =>
        PushEvent("windowMaximized", new { maximized });

    public void PushToast(string message) =>
        PushEvent("toast", new { message });

    public void PushEvent(string eventName, object? data)
    {
        if (_core is null || _window.IsDisposed) return;
        var json = JsonSerializer.Serialize(new { type = "event", @event = eventName, data }, JsonOptions);
        RunOnUi(() =>
        {
            try { _core?.PostWebMessageAsJson(json); } catch { }
        });
    }

    private void SendResponse(long id, bool ok, object? data = null, string? error = null)
    {
        if (_core is null || _window.IsDisposed) return;
        var json = ok
            ? JsonSerializer.Serialize(new { type = "response", id, ok = true, data }, JsonOptions)
            : JsonSerializer.Serialize(new { type = "response", id, ok = false, error = error ?? "Unknown error" }, JsonOptions);
        RunOnUi(() =>
        {
            try { _core?.PostWebMessageAsJson(json); } catch { }
        });
    }

    private static bool TryParseRequestId(JsonElement idEl, out long id)
    {
        id = 0;
        switch (idEl.ValueKind)
        {
            case JsonValueKind.Number:
                return idEl.TryGetInt64(out id);
            case JsonValueKind.String:
                return !string.IsNullOrEmpty(idEl.GetString()); // Answered by echoing the raw string id.
            case JsonValueKind.Null:
            case JsonValueKind.Undefined:
                return true; // Fire-and-forget message (no response expected).
            default:
                return false;
        }
    }

    private void SendInvalidIdResponse(JsonElement rawId) =>
        SendRawIdResponse(rawId, ok: false, error: "Invalid request id");

    /// <summary>Responds with the caller's id echoed verbatim (string ids, or ids that are not valid integers).</summary>
    private void SendRawIdResponse(JsonElement rawId, bool ok, object? data = null, string? error = null)
    {
        if (_core is null || _window.IsDisposed) return;
        string json;
        try
        {
            var id = rawId.Clone();
            json = ok
                ? JsonSerializer.Serialize(new { type = "response", id, ok = true, data }, JsonOptions)
                : JsonSerializer.Serialize(new { type = "response", id, ok = false, error = error ?? "Unknown error" }, JsonOptions);
        }
        catch
        {
            return;
        }
        RunOnUi(() =>
        {
            try { _core?.PostWebMessageAsJson(json); } catch { }
        });
    }

    private async void OnWebMessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        try
        {
            // Security: only accept bridge RPC messages originating from our bundled UI virtual host
            if (string.IsNullOrEmpty(e.Source) ||
                !e.Source.StartsWith("https://parcelzip.app/", StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            using var rawDoc = JsonDocument.Parse(e.WebMessageAsJson);
            JsonDocument? unwrappedDoc = null;
            JsonElement root;
            if (rawDoc.RootElement.ValueKind == JsonValueKind.String && rawDoc.RootElement.GetString() is { } innerJson)
            {
                unwrappedDoc = JsonDocument.Parse(innerJson);
                root = unwrappedDoc.RootElement;
            }
            else
            {
                root = rawDoc.RootElement;
            }

            using var _ = unwrappedDoc;

            // Handle native dropped files via WebView2 AdditionalObjects
            if (root.TryGetProperty("type", out var typeProp) && typeProp.GetString() == "dropFiles")
            {
                if (_isDraggingOut || _pendingDrop is not null) return;
                var droppedPaths = new List<string>();
                if (e.AdditionalObjects is not null)
                {
                    foreach (var obj in e.AdditionalObjects)
                    {
                        if (obj is CoreWebView2File file && !string.IsNullOrEmpty(file.Path))
                        {
                            droppedPaths.Add(file.Path);
                        }
                    }
                }
                if (droppedPaths.Count > 0)
                {
                    await _vm.HandleDroppedPathsAsync(droppedPaths, RequestDropActionAsync, OpenCreateDialog);
                }
                return;
            }

            long id = 0;
            JsonElement? stringId = null;
            if (root.TryGetProperty("id", out var idEl))
            {
                if (!TryParseRequestId(idEl, out id))
                {
                    // Echo the caller's raw id back so its pending promise settles instead of hanging forever.
                    SendInvalidIdResponse(idEl);
                    return;
                }
                if (idEl.ValueKind == JsonValueKind.String) stringId = idEl.Clone();
            }
            string method = root.TryGetProperty("method", out var mEl) ? (mEl.GetString() ?? string.Empty) : string.Empty;
            JsonElement p = root.TryGetProperty("params", out var pEl) ? pEl : default;

            try
            {
                var frame = method is "extractArchive" or "extractEntries" or "testIntegrity" ? _vm.CurrentFrame : null;
                var previousPassword = frame?.Password;
                var result = await DispatchMethodAsync(method, p);
                if (frame is not null && ReferenceEquals(frame, _vm.CurrentFrame) && frame.Password != previousPassword)
                    PushEvent("refreshLockedPreview", null);
                if (stringId is { } sid) SendRawIdResponse(sid, ok: true, data: result);
                else if (id > 0) SendResponse(id, ok: true, data: result);
            }
            catch (Exception ex)
            {
                if (stringId is { } sid) SendRawIdResponse(sid, ok: false, error: ex.Message);
                else if (id > 0) SendResponse(id, ok: false, error: ex.Message);
            }
        }
        catch
        {
            // Ignore malformed messages
        }
    }

    private async Task<object?> DispatchMethodAsync(string method, JsonElement p)
    {
        var integration = await TryDispatchIntegrationAsync(method, p);
        if (integration.Handled) return integration.Result;

        switch (method)
        {
            case "init":
                FrontendReady?.Invoke();
                return new
                {
                    state = BuildArchiveState(fullSnapshot: true),
                    settings = BuildSettingsDto(),
                    i18n = new { lang = L10n.ResolvedLanguageCode(), strings = L10n.GetCurrentCatalog() },
                    maximized = _window.WindowState == FormWindowState.Maximized,
                    onboarding = BuildOnboardingLaunchDto()
                };

            case "listingPage":
            {
                int start = GetInt(p, "start", -1);
                var entries = _vm.VisibleEntries;
                if (_pagedListingId is null || GetString(p, "id") != _pagedListingId ||
                    _vm.VisibleEntriesRevision != _sentEntriesRevision || start < 0 || start >= entries.Count)
                    return null;
                var folder = L10n.S("文件夹");
                var file = L10n.S("文件");
                return Enumerable.Range(start, Math.Min(ListingPageSize, entries.Count - start))
                    .Select(i => BuildEntryDto(entries[i], folder, file)).ToArray();
            }

            case "windowMinimize":
                _window.WindowState = FormWindowState.Minimized;
                return null;

            case "windowToggleMaximize":
                _window.WindowState = _window.WindowState == FormWindowState.Maximized
                    ? FormWindowState.Normal
                    : FormWindowState.Maximized;
                return new { maximized = _window.WindowState == FormWindowState.Maximized };

            case "windowClose":
                // Defer out of WebView2 COM WebMessageReceived callback so WebView2 is not disposed re-entrantly
                RunOnUiDeferred(() => _window.Close());
                return null;

            case "syncChromeTheme":
            {
                // Fallback from the WebUI whenever its effective theme changes (incl. prefers-color-scheme flips),
                // so the Win32 frame, form BackColor and WebView2 default background never disagree with the page.
                var requested = GetString(p, "theme");
                string theme;
                if (requested is { } r && r is "dark" or "light" or "system")
                {
                    theme = r;
                }
                else if (p.ValueKind == JsonValueKind.Object
                    && p.TryGetProperty("dark", out var darkEl)
                    && (darkEl.ValueKind == JsonValueKind.True || darkEl.ValueKind == JsonValueKind.False))
                {
                    theme = darkEl.GetBoolean() ? "dark" : "light";
                }
                else
                {
                    theme = AppSettingsStore.Shared.AppTheme;
                }
                var dark = await RunOnUiAsync(() =>
                {
                    _window.UpdateBackdropTheme(theme);
                    return _window.IsDarkChrome;
                });
                return new { theme = dark ? "dark" : "light" };
            }

            case "windowStartDrag":
                // Defer out of WebView2 WebMessageReceived so Win32 modal drag loop never re-enters COM callback
                RunOnUiDeferred(() => Win32InteropHelper.BeginWindowDrag(_window.Handle));
                return null;

            case "openArchivePicker":
            {
                bool newWin = GetBool(p, "newWindow");
                var path = await RunOnUiAsync(() => Win32InteropHelper.PickOpenArchiveFile(_window));
                if (!string.IsNullOrEmpty(path))
                {
                    if (newWin) await ParcelZipAppContext.Instance.OpenInNewWindowAsync(path);
                    else await _vm.OpenArchiveAsync(path);
                }
                return new { opened = !string.IsNullOrEmpty(path) };
            }

            case "openArchivePath":
            {
                var path = GetString(p, "path");
                if (!string.IsNullOrEmpty(path)) await _vm.OpenArchiveAsync(path);
                return null;
            }

            case "navigateDirectory":
                _vm.CurrentDirectoryPath = GetString(p, "path") ?? string.Empty;
                PushEvent("state", BuildArchiveState());
                return null;

            case "navigateBreadcrumb":
            {
                int frameIdx = GetInt(p, "frameIndex");
                var dirPath = GetString(p, "directoryPath") ?? string.Empty;
                bool staysInCurrentFrame = frameIdx == _vm.NestedDepth;
                await _vm.NavigateToBreadcrumbAsync(new BreadcrumbSegment(string.Empty, frameIdx, dirPath, false, false));
                if (staysInCurrentFrame) PushEvent("state", BuildArchiveState());
                return null;
            }

            case "navigateUp":
                await _vm.NavigateUpAsync();
                PushEvent("state", BuildArchiveState());
                return null;

            case "drillIntoEntry":
            {
                var entry = FindVisibleEntry(GetString(p, "entryId"));
                if (entry is not null)
                {
                    var outcome = await _vm.DrillIntoNestedEntryAsync(entry);
                    return new
                    {
                        entered = outcome == ArchiveDocumentViewModel.DrillOutcome.Entered,
                        notArchive = outcome == ArchiveDocumentViewModel.DrillOutcome.NotArchive,
                        name = entry.Name
                    };
                }
                return new { entered = false, notArchive = false, name = string.Empty };
            }

            case "stopSearch":
                CancelManagedCts(ref _searchCts);
                return null;
            case "findFiles":
            {
                var cts = ReplaceManagedCts(ref _searchCts);
                using var search = new CtsScope(cts, () => Interlocked.CompareExchange(ref _searchCts, null, cts));
                using var timeoutCts = new CancellationTokenSource(TimeSpan.FromSeconds(45));
                using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(search.Token, timeoutCts.Token);
                return await _vm.FindFilesAsync(GetInt(p, "scope", 1), GetString(p, "query") ?? "",
                    GetString(p, "ext") ?? "", GetString(p, "minMB"), GetString(p, "since"),
                    linkedCts.Token, timeoutCts.Token);
            }
            case "showInOriginalFolder":
            {
                var selected = _vm.ShowInOriginalFolder(GetString(p, "id") ?? "");
                PushEvent("state", BuildArchiveState());
                return selected;
            }
            case "locateFile":
            {
                var selected = await _vm.LocateFileAsync(GetInt(p, "index", -1));
                PushEvent("state", BuildArchiveState());
                return selected;
            }

            case "solidThumbnails":
                _solidThumbnails = GetBool(p, "enabled");
                if (!_solidThumbnails) CancelManagedCts(ref _thumbnailBatchCts);
                return null;

            case "setImageScope":
                _vm.SetImageScope(GetInt(p, "scope", 0));
                PushEvent("state", BuildArchiveState());
                return null;

            case "setSearch":
                _vm.SearchQuery = GetString(p, "query") ?? string.Empty;
                PushEvent("state", BuildArchiveState());
                return null;

            case "setSort":
            {
                var col = GetString(p, "column")?.ToLowerInvariant() switch
                {
                    "size" => ArchiveSortColumn.Size,
                    "ratio" => ArchiveSortColumn.Ratio,
                    "kind" => ArchiveSortColumn.Kind,
                    "modified" => ArchiveSortColumn.Modified,
                    _ => ArchiveSortColumn.Name
                };
                _vm.ToggleSort(col);
                PushEvent("state", BuildArchiveState());
                return null;
            }

            case "setCodePage":
            {
                _vm.CodePage = GetString(p, "codePage") switch
                {
                    "65001" => CodePageOption.Utf8,
                    "936" => CodePageOption.Gbk,
                    "932" => CodePageOption.ShiftJis,
                    "950" => CodePageOption.Big5,
                    "949" => CodePageOption.EucKr,
                    _ => CodePageOption.Auto
                };
                await _vm.ReloadCurrentArchiveAsync();
                return null;
            }

            case "selectedSize":
            {
                var selected = FindVisibleEntries(GetStringArray(p, "entryIds"));
                var size = await _vm.EstimateSelectedSizeAsync(selected);
                return size.HasValue ? ByteCountFormatter.Format(size.Value) : "—";
            }
            case "chooseTaskFolder":
            {
                var generation = _listingGeneration;
                var dir = await RunOnUiAsync(() => Win32InteropHelper.PickFolder(_window, title: L10n.S("选择解压目标文件夹")));
                if (generation != _listingGeneration || string.IsNullOrEmpty(dir)) return false;
                _chosenDirectory = dir;
                return true;
            }
            case "extractToTaskFolder":
            {
                if (_chosenDirectory is not { } target) return null;
                if (GetBool(p, "selected"))
                {
                    var entries = FindVisibleEntries(GetStringArray(p, "entryIds"));
                    if (entries.Count > 0) await EnqueueExtractionAsync(() => _vm.ExtractSelectedEntriesAsync(entries, target));
                }
                else await EnqueueExtractionAsync(() => _vm.ExtractCurrentArchiveAsync(ExtractMode.ToCustom(target)));
                return null;
            }
            case "spaceSummary": return await SpaceSummaryAsync();
            case "browserJobs": return BrowserJobs();
            case "clearJobs":
                lock (External) External.RemoveAll(j => j.Handle == null);
                foreach (var owner in OpenBridges) owner._jobs.RemoveAll(j => j.State is not ("queued" or "running"));
                return null;
            case "stopJob":
            case "retryJob":
            {
                var id = GetString(p, "id");
                if (method == "stopJob")
                {
                    ArchiveTaskHandle? external;
                    lock (External) external = External.Find(j => j.Id.ToString() == id)?.Handle;
                    if (external != null) { external.Cancel(); return null; }
                }
                var owner = OpenBridges.FirstOrDefault(b => b._jobs.Exists(j => j.Id.ToString() == id));
                var job = owner?._jobs.Find(j => j.Id.ToString() == id);
                if (owner == null || job == null) return null;
                if (method == "stopJob" && job.State is ("queued" or "running"))
                {
                    job.Stop.Cancel();
                    if (job.State == "running") owner._vm.CancelActiveTask();
                }
                if (method == "retryJob" && job.State == "failed")
                {
                    owner._jobs.Remove(job);
                    await owner.RunQueuedJobAsync(new ExtractionJob { Name = job.Name, Run = job.Run });
                }
                return null;
            }

            case "extractArchive":
            {
                var mode = GetString(p, "mode");
                switch (mode)
                {
                    case "here": await EnqueueExtractionAsync(() => _vm.ExtractCurrentArchiveAsync(ExtractMode.Here)); break;
                    case "folder": await EnqueueExtractionAsync(() => _vm.ExtractCurrentArchiveAsync(ExtractMode.ToNamedFolder)); break;
                    case "custom":
                    {
                        var dir = await RunOnUiAsync(() => Win32InteropHelper.PickFolder(_window, title: L10n.S("选择解压目标文件夹")));
                        if (!string.IsNullOrEmpty(dir)) await EnqueueExtractionAsync(() => _vm.ExtractCurrentArchiveAsync(ExtractMode.ToCustom(dir)));
                        break;
                    }
                    case "recursive": await EnqueueExtractionAsync(async () => (await _vm.RecursiveExtractToBottomAsync())?.OutputPath); break;
                    default: await EnqueueExtractionAsync(() => _vm.ExtractCurrentArchiveAsync(ExtractMode.Smart)); break;
                }
                return null;
            }

            case "extractEntries":
            {
                var generation = _listingGeneration;
                var entries = FindVisibleEntries(GetStringArray(p, "entryIds"));
                if (entries.Count > 0)
                {
                    var dir = await RunOnUiAsync(() => Win32InteropHelper.PickFolder(_window, title: L10n.S("选择解压目标文件夹")));
                    if (generation == _listingGeneration && !string.IsNullOrEmpty(dir)) await EnqueueExtractionAsync(() => _vm.ExtractSelectedEntriesAsync(entries, dir));
                }
                return null;
            }

            case "dragOutEntries":
            {
                var entries = FindVisibleEntries(GetStringArray(p, "entryIds"));
                if (entries.Count == 0) return new { started = false };
                var snapshot = _vm.CaptureDragOutSnapshot(entries);
                return new { started = snapshot is not null && BeginDeferredDragOut(snapshot) };
            }

            case "dragOutDirectory":
            {
                var dirPath = GetString(p, "path") ?? string.Empty;
                var entries = _vm.ResolveDirectoryEntriesForDrag(dirPath);
                if (entries.Count == 0) return new { started = false };
                var overrideLabel = string.IsNullOrWhiteSpace(dirPath) ? _vm.CurrentFrame?.DisplayName : null;
                var snapshot = _vm.CaptureDragOutSnapshot(entries, overrideLabel);
                return new { started = snapshot is not null && BeginDeferredDragOut(snapshot) };
            }

            case "testIntegrity":
            {
                var report = await _vm.TestIntegrityAsync();
                if (report is not null)
                {
                    PushEvent("openDialog", new { dialog = "integrity", payload = BuildIntegrityDto(report) });
                }
                return null;
            }

            case "resolveDrop":
                if (_pendingDrop is { } drop && drop.Id == GetString(p, "requestId"))
                {
                    drop.Reply.TrySetResult(GetString(p, "action") switch
                    {
                        "add" => DropAction.Add,
                        "create" => DropAction.Create,
                        _ => DropAction.Cancel
                    });
                }
                return null;

            case "addFilesToArchive":
            {
                var files = await RunOnUiAsync(() => Win32InteropHelper.PickMultipleFiles(_window));
                if (files.Count > 0) await _vm.AddFilesToCurrentArchiveAsync(files);
                return null;
            }

            case "saveArchiveComment":
            {
                await _vm.SaveArchiveCommentAsync(GetString(p, "comment") ?? string.Empty);
                return null;
            }

            case "deleteEntries":
            {
                var entries = FindVisibleEntries(GetStringArray(p, "entryIds"));
                if (entries.Count > 0) await _vm.DeleteEntriesAsync(entries);
                return null;
            }

            case "renameEntry":
            {
                var entry = FindVisibleEntry(GetString(p, "entryId"));
                var newName = GetString(p, "newName");
                if (entry is not null && !string.IsNullOrWhiteSpace(newName))
                {
                    await _vm.RenameEntryAsync(entry, newName);
                }
                return null;
            }

            case "loadPreview":
                return await LoadPreviewDtoAsync(GetString(p, "entryId"), GetBool(p, "force"), GetBool(p, "unlock"));

            case "loadOfficeSheet":
                return await LoadOfficeSheetDtoAsync(GetString(p, "entryId"), GetInt(p, "sheetIndex", -1));

            case "preloadThumbnails":
                return await PreloadThumbnailsAsync(GetStringArray(p, "entryIds"), GetInt(p, "maxSize", 160), GetBool(p, "allFiles"));

            case "openExternal":
            {
                var entry = FindVisibleEntry(GetString(p, "entryId"));
                if (entry is not null && _vm.CurrentFrame is not null)
                {
                    var archivePath = _vm.CurrentFrame.ArchivePath;
                    var cp = _vm.CodePage;
                    var explicitType = CurrentExplicitArchiveType;
                    var cached = await _vm.ExecuteWithPasswordRetryAsync(entry.Name, (pwd, token) =>
                        PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, cancellationToken: token));
                    ShellIntegrationService.OpenWithDefaultApp(cached);
                }
                return null;
            }

            case "copyText":
            {
                var text = GetString(p, "text") ?? string.Empty;
                RunOnUi(() => { try { Clipboard.SetText(text); } catch { } });
                return null;
            }

            case "cancelTask":
                _vm.CancelActiveTask();
                _modalTaskHandle?.Cancel();
                CancelExternalTaskHandles();
                return null;

            case "submitPassword":
                return await SubmitPasswordAsync(p);

            case "pickFilesForCreate":
            {
                bool folder = GetBool(p, "folder");
                if (folder)
                {
                    var d = await RunOnUiAsync(() => Win32InteropHelper.PickFolder(_window, title: L10n.S("选择要压缩的项目")));
                    return new { paths = string.IsNullOrEmpty(d) ? Array.Empty<string>() : new[] { d } };
                }
                return new { paths = await RunOnUiAsync(() => Win32InteropHelper.PickMultipleFiles(_window)) };
            }

            case "pickFolder":
                return new { path = await RunOnUiAsync(() => Win32InteropHelper.PickFolder(_window)) };

            case "pickSaveFile":
            {
                var suggested = GetString(p, "suggestedName") ?? "repaired";
                var ext = GetString(p, "ext") ?? "zip";
                return new { path = await RunOnUiAsync(() => Win32InteropHelper.PickSaveFile(_window, suggested, ext)) };
            }

            case "createArchive":
                return await RunCreateArchiveAsync(p);

            case "getRepairDefaults":
            {
                var src = GetString(p, "sourcePath") ?? _vm.CurrentFrame?.ArchivePath ?? string.Empty;
                if (string.IsNullOrWhiteSpace(src))
                {
                    src = await RunOnUiAsync(() => Win32InteropHelper.PickOpenArchiveFile(_window)) ?? string.Empty;
                }
                return BuildRepairDefaults(src);
            }

            case "runRepair":
                return await RunRepairAsync(p);

            case "verifyRepairedArchive":
            {
                var path = GetString(p, "path") ?? string.Empty;
                var pwd = GetString(p, "password");
                var rep = await SevenZipEngine.Shared.TestIntegrityAsync(path, string.IsNullOrEmpty(pwd) ? null : pwd);
                return BuildIntegrityDto(rep);
            }

            case "revealInExplorer":
            {
                var path = GetString(p, "path");
                if (!string.IsNullOrEmpty(path)) ShellIntegrationService.RevealInExplorer(path);
                return null;
            }

            case "checkUpdates": return await CheckReleaseAsync();
            case "releaseLink":
            {
                int index = GetInt(p, "index", -1);
                if (index >= 0 && index < _releaseLinks.Count)
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(_releaseLinks[index]) { UseShellExecute = true });
                return null;
            }

            case "getSettings":
            {
                var shellStatus = await ShellIntegrationService.GetStatusAsync();
                return new
                {
                    settings = BuildSettingsDto(),
                    shellStatus = new { isEnabled = shellStatus.IsEnabled, statusMessage = shellStatus.StatusMessage }
                };
            }

            case "updateSettings":
                return ApplySettingsUpdate(p);

            case "enableShellExt":
            {
                var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "ParcelZip.exe");
                var (ok, msg) = await ShellIntegrationService.EnableExplorerContextMenuAsync(exe);
                var st = await ShellIntegrationService.GetStatusAsync();
                return new { success = ok, message = msg, shellStatus = new { isEnabled = st.IsEnabled, statusMessage = st.StatusMessage } };
            }

            case "disableShellExt":
            {
                var (ok, msg) = await ShellIntegrationService.DisableExplorerContextMenuAsync();
                var st = await ShellIntegrationService.GetStatusAsync();
                return new { success = ok, message = msg, shellStatus = new { isEnabled = st.IsEnabled, statusMessage = st.StatusMessage } };
            }

            case "refreshShellStatus":
            {
                var st = await ShellIntegrationService.GetStatusAsync();
                return new { isEnabled = st.IsEnabled, statusMessage = st.StatusMessage };
            }

            case "clearCache":
                PreviewCacheManager.Shared.ClearCache();
                NestedWorkspaceManager.Shared.ClearInactiveScratchDirectories();
                return new { message = L10n.S("已清理所有临时预览与嵌套缓存。") };

            default:
                throw new NotSupportedException($"Unknown method: {method}");
        }
    }

    private async Task<DropAction> RequestDropActionAsync(int count)
    {
        if (_core is null || _window.IsDisposed || _pendingDrop is not null) return DropAction.Cancel;
        var requestId = Guid.NewGuid().ToString("N");
        var reply = new TaskCompletionSource<DropAction>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pendingDrop = (requestId, reply);
        try
        {
            PushEvent("openDialog", new { dialog = "drop", payload = new { requestId, count } });
            return await reply.Task;
        }
        finally
        {
            _pendingDrop = null;
        }
    }

    private bool BeginDeferredDragOut(ArchiveDocumentViewModel.DragOutSnapshot snapshot)
    {
        if (_isDraggingOut || _window.IsDisposed || !_window.IsHandleCreated) return false;
        _isDraggingOut = true;
        PushEvent("dragOutState", new { active = true });

        var visual = new DragVisualDescriptor(
            snapshot.Label,
            snapshot.SelectedEntries.Count,
            snapshot.IsDirectory,
            snapshot.RepresentativeExtension,
            IsDarkThemeActive());

        // Defer out of WebView2 WebMessageReceived so Win32 OLE DoDragDrop modal loop never re-enters COM callback.
        try
        {
            _window.BeginInvoke(() =>
            {
                if (_window.IsDisposed)
                {
                    _isDraggingOut = false;
                    return;
                }
                try
                {
                    DeferredFileDragOut.StartDeferredDragOut(
                        visual,
                        materializeAsync: async () =>
                        {
                            var (scratchDir, staged) = await _vm.StageDragOutSnapshotAsync(snapshot);
                            return new DeferredDragPayload(scratchDir, staged);
                        },
                        onFinished: (scratchDir, wasAsync) =>
                        {
                            if (string.IsNullOrEmpty(scratchDir)) return;
                            try
                            {
                                if (wasAsync || !Directory.Exists(scratchDir) || !Directory.EnumerateFileSystemEntries(scratchDir).Any())
                                {
                                    NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratchDir);
                                }
                            }
                            catch { }
                        },
                        ownerWindowHandle: _window.Handle);
                }
                finally
                {
                    _isDraggingOut = false;
                    PushEvent("dragOutState", new { active = false });
                }
            });
            return true;
        }
        catch
        {
            _isDraggingOut = false;
            PushEvent("dragOutState", new { active = false });
            return false;
        }
    }

    private static bool IsDarkThemeActive()
    {
        var theme = AppSettingsStore.Shared.AppTheme;
        if (string.Equals(theme, "dark", StringComparison.OrdinalIgnoreCase)) return true;
        if (string.Equals(theme, "light", StringComparison.OrdinalIgnoreCase)) return false;
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (key?.GetValue("AppsUseLightTheme") is int v) return v == 0;
        }
        catch { }
        return false;
    }

    private static ulong AutoPreviewLimitBytes(ArchiveEntry entry)
    {
        if (entry.IsCameraRawFile) return 200UL * 1024 * 1024;
        if (entry.IsImageFile || entry.IsSvgFile || entry.IsTextLikeFile || entry.IsPdfFile ||
            entry.IsRtfFile || entry.IsFontFile || entry.IsOfficeDocumentFile)
            return 100UL * 1024 * 1024;
        // Ten minutes of CD-quality WAV is about 100 MB, so audio needs more room than other media.
        if (entry.IsAudioFile) return 200UL * 1024 * 1024;
        return 50UL * 1024 * 1024;
    }

    private DetectedArchiveType? CurrentExplicitArchiveType =>
        _vm.Metadata is { IsSplitVolume: false, PolyglotDetection: { } det } && (det.PayloadOffset > 0 || det.IsDisguised)
            ? det.ArchiveType
            : null;

    private async Task<object?> LoadPreviewDtoAsync(string? entryId, bool force = false, bool unlock = false)
    {
        using var fgScope = BeginForegroundPreviewScope();
        var fgToken = fgScope.Token;
        CancelManagedCts(ref _adjacentPrefetchCts);

        var entry = FindVisibleEntry(entryId);
        if (entry is null || _vm.CurrentFrame is null) return null;

        if (entry.IsDirectory)
        {
            return new { kind = "binary", entryId = entry.Id, name = entry.Name, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel, canDrillIn = false };
        }
        if (entry.IsKnownArchiveFile)
        {
            return new { kind = "archive", entryId = entry.Id, name = entry.Name, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel, canDrillIn = true };
        }

        // Large file guard (100% parity with macOS)
        if (!force && entry.Size > AutoPreviewLimitBytes(entry))
        {
            var space = NestedWorkspaceManager.Shared.CheckDiskSpace(entry.Size);
            return new
            {
                kind = "tooLarge",
                entryId = entry.Id,
                name = entry.Name,
                sizeText = entry.FormattedSize,
                kindLabel = entry.KindLabel,
                availableText = ByteCountFormatter.Format(space.AvailableBytes),
                diskSufficient = space.IsSufficient,
                canDrillIn = entry.IsPotentiallyNestedArchive
            };
        }

        // A regular ZIP can list its child without verifying its contents. Try known
        // layer passwords quietly on selection, and only prompt on an explicit unlock.
        if (entry.IsEncrypted && !unlock && !_vm.ArchiveStack.Any(f => !string.IsNullOrEmpty(f.Password)))
        {
            return new { kind = "locked", entryId = entry.Id, name = entry.Name, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel };
        }

        var archivePath = _vm.CurrentFrame.ArchivePath;
        var cp = _vm.CodePage;
        var explicitType = CurrentExplicitArchiveType;

        Task<T> LoadWithPasswordAsync<T>(Func<string?, CancellationToken, Task<T>> load) =>
            _vm.ExecuteWithPasswordRetryAsync(entry.Name, load, async (_, _, isRetry, verify, token) =>
            {
                var response = await RequestPasswordAsync(
                    L10n.S("输入密码以预览文件"),
                    L10n.F("「%@」位于加密压缩包内，密码仅在当前窗口会话中生效。", entry.Name),
                    isRetry, showSessionReuseOption: false, showSkipButton: false, verify, token);
                return response.Cancelled ? null : response.Password;
            }, fgToken, allowPrompt: unlock || !entry.IsEncrypted);

        if (entry.IsEncrypted)
        {
            try
            {
                // Preparing the preview verifies the password and populates the cache used below.
                await LoadWithPasswordAsync((pwd, token) =>
                    PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, PreviewPriority.Foreground, token));
            }
            catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled ||
                                                     (!unlock && ArchivePasswordAttempt.IsPasswordError(ex)))
            {
                return new { kind = "locked", entryId = entry.Id, name = entry.Name, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel };
            }
        }

        if (entry.IsImageFile || entry.IsSvgFile)
        {
            var cached = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, PreviewPriority.Foreground, token));
            fgToken.ThrowIfCancellationRequested();
            var usedPwd = _vm.CurrentFrame?.Password;
            var prepared = await Task.Run(() => PreviewImageTranscoder.PrepareForWebPreview(cached, entry.FileExtension), fgToken);
            fgToken.ThrowIfCancellationRequested();
            var fileName = Path.GetFileName(prepared.DisplayFilePath);
            var url = $"https://parcelzip.preview/{Uri.EscapeDataString(fileName)}";
            // Preload adjacent images in background with cancellation and lower priority than foreground preview
            if (_vm.Metadata?.IsSolid != true || _solidThumbnails) StartAdjacentImagePrefetch(entry, archivePath, usedPwd, cp, explicitType);
            return new
            {
                kind = "image",
                entryId = entry.Id,
                name = entry.Name,
                url,
                width = prepared.Width,
                height = prepared.Height,
                cameraModel = prepared.CameraModel,
                isRaw = entry.IsCameraRawFile,
                sizeText = entry.FormattedSize,
                kindLabel = entry.KindLabel
            };
        }

        if (entry.IsFontFile)
        {
            var cached = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, PreviewPriority.Foreground, token));
            var url = $"https://parcelzip.preview/{Uri.EscapeDataString(Path.GetFileName(cached))}";
            return new { kind = "font", entryId = entry.Id, name = entry.Name, url, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel };
        }

        if (entry.IsOfficeDocumentFile || entry.IsRtfFile)
        {
            var cached = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, PreviewPriority.Foreground, token));
            fgToken.ThrowIfCancellationRequested();
            if (entry.FileExtension is "pages" or "numbers" or "key" &&
                await Task.Run(() => OfficeDocumentPreviewer.TryExtractIWorkPreview(cached), fgToken) is { } pagePicture)
            {
                return new { kind = "image", entryId = entry.Id, name = entry.Name, url = PreviewUrl(pagePicture), sizeText = entry.FormattedSize, kindLabel = entry.KindLabel };
            }
            var doc = await Task.Run(() => OfficeDocumentPreviewer.RenderDocument(cached, entry.FileExtension), fgToken);
            if (doc.Supported)
            {
                string? rawSource = null;
                if (entry.IsRtfFile)
                {
                    try
                    {
                        var rawBytes = await PreviewCacheManager.Shared.ReadCachedBytesAsync(archivePath, entry, _vm.CurrentFrame?.Password, cp, explicitType, 256 * 1024, fgToken);
                        rawSource = DecodeTextSmart(rawBytes, entry.Size > 256 * 1024, cp).Text;
                    }
                    catch (OperationCanceledException) { throw; }
                    catch { }
                }
                return new
                {
                    kind = "office",
                    entryId = entry.Id,
                    name = entry.Name,
                    html = doc.RenderedHtml,
                    text = rawSource ?? doc.PlainText,
                    hasRawSource = entry.IsRtfFile && !string.IsNullOrEmpty(rawSource),
                    formatSummary = doc.FormatSummary,
                    lazySheets = doc.LazySheets,
                    sheetNames = doc.SheetNames,
                    sizeText = entry.FormattedSize,
                    kindLabel = entry.KindLabel
                };
            }
        }

        // Disambiguate .ts / .mts: TypeScript text source vs binary MPEG-TS video stream
        bool treatAsTextTs = false;
        if (entry.FileExtension is "ts" or "mts")
        {
            var probe = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.ReadCachedBytesAsync(archivePath, entry, pwd, cp, explicitType, 4096, token));
            treatAsTextTs = !IsLikelyBinaryData(probe);
        }

        if (entry.IsVideoFile && !treatAsTextTs)
        {
            var cached = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, PreviewPriority.Foreground, token));
            var url = $"https://parcelzip.preview/{Uri.EscapeDataString(Path.GetFileName(cached))}";
            return new { kind = "video", entryId = entry.Id, name = entry.Name, url, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel, canDrillIn = entry.IsPotentiallyNestedArchive };
        }

        if (entry.IsAudioFile)
        {
            var cached = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, PreviewPriority.Foreground, token));
            if (AudioPreviewConverter.NeedsConversion(cached, entry.FileExtension))
            {
                // Without a codec the original goes to the player, whose error handler offers the default app.
                cached = await MediaFoundationAudio.ConvertAsync(cached, fgToken) ?? cached;
                fgToken.ThrowIfCancellationRequested();
            }
            var url = $"https://parcelzip.preview/{Uri.EscapeDataString(Path.GetFileName(cached))}";
            return new { kind = "audio", entryId = entry.Id, name = entry.Name, url, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel };
        }

        if (entry.IsPdfFile)
        {
            var cached = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, PreviewPriority.Foreground, token));
            var url = $"https://parcelzip.preview/{Uri.EscapeDataString(Path.GetFileName(cached))}";
            return new { kind = "pdf", entryId = entry.Id, name = entry.Name, url, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel };
        }

        if (entry.IsTextLikeFile)
        {
            const int maxBytes = 512 * 1024;
            var bytes = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.ReadCachedBytesAsync(archivePath, entry, pwd, cp, explicitType, maxBytes, token));
            bool truncated = entry.Size > (ulong)maxBytes;
            if (IsLikelyBinaryData(bytes))
            {
                var (hexText, sig) = PreviewImageTranscoder.BuildHexPreview(bytes, entry.Size);
                return new
                {
                    kind = "binary",
                    entryId = entry.Id,
                    name = entry.Name,
                    hexText,
                    signatureLabel = sig,
                    inspectedBytes = Math.Min(bytes.Length, 8192),
                    sizeText = entry.FormattedSize,
                    kindLabel = entry.KindLabel,
                    canDrillIn = entry.IsPotentiallyNestedArchive
                };
            }
            var (text, encoding) = DecodeTextSmart(bytes, truncated, cp);
            if (truncated)
            {
                text += $"\n\n--- [{L10n.S("已截断，仅预览前 512 KB")}] ---";
            }
            var kind = entry.IsMarkdownFile ? "markdown"
                : entry.IsSubtitleFile ? "subtitle"
                : entry.IsTabularFile ? "tabular"
                : entry.IsHtmlFile ? "html"
                : "text";
            return new { kind, entryId = entry.Id, name = entry.Name, text, encoding, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel };
        }

        // Unknown binary file -> read first 8 KB for instant Hex Inspector + magic signature
        try
        {
            var headBytes = await LoadWithPasswordAsync((pwd, token) =>
                PreviewCacheManager.Shared.ReadCachedBytesAsync(archivePath, entry, pwd, cp, explicitType, 8192, token));
            if (PreviewTextSniffer.IsLikelyText(headBytes, truncated: entry.Size > (ulong)headBytes.Length))
            {
                const int maxTextBytes = 512 * 1024;
                var textBytes = await PreviewCacheManager.Shared.ReadCachedBytesAsync(
                    archivePath, entry, _vm.CurrentFrame?.Password, cp, explicitType, maxTextBytes, fgToken);
                bool cut = entry.Size > maxTextBytes;
                var (sniffedText, sniffedEncoding) = DecodeTextSmart(textBytes, cut, cp);
                if (cut) sniffedText += $"\n\n--- [{L10n.S("已截断，仅预览前 512 KB")}] ---";
                return new { kind = "text", entryId = entry.Id, name = entry.Name, text = sniffedText, encoding = sniffedEncoding, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel };
            }
            var (hexText, sig) = PreviewImageTranscoder.BuildHexPreview(headBytes, entry.Size);
            return new
            {
                kind = "binary",
                entryId = entry.Id,
                name = entry.Name,
                hexText,
                signatureLabel = sig,
                inspectedBytes = headBytes.Length,
                sizeText = entry.FormattedSize,
                kindLabel = entry.KindLabel,
                canDrillIn = entry.IsPotentiallyNestedArchive
            };
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch
        {
            return new { kind = "binary", entryId = entry.Id, name = entry.Name, sizeText = entry.FormattedSize, kindLabel = entry.KindLabel, canDrillIn = entry.IsPotentiallyNestedArchive };
        }
    }

    private async Task<object?> LoadOfficeSheetDtoAsync(string? entryId, int sheetIndex)
    {
        if (sheetIndex < 0) return null;
        var entry = FindVisibleEntry(entryId);
        if (entry is null || _vm.CurrentFrame is null) return null;
        if (entry.FileExtension is not ("xlsx" or "xlsm" or "xltx" or "xltm")) return null;

        var sheetCts = ReplaceManagedCts(ref _officeSheetCts);
        var ct = sheetCts.Token;
        try
        {
            var archivePath = _vm.CurrentFrame.ArchivePath;
            var cp = _vm.CodePage;
            var explicitType = CurrentExplicitArchiveType;
            var cached = await _vm.ExecuteWithPasswordRetryAsync(entry.Name, (pwd, token) =>
                PreviewCacheManager.Shared.GetCachedFilePathAsync(archivePath, entry, pwd, cp, explicitType, PreviewPriority.Foreground, token),
                cancellationToken: ct);
            ct.ThrowIfCancellationRequested();
            var sheet = await Task.Run(() => OfficeDocumentPreviewer.RenderXlsxSheet(cached, sheetIndex), ct);
            if (!sheet.Supported) return null;

            return new
            {
                entryId = entry.Id,
                sheetIndex = sheet.SheetIndex,
                sheetName = sheet.SheetName,
                html = sheet.PanelInnerHtml,
                text = sheet.PlainText
            };
        }
        finally
        {
            Interlocked.CompareExchange(ref _officeSheetCts, null, sheetCts);
            try { sheetCts.Dispose(); } catch { }
        }
    }

    private void StartAdjacentImagePrefetch(ArchiveEntry currentEntry, string archivePath, string? password, CodePageOption codePage, DetectedArchiveType? explicitType)
    {
        var adjacent = _vm.GetAdjacentImageEntries(currentEntry, 2)
            .Where(adj => adj.Size <= AutoPreviewLimitBytes(adj) && (!adj.IsEncrypted || !string.IsNullOrEmpty(password)))
            .ToList();
        if (adjacent.Count == 0) return;

        var cts = ReplaceManagedCts(ref _adjacentPrefetchCts);
        var ct = cts.Token;
        _ = Task.Run(async () =>
        {
            try
            {
                foreach (var adj in adjacent)
                {
                    if (ct.IsCancellationRequested) break;
                    try
                    {
                        var adjCached = await PreviewCacheManager.Shared.GetCachedFilePathAsync(
                            archivePath, adj, password, codePage, explicitType, PreviewPriority.Background, ct).ConfigureAwait(false);
                        if (ct.IsCancellationRequested) break;
                        _ = PreviewImageTranscoder.PrepareForWebPreview(adjCached, adj.FileExtension);
                    }
                    catch (OperationCanceledException)
                    {
                        break;
                    }
                    catch { }
                }
            }
            finally
            {
                Interlocked.CompareExchange(ref _adjacentPrefetchCts, null, cts);
                try { cts.Dispose(); } catch { }
            }
        });
    }

    private static Task<string?> VideoDurationAsync(string path, CancellationToken token) =>
        NativeMediaInterop.TryGetVideoDurationAsync(path, token);

    private async Task<object> PreloadThumbnailsAsync(List<string> entryIds, int maxSize = 160, bool allFiles = false)
    {
        if (_vm.CurrentFrame is null || entryIds.Count == 0 || (_vm.Metadata?.IsSolid == true && !_solidThumbnails))
        {
            CancelManagedCts(ref _thumbnailBatchCts);
            return new { items = Array.Empty<object>() };
        }

        using var thumbScope = BeginThumbnailBatchScope();
        thumbScope.Cts.CancelAfter(TimeSpan.FromSeconds(15));
        var ct = thumbScope.Token;

        var archivePath = _vm.CurrentFrame.ArchivePath;
        var pwd = _vm.CurrentFrame.Password;
        var cp = _vm.CodePage;
        var explicitType = CurrentExplicitArchiveType;
        int maxDim = Math.Clamp(maxSize, 64, 512);

        var seen = new HashSet<string>(StringComparer.Ordinal);
        var targets = new List<ArchiveEntry>();
        var skippedIds = new ConcurrentBag<string>();
        var lockedIds = new List<string>();
        var iconOnly = new List<ArchiveEntry>();
        foreach (var id in entryIds)
        {
            if (targets.Count >= 48) break;
            if (!seen.Add(id)) continue;
            var entry = FindVisibleEntry(id);
            if (entry is null || entry.IsDirectory) continue;
            bool isPicture = entry.IsImageFile || entry.IsSvgFile;
            if (!isPicture && !allFiles) continue;
            if (entry.UncompressedSize is null || entry.Size > 50UL * 1024 * 1024 ||
                (entry.Size > 8UL * 1024 * 1024 && entry.PackedSize < entry.Size / 1000))
            {
                if (isPicture) skippedIds.Add(entry.Id);
                else iconOnly.Add(entry);
                continue;
            }
            if (entry.IsEncrypted && string.IsNullOrEmpty(pwd))
            {
                // Not a failure: these load as soon as a password is known (other files show their icon).
                if (isPicture) lockedIds.Add(entry.Id);
                else iconOnly.Add(entry);
                continue;
            }
            targets.Add(entry);
        }

        // Files that are not extracted (too large, or locked): Explorer's type icon, by extension only.
        var iconItems = new List<object>();
        try
        {
            foreach (var entry in iconOnly)
            {
                var iconPath = await ShellThumbnailService.TypeIconPngAsync(entry.FileExtension, maxDim, ct).ConfigureAwait(false);
                if (iconPath is not null) iconItems.Add(new { entryId = entry.Id, url = PreviewUrl(iconPath) });
            }
        }
        catch (OperationCanceledException)
        {
            return new { items = Array.Empty<object>() }; // superseded by a newer request
        }

        if (targets.Count == 0) return new { items = iconItems, skippedIds = skippedIds.ToArray(), lockedIds };

        var results = new object?[targets.Count];
        int nextIndex = -1;
        int workerCount = Math.Min(2, targets.Count);
        var workers = new Task[workerCount];
        for (int w = 0; w < workerCount; w++)
        {
            workers[w] = Task.Run(async () =>
            {
                while (!ct.IsCancellationRequested)
                {
                    int idx = Interlocked.Increment(ref nextIndex);
                    if (idx >= targets.Count) break;
                    var entry = targets[idx];
                    try
                    {
                        var cached = await PreviewCacheManager.Shared.GetCachedFilePathAsync(
                            archivePath, entry, pwd, cp, explicitType, PreviewPriority.Background, ct).ConfigureAwait(false);
                        ct.ThrowIfCancellationRequested();
                        if (entry.IsTextLikeFile)
                        {
                            // Text and code: the first lines, drawn by the WebUI as a coloured snapshot.
                            var snippet = ReadThumbnailSnippet(cached, cp);
                            if (snippet is not null && !ct.IsCancellationRequested)
                            {
                                results[idx] = new { entryId = entry.Id, snippet };
                                continue;
                            }
                        }
                        if (!entry.IsImageFile && !entry.IsSvgFile)
                        {
                            // Explorer's own thumbnail (PDF page, video frame, document…), or its type icon.
                            var shellPath = await ShellThumbnailService.ThumbnailPngAsync(cached, entry.FileExtension, maxDim).ConfigureAwait(false);
                            if (shellPath is not null && !ct.IsCancellationRequested)
                            {
                                var duration = entry.IsVideoFile ? await VideoDurationAsync(cached, ct).ConfigureAwait(false) : null;
                                results[idx] = new { entryId = entry.Id, url = PreviewUrl(shellPath), duration };
                            }
                            else if (!ct.IsCancellationRequested)
                                skippedIds.Add(entry.Id);
                            continue;
                        }
                        var prepared = PreviewImageTranscoder.PrepareThumbnailForWeb(cached, entry.FileExtension, maxDim);
                        if (prepared.Supported && !ct.IsCancellationRequested)
                        {
                            results[idx] = new
                            {
                                entryId = entry.Id,
                                url = $"https://parcelzip.preview/{Uri.EscapeDataString(Path.GetFileName(prepared.DisplayFilePath))}"
                            };
                        }
                        else if (!ct.IsCancellationRequested)
                        {
                            skippedIds.Add(entry.Id);
                        }
                    }
                    catch (OperationCanceledException)
                    {
                        break;
                    }
                    catch
                    {
                        if (!ct.IsCancellationRequested) skippedIds.Add(entry.Id);
                    }
                }
            });
        }

        try
        {
            await Task.WhenAll(workers).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { }

        var items = new List<object>(targets.Count + iconItems.Count);
        items.AddRange(iconItems);
        foreach (var item in results)
        {
            if (item is not null) items.Add(item);
        }
        return new { items, skippedIds = skippedIds.ToArray(), lockedIds };
    }

    /// <summary>First characters of a text file for its filmstrip snapshot; null when it is really binary.</summary>
    private static string? ReadThumbnailSnippet(string path, CodePageOption codePage)
    {
        try
        {
            const int max = 4096;
            using var stream = new FileStream(WindowsPathSanitizer.ToLongPath(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var buffer = new byte[max];
            int read = 0;
            while (read < max)
            {
                int n = stream.Read(buffer, read, max - read);
                if (n <= 0) break;
                read += n;
            }
            var bytes = read == max ? buffer : buffer[..read];
            if (IsLikelyBinaryData(bytes)) return null;
            return DecodeTextSmart(bytes, stream.Length > read, codePage).Text;
        }
        catch
        {
            return null;
        }
    }

    private static string PreviewUrl(string filePath) => $"https://parcelzip.preview/{Uri.EscapeDataString(Path.GetFileName(filePath))}";

    private static CancellationTokenSource ReplaceManagedCts(ref CancellationTokenSource? slot)
    {
        var next = new CancellationTokenSource();
        var prev = Interlocked.Exchange(ref slot, next);
        if (prev is not null)
        {
            try { prev.Cancel(); } catch (ObjectDisposedException) { }
        }
        return next;
    }

    private static void CancelManagedCts(ref CancellationTokenSource? slot)
    {
        var prev = Interlocked.Exchange(ref slot, null);
        if (prev is not null)
        {
            try { prev.Cancel(); } catch (ObjectDisposedException) { }
        }
    }

    private CtsScope BeginForegroundPreviewScope()
    {
        var cts = ReplaceManagedCts(ref _foregroundPreviewCts);
        return new CtsScope(cts, () => Interlocked.CompareExchange(ref _foregroundPreviewCts, null, cts));
    }

    private CtsScope BeginThumbnailBatchScope()
    {
        var cts = ReplaceManagedCts(ref _thumbnailBatchCts);
        return new CtsScope(cts, () => Interlocked.CompareExchange(ref _thumbnailBatchCts, null, cts));
    }

    private readonly struct CtsScope : IDisposable
    {
        private readonly Action _clearSlot;
        public CancellationTokenSource Cts { get; }
        public CancellationToken Token => Cts.Token;

        public CtsScope(CancellationTokenSource cts, Action clearSlot)
        {
            Cts = cts;
            _clearSlot = clearSlot;
        }

        public void Dispose()
        {
            _clearSlot();
            try { Cts.Dispose(); } catch { }
        }
    }

    private async Task<object> RunCreateArchiveAsync(JsonElement p)
    {
        var sources = GetStringArray(p, "sources");
        var outputDir = GetString(p, "outputDir") ?? Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
        var rawName = GetString(p, "name")?.Trim();
        var name = WindowsPathSanitizer.SanitizeSegment(string.IsNullOrWhiteSpace(rawName) ? "Archive" : rawName);
        if (string.IsNullOrWhiteSpace(name) || name == "_") name = "Archive";
        var fmt = GetString(p, "format") switch
        {
            "7z" => OutputArchiveFormat.SevenZip,
            "tar" => OutputArchiveFormat.Tar,
            "tar.gz" => OutputArchiveFormat.TarGz,
            "tar.bz2" => OutputArchiveFormat.TarBz2,
            "tar.xz" => OutputArchiveFormat.TarXz,
            _ => OutputArchiveFormat.Zip
        };
        var level = (CompressionLevel)GetInt(p, "level", 5);
        var pwd = GetString(p, "password");
        int split = GetInt(p, "splitVolumeSizeMB", 0);

        bool selfExtracting = fmt.SupportsSelfExtracting() && GetBool(p, "selfExtracting", false);
        var comment = fmt.SupportsComment() ? GetString(p, "comment") : null;
        var extSuffix = "." + (selfExtracting ? "exe" : fmt.FileExtension());
        var fileName = name.EndsWith(extSuffix, StringComparison.OrdinalIgnoreCase) ? name : $"{name}{extSuffix}";
        var outPath = Path.Combine(outputDir, fileName);
        var handle = new ArchiveTaskHandle();
        _modalTaskHandle = handle;
        RegisterExternalTaskHandle(handle);
        using var job = new ExternalJob(fileName, handle);
        try
        {
            PushProgress(new ArchiveTaskProgress(L10n.S("排队中"), -1, fileName));
            using var writer = await ArchiveWriter.AcquireAsync(handle, _windowClosing.Token);
            job.State = "running";
            var created = await SevenZipEngine.Shared.CreateArchiveAsync(
                sources,
                new CompressionOptions
                {
                    OutputPath = outPath,
                    Format = fmt,
                    Level = level,
                    Password = string.IsNullOrEmpty(pwd) ? null : pwd,
                    UseAes256 = GetBool(p, "useAes256", true),
                    EncryptFileNames = GetBool(p, "encryptFileNames", true),
                    SplitVolumeSizeMB = split > 0 ? split : null,
                    ExcludeMacJunk = GetBool(p, "excludeMacJunk", true),
                    SelfExtracting = selfExtracting,
                    Comment = string.IsNullOrWhiteSpace(comment) ? null : comment
                },
                taskHandle: handle,
                onProgress: prog => { job.Progress = prog; PushProgress(prog); });
            job.Complete(created);
            PushProgress(null);
            await _vm.OpenArchiveAsync(created, string.IsNullOrEmpty(pwd) ? null : pwd);
            return new { createdPath = created };
        }
        finally
        {
            UnregisterExternalTaskHandle(handle);
            if (ReferenceEquals(_modalTaskHandle, handle)) _modalTaskHandle = null;
            PushProgress(null);
        }
    }

    private async Task<object> RunRepairAsync(JsonElement p)
    {
        var sourcePath = GetString(p, "sourcePath") ?? _vm.CurrentFrame?.ArchivePath ?? string.Empty;
        var mode = GetString(p, "mode") ?? "strip";
        var outputPath = GetString(p, "outputPath") ?? string.Empty;
        var pwd = GetString(p, "password");

        var handle = new ArchiveTaskHandle();
        _modalTaskHandle = handle;
        RegisterExternalTaskHandle(handle);
        try
        {
            using var writer = await ArchiveWriter.AcquireAsync(handle, _windowClosing.Token);
            RepairReport rep;
            if (mode == "salvage")
            {
                rep = await ArchiveRepairService.Shared.SalvageDamagedArchiveAsync(
                    sourcePath, outputPath, string.IsNullOrEmpty(pwd) ? null : pwd,
                    CodePageOption.Auto, handle, PushProgress);
            }
            else
            {
                rep = await ArchiveRepairService.Shared.StripDisguiseAndRepairAsync(
                    sourcePath, outputPath, handle, PushProgress);
            }
            return new
            {
                mode = rep.Mode == RepairMode.SalvageDamagedArchive ? "salvage" : "strip",
                succeeded = rep.Succeeded,
                outputPath = rep.OutputPath,
                summary = rep.Summary,
                strippedPrefixBytes = rep.StrippedPrefixBytes,
                strippedTrailingBytes = rep.StrippedTrailingBytes,
                adjustedOffsets = rep.AdjustedOffsets,
                salvagedFileCount = rep.SalvagedFileCount,
                damagedEntries = rep.DamagedEntries.Select(d => new { path = d.Path, reason = d.Reason }).ToList()
            };
        }
        finally
        {
            UnregisterExternalTaskHandle(handle);
            if (ReferenceEquals(_modalTaskHandle, handle)) _modalTaskHandle = null;
            PushProgress(null);
        }
    }

    private object BuildRepairDefaults(string sourcePath)
    {
        var det = !string.IsNullOrEmpty(sourcePath) && File.Exists(sourcePath) ? PolyglotDetector.Detect(sourcePath) : null;
        var parentDir = !string.IsNullOrEmpty(sourcePath)
            ? (Path.GetDirectoryName(Path.GetFullPath(sourcePath)) ?? Environment.GetFolderPath(Environment.SpecialFolder.Desktop))
            : Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
        var stem = !string.IsNullOrEmpty(sourcePath) ? SmartExtractService.Shared.CleanArchiveStem(sourcePath) : "Archive";
        var ext = det?.ArchiveType.FileExtension() ?? "zip";
        return new
        {
            sourcePath,
            displayName = Path.GetFileName(sourcePath),
            defaultExt = ext,
            defaultStripOut = Path.Combine(parentDir, $"{stem}_{L10n.S("已修复")}.{ext}"),
            defaultSalvageDir = Path.Combine(parentDir, $"{stem}_{L10n.S("抢救结果")}"),
            detection = det is null ? null : new
            {
                archiveType = det.ArchiveType.DisplayName(),
                isDisguised = det.IsDisguised,
                isZip64 = det.IsZip64,
                payloadOffset = det.PayloadOffset,
                formattedOffset = det.FormattedOffset,
                disguiseContainer = det.DisguiseContainer,
                trailingGarbageBytes = det.TrailingGarbageBytes,
                formattedTrailing = ByteCountFormatter.Format(det.TrailingGarbageBytes)
            }
        };
    }

    private object ApplySettingsUpdate(JsonElement p)
    {
        var s = AppSettingsStore.Shared;
        bool classicMenuNeedsRefresh = false;
        if (TryGetString(p, "appLanguage", out var lang))
        {
            var parsed = AppLanguageHelper.Parse(lang);
            if (s.AppLanguage != parsed) classicMenuNeedsRefresh = true;
            s.AppLanguage = parsed;
        }
        if (TryGetString(p, "theme", out var theme) || TryGetString(p, "appTheme", out theme))
        {
            s.AppTheme = theme;
            RunOnUi(() => _window.UpdateBackdropTheme(s.AppTheme));
        }
        if (TryGetString(p, "explorerMenuStyle", out var style))
        {
            var nextStyle = style == "flat" ? ExplorerMenuStyle.Flat : ExplorerMenuStyle.Submenu;
            if (s.ExplorerMenuStyle != nextStyle) classicMenuNeedsRefresh = true;
            s.ExplorerMenuStyle = nextStyle;
        }
        if (classicMenuNeedsRefresh)
        {
            var exe = CurrentExecutablePath;
            _ = Task.Run(() => ShellIntegrationService.RefreshClassicContextMenuIfRegistered(exe));
        }
        if (TryGetBool(p, "detectDisguisedInExplorerMenu", out var det)) s.DetectDisguisedInExplorerMenu = det;
        if (TryGetString(p, "doubleClickArchiveAction", out var dcAction))
            s.DoubleClickArchiveAction = DoubleClickArchiveActionExtensions.Parse(dcAction);
        if (TryGetBool(p, "skipMacJunkOnExtract", out var junk))
        {
            bool changed = s.SkipMacJunkOnExtract != junk;
            s.SkipMacJunkOnExtract = junk;
            if (changed && _vm.IsArchiveOpen)
            {
                _vm.RefreshForSettingsChange();
                PushEvent("state", BuildArchiveState());
            }
        }
        if (TryGetString(p, "extractConflictPolicy", out var policy)) s.ExtractConflictPolicy = ExtractConflictPolicyExtensions.Parse(policy);
        if (TryGetBool(p, "revealInExplorerAfterExtract", out var rev)) s.RevealInExplorerAfterExtract = rev;
        if (TryGetBool(p, "showSidebarByDefault", out var sb)) s.ShowSidebarByDefault = sb;
        if (TryGetBool(p, "showPreviewInspectorByDefault", out var pv)) s.ShowPreviewInspectorByDefault = pv;
        if (TryGetString(p, "filmstripContent", out var film)) s.FilmstripContent = film;
        if (p.TryGetProperty("defaultPreviewWidthFraction", out var frac) && frac.ValueKind == JsonValueKind.Number && frac.TryGetDouble(out var fv))
            s.DefaultPreviewWidthFraction = fv;

        return new
        {
            settings = BuildSettingsDto(),
            i18n = new { lang = L10n.ResolvedLanguageCode(), strings = L10n.GetCurrentCatalog() }
        };
    }

    private static object BuildSettingsDto()
    {
        var s = AppSettingsStore.Shared;
        return new
        {
            appLanguage = s.AppLanguage.ToCode(),
            theme = s.AppTheme,
            appTheme = s.AppTheme,
            explorerMenuStyle = s.ExplorerMenuStyle == ExplorerMenuStyle.Flat ? "flat" : "submenu",
            detectDisguisedInExplorerMenu = s.DetectDisguisedInExplorerMenu,
            doubleClickArchiveAction = s.DoubleClickArchiveAction.WireValue(),
            skipMacJunkOnExtract = s.SkipMacJunkOnExtract,
            extractConflictPolicy = s.ExtractConflictPolicy.WireValue(),
            revealInExplorerAfterExtract = s.RevealInExplorerAfterExtract,
            showSidebarByDefault = s.ShowSidebarByDefault,
            showPreviewInspectorByDefault = s.ShowPreviewInspectorByDefault,
            defaultPreviewWidthFraction = s.DefaultPreviewWidthFraction,
            filmstripContent = s.FilmstripContent
        };
    }

    private readonly List<string> _releaseLinks = [];
    private static readonly HttpClient Releases = new() { Timeout = TimeSpan.FromSeconds(12) };

    private async Task<object> CheckReleaseAsync()
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, "https://api.github.com/repos/ArtoriaShu/ParcelZip/releases/latest");
        request.Headers.UserAgent.ParseAdd("ParcelZip");
        using var response = await Releases.SendAsync(request);
        response.EnsureSuccessStatusCode();
        using var document = JsonDocument.Parse(await response.Content.ReadAsStreamAsync());
        var match = StableRelease.Match(document.RootElement, typeof(WebBridge).Assembly.GetName().Version!);
        _releaseLinks.Clear();
        _releaseLinks.AddRange(match.Links);
        return new { match.Current, match.Tag, match.Newer, match.Names };
    }

    private object BuildArchiveState(bool fullSnapshot = false)
    {
        var state = new Dictionary<string, object?>
        {
            ["isOpen"] = _vm.IsArchiveOpen,
            ["archivePath"] = _vm.CurrentFrame?.ArchivePath ?? string.Empty,
            ["windowTitle"] = _vm.WindowTitle,
            ["isEditable"] = _vm.IsEditable,
            ["canNavigateUp"] = _vm.CanNavigateUp,
            ["canQuickRecursiveUnpack"] = _vm.CanQuickRecursiveUnpack,
            ["codePage"] = _vm.CodePage.WireValue(),
            ["sortColumn"] = _vm.SortColumn.ToString().ToLowerInvariant(),
            ["sortAscending"] = _vm.SortAscending,
            ["currentDirectoryPath"] = _vm.CurrentDirectoryPath,
            ["isSolid"] = _vm.Metadata?.IsSolid == true,
            ["listingGeneration"] = _listingGeneration,
            ["imageScope"] = _vm.ImageScope,
            ["archiveDirectory"] = Path.GetDirectoryName(_vm.ArchiveStack.FirstOrDefault()?.ArchivePath),
            ["searchQuery"] = _vm.SearchQuery,
            ["polyglotBadge"] = _vm.PolyglotBadgeText,
            ["polyglot"] = _vm.Metadata?.PolyglotDetection is { IsDisguised: true } detection
                ? new
                {
                    archiveType = detection.ArchiveType.DisplayName(),
                    container = detection.DisguiseContainer,
                    offset = detection.PayloadOffset,
                    offsetText = detection.FormattedOffset,
                    trailingText = detection.TrailingGarbageBytes > 0 ? ByteCountFormatter.Format(detection.TrailingGarbageBytes) : null
                }
                : null,
            ["archiveComment"] = _vm.ArchiveComment,
            ["canEditComment"] = _vm.CanEditArchiveComment,
            ["statusSummary"] = _vm.StatusSummary,
            ["archiveType"] = _vm.ArchiveTypeLabel,
            ["isZip64"] = _vm.IsZip64Archive,
            ["physicalSizeText"] = _vm.PhysicalSizeText,
            ["isNested"] = _vm.IsInsideNestedArchive,
            ["breadcrumbs"] = _vm.Breadcrumbs.Select(b => new
            {
                label = b.Label,
                frameIndex = b.FrameIndex,
                directoryPath = b.DirectoryPath,
                isArchiveFrame = b.IsArchiveFrame,
                isDisguised = b.IsDisguised
            }).ToList()
        };
        var tree = _vm.RootDirectory;
        if (fullSnapshot || !ReferenceEquals(tree, _sentDirectoryTree))
        {
            state["directoryTree"] = tree is null ? null : MapTree(tree);
            _sentDirectoryTree = tree;
        }
        if (fullSnapshot || _sentEntriesRevision != _vm.VisibleEntriesRevision)
        {
            // Avoid simultaneously allocating the DTOs and several complete UTF-16 JSON
            // copies for very large listings. WebView2 delivers these messages in order.
            var entries = _vm.VisibleEntries;
            var folderLabel = L10n.S("文件夹");
            var fileLabel = L10n.S("文件");
            _pagedListingId = null;
            if (entries.Count <= 4096) state["entries"] = entries.Select(e => BuildEntryDto(e, folderLabel, fileLabel)).ToArray();
            else
            {
                var id = Guid.NewGuid().ToString("N");
                int offset = 0;
                // Keep IDs, names and selection data local to the WebView. Formatting and
                // serializing every column is expensive and unnecessary outside the viewport.
                _pagedListingId = id;
                state["pageSize"] = ListingPageSize;
                foreach (var batch in entries.Chunk(2048))
                {
                    PushEvent("listingChunk", new { id, offset, entries = batch.Select(e => new ListingIndexEntry(e)) });
                    offset += batch.Length;
                }
                state["listingId"] = id;
                state["listingCount"] = offset;
            }
            state["restoredEntryId"] = _vm.RestoredEntryId;
            _sentEntriesRevision = _vm.VisibleEntriesRevision;
        }
        return state;
    }

    // Only the index is sparse. Preserve unknown vs zero sizes and keep the
    // full DTO and event envelope (including offset zero) unchanged.
    private readonly struct ListingIndexEntry(ArchiveEntry entry)
    {
        public string Id => entry.Id;
        public ulong? Size => entry.UncompressedSize;
        public string FileType => ClassifyFileType(entry);
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public string? Name => entry.Name == entry.Id ? null : entry.Name;
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public string? Path => entry.Path == entry.Id ? null : entry.Path;
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public string? NormalizedPath => entry.NormalizedPath == entry.Id ? null : entry.NormalizedPath;
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool IsDirectory => entry.IsDirectory;
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool IsEncrypted => entry.IsEncrypted;
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool IsKnownArchive => entry.IsKnownArchiveFile;
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool IsPotentiallyNestedArchive => entry.IsPotentiallyNestedArchive;
    }

    private static object BuildEntryDto(ArchiveEntry e, string folderLabel, string fileLabel) => new
        {
            id = e.Id,
            path = e.Path,
            normalizedPath = e.NormalizedPath,
            name = e.Name,
            isDirectory = e.IsDirectory,
            size = e.UncompressedSize,
            exactBytes = e.UncompressedSize?.ToString(System.Globalization.CultureInfo.InvariantCulture),
            packedSize = e.PackedSize,
            formattedSize = e.FormattedSize,
            formattedPackedSize = e.FormattedPackedSize,
            compressionRatio = e.CompressionRatio is { } r ? (int)Math.Round(r * 100) : (int?)null,
            formattedRatio = e.FormattedRatio,
            method = e.Method,
            crc = e.Crc,
            kindLabel = e.IsDirectory ? folderLabel : (string.IsNullOrEmpty(e.FileExtension) ? fileLabel : e.FileExtension.ToUpperInvariant()),
            formattedModified = e.FormattedModified,
            isEncrypted = e.IsEncrypted,
            fileType = ClassifyFileType(e),
            isKnownArchive = e.IsKnownArchiveFile,
            isPotentiallyNestedArchive = e.IsPotentiallyNestedArchive
    };

    private static object MapTree(ArchiveDirectoryNode node) => new
    {
        fullPath = node.FullPath,
        name = node.Name,
        totalFileCount = node.TotalFileCount,
        children = node.Children.Select(MapTree).ToList()
    };

    private static string ClassifyFileType(ArchiveEntry e)
    {
        if (e.IsDirectory) return "dir";
        if (e.IsImageFile || e.IsSvgFile) return "image";
        if (e.IsVideoFile) return "video";
        if (e.IsAudioFile) return "audio";
        if (e.IsPdfFile) return "pdf";
        if (e.IsFontFile) return "font";
        if (e.IsOfficeDocumentFile || e.IsRtfFile) return "office";
        if (e.IsMarkdownFile) return "markdown";
        if (e.IsSubtitleFile) return "subtitle";
        if (e.IsTabularFile) return "tabular";
        if (e.IsHtmlFile) return "html";
        if (e.IsTextLikeFile) return "text";
        if (e.IsKnownArchiveFile) return "archive";
        return "other";
    }

    private static object BuildIntegrityDto(IntegrityTestReport r) => new
    {
        archivePath = r.ArchivePath,
        fileName = Path.GetFileName(r.ArchivePath),
        passed = r.Passed,
        testedFilesCount = r.TestedFilesCount,
        totalUncompressedBytes = r.TotalUncompressedBytes,
        formattedSize = ByteCountFormatter.Format(r.TotalUncompressedBytes),
        formattedTotalSize = ByteCountFormatter.Format(r.TotalUncompressedBytes),
        durationSeconds = r.DurationSeconds,
        rawSummary = r.RawSummary,
        errors = r.Errors
    };

    public void PushProgress(ArchiveTaskProgress? p)
    {
        if (_core is null || _window.IsDisposed) return;
        long gen = Interlocked.Increment(ref _progressGen);
        object? payload = p is null
            ? null
            : new
            {
                title = p.Title,
                fraction = p.FractionCompleted,
                currentItem = p.CurrentItem,
                speedText = p.BytesPerSecond is { } bps && double.IsFinite(bps) && bps > 0
                    ? $"{ByteCountFormatter.Format((ulong)Math.Min(bps, (double)ulong.MaxValue / 2))}/s"
                    : string.Empty,
                etaText = p.EstimatedRemainingSeconds is { } eta && double.IsFinite(eta) && eta > 0.5
                    ? L10n.F("剩余 %@", ByteCountFormatter.FormatDuration(eta))
                    : string.Empty
            };
        var json = JsonSerializer.Serialize(new { type = "event", @event = "progress", data = payload }, JsonOptions);
        RunOnUi(() =>
        {
            // Drop stale queued progress updates so a delayed background tick can never resurrect a cleared banner
            if (gen != Volatile.Read(ref _progressGen)) return;
            try { _core?.PostWebMessageAsJson(json); } catch { }
        });
    }

    private void OnViewModelPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ArchiveDocumentViewModel.CurrentDirectoryPath)
            or nameof(ArchiveDocumentViewModel.SearchQuery) or nameof(ArchiveDocumentViewModel.CodePage))
        {
            if (e.PropertyName != nameof(ArchiveDocumentViewModel.SearchQuery))
            {
                CancelManagedCts(ref _foregroundPreviewCts);
                CancelManagedCts(ref _officeSheetCts);
            }
            CancelManagedCts(ref _adjacentPrefetchCts);
            CancelManagedCts(ref _thumbnailBatchCts);
        }
        else if (e.PropertyName == nameof(ArchiveDocumentViewModel.ActiveTask)) PushProgress(_vm.ActiveTask);
        else if (e.PropertyName == nameof(ArchiveDocumentViewModel.ToastMessage) && !string.IsNullOrEmpty(_vm.ToastMessage))
            PushToast(_vm.ToastMessage);
    }

    private void OnArchiveStateChanged()
    {
        _solidThumbnails = false;
        _listingGeneration++;
        _chosenDirectory = null;
        CancelManagedCts(ref _foregroundPreviewCts);
        CancelManagedCts(ref _officeSheetCts);
        CancelManagedCts(ref _adjacentPrefetchCts);
        CancelManagedCts(ref _thumbnailBatchCts);
        RunOnUi(() => _window.Text = _vm.WindowTitle);
        PushEvent("state", BuildArchiveState());
    }

    private void OnLanguageChanged()
    {
        PushEvent("i18n", new { lang = L10n.ResolvedLanguageCode(), strings = L10n.GetCurrentCatalog() });
    }

    private ArchiveEntry? FindVisibleEntry(string? id) =>
        _vm.FindVisibleEntry(id);

    private List<ArchiveEntry> FindVisibleEntries(IReadOnlyList<string> ids) => _vm.FindVisibleEntries(ids);

    internal static bool IsLikelyBinaryData(byte[] bytes)
    {
        if (bytes.Length == 0) return false;
        // Skip BOM-marked UTF-16 / UTF-32
        if (bytes.Length >= 4 && ((bytes[0] == 0xFF && bytes[1] == 0xFE && bytes[2] == 0x00 && bytes[3] == 0x00) ||
                                  (bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0xFE && bytes[3] == 0xFF)))
            return false;
        if (bytes.Length >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF)))
            return false;

        int sample = Math.Min(bytes.Length, 4096);
        int nuls = 0, evenNuls = 0, oddNuls = 0;
        for (int i = 0; i < sample; i++)
        {
            if (bytes[i] == 0)
            {
                nuls++;
                if ((i & 1) == 0) evenNuls++; else oddNuls++;
            }
        }
        if (nuls == 0) return false;
        double ratio = (double)nuls / sample;
        // Alternating NULs indicate BOM-less UTF-16, not binary
        if (ratio > 0.15 && (oddNuls > evenNuls * 4 || evenNuls > oddNuls * 4)) return false;
        return nuls >= 4 || ratio > 0.01;
    }

    internal static (string Text, string EncodingName) DecodeTextSmart(
        byte[] bytes, bool truncated = false, CodePageOption preferredCodePage = CodePageOption.Auto)
    {
        if (bytes.Length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xFE && bytes[2] == 0x00 && bytes[3] == 0x00)
        {
            int len = bytes.Length - 4;
            if (truncated) len -= len % 4;
            return (Encoding.UTF32.GetString(bytes, 4, len), "UTF-32 LE");
        }
        if (bytes.Length >= 4 && bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0xFE && bytes[3] == 0xFF)
        {
            int len = bytes.Length - 4;
            if (truncated) len -= len % 4;
            return (new UTF32Encoding(bigEndian: true, byteOrderMark: false).GetString(bytes, 4, len), "UTF-32 BE");
        }
        if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
        {
            var body = TrimTruncatedUtf8(bytes.AsSpan(3), truncated);
            return (Encoding.UTF8.GetString(body), "UTF-8 (BOM)");
        }
        if (bytes.Length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE)
        {
            int len = bytes.Length - 2;
            if ((len & 1) != 0) len--;
            return (Encoding.Unicode.GetString(bytes, 2, len), "UTF-16 LE");
        }
        if (bytes.Length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF)
        {
            int len = bytes.Length - 2;
            if ((len & 1) != 0) len--;
            return (Encoding.BigEndianUnicode.GetString(bytes, 2, len), "UTF-16 BE");
        }

        // BOM-less UTF-16 detection
        int sample = Math.Min(bytes.Length, 4096);
        int evenNuls = 0, oddNuls = 0;
        for (int i = 0; i < sample; i++)
        {
            if (bytes[i] == 0) { if ((i & 1) == 0) evenNuls++; else oddNuls++; }
        }
        if (sample > 8 && (oddNuls + evenNuls) > sample * 0.15 && (oddNuls > evenNuls * 4 || evenNuls > oddNuls * 4))
        {
            int len = bytes.Length & ~1;
            return oddNuls > evenNuls
                ? (Encoding.Unicode.GetString(bytes, 0, len), "UTF-16 LE")
                : (Encoding.BigEndianUnicode.GetString(bytes, 0, len), "UTF-16 BE");
        }

        var utf8Span = TrimTruncatedUtf8(bytes, truncated);
        try
        {
            return (new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(utf8Span), "UTF-8");
        }
        catch
        {
            int cpNum = preferredCodePage switch
            {
                CodePageOption.ShiftJis => 932,
                CodePageOption.Big5 => 950,
                CodePageOption.EucKr => 949,
                _ => 936
            };
            string cpLabel = cpNum switch
            {
                932 => "Shift-JIS (CP932)",
                950 => "Big5 (CP950)",
                949 => "EUC-KR (CP949)",
                _ => "GBK (CP936)"
            };
            try { return (Encoding.GetEncoding(cpNum).GetString(bytes), cpLabel); }
            catch { return (Encoding.UTF8.GetString(utf8Span), "UTF-8"); }
        }
    }

    private static ReadOnlySpan<byte> TrimTruncatedUtf8(ReadOnlySpan<byte> span, bool truncated)
    {
        if (!truncated || span.Length == 0) return span;
        int i = span.Length - 1;
        int minIdx = Math.Max(0, span.Length - 4);
        int cont = 0;
        while (i >= minIdx && (span[i] & 0xC0) == 0x80)
        {
            cont++;
            if (i == 0) break;
            i--;
        }
        byte lead = span[i];
        int expected = lead < 0x80 ? 1 : (lead & 0xE0) == 0xC0 ? 2 : (lead & 0xF0) == 0xE0 ? 3 : (lead & 0xF8) == 0xF0 ? 4 : 1;
        return (cont + 1 < expected) ? span[..i] : span;
    }

    private void RunOnUi(Action action)
    {
        if (_window.IsDisposed || !_window.IsHandleCreated) return;
        try
        {
            if (_window.InvokeRequired) _window.BeginInvoke(action);
            else action();
        }
        catch (ObjectDisposedException) { }
        catch (InvalidOperationException) { }
    }

    private void RunOnUiDeferred(Action action)
    {
        if (_window.IsDisposed || !_window.IsHandleCreated) return;
        try
        {
            _window.BeginInvoke(() =>
            {
                if (!_window.IsDisposed) action();
            });
        }
        catch (ObjectDisposedException) { }
        catch (InvalidOperationException) { }
    }

    private Task<T> RunOnUiAsync<T>(Func<T> func)
    {
        var tcs = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (_window.IsDisposed || !_window.IsHandleCreated)
        {
            tcs.TrySetCanceled();
            return tcs.Task;
        }
        try
        {
            _window.BeginInvoke(() =>
            {
                if (_window.IsDisposed) { tcs.TrySetCanceled(); return; }
                try { tcs.TrySetResult(func()); }
                catch (Exception ex) { tcs.TrySetException(ex); }
            });
        }
        catch (Exception ex)
        {
            tcs.TrySetException(ex);
        }
        return tcs.Task;
    }

    private static string? GetString(JsonElement el, string name) =>
        el.ValueKind == JsonValueKind.Object && el.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    private static bool TryGetString(JsonElement el, string name, out string value)
    {
        var s = GetString(el, name);
        if (s is not null) { value = s; return true; }
        value = string.Empty;
        return false;
    }

    private static bool GetBool(JsonElement el, string name, bool fallback = false) =>
        el.ValueKind == JsonValueKind.Object && el.TryGetProperty(name, out var v) && (v.ValueKind == JsonValueKind.True || v.ValueKind == JsonValueKind.False)
            ? v.GetBoolean()
            : fallback;

    private static bool TryGetBool(JsonElement el, string name, out bool value)
    {
        if (el.ValueKind == JsonValueKind.Object && el.TryGetProperty(name, out var v) && (v.ValueKind == JsonValueKind.True || v.ValueKind == JsonValueKind.False))
        {
            value = v.GetBoolean();
            return true;
        }
        value = false;
        return false;
    }

    private static int GetInt(JsonElement el, string name, int fallback = 0) =>
        el.ValueKind == JsonValueKind.Object && el.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out var i) ? i : fallback;

    private static List<string> GetStringArray(JsonElement el, string name)
    {
        var list = new List<string>();
        if (el.ValueKind == JsonValueKind.Object && el.TryGetProperty(name, out var arr) && arr.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in arr.EnumerateArray())
            {
                if (item.ValueKind == JsonValueKind.String && item.GetString() is { } s) list.Add(s);
            }
        }
        return list;
    }

    public void Dispose()
    {
        _windowClosing.Cancel();
        OpenBridges.Remove(this);
        _pendingDrop?.Reply.TrySetResult(DropAction.Cancel);
        CancelManagedCts(ref _searchCts);
        _modalTaskHandle?.Cancel();
        CancelExternalTaskHandles();
        CancelManagedCts(ref _foregroundPreviewCts);
        CancelManagedCts(ref _officeSheetCts);
        CancelManagedCts(ref _adjacentPrefetchCts);
        CancelManagedCts(ref _thumbnailBatchCts);
        _vm.PropertyChanged -= OnViewModelPropertyChanged;
        _vm.ArchiveStateChanged -= OnArchiveStateChanged;
        L10n.LanguageChanged -= OnLanguageChanged;
        if (_core is not null) _core.WebMessageReceived -= OnWebMessageReceived;
        foreach (var requestId in _pendingPasswords.Keys)
        {
            if (!_pendingPasswords.TryRemove(requestId, out var request)) continue;
            try { request.VerificationCancellation.Cancel(); } catch (ObjectDisposedException) { }
            request.Completion.TrySetResult(new PasswordPromptResponse(string.Empty, false, false, true));
        }
    }
}

using ParcelZip.App.ViewModels;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using DropAction = ParcelZip.App.ViewModels.ArchiveDocumentViewModel.DropAction;
using Xunit;

namespace ParcelZip.Tests;

public sealed class DocumentFlowTests : IDisposable
{
    private sealed class Settings : IExtractionSettings
    {
        public bool SkipMacJunkOnExtract => true;
        public ExtractConflictPolicy ExtractConflictPolicy => ExtractConflictPolicy.KeepBoth;
        public bool RevealInExplorerAfterExtract => false;
    }

    private readonly string _root = Directory.CreateTempSubdirectory("ParcelZipDocument-").FullName;
    private readonly ArchiveDocumentViewModel _document = new(new Settings());
    private const string Outer = "outer-fixture";
    private const string Inner = "inner-fixture";
    private const string Photo = "画像サンプル.png";
    private static readonly byte[] Image = Convert.FromBase64String(
        "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFklEQVR42mPQCDjxvwKIGTQWABlADABTZAo9Dx1ELAAAAABJRU5ErkJggg==");
    private readonly Queue<string> _answers = new();
    private int _prompts;

    public DocumentFlowTests()
    {
        _document.PasswordPromptHandler = async (_, _, _, verify, token) =>
        {
            _prompts++;
            if (!_answers.TryDequeue(out var answer)) return null;
            await verify(answer, token);
            return answer;
        };
    }

    [Fact]
    public async Task LargeNameSortKeepsPositionsAcrossFilterAndDirectionChanges()
    {
        var file = Path.Combine(_root, "ordered.zip");
        using (var zip = System.IO.Compression.ZipFile.Open(file, System.IO.Compression.ZipArchiveMode.Create))
        {
            for (int i = 0; i < 5000; i++) zip.CreateEntry($"item-{i}.txt");
        }
        Assert.True(await _document.OpenArchiveAsync(file));
        Assert.Equal("item-9.txt", _document.VisibleEntries[9].Name);
        _document.ToggleSort(ArchiveSortColumn.Name);
        Assert.Equal("item-4999.txt", _document.VisibleEntries[0].Name);
        Assert.Same(_document.VisibleEntries[4999], _document.FindVisibleEntry("item-0.txt"));
        _document.SearchQuery = "item-499";
        Assert.Equal(11, _document.VisibleEntries.Count);
        Assert.Null(_document.FindVisibleEntry("item-0.txt"));
        _document.SearchQuery = "";
        _document.ToggleSort(ArchiveSortColumn.Name);
        Assert.Equal("item-4999.txt", _document.VisibleEntries[4999].Name);
    }

    [Fact]
    public async Task ImageScopeAndNestedSearchRespectLocationAndLimits()
    {
        var file = Path.Combine(_root, "browser.zip");
        using (var zip = System.IO.Compression.ZipFile.Open(file, System.IO.Compression.ZipArchiveMode.Create))
        {
            foreach (var name in new[] { "one.png", "sub/two.png" })
            {
                using var picture = zip.CreateEntry(name).Open();
                picture.Write(Image);
            }
            using var child = zip.CreateEntry("nested.zip").Open();
            using var nested = new System.IO.Compression.ZipArchive(child, System.IO.Compression.ZipArchiveMode.Create);
            using var item = nested.CreateEntry("images/needle.txt").Open();
            item.Write("result"u8);
        }
        Assert.True(await _document.OpenArchiveAsync(file));
        var folder = Assert.Single(_document.VisibleEntries, e => e.IsDirectory);
        Assert.Equal((ulong)Image.Length, await _document.EstimateSelectedSizeAsync([folder]));
        _document.SetImageScope(1);
        Assert.Single(_document.VisibleEntries);
        _document.SetImageScope(2);
        Assert.Equal(2, _document.VisibleEntries.Count);
        Assert.Equal((ulong)Image.Length, await _document.EstimateSelectedSizeAsync([folder, _document.FindVisibleEntry("sub/two.png")!]));
        var output = Path.Combine(_root, "selected-output");
        Assert.NotNull(await _document.ExtractSelectedEntriesAsync([folder, _document.FindVisibleEntry("sub/two.png")!], output));
        var extracted = Assert.Single(Directory.EnumerateFiles(output, "*", SearchOption.AllDirectories));
        Assert.Equal(Path.Combine(output, "sub", "two.png"), extracted);
        Assert.Equal(Image, await File.ReadAllBytesAsync(extracted));
        Assert.Equal("sub/two.png", _document.ShowInOriginalFolder("sub/two.png"));
        Assert.Equal("sub", _document.CurrentDirectoryPath);
        Assert.Equal(0, _document.ImageScope);
        _document.CurrentDirectoryPath = "";
        await _document.FindFilesAsync(1, "needle", "", null, null, CancellationToken.None);
        Assert.Null(await _document.LocateFileAsync(0));
        await _document.FindFilesAsync(2, "needle", "txt", "1", null, CancellationToken.None);
        Assert.Null(await _document.LocateFileAsync(0));
        await _document.FindFilesAsync(2, "needle", ".TXT", null, null, CancellationToken.None);
        Assert.Equal("images/needle.txt", await _document.LocateFileAsync(0));
        Assert.Equal("images", _document.CurrentDirectoryPath);
        Assert.Equal(1, _document.NestedDepth);
        Assert.Null(await _document.LocateFileAsync(0));
        Assert.Equal(0, _prompts);
    }

    [Fact]
    public async Task DraggingImagesFromDifferentFoldersKeepsEveryDuplicateName()
    {
        var file = Path.Combine(_root, "photos.zip");
        string[] paths = ["a/photo.png", "b/photo.png", "c/PHOTO.png", "d/photo_1.png"];
        using (var zip = System.IO.Compression.ZipFile.Open(file, System.IO.Compression.ZipArchiveMode.Create))
        {
            foreach (var path in paths)
            {
                using var writer = new StreamWriter(zip.CreateEntry(path).Open());
                writer.Write(path);
            }
        }
        Assert.True(await _document.OpenArchiveAsync(file));
        _document.SetImageScope(2);
        Assert.Equal(paths.Length, _document.VisibleEntries.Count);
        var (scratch, staged) = await _document.StageEntriesForDragOutAsync(_document.VisibleEntries);
        Assert.NotNull(scratch);
        try
        {
            Assert.Equal(paths.Length, staged.Count);
            Assert.All(staged, path => Assert.Equal(scratch, Path.GetDirectoryName(path)));
            Assert.Equal(paths.Order(), staged.Select(File.ReadAllText).Order());
        }
        finally
        {
            NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
        }
    }

    [Fact]
    public async Task DraggingNestedSubfolderPromotesOnlySelectedFolder()
    {
        var file = Path.Combine(_root, "nested-drag.zip");
        using (var zip = System.IO.Compression.ZipFile.Open(file, System.IO.Compression.ZipArchiveMode.Create))
        {
            using (var w = new StreamWriter(zip.CreateEntry("outer/inner/hello.txt").Open())) w.Write("hello-inner");
            using (var w = new StreamWriter(zip.CreateEntry("outer/note.txt").Open())) w.Write("outer-note");
            using (var w = new StreamWriter(zip.CreateEntry("other/skip.txt").Open())) w.Write("skip");
        }
        Assert.True(await _document.OpenArchiveAsync(file));
        var innerEntries = _document.ResolveDirectoryEntriesForDrag("outer/inner");
        Assert.Single(innerEntries);
        var (scratch, staged) = await _document.StageEntriesForDragOutAsync(innerEntries);
        Assert.NotNull(scratch);
        try
        {
            Assert.Single(staged);
            Assert.Equal("inner", Path.GetFileName(staged[0]));
            Assert.Equal(scratch, Path.GetDirectoryName(staged[0]));
            Assert.Equal("hello-inner", File.ReadAllText(Path.Combine(staged[0], "hello.txt")));
        }
        finally
        {
            NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
        }

        // Root directory drag exports top-level folders directly
        var rootEntries = _document.ResolveDirectoryEntriesForDrag("");
        Assert.Equal(2, rootEntries.Count);
        var (rootScratch, rootStaged) = await _document.StageEntriesForDragOutAsync(rootEntries);
        Assert.NotNull(rootScratch);
        try
        {
            Assert.Equal(["other", "outer"], rootStaged.Select(p => Path.GetFileName(p)!).Order().ToArray());
            Assert.Equal("outer-note", File.ReadAllText(Path.Combine(rootScratch, "outer", "note.txt")));
        }
        finally
        {
            NestedWorkspaceManager.Shared.ReleaseScratchDirectory(rootScratch);
        }
    }

    [Fact]
    public void DeferredDataObjectDelaysMaterializationUntilDrop()
    {
        var file = Path.Combine(_root, "deferred.txt");
        File.WriteAllText(file, "payload");
        int materializeCalls = 0;
        bool? finishedAsync = null;

        using var dataObj = new ParcelZip.App.Interop.DeferredFileDragOut.DeferredHDropDataObject(
            materializeAsync: () =>
            {
                Interlocked.Increment(ref materializeCalls);
                return Task.FromResult(new ParcelZip.App.Interop.DeferredDragPayload(null, [file]));
            },
            uiThreadId: -1,
            onFinished: (_, wasAsync) => finishedAsync = wasAsync);

        var hdropFmt = new System.Runtime.InteropServices.ComTypes.FORMATETC
        {
            cfFormat = 15,
            dwAspect = System.Runtime.InteropServices.ComTypes.DVASPECT.DVASPECT_CONTENT,
            lindex = -1,
            tymed = System.Runtime.InteropServices.ComTypes.TYMED.TYMED_HGLOBAL
        };

        // Hover probing advertises CF_HDROP without running extraction
        Assert.Equal(0, dataObj.QueryGetData(ref hdropFmt));
        Assert.Equal(0, materializeCalls);

        // Starting async drop triggers extraction once when GetData is called
        Assert.Equal(0, dataObj.StartOperation(null));
        Assert.True(dataObj.WasAsyncOperationStarted);
        dataObj.GetData(ref hdropFmt, out var medium1);
        Assert.Equal(System.Runtime.InteropServices.ComTypes.TYMED.TYMED_HGLOBAL, medium1.tymed);
        Assert.NotEqual(IntPtr.Zero, medium1.unionmember);
        Assert.Equal(1, materializeCalls);

        // Second GetData reuses the cached payload without re-extracting
        dataObj.GetData(ref hdropFmt, out var medium2);
        Assert.Equal(1, materializeCalls);

        Assert.Equal(0, dataObj.EndOperation(0, null, 1));
        Assert.True(finishedAsync);
    }

    [Fact]
    public async Task LockedNestedSearchDoesNotPrompt()
    {
        await OpenAsync(Inner);
        await _document.FindFilesAsync(2, Photo, "", null, null, CancellationToken.None);
        Assert.Null(await _document.LocateFileAsync(0));
        Assert.Equal(0, _prompts);
    }

    [Fact]
    public async Task WriterCancelsQueuedTasksAndReleasesTheLane()
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        using (await ParcelZip.App.ArchiveWriter.AcquireAsync(token: timeout.Token))
        {
            var handle = new ArchiveTaskHandle();
            var queued = ParcelZip.App.ArchiveWriter.AcquireAsync(handle, timeout.Token);
            Assert.False(queued.IsCompleted);
            handle.Cancel();
            var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => queued);
            Assert.Equal(ArchiveEngineErrorKind.Cancelled, error.Kind);
        }
        using var next = await ParcelZip.App.ArchiveWriter.AcquireAsync(token: timeout.Token);
    }

    [Fact]
    public void DiskHeadroomAndUnitBoundaries()
    {
        const ulong margin = 100UL * 1024 * 1024;
        var warning = ArchiveEngineException.InsufficientDiskSpace(9, 87UL << 20).Message;
        foreach (var bytes in new[] { 9UL, margin, 87UL << 20 })
            Assert.Contains(ByteCountFormatter.Format(bytes), warning);
        Assert.False(new DiskSpaceInfo(ulong.MaxValue, ulong.MaxValue, _root).IsSufficient);
        Assert.True(new DiskSpaceInfo(1, margin + 1, _root).IsSufficient);
        Assert.False(new DiskSpaceInfo(1, margin, _root).IsSufficient);
        Assert.Equal("1023 B", ByteCountFormatter.Format(1023));
        Assert.EndsWith(" KB", ByteCountFormatter.Format(1024));
        Assert.EndsWith(" MB", ByteCountFormatter.Format(1 << 20));
    }

    [Fact]
    public async Task CancelledSearchDoesNotOverrideNewerResults()
    {
        var path = Path.Combine(_root, "search.zip");
        using (var zip = System.IO.Compression.ZipFile.Open(path, System.IO.Compression.ZipArchiveMode.Create))
        {
            for (int i = 0; i < 1200; i++) zip.CreateEntry($"folder/{i}.txt");
            zip.CreateEntry("target.jpg");
        }
        Assert.True(await _document.OpenArchiveAsync(path));
        using var cancellation = new CancellationTokenSource();
        var old = _document.FindFilesAsync(1, "folder", "", null, null, cancellation.Token);
        cancellation.Cancel();
        var latest = _document.FindFilesAsync(1, "target", "jpg", null, null, CancellationToken.None);
        await Task.WhenAll(old, latest);
        Assert.Equal("target.jpg", await _document.LocateFileAsync(0));
        Assert.Null(await _document.LocateFileAsync(1));
    }

    [Theory]
    [InlineData("v1.10.0", false, 4)]
    [InlineData("v1.9.9", false, 1)]
    [InlineData("v1.11.0", false, 1)]
    [InlineData("v1.10.0", true, 0)]
    [InlineData("v1.10.0-rc", false, 0)]
    [InlineData("v1.10.0.0", false, 0)]
    public void ReleaseLinksAreCanonicalAndPlatformSpecific(string tag, bool prerelease, int count)
    {
        var data = System.Text.Json.JsonSerializer.SerializeToElement(new {
            tag_name = tag, draft = false, prerelease,
            assets = new[] { "setup.exe", "portable.zip", "lightweight.zip", "other.zip" }
                .Select(suffix => new { name = "ParcelZip-1.10.0-windows-x64-" + suffix })
        });
        var current = new Version(1, 9, 9);
        if (count == 0)
        {
            Assert.Throws<InvalidDataException>(() => ParcelZip.App.StableRelease.Match(data, current));
            return;
        }
        var release = ParcelZip.App.StableRelease.Match(data, current);
        Assert.Equal(count, release.Links.Count);
        Assert.All(release.Links, link => Assert.StartsWith("https://github.com/ArtoriaShu/ParcelZip/releases/", link));
    }

    private async Task<string> OpenAsync(string childPassword)
    {
        var photo = Path.Combine(_root, Photo);
        File.WriteAllBytes(photo, Image);
        var engine = SevenZipEngine.Shared;
        var child = await engine.CreateArchiveAsync([photo], new CompressionOptions
        {
            OutputPath = Path.Combine(_root, "inner.zip"), Password = childPassword, UseAes256 = false
        });
        var outer = await engine.CreateArchiveAsync([child], new CompressionOptions
        {
            OutputPath = Path.Combine(_root, "outer.zip"), Password = Outer, UseAes256 = false
        });
        Assert.True(await _document.OpenArchiveAsync(outer));
        return outer;
    }

    private async Task EnterAsync()
    {
        var result = await _document.DrillIntoNestedEntryAsync(Assert.Single(_document.VisibleEntries));
        Assert.Equal(ArchiveDocumentViewModel.DrillOutcome.Entered, result);
        Assert.Equal(Photo, Assert.Single(_document.VisibleEntries).Name);
    }

    private async Task CheckPreviewAsync()
    {
        var entry = Assert.Single(_document.VisibleEntries);
        var frame = _document.CurrentFrame!;
        var path = await new PreviewCacheManager(Path.Combine(_root, "preview")).GetCachedFilePathAsync(
            frame.ArchivePath, entry, frame.Password, CodePageOption.Auto, null);
        Assert.Equal(Image, File.ReadAllBytes(path));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task PreviewSelectionNeverPromptsAndOnlyReusesMatchingPassword(bool shared)
    {
        await OpenAsync(shared ? Outer : Inner);
        _answers.Enqueue(Outer);
        await EnterAsync();
        var entry = Assert.Single(_document.VisibleEntries);
        var frame = _document.CurrentFrame!;
        var cache = new PreviewCacheManager(Path.Combine(_root, "preview"));
        Task<string> Preview(bool unlock) => _document.ExecuteWithPasswordRetryAsync(
            entry.Name, (password, token) => cache.GetCachedFilePathAsync(
                frame.ArchivePath, entry, password, CodePageOption.Auto, null, token), allowPrompt: unlock);
        if (!shared)
        {
            var error = await Assert.ThrowsAsync<ArchiveEngineException>(() => Preview(false));
            Assert.True(ArchivePasswordAttempt.IsPasswordError(error));
            Assert.Null(frame.Password);
            Assert.Equal(1, _prompts);
            _answers.Enqueue(Inner);
        }
        Assert.Equal(Image, File.ReadAllBytes(await Preview(!shared)));
        Assert.Equal(shared ? 1 : 2, _prompts);
        await CheckPreviewAsync();
    }

    [Fact]
    public async Task CancellingInnerPromptDoesNotPublishPartialOutputOrPasswords()
    {
        await OpenAsync(Inner);
        _answers.Enqueue(Outer);
        var output = Path.Combine(_root, "cancelled");
        Assert.Null(await _document.RecursiveExtractToBottomAsync(output));
        Assert.Equal(2, _prompts);
        Assert.Null(_document.CurrentFrame!.Password);
        Assert.False(File.Exists(Path.Combine(output, Photo)));
        Assert.Null(_document.ActiveTask);
        _answers.Enqueue(Outer);
        _answers.Enqueue(Inner);
        Assert.NotNull(await _document.RecursiveExtractToBottomAsync(output));
        Assert.Equal(4, _prompts);
        Assert.Equal(Image, File.ReadAllBytes(Path.Combine(output, Photo)));
    }

    [Fact]
    public async Task EditSearchSortExtractAndReopen()
    {
        string Source(string name, string text)
        {
            var file = Path.Combine(_root, name);
            File.WriteAllText(file, text);
            return file;
        }
        var first = Source("a.txt", "abc");
        var second = Source("b.txt", "b");
        var archive = await SevenZipEngine.Shared.CreateArchiveAsync([first, second],
            new CompressionOptions { OutputPath = Path.Combine(_root, "edit.zip") });
        Assert.True(await _document.OpenArchiveAsync(archive));
        await _document.AddFilesToCurrentArchiveAsync([Source("c.txt", "新内容")]);
        Assert.Equal(3, _document.VisibleEntries.Count);
        _document.ToggleSort(ArchiveSortColumn.Size);
        Assert.Equal(new[] { "b.txt", "a.txt", "c.txt" }, _document.VisibleEntries.Select(e => e.Name));
        _document.SearchQuery = "MISSING";
        Assert.Empty(_document.VisibleEntries);
        _document.SearchQuery = "C.TXT";
        await _document.RenameEntryAsync(Assert.Single(_document.VisibleEntries), "新 名称.txt");
        _document.SearchQuery = "";
        var changed = _document.VisibleEntries.Single(e => e.Name == "新 名称.txt");
        var output = Path.Combine(_root, "selected");
        Assert.NotNull(await _document.ExtractSelectedEntriesAsync([changed], output));
        Assert.Equal("新内容", File.ReadAllText(Assert.Single(Directory.GetFiles(output))));
        await _document.DeleteEntriesAsync([_document.VisibleEntries.Single(e => e.Name == "b.txt")]);
        await _document.SaveArchiveCommentAsync("测试 café");
        Assert.True(await _document.OpenArchiveAsync(archive));
        Assert.Equal("测试 café", _document.Metadata!.Comment);
        Assert.Equal(new[] { "a.txt", "新 名称.txt" }, _document.VisibleEntries.Select(e => e.Name).Order(StringComparer.Ordinal));
        Assert.True((await _document.TestIntegrityAsync())?.Passed);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ExtractFirstThenBrowseBothLayers(bool recursive)
    {
        await OpenAsync(Inner);
        _answers.Enqueue(Outer);
        _answers.Enqueue(Inner);
        var output = Path.Combine(_root, "result");
        if (recursive)
            Assert.NotNull(await _document.RecursiveExtractToBottomAsync(output));
        else
            Assert.NotNull(await _document.ExtractCurrentArchiveAsync(ExtractMode.ToCustom(output)));
        Assert.Equal(Image, File.ReadAllBytes(Path.Combine(output, Photo)));
        Assert.Equal(2, _prompts);
        await EnterAsync();
        await CheckPreviewAsync();
        Assert.Equal(2, _prompts);
    }

    [Fact]
    public async Task ParentBreadcrumbRestoresChildWithinFolder()
    {
        await OpenAsync(Inner);
        var folder = Directory.CreateDirectory(Path.Combine(_root, "folder")).FullName;
        File.Copy(Path.Combine(_root, "inner.zip"), Path.Combine(folder, "inner.zip"));
        var archive = await SevenZipEngine.Shared.CreateArchiveAsync([folder, Path.Combine(_root, Photo)],
            new CompressionOptions { OutputPath = Path.Combine(_root, "folders.zip") });
        Assert.True(await _document.OpenArchiveAsync(archive));
        _document.CurrentDirectoryPath = "folder";
        var id = Assert.Single(_document.VisibleEntries).Id;
        await EnterAsync();
        await _document.NavigateToBreadcrumbAsync(_document.Breadcrumbs[0]);
        Assert.Equal("folder", _document.CurrentDirectoryPath);
        Assert.Equal(id, _document.RestoredEntryId);
        _document.CurrentDirectoryPath = "";
        Assert.Null(_document.RestoredEntryId);
    }

    [Fact]
    public async Task ReturnToChildThenSwitchToSameNamedDocument()
    {
        var outer = await OpenAsync(Inner);
        _answers.Enqueue(Outer);
        await EnterAsync();
        _answers.Enqueue(Inner);
        var output = Path.Combine(_root, "result");
        Assert.NotNull(await _document.ExtractCurrentArchiveAsync(ExtractMode.ToCustom(output)));
        Assert.Equal(Image, File.ReadAllBytes(Path.Combine(output, Photo)));
        await CheckPreviewAsync();
        await _document.NavigateUpAsync();
        Assert.Equal(Assert.Single(_document.VisibleEntries).Id, _document.RestoredEntryId);
        await EnterAsync();
        Assert.Null(_document.RestoredEntryId);
        await CheckPreviewAsync();
        Assert.Equal(2, _prompts);

        var copy = Path.Combine(Directory.CreateDirectory(Path.Combine(_root, "other")).FullName, "outer.zip");
        File.Copy(outer, copy);
        Assert.True(await _document.OpenArchiveAsync(copy));
        Assert.Null(_document.CurrentFrame!.Password);
        _answers.Enqueue(Outer);
        await EnterAsync();
        Assert.Equal(3, _prompts);
        Assert.Null(_document.CurrentFrame!.Password);
    }

    private async Task<string> CreateDropTargetAsync()
    {
        var file = Path.Combine(_root, "original.txt");
        File.WriteAllText(file, "original");
        return await SevenZipEngine.Shared.CreateArchiveAsync([file],
            new CompressionOptions { OutputPath = Path.Combine(_root, "target.zip") });
    }

    [Fact]
    public async Task DropRequiresExplicitAddBeforeModifyingArchive()
    {
        var target = await CreateDropTargetAsync();
        var original = File.ReadAllBytes(target);
        var file = Path.Combine(_root, "dropped.txt");
        File.WriteAllText(file, "dropped");
        Assert.True(await _document.OpenArchiveAsync(target));
        var decision = new TaskCompletionSource<DropAction>(TaskCreationOptions.RunContinuationsAsynchronously);
        var pending = _document.HandleDroppedPathsAsync([file], count =>
        {
            Assert.Equal(1, count);
            return decision.Task;
        }, _ => Assert.Fail("Unexpected create dialog"));
        Assert.False(pending.IsCompleted);
        Assert.Equal(original, File.ReadAllBytes(target));
        decision.SetResult(DropAction.Cancel);
        await pending;
        Assert.Equal(original, File.ReadAllBytes(target));

        IReadOnlyList<string>? sources = null;
        await _document.HandleDroppedPathsAsync([file], _ => Task.FromResult(DropAction.Create), files => sources = files);
        Assert.NotNull(sources);
        Assert.Equal(file, Assert.Single(sources));
        Assert.Equal(original, File.ReadAllBytes(target));

        await _document.HandleDroppedPathsAsync([file], _ => Task.FromResult(DropAction.Add),
            _ => Assert.Fail("Unexpected create dialog"));
        Assert.True(await _document.OpenArchiveAsync(target));
        Assert.Contains(_document.VisibleEntries, e => e.Name == "dropped.txt");
        Assert.Contains(_document.VisibleEntries, e => e.Name == "original.txt");
    }

    [Fact]
    public async Task StaleDropCannotWriteIntoAnotherArchive()
    {
        var target = await CreateDropTargetAsync();
        var other = Path.Combine(_root, "other.zip");
        File.Copy(target, other);
        var original = File.ReadAllBytes(target);
        var file = Path.Combine(_root, "extra.txt");
        File.WriteAllText(file, "extra");
        Assert.True(await _document.OpenArchiveAsync(target));
        await _document.HandleDroppedPathsAsync([file], async _ =>
        {
            Assert.True(await _document.OpenArchiveAsync(other));
            return DropAction.Add;
        }, _ => Assert.Fail("Unexpected create dialog"));
        Assert.Equal(original, File.ReadAllBytes(target));
        Assert.Equal(original, File.ReadAllBytes(other));
    }

    [Fact]
    public async Task DroppedArchiveOpensAndNamedExtractionUnpacksSingleInnerArchive()
    {
        var html = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "WebUI", "index.html"));
        Assert.Matches("data-extract=\"folder\"[^>]*>(?:(?!</button>)[\\s\\S])*data-i18n=\"解压到同名文件夹（自动展开单一内层包）\"", html);

        var inner = await CreateDropTargetAsync();
        var outer = await SevenZipEngine.Shared.CreateArchiveAsync([inner],
            new CompressionOptions { OutputPath = Path.Combine(_root, "bundle.zip") });
        await _document.HandleDroppedPathsAsync([outer], _ => throw new InvalidOperationException("Unexpected prompt"),
            _ => Assert.Fail("Unexpected create dialog"));
        Assert.Equal("target.zip", Assert.Single(_document.VisibleEntries).Name);
        Assert.NotNull(await _document.ExtractCurrentArchiveAsync(ExtractMode.ToNamedFolder));
        var output = Assert.Single(Directory.GetFiles(Path.Combine(_root, "bundle")));
        Assert.Equal("original.txt", Path.GetFileName(output));
        Assert.Equal("original", File.ReadAllText(output));
    }

    public void Dispose()
    {
        _document.Dispose();
        WindowsPathSanitizer.SafeDeleteDirectory(_root);
    }
}

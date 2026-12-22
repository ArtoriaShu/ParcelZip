using System.Runtime.InteropServices;
using ParcelZip.Core.Services;

namespace ParcelZip.App.Interop;

/// <summary>
/// Decodes audio Chromium cannot play (WMA, AMR, AC-3, ALAC, ADPCM / GSM / MP3 inside WAV…) to a 16-bit PCM WAV with
/// the codecs built into Windows. Called through raw vtables, like <see cref="NativeMediaInterop"/>.
/// </summary>
internal static unsafe class MediaFoundationAudio
{
    private const uint MfVersion = 0x00020070;
    private const uint FirstAudioStream = 0xFFFFFFFD;
    private const uint AllStreams = 0xFFFFFFFE;
    private const uint EndOfStream = 0x2;
    private const uint StreamError = 0x1;
    private const uint TypeChanged = 0x20;
    /// <summary>About 25 minutes of CD-quality sound; longer files preview their beginning.</summary>
    private const uint MaxOutputBytes = 256u * 1024 * 1024;

    private static readonly Guid MajorType = new("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    private static readonly Guid Subtype = new("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    private static readonly Guid AudioType = new("73647561-0000-0010-8000-00aa00389b71");
    private static readonly Guid PcmFormat = new("00000001-0000-0010-8000-00aa00389b71");
    private static readonly Guid Channels = new("37e48bf5-645e-4c5b-89de-ada9e29b696a");
    private static readonly Guid SampleRate = new("5faeeae7-0290-4c31-9e8a-c534f68d9dba");
    private static readonly Guid BitsPerSample = new("f2deb57f-40fa-4764-aa33-ed4f2d1ff669");

    [DllImport("mfplat.dll", PreserveSig = true)]
    private static extern int MFStartup(uint version, uint flags);

    [DllImport("mfplat.dll", PreserveSig = true)]
    private static extern int MFShutdown();

    [DllImport("mfplat.dll", PreserveSig = true)]
    private static extern int MFCreateMediaType(out nint mediaType);

    [DllImport("mfreadwrite.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int MFCreateSourceReaderFromURL(string url, nint attributes, out nint reader);

    /// <summary>The path of a playable WAV next to <paramref name="path"/>, or null when Windows has no codec for it.</summary>
    public static Task<string?> ConvertAsync(string path, CancellationToken token) => Task.Run(() =>
    {
        var output = path + ".preview.wav";
        if (File.Exists(output)) return output;
        if (AudioPreviewConverter.TryConvertAiff(path, output, token) || TryDecode(path, output, token))
        {
            PreviewCacheManager.Shared.NoteDerivedFileWritten(output);
            return output;
        }
        token.ThrowIfCancellationRequested();
        return null;
    }, token);

    private static bool TryDecode(string path, string output, CancellationToken token)
    {
        nint reader = 0, wanted = 0, actual = 0;
        bool started = false;
        var temp = $"{output}.tmp.{Guid.NewGuid():N}";
        try
        {
            if (MFStartup(MfVersion, 1 /* MFSTARTUP_LITE */) < 0) return false;
            started = true;
            if (MFCreateSourceReaderFromURL(path, 0, out reader) < 0 || reader == 0) return false;
            // IMFSourceReader: SetStreamSelection (4), GetCurrentMediaType (6), SetCurrentMediaType (7), ReadSample (9)
            var select = (delegate* unmanaged[Stdcall]<nint, uint, int, int>)Slot(reader, 4);
            _ = select(reader, AllStreams, 0);
            if (select(reader, FirstAudioStream, 1) < 0) return false;

            if (MFCreateMediaType(out wanted) < 0 || wanted == 0) return false;
            if (SetGuid(wanted, MajorType, AudioType) < 0 || SetGuid(wanted, Subtype, PcmFormat) < 0 ||
                SetUInt32(wanted, BitsPerSample, 16) < 0) return false;
            if (((delegate* unmanaged[Stdcall]<nint, uint, uint*, nint, int>)Slot(reader, 7))(reader, FirstAudioStream, null, wanted) < 0) return false;
            if (((delegate* unmanaged[Stdcall]<nint, uint, nint*, int>)Slot(reader, 6))(reader, FirstAudioStream, &actual) < 0) return false;
            if (!TryGetUInt32(actual, Channels, out uint channels) || !TryGetUInt32(actual, SampleRate, out uint rate) ||
                !TryGetUInt32(actual, BitsPerSample, out uint bits) || channels is 0 or > 32 || rate == 0 || bits != 16) return false;

            uint written = 0;
            using (var file = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                file.Write(new byte[44]);
                var read = (delegate* unmanaged[Stdcall]<nint, uint, uint, uint*, uint*, long*, nint*, int>)Slot(reader, 9);
                while (written < MaxOutputBytes)
                {
                    token.ThrowIfCancellationRequested();
                    uint stream = 0, flags = 0;
                    long time = 0;
                    nint sample = 0;
                    int hr = read(reader, FirstAudioStream, 0, &stream, &flags, &time, &sample);
                    try
                    {
                        if (hr < 0 || (flags & StreamError) != 0) return false;
                        // The header describes one format, so a change in mid-stream ends the preview cleanly.
                        if ((flags & TypeChanged) != 0) break;
                        if (sample != 0) written += CopySample(sample, file);
                        if ((flags & EndOfStream) != 0) break;
                    }
                    finally
                    {
                        Release(ref sample);
                    }
                }
                if (written == 0) return false;
                file.Seek(0, SeekOrigin.Begin);
                file.Write(AudioPreviewConverter.WavHeader((int)channels, rate, 16, written));
            }
            File.Move(temp, output, overwrite: true);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or DllNotFoundException or EntryPointNotFoundException)
        {
            return false; // Windows N editions ship without Media Foundation.
        }
        finally
        {
            Release(ref actual);
            Release(ref wanted);
            Release(ref reader);
            if (started) _ = MFShutdown();
            WindowsPathSanitizer.SafeDeleteFile(temp, maxRetries: 1);
        }
    }

    private static uint CopySample(nint sample, FileStream file)
    {
        nint buffer = 0;
        // IMFSample::ConvertToContiguousBuffer (41); IMFMediaBuffer::Lock (3), Unlock (4)
        if (((delegate* unmanaged[Stdcall]<nint, nint*, int>)Slot(sample, 41))(sample, &buffer) < 0 || buffer == 0) return 0;
        try
        {
            byte* data = null;
            uint capacity = 0, length = 0;
            if (((delegate* unmanaged[Stdcall]<nint, byte**, uint*, uint*, int>)Slot(buffer, 3))(buffer, &data, &capacity, &length) < 0) return 0;
            try
            {
                file.Write(new ReadOnlySpan<byte>(data, (int)length));
                return length;
            }
            finally
            {
                _ = ((delegate* unmanaged[Stdcall]<nint, int>)Slot(buffer, 4))(buffer);
            }
        }
        finally
        {
            Release(ref buffer);
        }
    }

    // IMFAttributes: GetUINT32 (7), SetUINT32 (21), SetGUID (24)
    private static bool TryGetUInt32(nint attributes, Guid key, out uint value)
    {
        uint result = 0;
        int hr = ((delegate* unmanaged[Stdcall]<nint, Guid*, uint*, int>)Slot(attributes, 7))(attributes, &key, &result);
        value = result;
        return hr >= 0;
    }

    private static int SetUInt32(nint attributes, Guid key, uint value) =>
        ((delegate* unmanaged[Stdcall]<nint, Guid*, uint, int>)Slot(attributes, 21))(attributes, &key, value);

    private static int SetGuid(nint attributes, Guid key, Guid value) =>
        ((delegate* unmanaged[Stdcall]<nint, Guid*, Guid*, int>)Slot(attributes, 24))(attributes, &key, &value);

    private static nint Slot(nint obj, int index) => ((nint*)*(nint*)obj)[index];

    private static void Release(ref nint obj)
    {
        nint ptr = obj;
        obj = 0;
        if (ptr != 0) _ = ((delegate* unmanaged[Stdcall]<nint, uint>)Slot(ptr, 2))(ptr);
    }
}

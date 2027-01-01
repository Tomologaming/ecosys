using System.Runtime.InteropServices;

namespace Ecosys.Windows.Camera;

/// <summary>
/// Decodes Annex B H.264 access units to NV12 frames with the Windows Media
/// Foundation H.264 decoder MFT. Every COM object is released deterministically
/// and failures are reported through <see cref="LastError"/> instead of
/// exceptions thrown into the UI. Create and use one instance on one thread.
/// </summary>
public sealed class H264FrameDecoder : IDisposable
{
    private const int MfVersion = 0x00020070;
    private const uint MftEnumFlagSyncMft = 0x00000001;
    private const uint MftEnumFlagSortAndFilter = 0x00000040;
    private const int MftOutputDataBufferIncomplete = 0x00000100;
    private const int MfEInvalidStreamNumber = unchecked((int)0xC00D36B3);
    private const int MfETransformTypeNotSet = unchecked((int)0xC00D6D60);
    private const int MfETransformStreamChange = unchecked((int)0xC00D6D61);
    private const int MfETransformNeedMoreInput = unchecked((int)0xC00D6D72);
    private const uint MftOutputFlagProvidesSamples = 0x00000100;
    private const uint MftOutputFlagCanProvideSamples = 0x00000200;
    private const int MftMessageNotifyBeginStreaming = 0x10000000;
    private const int MftMessageNotifyStartOfStream = 0x10000002;

    private static readonly Guid CategoryVideoDecoder = new("d6c02d4b-6833-45b4-971a-05a4b04bab91");
    private static readonly Guid MfMediaTypeVideo = new("73646976-0000-0010-8000-00aa00389b71");
    private static readonly Guid MfVideoFormatH264 = new("34363248-0000-0010-8000-00aa00389b71");
    private static readonly Guid MfVideoFormatNv12 = new("3231564e-0000-0010-8000-00aa00389b71");
    private static readonly Guid MfMtMajorType = new("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    private static readonly Guid MfMtSubtype = new("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    private static readonly Guid MfMtFrameSize = new("1652c33d-d6b2-4012-b834-72030849a37d");
    private static readonly Guid MfMtFrameRate = new("c459a2e8-3d2c-4e44-b132-fee5156c7bb0");
    private static readonly Guid MfMtDefaultStride = new("644b4e48-1e02-4516-b0eb-c01ca9d49ac6");
    private static readonly Guid MfMtInterlaceMode = new("e2724bb8-e676-4806-b4b2-a8d6efb44ccd");
    private static readonly Guid MfMtAllSamplesIndependent = new("c9173739-5e56-461c-b713-46fb995cb95f");
    private static readonly Guid MfLowLatency = new("9c27891a-ed7a-40e1-88e8-b22727a024ee");
    private static readonly Guid IidAttributes = new("2cd2d921-c447-44a7-a13c-4adabfc247e3");

    private readonly int width;
    private readonly int height;
    private readonly int frameBytes;
    private IMFTransform? transform;
    private bool mfStarted;
    private bool comInitialized;
    private bool disposed;
    private bool streamingStarted;

    public bool IsAvailable => transform is not null;
    public string? LastError { get; private set; }
    public int Width => width;
    public int Height => height;

    public H264FrameDecoder(int width = VirtualCameraContract.FrameWidth, int height = VirtualCameraContract.FrameHeight)
    {
        if (width < 160 || height < 120)
            throw new ArgumentOutOfRangeException(nameof(width));
        this.width = width;
        this.height = height;
        frameBytes = width * height * 3 / 2;

        try
        {
            var hr = NativeMethods.CoInitializeEx(IntPtr.Zero, 0);
            if (hr >= 0)
                comInitialized = true;
            var startup = NativeMethods.MFStartup(MfVersion, 0);
            if (startup < 0)
            {
                LastError = $"Media Foundation konnte nicht gestartet werden (0x{startup:X8}).";
                return;
            }
            mfStarted = true;

            var created = CreateDecoder();
            if (created is null)
            {
                LastError ??= "Kein H.264-Decoder (Media Foundation MFT) gefunden.";
                return;
            }
            if (!ConfigureTypes(created))
            {
                try { Marshal.ReleaseComObject(created); } catch { }
                return;
            }
            transform = created;
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            LastError = $"Media Foundation ist nicht verfügbar: {ex.Message}";
        }
        catch (Exception ex)
        {
            LastError = $"H.264-Decoder konnte nicht initialisiert werden: {ex.Message}";
        }
    }

    /// <summary>
    /// Feeds one complete H.264 Annex B access unit (one picture, start codes
    /// included). Decoded NV12 frames are passed to <paramref name="onFrame"/>.
    /// </summary>
    public bool Decode(byte[] annexBAccessUnit, long timestampMs, Action<byte[], long> onFrame)
    {
        if (disposed || transform is null || annexBAccessUnit is null || annexBAccessUnit.Length == 0)
            return false;
        var mft = transform;
        try
        {
            EnsureStreamingStarted(mft);
            var first = Feed(mft, annexBAccessUnit, timestampMs);
            if (first < 0)
            {
                // The MFT may want us to drain pending output before accepting
                // more input; drain once and retry the same access unit.
                if (!Drain(mft, timestampMs, onFrame))
                    return false;
                first = Feed(mft, annexBAccessUnit, timestampMs);
                if (first < 0)
                {
                    LastError = $"H.264-Decoder hat den Frame abgelehnt (0x{first:X8}).";
                    return false;
                }
            }
            return Drain(mft, timestampMs, onFrame);
        }
        catch (Exception ex)
        {
            LastError = $"H.264-Decodierung fehlgeschlagen: {ex.Message}";
            return false;
        }
    }

    private static int Feed(IMFTransform mft, byte[] data, long timestampMs)
    {
        var sample = CreateInputSample(data, timestampMs);
        try
        {
            return mft.ProcessInput(0, sample, 0);
        }
        finally
        {
            try { Marshal.ReleaseComObject(sample); } catch { }
        }
    }

    private static IMFSample CreateInputSample(byte[] data, long timestampMs)
    {
        var hr = NativeMethods.MFCreateSample(out var sample);
        if (hr < 0 || sample is null)
            throw new InvalidOperationException($"MFCreateSample fehlgeschlagen (0x{hr:X8}).");
        hr = NativeMethods.MFCreateMemoryBuffer((uint)data.Length, out var buffer);
        if (hr < 0 || buffer is null)
        {
            Marshal.ReleaseComObject(sample);
            throw new InvalidOperationException($"MFCreateMemoryBuffer fehlgeschlagen (0x{hr:X8}).");
        }
        try
        {
            hr = buffer.Lock(out var pointer, out _, out _);
            if (hr < 0)
                throw new InvalidOperationException($"MediaBuffer.Lock fehlgeschlagen (0x{hr:X8}).");
            try
            {
                Marshal.Copy(data, 0, pointer, data.Length);
            }
            finally
            {
                buffer.Unlock();
            }
            hr = buffer.SetCurrentLength((uint)data.Length);
            if (hr < 0)
                throw new InvalidOperationException($"SetCurrentLength fehlgeschlagen (0x{hr:X8}).");
            hr = sample.AddBuffer(buffer);
            if (hr < 0)
                throw new InvalidOperationException($"AddBuffer fehlgeschlagen (0x{hr:X8}).");
            sample.SetSampleTime(timestampMs * 10_000);
            sample.SetSampleDuration(666_667);
            return sample;
        }
        finally
        {
            try { Marshal.ReleaseComObject(buffer); } catch { }
        }
    }

    private bool Drain(IMFTransform mft, long timestampMs, Action<byte[], long> onFrame)
    {
        var nv12 = new byte[frameBytes];
        for (var guard = 0; guard < 32; guard++)
        {
            // The Windows H.264 decoder MFT allocates its own output samples
            // (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES). Passing a caller sample to
            // such an MFT is invalid and makes ProcessOutput fail with
            // E_INVALIDARG, so only offer a sample when the output stream does
            // not provide/can provide samples. Always read the sample that the
            // MFT returns in MFT_OUTPUT_DATA_BUFFER.pSample.
            IMFSample? offeredSample = null;
            if (!OutputProvidesSamples(mft, out var requiredBufferBytes))
            {
                if (NativeMethods.MFCreateSample(out offeredSample) < 0)
                    offeredSample = null;
                var bufferBytes = Math.Max(frameBytes, requiredBufferBytes);
                if (offeredSample is not null &&
                    NativeMethods.MFCreateMemoryBuffer((uint)bufferBytes, out var outputBuffer) >= 0 &&
                    outputBuffer is not null)
                {
                    try
                    {
                        offeredSample.AddBuffer(outputBuffer);
                    }
                    finally
                    {
                        try { Marshal.ReleaseComObject(outputBuffer); } catch { }
                    }
                }
            }

            var offeredPointer = offeredSample is null
                ? IntPtr.Zero
                : Marshal.GetIUnknownForObject(offeredSample);
            var info = new MftOutputDataBuffer
            {
                StreamId = 0,
                Sample = offeredPointer,
                Status = 0,
                Events = IntPtr.Zero
            };
            int result;
            uint status = 0;
            try
            {
                result = mft.ProcessOutput(0, 1, ref info, out status);
            }
            catch (Exception ex)
            {
                try { if (offeredPointer != IntPtr.Zero) Marshal.Release(offeredPointer); } catch { }
                try { if (offeredSample is not null) Marshal.ReleaseComObject(offeredSample); } catch { }
                LastError = $"ProcessOutput fehlgeschlagen: {ex.Message}";
                return false;
            }
            try { if (offeredPointer != IntPtr.Zero) Marshal.Release(offeredPointer); } catch { }

            var returnedSample = offeredSample;
            IMFSample? mftSample = null;
            if (info.Sample != IntPtr.Zero && info.Sample != offeredPointer)
            {
                // The MFT replaced the offered sample with its own. The caller
                // owns the reference in pSample and must release it again.
                try
                {
                    mftSample = (IMFSample)Marshal.GetObjectForIUnknown(info.Sample);
                    returnedSample = mftSample;
                }
                catch
                {
                    returnedSample = null;
                }
                finally
                {
                    try { Marshal.Release(info.Sample); } catch { }
                }
            }
            else if (info.Sample == IntPtr.Zero)
            {
                returnedSample = null;
            }

            try
            {
                if (result == MfETransformNeedMoreInput || result == MfEInvalidStreamNumber)
                    return true;
                if (result == MfETransformStreamChange || result == MfETransformTypeNotSet)
                {
                    if (!SelectOutputType(mft))
                    {
                        LastError ??= "Der H.264-Decoder lieferte keinen passenden NV12-Ausgabetyp.";
                        return false;
                    }
                    streamingStarted = false;
                    EnsureStreamingStarted(mft);
                    continue;
                }
                if (result < 0)
                {
                    LastError = $"H.264-Decoder ProcessOutput fehlgeschlagen (0x{result:X8}).";
                    return false;
                }

                if (returnedSample is not null && (info.Status & MftOutputDataBufferIncomplete) == 0)
                {
                    var bufferHr = returnedSample.ConvertToContiguousBuffer(out var mediaBuffer);
                    if (bufferHr >= 0 && mediaBuffer is not null)
                    {
                        try
                        {
                            if (mediaBuffer.Lock(out var pointer, out _, out var currentLength) >= 0)
                            {
                                try
                                {
                                    if (currentLength >= (uint)frameBytes)
                                    {
                                        Marshal.Copy(pointer, nv12, 0, frameBytes);
                                        onFrame((byte[])nv12.Clone(), timestampMs);
                                    }
                                }
                                finally
                                {
                                    mediaBuffer.Unlock();
                                }
                            }
                        }
                        finally
                        {
                            try { Marshal.ReleaseComObject(mediaBuffer); } catch { }
                        }
                    }
                }
            }
            finally
            {
                try { if (mftSample is not null) Marshal.ReleaseComObject(mftSample); } catch { }
                try { if (offeredSample is not null) Marshal.ReleaseComObject(offeredSample); } catch { }
            }
        }
        return true;
    }

    /// <summary>
    /// Returns true when the decoder allocates its own output samples. In that
    /// case pSample must be NULL in MFT_OUTPUT_DATA_BUFFER; offering a sample
    /// to an MFT with MFT_OUTPUT_STREAM_PROVIDES_SAMPLES is an error.
    /// </summary>
    private static bool OutputProvidesSamples(IMFTransform mft, out int requiredBufferBytes)
    {
        requiredBufferBytes = 0;
        var size = Marshal.SizeOf<MftOutputStreamInfo>();
        var pointer = Marshal.AllocHGlobal(size);
        try
        {
            Marshal.StructureToPtr(default(MftOutputStreamInfo), pointer, false);
            if (mft.GetOutputStreamInfo(0, pointer) < 0)
                return true;
            var info = Marshal.PtrToStructure<MftOutputStreamInfo>(pointer);
            if ((info.Flags & (MftOutputFlagProvidesSamples | MftOutputFlagCanProvideSamples)) != 0)
                return true;
            if (info.Size > 0 && info.Size < int.MaxValue)
                requiredBufferBytes = (int)info.Size;
            return false;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    /// <summary>Sends the optional begin/start streaming notifications once the types are set.</summary>
    private void EnsureStreamingStarted(IMFTransform mft)
    {
        if (streamingStarted)
            return;
        var begin = mft.ProcessMessage(MftMessageNotifyBeginStreaming, IntPtr.Zero);
        var start = mft.ProcessMessage(MftMessageNotifyStartOfStream, IntPtr.Zero);
        if (begin >= 0 && start >= 0)
            streamingStarted = true;
    }

    private static IMFTransform? CreateDecoder()
    {
        var inputInfo = new MftRegisterTypeInfo { MajorType = MfMediaTypeVideo, SubType = MfVideoFormatH264 };
        var outputInfo = new MftRegisterTypeInfo { MajorType = MfMediaTypeVideo, SubType = MfVideoFormatNv12 };
        var inputPtr = Marshal.AllocHGlobal(Marshal.SizeOf<MftRegisterTypeInfo>());
        var outputPtr = Marshal.AllocHGlobal(Marshal.SizeOf<MftRegisterTypeInfo>());
        try
        {
            Marshal.StructureToPtr(inputInfo, inputPtr, false);
            Marshal.StructureToPtr(outputInfo, outputPtr, false);
            var hr = NativeMethods.MFTEnumEx(
                CategoryVideoDecoder,
                MftEnumFlagSyncMft | MftEnumFlagSortAndFilter,
                inputPtr,
                outputPtr,
                out var activates,
                out var count);
            if (hr < 0 || activates == IntPtr.Zero || count == 0)
            {
                if (activates != IntPtr.Zero)
                    Marshal.FreeCoTaskMem(activates);
                return null;
            }
            try
            {
                for (var index = 0; index < count; index++)
                {
                    var raw = Marshal.ReadIntPtr(activates, index * IntPtr.Size);
                    if (raw == IntPtr.Zero)
                        continue;
                    IMFActivate? activate;
                    try
                    {
                        activate = (IMFActivate)Marshal.GetObjectForIUnknown(raw);
                    }
                    finally
                    {
                        try { Marshal.Release(raw); } catch { }
                    }
                    if (activate is null)
                        continue;
                    try
                    {
                        var iid = typeof(IMFTransform).GUID;
                        var activateHr = activate.ActivateObject(ref iid, out var transformPtr);
                        if (activateHr < 0 || transformPtr == IntPtr.Zero)
                            continue;
                        TrySetLowLatency(transformPtr);
                        var transform = (IMFTransform)Marshal.GetObjectForIUnknown(transformPtr);
                        try { Marshal.Release(transformPtr); } catch { }
                        return transform;
                    }
                    catch
                    {
                        // Try the next registered decoder.
                    }
                    finally
                    {
                        try { Marshal.ReleaseComObject(activate); } catch { }
                    }
                }
                return null;
            }
            finally
            {
                Marshal.FreeCoTaskMem(activates);
            }
        }
        finally
        {
            Marshal.FreeHGlobal(inputPtr);
            Marshal.FreeHGlobal(outputPtr);
        }
    }

    private static void TrySetLowLatency(IntPtr transformPtr)
    {
        var iid = IidAttributes;
        if (Marshal.QueryInterface(transformPtr, ref iid, out var attributesPtr) < 0 || attributesPtr == IntPtr.Zero)
            return;
        try
        {
            var attributes = (IMFAttributes)Marshal.GetObjectForIUnknown(attributesPtr);
            try
            {
                var key = MfLowLatency;
                attributes.SetUINT32(ref key, 1);
            }
            finally
            {
                try { Marshal.ReleaseComObject(attributes); } catch { }
            }
        }
        finally
        {
            try { Marshal.Release(attributesPtr); } catch { }
        }
    }

    private bool ConfigureTypes(IMFTransform mft)
    {
        var inputType = CreateMediaType();
        if (inputType is null)
            return false;
        try
        {
            var key = MfMtMajorType;
            var value = MfMediaTypeVideo;
            inputType.SetGUID(ref key, ref value);
            key = MfMtSubtype;
            value = MfVideoFormatH264;
            inputType.SetGUID(ref key, ref value);
            var inputHr = mft.SetInputType(0, inputType, 0);
            if (inputHr < 0)
            {
                LastError = $"H.264-Eingabetyp wurde abgelehnt (0x{inputHr:X8}).";
                return false;
            }
        }
        finally
        {
            try { Marshal.ReleaseComObject(inputType); } catch { }
        }

        if (SelectOutputType(mft))
            return true;

        // Some decoder builds only expose their output type after input arrives.
        // Leave the output type unset then; the stream-change path negotiates it.
        LastError = null;
        return true;
    }

    private bool SelectOutputType(IMFTransform mft)
    {
        var explicitType = CreateMediaType();
        if (explicitType is not null)
        {
            try
            {
                ApplyOutputFormat(explicitType);
                if (mft.SetOutputType(0, explicitType, 0) >= 0)
                    return true;
            }
            finally
            {
                try { Marshal.ReleaseComObject(explicitType); } catch { }
            }
        }

        for (uint index = 0; index < 16; index++)
        {
            var hr = mft.GetOutputAvailableType(0, index, out var available);
            if (hr < 0 || available is null)
            {
                if (hr == MfEInvalidStreamNumber)
                    break;
                continue;
            }
            try
            {
                if (!MatchesOutputFormat(available))
                    continue;
                if (mft.SetOutputType(0, available, 0) >= 0)
                    return true;
            }
            finally
            {
                try { Marshal.ReleaseComObject(available); } catch { }
            }
        }
        return false;
    }

    private void ApplyOutputFormat(IMFMediaType type)
    {
        var key = MfMtMajorType;
        var value = MfMediaTypeVideo;
        type.SetGUID(ref key, ref value);
        key = MfMtSubtype;
        value = MfVideoFormatNv12;
        type.SetGUID(ref key, ref value);
        key = MfMtFrameSize;
        type.SetUINT64(ref key, ((ulong)(uint)height << 32) | (uint)width);
        key = MfMtFrameRate;
        type.SetUINT64(ref key, ((ulong)VirtualCameraContract.FrameRate << 32) | 1);
        key = MfMtInterlaceMode;
        type.SetUINT32(ref key, 2); // progressive
        key = MfMtDefaultStride;
        type.SetUINT32(ref key, (uint)width);
        key = MfMtAllSamplesIndependent;
        type.SetUINT32(ref key, 1);
    }

    private bool MatchesOutputFormat(IMFMediaType type)
    {
        var key = MfMtMajorType;
        if (type.GetGUID(ref key, out var major) < 0 || major != MfMediaTypeVideo)
            return false;
        key = MfMtSubtype;
        if (type.GetGUID(ref key, out var subtype) < 0 || subtype != MfVideoFormatNv12)
            return false;
        key = MfMtFrameSize;
        if (type.GetUINT64(ref key, out var size) < 0)
            return false;
        var typeWidth = (int)(size & 0xFFFF_FFFF);
        var typeHeight = (int)(size >> 32);
        if (typeWidth == 0 && typeHeight == 0)
            return true; // decoder reports the size after the first SPS
        return typeWidth == width && typeHeight == height;
    }

    private static IMFMediaType? CreateMediaType()
    {
        var hr = NativeMethods.MFCreateMediaType(out var type);
        return hr >= 0 ? type : null;
    }

    /// <summary>Converts tight-packed NV12 to top-down BGRA32 for the preview.</summary>
    public static bool Nv12ToBgra(byte[] nv12, int width, int height, byte[] bgra)
    {
        if (nv12 is null || bgra is null || width <= 0 || height <= 0)
            return false;
        if (nv12.Length < width * height * 3 / 2 || bgra.Length < width * height * 4)
            return false;
        var ySize = width * height;
        for (var y = 0; y < height; y++)
        {
            var yRow = y * width;
            var uvRow = ySize + (y >> 1) * width;
            var outRow = y * width * 4;
            for (var x = 0; x < width; x++)
            {
                var c = nv12[yRow + x] - 16;
                if (c < 0) c = 0;
                var uvIndex = uvRow + (x & ~1);
                var u = nv12[uvIndex] - 128;
                var v = nv12[uvIndex + 1] - 128;
                var yTerm = 298 * c + 128;
                var r = (yTerm + 409 * v) >> 8;
                var g = (yTerm - 100 * u - 208 * v) >> 8;
                var b = (yTerm + 516 * u) >> 8;
                if (r < 0) r = 0; else if (r > 255) r = 255;
                if (g < 0) g = 0; else if (g > 255) g = 255;
                if (b < 0) b = 0; else if (b > 255) b = 255;
                var o = outRow + x * 4;
                bgra[o] = (byte)b;
                bgra[o + 1] = (byte)g;
                bgra[o + 2] = (byte)r;
                bgra[o + 3] = 255;
            }
        }
        return true;
    }

    public void Dispose()
    {
        if (disposed)
            return;
        disposed = true;
        if (transform is not null)
        {
            try { Marshal.ReleaseComObject(transform); } catch { }
            transform = null;
        }
        if (mfStarted)
        {
            try { NativeMethods.MFShutdown(); } catch { }
            mfStarted = false;
        }
        if (comInitialized)
        {
            try { NativeMethods.CoUninitialize(); } catch { }
            comInitialized = false;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MftRegisterTypeInfo
    {
        public Guid MajorType;
        public Guid SubType;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MftOutputDataBuffer
    {
        public int StreamId;
        public IntPtr Sample;
        public int Status;
        public IntPtr Events;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MftOutputStreamInfo
    {
        public uint Flags;
        public uint Size;
        public uint Alignment;
    }

    [ComImport, Guid("2cd2d921-c447-44a7-a13c-4adabfc247e3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFAttributes
    {
        [PreserveSig] int GetItem(ref Guid guidKey, IntPtr value);
        [PreserveSig] int GetItemType(ref Guid guidKey, out int type);
        [PreserveSig] int CompareItem(ref Guid guidKey, IntPtr value, out int result);
        [PreserveSig] int Compare(IMFAttributes theirs, int matchType, out int result);
        [PreserveSig] int GetUINT32(ref Guid guidKey, out uint value);
        [PreserveSig] int GetUINT64(ref Guid guidKey, out ulong value);
        [PreserveSig] int GetDouble(ref Guid guidKey, out double value);
        [PreserveSig] int GetGUID(ref Guid guidKey, out Guid value);
        [PreserveSig] int GetStringLength(ref Guid guidKey, out uint length);
        [PreserveSig] int GetString(ref Guid guidKey, IntPtr value, uint size, out uint length);
        [PreserveSig] int GetAllocatedString(ref Guid guidKey, out IntPtr value, out uint length);
        [PreserveSig] int GetBlobSize(ref Guid guidKey, out uint size);
        [PreserveSig] int GetBlob(ref Guid guidKey, IntPtr value, uint size, out uint blobSize);
        [PreserveSig] int GetAllocatedBlob(ref Guid guidKey, out IntPtr value, out uint size);
        [PreserveSig] int GetUnknown(ref Guid guidKey, ref Guid iid, out IntPtr value);
        [PreserveSig] int SetItem(ref Guid guidKey, IntPtr value);
        [PreserveSig] int DeleteItem(ref Guid guidKey);
        [PreserveSig] int DeleteAllItems();
        [PreserveSig] int SetUINT32(ref Guid guidKey, uint value);
        [PreserveSig] int SetUINT64(ref Guid guidKey, ulong value);
        [PreserveSig] int SetDouble(ref Guid guidKey, double value);
        [PreserveSig] int SetGUID(ref Guid guidKey, ref Guid guidValue);
        [PreserveSig] int SetString(ref Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string value);
        [PreserveSig] int SetBlob(ref Guid guidKey, IntPtr value, uint size);
        [PreserveSig] int SetUnknown(ref Guid guidKey, IntPtr value);
        [PreserveSig] int LockStore();
        [PreserveSig] int UnlockStore();
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetItemByIndex(uint index, out Guid guidKey, IntPtr value);
        [PreserveSig] int CopyAllItems(IMFAttributes destination);
    }

    [ComImport, Guid("44ae0fa8-ea31-4109-8d2e-4cae4997c555"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaType
    {
        [PreserveSig] int GetItem(ref Guid guidKey, IntPtr value);
        [PreserveSig] int GetItemType(ref Guid guidKey, out int type);
        [PreserveSig] int CompareItem(ref Guid guidKey, IntPtr value, out int result);
        [PreserveSig] int Compare(IMFAttributes theirs, int matchType, out int result);
        [PreserveSig] int GetUINT32(ref Guid guidKey, out uint value);
        [PreserveSig] int GetUINT64(ref Guid guidKey, out ulong value);
        [PreserveSig] int GetDouble(ref Guid guidKey, out double value);
        [PreserveSig] int GetGUID(ref Guid guidKey, out Guid value);
        [PreserveSig] int GetStringLength(ref Guid guidKey, out uint length);
        [PreserveSig] int GetString(ref Guid guidKey, IntPtr value, uint size, out uint length);
        [PreserveSig] int GetAllocatedString(ref Guid guidKey, out IntPtr value, out uint length);
        [PreserveSig] int GetBlobSize(ref Guid guidKey, out uint size);
        [PreserveSig] int GetBlob(ref Guid guidKey, IntPtr value, uint size, out uint blobSize);
        [PreserveSig] int GetAllocatedBlob(ref Guid guidKey, out IntPtr value, out uint size);
        [PreserveSig] int GetUnknown(ref Guid guidKey, ref Guid iid, out IntPtr value);
        [PreserveSig] int SetItem(ref Guid guidKey, IntPtr value);
        [PreserveSig] int DeleteItem(ref Guid guidKey);
        [PreserveSig] int DeleteAllItems();
        [PreserveSig] int SetUINT32(ref Guid guidKey, uint value);
        [PreserveSig] int SetUINT64(ref Guid guidKey, ulong value);
        [PreserveSig] int SetDouble(ref Guid guidKey, double value);
        [PreserveSig] int SetGUID(ref Guid guidKey, ref Guid guidValue);
        [PreserveSig] int SetString(ref Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string value);
        [PreserveSig] int SetBlob(ref Guid guidKey, IntPtr value, uint size);
        [PreserveSig] int SetUnknown(ref Guid guidKey, IntPtr value);
        [PreserveSig] int LockStore();
        [PreserveSig] int UnlockStore();
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetItemByIndex(uint index, out Guid guidKey, IntPtr value);
        [PreserveSig] int CopyAllItems(IMFAttributes destination);
        [PreserveSig] int GetMajorType(out Guid majorType);
        [PreserveSig] int IsCompressedFormat(out int compressed);
        [PreserveSig] int IsEqual(IMFMediaType other, out uint flags);
        [PreserveSig] int GetRepresentation(Guid representation, out IntPtr value);
        [PreserveSig] int FreeRepresentation(Guid representation, IntPtr value);
    }

    [ComImport, Guid("7fee9e9a-4a89-47a6-899c-b6a53a70fb67"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFActivate
    {
        [PreserveSig] int GetItem(ref Guid guidKey, IntPtr value);
        [PreserveSig] int GetItemType(ref Guid guidKey, out int type);
        [PreserveSig] int CompareItem(ref Guid guidKey, IntPtr value, out int result);
        [PreserveSig] int Compare(IMFAttributes theirs, int matchType, out int result);
        [PreserveSig] int GetUINT32(ref Guid guidKey, out uint value);
        [PreserveSig] int GetUINT64(ref Guid guidKey, out ulong value);
        [PreserveSig] int GetDouble(ref Guid guidKey, out double value);
        [PreserveSig] int GetGUID(ref Guid guidKey, out Guid value);
        [PreserveSig] int GetStringLength(ref Guid guidKey, out uint length);
        [PreserveSig] int GetString(ref Guid guidKey, IntPtr value, uint size, out uint length);
        [PreserveSig] int GetAllocatedString(ref Guid guidKey, out IntPtr value, out uint length);
        [PreserveSig] int GetBlobSize(ref Guid guidKey, out uint size);
        [PreserveSig] int GetBlob(ref Guid guidKey, IntPtr value, uint size, out uint blobSize);
        [PreserveSig] int GetAllocatedBlob(ref Guid guidKey, out IntPtr value, out uint size);
        [PreserveSig] int GetUnknown(ref Guid guidKey, ref Guid iid, out IntPtr value);
        [PreserveSig] int SetItem(ref Guid guidKey, IntPtr value);
        [PreserveSig] int DeleteItem(ref Guid guidKey);
        [PreserveSig] int DeleteAllItems();
        [PreserveSig] int SetUINT32(ref Guid guidKey, uint value);
        [PreserveSig] int SetUINT64(ref Guid guidKey, ulong value);
        [PreserveSig] int SetDouble(ref Guid guidKey, double value);
        [PreserveSig] int SetGUID(ref Guid guidKey, ref Guid guidValue);
        [PreserveSig] int SetString(ref Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string value);
        [PreserveSig] int SetBlob(ref Guid guidKey, IntPtr value, uint size);
        [PreserveSig] int SetUnknown(ref Guid guidKey, IntPtr value);
        [PreserveSig] int LockStore();
        [PreserveSig] int UnlockStore();
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetItemByIndex(uint index, out Guid guidKey, IntPtr value);
        [PreserveSig] int CopyAllItems(IMFAttributes destination);
        [PreserveSig] int ActivateObject(ref Guid riid, out IntPtr ppv);
        [PreserveSig] int ShutdownObject();
        [PreserveSig] int DetachObject();
    }

    [ComImport, Guid("c40a00f2-b93a-4d80-ae8c-5a1c634f58e4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFSample
    {
        [PreserveSig] int GetItem(ref Guid guidKey, IntPtr value);
        [PreserveSig] int GetItemType(ref Guid guidKey, out int type);
        [PreserveSig] int CompareItem(ref Guid guidKey, IntPtr value, out int result);
        [PreserveSig] int Compare(IMFAttributes theirs, int matchType, out int result);
        [PreserveSig] int GetUINT32(ref Guid guidKey, out uint value);
        [PreserveSig] int GetUINT64(ref Guid guidKey, out ulong value);
        [PreserveSig] int GetDouble(ref Guid guidKey, out double value);
        [PreserveSig] int GetGUID(ref Guid guidKey, out Guid value);
        [PreserveSig] int GetStringLength(ref Guid guidKey, out uint length);
        [PreserveSig] int GetString(ref Guid guidKey, IntPtr value, uint size, out uint length);
        [PreserveSig] int GetAllocatedString(ref Guid guidKey, out IntPtr value, out uint length);
        [PreserveSig] int GetBlobSize(ref Guid guidKey, out uint size);
        [PreserveSig] int GetBlob(ref Guid guidKey, IntPtr value, uint size, out uint blobSize);
        [PreserveSig] int GetAllocatedBlob(ref Guid guidKey, out IntPtr value, out uint size);
        [PreserveSig] int GetUnknown(ref Guid guidKey, ref Guid iid, out IntPtr value);
        [PreserveSig] int SetItem(ref Guid guidKey, IntPtr value);
        [PreserveSig] int DeleteItem(ref Guid guidKey);
        [PreserveSig] int DeleteAllItems();
        [PreserveSig] int SetUINT32(ref Guid guidKey, uint value);
        [PreserveSig] int SetUINT64(ref Guid guidKey, ulong value);
        [PreserveSig] int SetDouble(ref Guid guidKey, double value);
        [PreserveSig] int SetGUID(ref Guid guidKey, ref Guid guidValue);
        [PreserveSig] int SetString(ref Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string value);
        [PreserveSig] int SetBlob(ref Guid guidKey, IntPtr value, uint size);
        [PreserveSig] int SetUnknown(ref Guid guidKey, IntPtr value);
        [PreserveSig] int LockStore();
        [PreserveSig] int UnlockStore();
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetItemByIndex(uint index, out Guid guidKey, IntPtr value);
        [PreserveSig] int CopyAllItems(IMFAttributes destination);
        [PreserveSig] int GetSampleFlags(out uint flags);
        [PreserveSig] int SetSampleFlags(uint flags);
        [PreserveSig] int GetSampleTime(out long time);
        [PreserveSig] int SetSampleTime(long time);
        [PreserveSig] int GetSampleDuration(out long duration);
        [PreserveSig] int SetSampleDuration(long duration);
        [PreserveSig] int GetBufferCount(out uint count);
        [PreserveSig] int GetBufferByIndex(uint index, out IMFMediaBuffer buffer);
        [PreserveSig] int ConvertToContiguousBuffer(out IMFMediaBuffer buffer);
        [PreserveSig] int AddBuffer(IMFMediaBuffer buffer);
        [PreserveSig] int RemoveBufferByIndex(uint index);
        [PreserveSig] int RemoveAllBuffers();
        [PreserveSig] int GetTotalLength(out uint length);
        [PreserveSig] int CopyToBuffer(IMFMediaBuffer buffer);
    }

    [ComImport, Guid("045fa593-8799-42b8-bc8d-8968c6453507"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaBuffer
    {
        [PreserveSig] int Lock(out IntPtr buffer, out uint maxLength, out uint currentLength);
        [PreserveSig] int Unlock();
        [PreserveSig] int GetCurrentLength(out uint length);
        [PreserveSig] int SetCurrentLength(uint length);
        [PreserveSig] int GetMaxLength(out uint length);
    }

    [ComImport, Guid("bf94c121-5b05-4e6f-8000-ba598961414d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFTransform
    {
        [PreserveSig] int GetStreamLimits(out uint inputMin, out uint inputMax, out uint outputMin, out uint outputMax);
        [PreserveSig] int GetStreamCount(out uint inputCount, out uint outputCount);
        [PreserveSig] int GetStreamIDs(uint inputIdSize, IntPtr inputIds, uint outputIdSize, IntPtr outputIds);
        [PreserveSig] int GetInputStreamInfo(uint streamId, IntPtr info);
        [PreserveSig] int GetOutputStreamInfo(uint streamId, IntPtr info);
        [PreserveSig] int GetAttributes(out IntPtr attributes);
        [PreserveSig] int GetInputStreamAttributes(uint streamId, out IntPtr attributes);
        [PreserveSig] int GetOutputStreamAttributes(uint streamId, out IntPtr attributes);
        [PreserveSig] int DeleteInputStream(uint streamId);
        [PreserveSig] int AddInputStreams(uint count, IntPtr streamIds);
        [PreserveSig] int GetInputAvailableType(uint streamId, uint index, out IMFMediaType type);
        [PreserveSig] int GetOutputAvailableType(uint streamId, uint index, out IMFMediaType type);
        [PreserveSig] int SetInputType(uint streamId, IMFMediaType? type, uint flags);
        [PreserveSig] int SetOutputType(uint streamId, IMFMediaType? type, uint flags);
        [PreserveSig] int GetInputCurrentType(uint streamId, out IMFMediaType type);
        [PreserveSig] int GetOutputCurrentType(uint streamId, out IMFMediaType type);
        [PreserveSig] int GetInputStatus(uint streamId, out uint flags);
        [PreserveSig] int GetOutputStatus(out uint flags);
        [PreserveSig] int SetOutputBounds(long lower, long upper);
        [PreserveSig] int ProcessEvent(uint streamId, IntPtr events);
        [PreserveSig] int ProcessMessage(int message, IntPtr param);
        [PreserveSig] int ProcessInput(uint streamId, IMFSample? sample, uint flags);
        [PreserveSig] int ProcessOutput(uint flags, uint count, ref MftOutputDataBuffer buffers, out uint status);
    }

    private static class NativeMethods
    {
        [DllImport("ole32.dll", ExactSpelling = true)]
        internal static extern int CoInitializeEx(IntPtr reserved, uint coInit);

        [DllImport("ole32.dll", ExactSpelling = true)]
        internal static extern void CoUninitialize();

        [DllImport("mfplat.dll", ExactSpelling = true)]
        internal static extern int MFStartup(int version, int flags);

        [DllImport("mfplat.dll", ExactSpelling = true)]
        internal static extern int MFShutdown();

        [DllImport("mfplat.dll", ExactSpelling = true)]
        internal static extern int MFCreateMediaType(out IMFMediaType? mediaType);

        [DllImport("mfplat.dll", ExactSpelling = true)]
        internal static extern int MFCreateSample(out IMFSample? sample);

        [DllImport("mfplat.dll", ExactSpelling = true)]
        internal static extern int MFCreateMemoryBuffer(uint maxLength, out IMFMediaBuffer? buffer);

        [DllImport("mfplat.dll", ExactSpelling = true)]
        internal static extern int MFTEnumEx(
            Guid category,
            uint flags,
            IntPtr inputType,
            IntPtr outputType,
            out IntPtr activates,
            out uint count);
    }
}

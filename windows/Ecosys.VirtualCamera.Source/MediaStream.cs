using System.Runtime.InteropServices;
using Ecosys.Windows.Camera;

namespace Ecosys.VirtualCamera.Source;

/// <summary>
/// Single NV12 video stream of the virtual camera. Samples are pulled by the
/// Media Foundation pipeline through RequestSample(); each request returns the
/// newest frame from shared memory (or a black frame when no live signal is
/// available).
/// </summary>
[ComVisible(true)]
[Guid("c0e6a1a1-6f0f-4d6a-9d63-5b6d8a2e7f01")]
[ClassInterface(ClassInterfaceType.None)]
public sealed class MediaStream : ComAttributeStore, IMFMediaStream2, IMFMediaStream, IMFAttributes
{
    private static readonly Guid StreamGuid = Guid.Empty;

    private readonly object gate = new();
    private readonly MediaSource source;
    private readonly IMFStreamDescriptor descriptor;
    private readonly SharedFrameReader frameReader;
    private readonly byte[] frameBuffer = new byte[VirtualCameraContract.Nv12Bytes];
    private IMFMediaEventQueue queue;
    private MfStreamState state = MfStreamState.Stopped;
    private bool shutdown;

    internal MediaStream(MediaSource source, uint index, SharedFrameReader frameReader)
    {
        this.source = source;
        this.frameReader = frameReader;

        SetGUID(MfGuids.MF_DEVICESTREAM_STREAM_CATEGORY, MfGuids.PINNAME_VIDEO_CAPTURE).ThrowIfFailed("stream category");
        SetUINT32(MfGuids.MF_DEVICESTREAM_STREAM_ID, index).ThrowIfFailed("stream id");
        SetUINT32(MfGuids.MF_DEVICESTREAM_FRAMESERVER_SHARED, 1).ThrowIfFailed("frame server shared");
        SetUINT32(MfGuids.MF_DEVICESTREAM_ATTRIBUTE_FRAMESOURCE_TYPES, 1 /* Color */).ThrowIfFailed("frame source type");

        MfApi.MFCreateEventQueue(out queue).ThrowIfFailed("MFCreateEventQueue");

        MfApi.MFCreateMediaType(out var mediaType).ThrowIfFailed("MFCreateMediaType");
        mediaType.SetGUID(MfGuids.MF_MT_MAJOR_TYPE, MfGuids.MFMediaType_Video).ThrowIfFailed("major type");
        mediaType.SetGUID(MfGuids.MF_MT_SUBTYPE, MfGuids.MFVideoFormat_NV12).ThrowIfFailed("subtype");
        mediaType.SetUINT64(MfGuids.MF_MT_FRAME_SIZE, PackRatio(VirtualCameraContract.FrameWidth, VirtualCameraContract.FrameHeight)).ThrowIfFailed("frame size");
        mediaType.SetUINT64(MfGuids.MF_MT_FRAME_RATE, PackRatio(VirtualCameraContract.FrameRate, 1)).ThrowIfFailed("frame rate");
        mediaType.SetUINT64(MfGuids.MF_MT_PIXEL_ASPECT_RATIO, PackRatio(1, 1)).ThrowIfFailed("pixel aspect ratio");
        mediaType.SetUINT32(MfGuids.MF_MT_DEFAULT_STRIDE, (uint)VirtualCameraContract.Nv12Stride).ThrowIfFailed("stride");
        mediaType.SetUINT32(MfGuids.MF_MT_INTERLACE_MODE, 2 /* Progressive */).ThrowIfFailed("interlace mode");
        mediaType.SetUINT32(MfGuids.MF_MT_ALL_SAMPLES_INDEPENDENT, 1).ThrowIfFailed("independent samples");
        var bitrate = (uint)(VirtualCameraContract.Nv12Bytes * 8 * VirtualCameraContract.FrameRate);
        mediaType.SetUINT32(MfGuids.MF_MT_AVG_BITRATE, bitrate).ThrowIfFailed("bitrate");

        MfApi.MFCreateStreamDescriptor(index, 1, new[] { mediaType }, out descriptor).ThrowIfFailed("MFCreateStreamDescriptor");
        descriptor.GetMediaTypeHandler(out var handler).ThrowIfFailed("GetMediaTypeHandler");
        handler.SetCurrentMediaType(mediaType).ThrowIfFailed("SetCurrentMediaType");
    }

    internal IMFStreamDescriptor Descriptor => descriptor;

    internal int Start(IMFMediaType type)
    {
        lock (gate)
        {
            if (queue is null || shutdown)
                return Hr.MF_E_SHUTDOWN;
            var empty = StreamGuid;
            var noValue = PropVariant.Empty;
            queue.QueueEventParamVar(MfEvents.MEStreamStarted, empty, Hr.S_OK, ref noValue).ThrowIfFailed("MEStreamStarted");
            state = MfStreamState.Running;
            return Hr.S_OK;
        }
    }

    internal int Stop()
    {
        lock (gate)
        {
            if (queue is null || shutdown)
                return Hr.MF_E_SHUTDOWN;
            var empty = StreamGuid;
            var noValue = PropVariant.Empty;
            queue.QueueEventParamVar(MfEvents.MEStreamStopped, empty, Hr.S_OK, ref noValue).ThrowIfFailed("MEStreamStopped");
            state = MfStreamState.Stopped;
            return Hr.S_OK;
        }
    }

    internal void Shutdown()
    {
        lock (gate)
        {
            shutdown = true;
            try { queue?.Shutdown(); } catch { }
        }
    }

    // IMFMediaStream / IMFMediaStream2

    public int GetEvent(uint dwFlags, out IMFMediaEvent ppEvent)
    {
        lock (gate)
        {
            if (queue is null || shutdown)
            {
                ppEvent = null;
                return Hr.MF_E_SHUTDOWN;
            }
            return queue.GetEvent(dwFlags, out ppEvent);
        }
    }

    public int BeginGetEvent(IMFAsyncCallback pCallback, [MarshalAs(UnmanagedType.IUnknown)] object punkState)
    {
        lock (gate)
        {
            if (queue is null || shutdown)
                return Hr.MF_E_SHUTDOWN;
            return queue.BeginGetEvent(pCallback, punkState);
        }
    }

    public int EndGetEvent(IMFAsyncResult pResult, out IMFMediaEvent ppEvent)
    {
        lock (gate)
        {
            if (queue is null || shutdown)
            {
                ppEvent = null;
                return Hr.MF_E_SHUTDOWN;
            }
            return queue.EndGetEvent(pResult, out ppEvent);
        }
    }

    public int QueueEvent(IMFMediaEvent pEvent)
    {
        lock (gate)
        {
            if (queue is null || shutdown || pEvent is null)
                return Hr.MF_E_SHUTDOWN;
            return queue.QueueEvent(pEvent);
        }
    }

    public int GetMediaSource([MarshalAs(UnmanagedType.Interface)] out IMFMediaSource ppMediaSource)
    {
        ppMediaSource = source;
        return ppMediaSource is null ? Hr.MF_E_SHUTDOWN : Hr.S_OK;
    }

    public int GetStreamDescriptor([MarshalAs(UnmanagedType.Interface)] out IMFStreamDescriptor ppStreamDescriptor)
    {
        ppStreamDescriptor = descriptor;
        return ppStreamDescriptor is null ? Hr.MF_E_SHUTDOWN : Hr.S_OK;
    }

    public int RequestSample([MarshalAs(UnmanagedType.IUnknown)] object pToken)
    {
        lock (gate)
        {
            if (queue is null || shutdown)
                return Hr.MF_E_SHUTDOWN;

            frameReader.FillFrame(frameBuffer);

            MfApi.MFCreateSample(out var sample).ThrowIfFailed("MFCreateSample");
            MfApi.MFCreateMemoryBuffer((uint)VirtualCameraContract.Nv12Bytes, out var buffer).ThrowIfFailed("MFCreateMemoryBuffer");
            buffer.Lock(out var pointer, IntPtr.Zero, IntPtr.Zero).ThrowIfFailed("buffer lock");
            try
            {
                Marshal.Copy(frameBuffer, 0, pointer, VirtualCameraContract.Nv12Bytes);
            }
            finally
            {
                buffer.Unlock().ThrowIfFailed("buffer unlock");
            }
            buffer.SetCurrentLength((uint)VirtualCameraContract.Nv12Bytes).ThrowIfFailed("buffer length");
            sample.AddBuffer(buffer).ThrowIfFailed("AddBuffer");
            sample.SetSampleTime(MfApi.MFGetSystemTime()).ThrowIfFailed("sample time");
            var duration = 10_000_000L / VirtualCameraContract.FrameRate;
            sample.SetSampleDuration(duration).ThrowIfFailed("sample duration");
            if (pToken is not null)
                sample.SetUnknown(MfGuids.MFSampleExtension_Token, pToken);

            var empty = StreamGuid;
            queue.QueueEventParamUnk(MfEvents.MEMediaSample, empty, Hr.S_OK, sample).ThrowIfFailed("MEMediaSample");
            return Hr.S_OK;
        }
    }

    public int SetStreamState(MfStreamState value)
    {
        lock (gate)
        {
            if (state == value)
                return Hr.S_OK;
            return value switch
            {
                MfStreamState.Stopped => Stop(),
                MfStreamState.Running => Start(null),
                _ => Hr.MF_E_INVALID_STATE_TRANSITION
            };
        }
    }

    public int GetStreamState(out MfStreamState value)
    {
        lock (gate)
        {
            value = state;
            return Hr.S_OK;
        }
    }

    private static ulong PackRatio(int high, int low) => ((ulong)(uint)high << 32) | (uint)low;
}

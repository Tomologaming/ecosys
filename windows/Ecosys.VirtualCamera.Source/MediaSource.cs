using System.Runtime.InteropServices;
using Ecosys.Windows.Camera;

namespace Ecosys.VirtualCamera.Source;

/// <summary>
/// Media Foundation media source backing the Ecosys virtual camera. It exposes
/// one live NV12 stream. Events are queued through the Media Foundation event
/// queue (MFCreateEventQueue); the frame server reads them through the standard
/// IMFMediaEventGenerator methods on the source and the stream.
/// </summary>
[ComVisible(true)]
[Guid("c0e6a1a1-6f0f-4d6a-9d63-5b6d8a2e7f00")]
[ClassInterface(ClassInterfaceType.None)]
public sealed class MediaSource : ComAttributeStore, IMFMediaSourceEx, IMFMediaSource, IMFAttributes
{
    private static readonly Guid Empty = Guid.Empty;

    private readonly object gate = new();
    private readonly MediaStream[] streams;
    private readonly IMFPresentationDescriptor presentationDescriptor;
    private IMFMediaEventQueue queue;
    private bool shutdown;

    public MediaSource()
    {
        var frameReader = new SharedFrameReader();
        streams = new[] { new MediaStream(this, 0, frameReader) };
        MfApi.MFCreatePresentationDescriptor(streams.Length, new[] { streams[0].Descriptor }, out presentationDescriptor)
            .ThrowIfFailed("MFCreatePresentationDescriptor");
        MfApi.MFCreateEventQueue(out queue).ThrowIfFailed("MFCreateEventQueue");
    }

    /// <summary>Attributes the frame server expects on a virtual camera source.</summary>
    internal void SetVirtualCameraAttributes(Guid clsid)
    {
        SetUINT32(MfGuids.MF_VIRTUALCAMERA_PROVIDE_ASSOCIATED_CAMERA_SOURCES, 1).ThrowIfFailed("virtual camera attribute");
        SetGUID(MfGuids.MFT_TRANSFORM_CLSID_Attribute, clsid).ThrowIfFailed("transform clsid attribute");
    }

    // IMFMediaEventGenerator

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

    // IMFMediaSource

    public int GetCharacteristics(out uint pdwCharacteristics)
    {
        pdwCharacteristics = 1 /* MFMEDIASOURCE_IS_LIVE */;
        return Hr.S_OK;
    }

    public int CreatePresentationDescriptor(out IMFPresentationDescriptor ppPresentationDescriptor)
    {
        lock (gate)
        {
            if (shutdown)
            {
                ppPresentationDescriptor = null;
                return Hr.MF_E_SHUTDOWN;
            }
            return presentationDescriptor.Clone(out ppPresentationDescriptor);
        }
    }

    public int Start(IMFPresentationDescriptor pPresentationDescriptor, IntPtr pguidTimeFormat, IntPtr pvarStartPosition)
    {
        if (pguidTimeFormat != IntPtr.Zero)
        {
            var timeFormat = Marshal.PtrToStructure<Guid>(pguidTimeFormat);
            if (timeFormat != Guid.Empty)
                return Hr.E_INVALIDARG;
        }
        if (pPresentationDescriptor is null)
            return Hr.E_INVALIDARG;

        lock (gate)
        {
            if (queue is null || shutdown)
                return Hr.MF_E_SHUTDOWN;

            var status = pPresentationDescriptor.GetStreamDescriptorCount(out var count);
            if (status < 0 || count != (uint)streams.Length)
                return Hr.E_INVALIDARG;

            for (uint index = 0; index < count; index++)
            {
                pPresentationDescriptor.GetStreamDescriptorByIndex(index, out var selected, out var descriptor).ThrowIfFailed("GetStreamDescriptorByIndex");
                descriptor.GetStreamIdentifier(out var streamId).ThrowIfFailed("GetStreamIdentifier");
                if (streamId >= (uint)streams.Length)
                    return Hr.E_INVALIDARG;

                var stream = streams[streamId];
                _ = selected;
                presentationDescriptor.SelectStream(streamId).ThrowIfFailed("SelectStream");
                queue.QueueEventParamUnk(MfEvents.MENewStream, Empty, Hr.S_OK, stream).ThrowIfFailed("MENewStream");
                descriptor.GetMediaTypeHandler(out var handler).ThrowIfFailed("GetMediaTypeHandler");
                handler.GetCurrentMediaType(out var type).ThrowIfFailed("GetCurrentMediaType");
                stream.Start(type).ThrowIfFailed("stream start");
            }

            var time = PropVariant.FromInt64(MfApi.MFGetSystemTime());
            queue.QueueEventParamVar(MfEvents.MESourceStarted, Empty, Hr.S_OK, ref time).ThrowIfFailed("MESourceStarted");
            return Hr.S_OK;
        }
    }

    public int Stop()
    {
        lock (gate)
        {
            if (queue is null || shutdown)
                return Hr.MF_E_SHUTDOWN;
            for (uint index = 0; index < streams.Length; index++)
            {
                streams[index].Stop().ThrowIfFailed("stream stop");
                presentationDescriptor.DeselectStream(index).ThrowIfFailed("DeselectStream");
            }
            var time = PropVariant.FromInt64(MfApi.MFGetSystemTime());
            queue.QueueEventParamVar(MfEvents.MESourceStopped, Empty, Hr.S_OK, ref time).ThrowIfFailed("MESourceStopped");
            return Hr.S_OK;
        }
    }

    public int Pause() => Hr.MF_E_INVALID_STATE_TRANSITION;

    public int Shutdown()
    {
        lock (gate)
        {
            if (shutdown)
                return Hr.S_OK;
            shutdown = true;
            foreach (var stream in streams)
                stream.Shutdown();
            try { queue?.Shutdown(); } catch { }
            DeleteAllItems();
            return Hr.S_OK;
        }
    }

    // IMFMediaSourceEx

    public int GetSourceAttributes([MarshalAs(UnmanagedType.Interface)] out IMFAttributes ppAttributes)
    {
        ppAttributes = this;
        return Hr.S_OK;
    }

    public int GetStreamAttributes(uint dwStreamIdentifier, [MarshalAs(UnmanagedType.Interface)] out IMFAttributes ppAttributes)
    {
        if (dwStreamIdentifier >= (uint)streams.Length)
        {
            ppAttributes = null;
            return Hr.E_FAIL;
        }
        ppAttributes = streams[dwStreamIdentifier];
        return Hr.S_OK;
    }

    public int SetD3DManager([MarshalAs(UnmanagedType.IUnknown)] object pManager) => Hr.S_OK;
}

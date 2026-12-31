using System.Buffers.Binary;
using System.IO.MemoryMappedFiles;
using Ecosys.Windows.Camera;

namespace Ecosys.VirtualCamera.Source;

/// <summary>
/// Reads the latest NV12 frame from the named shared memory region written by
/// the Ecosys app. Any failure (region missing, wrong layout, "black" state)
/// yields a black frame so consuming programs never see stale or garbage data.
/// </summary>
internal sealed class SharedFrameReader : IDisposable
{
    private readonly object gate = new();
    private readonly byte[] header = new byte[VirtualCameraContract.HeaderBytes];
    private readonly byte[] blackFrame = CreateBlackFrame();
    private MemoryMappedFile map;
    private MemoryMappedViewAccessor view;

    public void FillFrame(byte[] destination)
    {
        lock (gate)
        {
            if (TryReadLiveFrame(destination))
                return;
        }
        Buffer.BlockCopy(blackFrame, 0, destination, 0, VirtualCameraContract.Nv12Bytes);
    }

    private bool TryReadLiveFrame(byte[] destination)
    {
        try
        {
            if (view is null && !Open())
                return false;

            view.ReadArray(0, header, 0, header.Length);
            var magic = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(0, 4));
            var version = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(4, 4));
            var width = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(8, 4));
            var height = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(12, 4));
            var format = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(16, 4));
            var state = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(20, 4));
            if (magic != VirtualCameraContract.Magic
                || version != VirtualCameraContract.Version
                || format != VirtualCameraContract.FormatNv12
                || width != VirtualCameraContract.FrameWidth
                || height != VirtualCameraContract.FrameHeight
                || state != VirtualCameraContract.StateLive)
            {
                return false;
            }

            view.ReadArray(VirtualCameraContract.HeaderBytes, destination, 0, VirtualCameraContract.Nv12Bytes);
            return true;
        }
        catch (Exception)
        {
            // The writer may have exited or is being recreated. Reopen on the next request.
            CloseView();
            return false;
        }
    }

    private bool Open()
    {
        try
        {
            map = MemoryMappedFile.OpenExisting(VirtualCameraContract.SharedMemoryName, MemoryMappedFileRights.Read);
            view = map.CreateViewAccessor(0, VirtualCameraContract.SharedMemoryBytes, MemoryMappedFileAccess.Read);
            return true;
        }
        catch (Exception)
        {
            CloseView();
            return false;
        }
    }

    private void CloseView()
    {
        try { view?.Dispose(); } catch { }
        try { map?.Dispose(); } catch { }
        view = null;
        map = null;
    }

    private static byte[] CreateBlackFrame()
    {
        var frame = new byte[VirtualCameraContract.Nv12Bytes];
        var yPlane = VirtualCameraContract.FrameWidth * VirtualCameraContract.FrameHeight;
        Array.Fill(frame, (byte)16, 0, yPlane);
        Array.Fill(frame, (byte)128, yPlane, frame.Length - yPlane);
        return frame;
    }

    public void Dispose()
    {
        lock (gate)
        {
            CloseView();
        }
    }
}

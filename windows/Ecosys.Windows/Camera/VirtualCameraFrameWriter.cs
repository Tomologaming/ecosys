using System.IO.MemoryMappedFiles;
using System.Runtime.InteropServices;

namespace Ecosys.Windows.Camera;

/// <summary>
/// Writes the latest decoded NV12 frame into the named shared-memory region
/// that the Media Foundation virtual camera source reads. When no live stream
/// exists, a black limited-range NV12 frame is written so consumers show a
/// stable black picture instead of stale images.
/// </summary>
public sealed class VirtualCameraFrameWriter : IDisposable
{
    private readonly object gate = new();
    private readonly byte[] blackFrame = CreateBlackFrame();
    private MemoryMappedFile? mapping;
    private MemoryMappedViewAccessor? view;
    private long frameCounter;
    private bool disposed;

    public bool IsAvailable => view is not null;

    public string? LastError { get; private set; }

    public VirtualCameraFrameWriter()
    {
        try
        {
            mapping = MemoryMappedFile.CreateOrOpen(
                VirtualCameraContract.SharedMemoryName,
                VirtualCameraContract.SharedMemoryBytes,
                MemoryMappedFileAccess.ReadWrite);
            view = mapping.CreateViewAccessor(0, VirtualCameraContract.SharedMemoryBytes, MemoryMappedFileAccess.ReadWrite);
            WriteHeaderLocked(VirtualCameraContract.StateBlack, 0);
            WritePixelsLocked(blackFrame);
        }
        catch (Exception ex)
        {
            LastError = $"Gemeinsamer Bildspeicher nicht verfügbar: {ex.Message}";
            Dispose();
        }
    }

    /// <summary>Publishes one tight-packed NV12 frame (width 1280, height 720).</summary>
    public bool WriteFrame(byte[] nv12)
    {
        if (nv12 is null || nv12.Length < VirtualCameraContract.Nv12Bytes)
            return false;
        lock (gate)
        {
            if (view is null)
                return false;
            try
            {
                // Pixels first, header last: the camera source checks the frame
                // counter before copying, so it never reads a half-written frame.
                WritePixelsLocked(nv12);
                frameCounter++;
                WriteHeaderLocked(VirtualCameraContract.StateLive, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
                return true;
            }
            catch (Exception ex)
            {
                LastError = $"Bild konnte nicht veröffentlicht werden: {ex.Message}";
                return false;
            }
        }
    }

    /// <summary>Publishes a black frame and marks the region as "no signal".</summary>
    public bool WriteBlack()
    {
        lock (gate)
        {
            if (view is null)
                return false;
            try
            {
                WritePixelsLocked(blackFrame);
                frameCounter++;
                WriteHeaderLocked(VirtualCameraContract.StateBlack, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
                return true;
            }
            catch (Exception ex)
            {
                LastError = $"Bild konnte nicht veröffentlicht werden: {ex.Message}";
                return false;
            }
        }
    }

    private void WritePixelsLocked(byte[] pixels)
    {
        view!.WriteArray(VirtualCameraContract.HeaderBytes, pixels, 0, VirtualCameraContract.Nv12Bytes);
    }

    private void WriteHeaderLocked(uint state, long timestampMs)
    {
        long offset = 0;
        view!.Write(offset + 0, VirtualCameraContract.Magic);
        view.Write(offset + 4, VirtualCameraContract.Version);
        view.Write(offset + 8, (uint)VirtualCameraContract.FrameWidth);
        view.Write(offset + 12, (uint)VirtualCameraContract.FrameHeight);
        view.Write(offset + 16, VirtualCameraContract.FormatNv12);
        view.Write(offset + 20, state);
        view.Write(offset + 24, frameCounter);
        view.Write(offset + 32, timestampMs);
        view.Write(offset + 40, 0u);
        view.Write(offset + 44, 0u);
        view.Write(offset + 48, 0UL);
        view.Write(offset + 56, 0UL);
    }

    private static byte[] CreateBlackFrame()
    {
        var frame = new byte[VirtualCameraContract.Nv12Bytes];
        // Limited-range BT.601 black: Y = 16, Cb = Cr = 128.
        frame.AsSpan(0, VirtualCameraContract.FrameWidth * VirtualCameraContract.FrameHeight).Fill(16);
        frame.AsSpan(VirtualCameraContract.FrameWidth * VirtualCameraContract.FrameHeight).Fill(128);
        return frame;
    }

    public void Dispose()
    {
        lock (gate)
        {
            if (disposed && view is null && mapping is null)
                return;
            disposed = true;
            try { view?.Dispose(); } catch { }
            try { mapping?.Dispose(); } catch { }
            view = null;
            mapping = null;
        }
    }
}

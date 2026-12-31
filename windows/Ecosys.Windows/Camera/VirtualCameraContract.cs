using System.Runtime.InteropServices;

namespace Ecosys.Windows.Camera;

/// <summary>
/// Contract shared by the main Ecosys app (frame writer + virtual camera host)
/// and the COM-hosted Media Foundation virtual camera media source
/// (Ecosys.VirtualCamera.Source). The source project links this file, so both
/// sides always agree on the CLSID, shared-memory name and frame layout.
/// </summary>
public static class VirtualCameraContract
{
    /// <summary>CLSID passed to MFCreateVirtualCamera and registered by regsvr32 on the comhost.</summary>
    public const string SourceClsid = "7c1f5a42-9e3d-4b58-9d61-2a5d1f0f4c11";

    /// <summary>Session-scoped named shared memory object (Local\ = current user session).</summary>
    public const string SharedMemoryName = @"Local\EcosysVirtualCamera.Frame.v1";

    /// <summary>Friendly name shown to other programs as a camera device.</summary>
    public const string CameraName = "Ecosys Continuity-Kamera";

    public const int FrameWidth = 1280;
    public const int FrameHeight = 720;
    public const int FrameRate = 15;
    public const int Nv12Stride = FrameWidth;
    public const int Nv12Bytes = FrameWidth * FrameHeight + FrameWidth * FrameHeight / 2;

    /// <summary>Size of the native header at the start of the shared memory region.</summary>
    public const int HeaderBytes = 64;

    /// <summary>Total size of the shared memory region: header + one NV12 frame.</summary>
    public const int SharedMemoryBytes = HeaderBytes + Nv12Bytes;

    public const uint Magic = 0x45435643; // "ECVC"
    public const uint Version = 1;
    public const uint FormatNv12 = 1;
    public const uint StateBlack = 0;
    public const uint StateLive = 1;
}

/// <summary>Header at offset 0 of the shared memory region. Fixed 64-byte layout.</summary>
[StructLayout(LayoutKind.Sequential, Pack = 1)]
public struct VirtualCameraFrameHeader
{
    public uint Magic;
    public uint Version;
    public uint Width;
    public uint Height;
    public uint Format;
    public uint State;
    public ulong FrameCounter;
    public ulong TimestampMs;
    public uint Reserved0;
    public uint Reserved1;
    public ulong Reserved2;
}

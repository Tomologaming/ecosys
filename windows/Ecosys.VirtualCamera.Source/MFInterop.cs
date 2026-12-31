using System.Runtime.InteropServices;

namespace Ecosys.VirtualCamera.Source;

/// <summary>
/// Minimal hand-written declarations of the Media Foundation COM interfaces and
/// flat API functions used by this virtual camera media source. No third-party
/// interop package is referenced. Only the methods this source actually calls
/// (or must forward for the CCW) carry meaningful implementations.
/// </summary>
internal static class Hr
{
    public const int S_OK = 0;
    public const int S_FALSE = 1;
    public const int E_FAIL = unchecked((int)0x80004005);
    public const int E_NOINTERFACE = unchecked((int)0x80004002);
    public const int E_NOTIMPL = unchecked((int)0x80004001);
    public const int E_INVALIDARG = unchecked((int)0x80070057);
    public const int E_POINTER = unchecked((int)0x80004003);
    public const int MF_E_SHUTDOWN = unchecked((int)0xC00D3E85);
    public const int MF_E_INVALID_STATE_TRANSITION = unchecked((int)0xC00D3E82);
    public const int MF_E_INVALIDMEDIATYPE = unchecked((int)0xC00D36B4);
    public const int MF_E_NO_EVENTS_AVAILABLE = unchecked((int)0xC00D3E80);
}

/// <summary>PROPVARIANT subset for x64: VT_EMPTY (0), VT_UI8 (21) and VT_UNKNOWN (13).</summary>
[StructLayout(LayoutKind.Explicit, Size = 24)]
public struct PropVariant
{
    [FieldOffset(0)] public ushort vt;
    [FieldOffset(8)] public long hVal;
    [FieldOffset(8)] public IntPtr ptr;

    public static PropVariant Empty => default;

    public static PropVariant FromInt64(long value) => new() { vt = 20 /* VT_I8 */, hVal = value };
}

internal static class MfGuids
{
    public static readonly Guid MFMediaType_Video = new("73646976-0000-0010-8000-00aa00389b71");
    public static readonly Guid MFVideoFormat_NV12 = new("3231564e-0000-0010-8000-00aa00389b71");
    public static readonly Guid MF_MT_MAJOR_TYPE = new("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    public static readonly Guid MF_MT_SUBTYPE = new("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    public static readonly Guid MF_MT_FRAME_SIZE = new("1652c33d-d6b2-4012-b834-72030849a37d");
    public static readonly Guid MF_MT_FRAME_RATE = new("c459a2e8-3d2c-4e44-b132-fee5156c7bb0");
    public static readonly Guid MF_MT_PIXEL_ASPECT_RATIO = new("c6376a1e-8d0a-4027-be45-6d9a0ad39bb6");
    public static readonly Guid MF_MT_DEFAULT_STRIDE = new("644b4e48-1e02-4516-b0eb-c01ca9d49ac6");
    public static readonly Guid MF_MT_INTERLACE_MODE = new("e2724bb8-e676-4806-b4b2-a8d6efb44ccd");
    public static readonly Guid MF_MT_ALL_SAMPLES_INDEPENDENT = new("c9173739-5e56-461c-b713-46fb995cb95f");
    public static readonly Guid MF_MT_AVG_BITRATE = new("20332624-fb0d-4d9e-bd0d-cbf6786c102e");
    public static readonly Guid MFSampleExtension_Token = new("8294da66-f328-4805-b551-00deb4c57a61");

    public static readonly Guid MF_DEVICESTREAM_STREAM_CATEGORY = new("2939e7b8-a62e-4579-b674-d4073dfabbba");
    public static readonly Guid MF_DEVICESTREAM_STREAM_ID = new("11bd5120-d124-446b-88e6-17060257fff9");
    public static readonly Guid MF_DEVICESTREAM_FRAMESERVER_SHARED = new("1cb378e9-b279-41d4-af97-34a243e68320");
    public static readonly Guid MF_DEVICESTREAM_ATTRIBUTE_FRAMESOURCE_TYPES = new("17145fd1-1b2b-423c-8001-2b6833ed3588");
    public static readonly Guid MF_VIRTUALCAMERA_PROVIDE_ASSOCIATED_CAMERA_SOURCES = new("f0273718-4a4d-4ac5-a15d-305eb5e90667");
    public static readonly Guid MFT_TRANSFORM_CLSID_Attribute = new("6821c42b-65a4-4e82-99bc-9a88205ecd0c");

    public static readonly Guid PINNAME_VIDEO_CAPTURE = new("fb6c4281-0353-11d1-905f-0000c0cc16ba");
}

internal static class MfEvents
{
    public const uint MEError = 0;
    public const uint MEEndOfStream = 1;
    public const uint MEMediaSample = 2;
    public const uint MEStreamStarted = 3;
    public const uint MEStreamStopped = 4;
    public const uint MEEndOfPresentation = 6;
    public const uint MENewStream = 7;
    public const uint MESourceStarted = 8;
    public const uint MESourceStopped = 9;
}

public enum MfStreamState : uint
{
    Stopped = 0,
    Paused = 1,
    Running = 2
}

[ComImport, Guid("2cd2d921-c447-44a7-a13c-4adabfc247e3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFAttributes
{
    [PreserveSig] int GetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pValue);
    [PreserveSig] int GetItemType([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out int pType);
    [PreserveSig] int CompareItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value, out int pbResult);
    [PreserveSig] int Compare(IMFAttributes pTheirs, int matchType, out int pbResult);
    [PreserveSig] int GetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint punValue);
    [PreserveSig] int GetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out ulong punValue);
    [PreserveSig] int GetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out double pfValue);
    [PreserveSig] int GetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out Guid pguidValue);
    [PreserveSig] int GetStringLength([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcchLength);
    [PreserveSig] int GetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pwszValue, uint cchBufSize, IntPtr pcchLength);
    [PreserveSig] int GetAllocatedString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr ppwszValue, out uint pcchLength);
    [PreserveSig] int GetBlobSize([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcbBlobSize);
    [PreserveSig] int GetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pBuf, int cbBufSize, IntPtr pcbBlobSize);
    [PreserveSig] int GetAllocatedBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out IntPtr ppBuf, out uint pcbSize);
    [PreserveSig] int GetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv);
    [PreserveSig] int SetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value);
    [PreserveSig] int DeleteItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey);
    [PreserveSig] int DeleteAllItems();
    [PreserveSig] int SetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, uint unValue);
    [PreserveSig] int SetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, ulong unValue);
    [PreserveSig] int SetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, double fValue);
    [PreserveSig] int SetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid guidValue);
    [PreserveSig] int SetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string wszValue);
    [PreserveSig] int SetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, byte[] pBuf, int cbBufSize);
    [PreserveSig] int SetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.IUnknown)] object pUnknown);
    [PreserveSig] int LockStore();
    [PreserveSig] int UnlockStore();
    [PreserveSig] int GetCount(out uint pcItems);
    [PreserveSig] int GetItemByIndex(uint unIndex, out Guid pguidKey, IntPtr pValue);
    [PreserveSig] int CopyAllItems(IMFAttributes pDest);
}

[ComImport, Guid("7fee9e9a-4a89-47a6-899c-b6a53a70fb67"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFActivate
{
    [PreserveSig] int GetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pValue);
    [PreserveSig] int GetItemType([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out int pType);
    [PreserveSig] int CompareItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value, out int pbResult);
    [PreserveSig] int Compare(IMFAttributes pTheirs, int matchType, out int pbResult);
    [PreserveSig] int GetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint punValue);
    [PreserveSig] int GetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out ulong punValue);
    [PreserveSig] int GetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out double pfValue);
    [PreserveSig] int GetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out Guid pguidValue);
    [PreserveSig] int GetStringLength([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcchLength);
    [PreserveSig] int GetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pwszValue, uint cchBufSize, IntPtr pcchLength);
    [PreserveSig] int GetAllocatedString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr ppwszValue, out uint pcchLength);
    [PreserveSig] int GetBlobSize([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcbBlobSize);
    [PreserveSig] int GetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pBuf, int cbBufSize, IntPtr pcbBlobSize);
    [PreserveSig] int GetAllocatedBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out IntPtr ppBuf, out uint pcbSize);
    [PreserveSig] int GetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv);
    [PreserveSig] int SetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value);
    [PreserveSig] int DeleteItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey);
    [PreserveSig] int DeleteAllItems();
    [PreserveSig] int SetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, uint unValue);
    [PreserveSig] int SetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, ulong unValue);
    [PreserveSig] int SetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, double fValue);
    [PreserveSig] int SetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid guidValue);
    [PreserveSig] int SetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string wszValue);
    [PreserveSig] int SetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, byte[] pBuf, int cbBufSize);
    [PreserveSig] int SetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.IUnknown)] object pUnknown);
    [PreserveSig] int LockStore();
    [PreserveSig] int UnlockStore();
    [PreserveSig] int GetCount(out uint pcItems);
    [PreserveSig] int GetItemByIndex(uint unIndex, out Guid pguidKey, IntPtr pValue);
    [PreserveSig] int CopyAllItems(IMFAttributes pDest);
    [PreserveSig] int ActivateObject([MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv);
    [PreserveSig] int ShutdownObject();
    [PreserveSig] int DetachObject();
}

[ComImport, Guid("a27003cf-2354-4f2a-8d6a-ab7cff15437e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFAsyncCallback
{
    [PreserveSig] int GetParameters(out uint pdwFlags, out uint pdwQueue);
    [PreserveSig] int Invoke(IMFAsyncResult pAsyncResult);
}

[ComImport, Guid("ac6b7889-0740-4d51-8619-905994a55cc6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFAsyncResult
{
    [PreserveSig] int GetState([MarshalAs(UnmanagedType.IUnknown)] out object ppunkState);
    [PreserveSig] int GetStatus();
    [PreserveSig] int SetStatus(int hrStatus);
    [PreserveSig] int GetObjectW([MarshalAs(UnmanagedType.IUnknown)] out object ppObject);
}

[ComImport, Guid("2cd0bd52-bcd5-4b89-b62c-eadc0c031e7d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaEventGenerator
{
    [PreserveSig] int GetEvent(uint dwFlags, out IMFMediaEvent ppEvent);
    [PreserveSig] int BeginGetEvent(IMFAsyncCallback pCallback, [MarshalAs(UnmanagedType.IUnknown)] object punkState);
    [PreserveSig] int EndGetEvent(IMFAsyncResult pResult, out IMFMediaEvent ppEvent);
    [PreserveSig] int QueueEvent(IMFMediaEvent pEvent);
}

[ComImport, Guid("df598932-f10c-4e39-bba2-c308f101daa3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaEvent
{
    [PreserveSig] int GetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pValue);
    [PreserveSig] int GetItemType([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out int pType);
    [PreserveSig] int CompareItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value, out int pbResult);
    [PreserveSig] int Compare(IMFAttributes pTheirs, int matchType, out int pbResult);
    [PreserveSig] int GetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint punValue);
    [PreserveSig] int GetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out ulong punValue);
    [PreserveSig] int GetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out double pfValue);
    [PreserveSig] int GetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out Guid pguidValue);
    [PreserveSig] int GetStringLength([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcchLength);
    [PreserveSig] int GetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pwszValue, uint cchBufSize, IntPtr pcchLength);
    [PreserveSig] int GetAllocatedString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr ppwszValue, out uint pcchLength);
    [PreserveSig] int GetBlobSize([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcbBlobSize);
    [PreserveSig] int GetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pBuf, int cbBufSize, IntPtr pcbBlobSize);
    [PreserveSig] int GetAllocatedBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out IntPtr ppBuf, out uint pcbSize);
    [PreserveSig] int GetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv);
    [PreserveSig] int SetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value);
    [PreserveSig] int DeleteItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey);
    [PreserveSig] int DeleteAllItems();
    [PreserveSig] int SetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, uint unValue);
    [PreserveSig] int SetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, ulong unValue);
    [PreserveSig] int SetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, double fValue);
    [PreserveSig] int SetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid guidValue);
    [PreserveSig] int SetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string wszValue);
    [PreserveSig] int SetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, byte[] pBuf, int cbBufSize);
    [PreserveSig] int SetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.IUnknown)] object pUnknown);
    [PreserveSig] int LockStore();
    [PreserveSig] int UnlockStore();
    [PreserveSig] int GetCount(out uint pcItems);
    [PreserveSig] int GetItemByIndex(uint unIndex, out Guid pguidKey, IntPtr pValue);
    [PreserveSig] int CopyAllItems(IMFAttributes pDest);
    [PreserveSig] int GetType(out uint pmet);
    [PreserveSig] int GetExtendedType(out Guid pguidExtendedType);
    [PreserveSig] int GetStatus(out int phrStatus);
    [PreserveSig] int GetValue(out PropVariant pvValue);
}

[ComImport, Guid("36f846fc-2256-48b6-b58e-e2b638316581"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaEventQueue
{
    [PreserveSig] int GetEvent(uint dwFlags, out IMFMediaEvent ppEvent);
    [PreserveSig] int BeginGetEvent(IMFAsyncCallback pCallback, [MarshalAs(UnmanagedType.IUnknown)] object punkState);
    [PreserveSig] int EndGetEvent(IMFAsyncResult pResult, out IMFMediaEvent ppEvent);
    [PreserveSig] int QueueEvent(IMFMediaEvent pEvent);
    [PreserveSig] int QueueEventParamVar(uint met, [MarshalAs(UnmanagedType.LPStruct)] Guid guidExtendedType, int hrStatus, ref PropVariant pvValue);
    [PreserveSig] int QueueEventParamUnk(uint met, [MarshalAs(UnmanagedType.LPStruct)] Guid guidExtendedType, int hrStatus, [MarshalAs(UnmanagedType.IUnknown)] object pUnk);
    [PreserveSig] int Shutdown();
}

[ComImport, Guid("279a808d-aec7-40c8-9c6b-a6b492c78a66"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaSource
{
    [PreserveSig] int GetEvent(uint dwFlags, out IMFMediaEvent ppEvent);
    [PreserveSig] int BeginGetEvent(IMFAsyncCallback pCallback, [MarshalAs(UnmanagedType.IUnknown)] object punkState);
    [PreserveSig] int EndGetEvent(IMFAsyncResult pResult, out IMFMediaEvent ppEvent);
    [PreserveSig] int QueueEvent(IMFMediaEvent pEvent);
    [PreserveSig] int GetCharacteristics(out uint pdwCharacteristics);
    [PreserveSig] int CreatePresentationDescriptor(out IMFPresentationDescriptor ppPresentationDescriptor);
    [PreserveSig] int Start(IMFPresentationDescriptor pPresentationDescriptor, IntPtr pguidTimeFormat, IntPtr pvarStartPosition);
    [PreserveSig] int Stop();
    [PreserveSig] int Pause();
    [PreserveSig] int Shutdown();
}

[ComImport, Guid("3c9b2eb9-86d5-4514-a394-f56664f9f0d8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaSourceEx
{
    [PreserveSig] int GetEvent(uint dwFlags, out IMFMediaEvent ppEvent);
    [PreserveSig] int BeginGetEvent(IMFAsyncCallback pCallback, [MarshalAs(UnmanagedType.IUnknown)] object punkState);
    [PreserveSig] int EndGetEvent(IMFAsyncResult pResult, out IMFMediaEvent ppEvent);
    [PreserveSig] int QueueEvent(IMFMediaEvent pEvent);
    [PreserveSig] int GetCharacteristics(out uint pdwCharacteristics);
    [PreserveSig] int CreatePresentationDescriptor(out IMFPresentationDescriptor ppPresentationDescriptor);
    [PreserveSig] int Start(IMFPresentationDescriptor pPresentationDescriptor, IntPtr pguidTimeFormat, IntPtr pvarStartPosition);
    [PreserveSig] int Stop();
    [PreserveSig] int Pause();
    [PreserveSig] int Shutdown();
    [PreserveSig] int GetSourceAttributes([MarshalAs(UnmanagedType.Interface)] out IMFAttributes ppAttributes);
    [PreserveSig] int GetStreamAttributes(uint dwStreamIdentifier, [MarshalAs(UnmanagedType.Interface)] out IMFAttributes ppAttributes);
    [PreserveSig] int SetD3DManager([MarshalAs(UnmanagedType.IUnknown)] object pManager);
}

[ComImport, Guid("d182108f-4ec6-443f-aa42-a71106ec825f"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaStream
{
    [PreserveSig] int GetEvent(uint dwFlags, out IMFMediaEvent ppEvent);
    [PreserveSig] int BeginGetEvent(IMFAsyncCallback pCallback, [MarshalAs(UnmanagedType.IUnknown)] object punkState);
    [PreserveSig] int EndGetEvent(IMFAsyncResult pResult, out IMFMediaEvent ppEvent);
    [PreserveSig] int QueueEvent(IMFMediaEvent pEvent);
    [PreserveSig] int GetMediaSource([MarshalAs(UnmanagedType.Interface)] out IMFMediaSource ppMediaSource);
    [PreserveSig] int GetStreamDescriptor([MarshalAs(UnmanagedType.Interface)] out IMFStreamDescriptor ppStreamDescriptor);
    [PreserveSig] int RequestSample([MarshalAs(UnmanagedType.IUnknown)] object pToken);
}

[ComImport, Guid("c5bc37d6-75c7-46a1-a132-81b5f723c20f"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaStream2
{
    [PreserveSig] int GetEvent(uint dwFlags, out IMFMediaEvent ppEvent);
    [PreserveSig] int BeginGetEvent(IMFAsyncCallback pCallback, [MarshalAs(UnmanagedType.IUnknown)] object punkState);
    [PreserveSig] int EndGetEvent(IMFAsyncResult pResult, out IMFMediaEvent ppEvent);
    [PreserveSig] int QueueEvent(IMFMediaEvent pEvent);
    [PreserveSig] int GetMediaSource([MarshalAs(UnmanagedType.Interface)] out IMFMediaSource ppMediaSource);
    [PreserveSig] int GetStreamDescriptor([MarshalAs(UnmanagedType.Interface)] out IMFStreamDescriptor ppStreamDescriptor);
    [PreserveSig] int RequestSample([MarshalAs(UnmanagedType.IUnknown)] object pToken);
    [PreserveSig] int SetStreamState(MfStreamState state);
    [PreserveSig] int GetStreamState(out MfStreamState state);
}

[ComImport, Guid("44ae0fa8-ea31-4109-8d2e-4cae4997c555"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaType
{
    [PreserveSig] int GetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pValue);
    [PreserveSig] int GetItemType([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out int pType);
    [PreserveSig] int CompareItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value, out int pbResult);
    [PreserveSig] int Compare(IMFAttributes pTheirs, int matchType, out int pbResult);
    [PreserveSig] int GetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint punValue);
    [PreserveSig] int GetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out ulong punValue);
    [PreserveSig] int GetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out double pfValue);
    [PreserveSig] int GetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out Guid pguidValue);
    [PreserveSig] int GetStringLength([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcchLength);
    [PreserveSig] int GetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pwszValue, uint cchBufSize, IntPtr pcchLength);
    [PreserveSig] int GetAllocatedString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr ppwszValue, out uint pcchLength);
    [PreserveSig] int GetBlobSize([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcbBlobSize);
    [PreserveSig] int GetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pBuf, int cbBufSize, IntPtr pcbBlobSize);
    [PreserveSig] int GetAllocatedBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out IntPtr ppBuf, out uint pcbSize);
    [PreserveSig] int GetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv);
    [PreserveSig] int SetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value);
    [PreserveSig] int DeleteItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey);
    [PreserveSig] int DeleteAllItems();
    [PreserveSig] int SetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, uint unValue);
    [PreserveSig] int SetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, ulong unValue);
    [PreserveSig] int SetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, double fValue);
    [PreserveSig] int SetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid guidValue);
    [PreserveSig] int SetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string wszValue);
    [PreserveSig] int SetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, byte[] pBuf, int cbBufSize);
    [PreserveSig] int SetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.IUnknown)] object pUnknown);
    [PreserveSig] int LockStore();
    [PreserveSig] int UnlockStore();
    [PreserveSig] int GetCount(out uint pcItems);
    [PreserveSig] int GetItemByIndex(uint unIndex, out Guid pguidKey, IntPtr pValue);
    [PreserveSig] int CopyAllItems(IMFAttributes pDest);
    [PreserveSig] int GetMajorType(out Guid pguidMajorType);
    [PreserveSig] int IsCompressedFormat(out int pfCompressed);
    [PreserveSig] int IsEqual(IMFMediaType pIMediaType, out uint pdwFlags);
    [PreserveSig] int GetRepresentation([MarshalAs(UnmanagedType.LPStruct)] Guid guidRepresentation, out IntPtr ppvRepresentation);
    [PreserveSig] int FreeRepresentation([MarshalAs(UnmanagedType.LPStruct)] Guid guidRepresentation, IntPtr pvRepresentation);
}

[ComImport, Guid("e93dcf6c-4b07-4e1e-8123-aa16ed6eadf5"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaTypeHandler
{
    [PreserveSig] int IsMediaTypeSupported(IMFMediaType pMediaType, out IMFMediaType ppMediaType);
    [PreserveSig] int GetMediaTypeCount(out uint pdwTypeCount);
    [PreserveSig] int GetMediaTypeByIndex(uint dwIndex, out IMFMediaType ppType);
    [PreserveSig] int SetCurrentMediaType(IMFMediaType pMediaType);
    [PreserveSig] int GetCurrentMediaType(out IMFMediaType ppMediaType);
    [PreserveSig] int GetMajorType(out Guid pguidMajorType);
}

[ComImport, Guid("03cb2711-24d7-4db6-a17f-f3a7a479a536"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFPresentationDescriptor
{
    [PreserveSig] int GetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pValue);
    [PreserveSig] int GetItemType([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out int pType);
    [PreserveSig] int CompareItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value, out int pbResult);
    [PreserveSig] int Compare(IMFAttributes pTheirs, int matchType, out int pbResult);
    [PreserveSig] int GetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint punValue);
    [PreserveSig] int GetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out ulong punValue);
    [PreserveSig] int GetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out double pfValue);
    [PreserveSig] int GetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out Guid pguidValue);
    [PreserveSig] int GetStringLength([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcchLength);
    [PreserveSig] int GetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pwszValue, uint cchBufSize, IntPtr pcchLength);
    [PreserveSig] int GetAllocatedString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr ppwszValue, out uint pcchLength);
    [PreserveSig] int GetBlobSize([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcbBlobSize);
    [PreserveSig] int GetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pBuf, int cbBufSize, IntPtr pcbBlobSize);
    [PreserveSig] int GetAllocatedBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out IntPtr ppBuf, out uint pcbSize);
    [PreserveSig] int GetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv);
    [PreserveSig] int SetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value);
    [PreserveSig] int DeleteItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey);
    [PreserveSig] int DeleteAllItems();
    [PreserveSig] int SetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, uint unValue);
    [PreserveSig] int SetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, ulong unValue);
    [PreserveSig] int SetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, double fValue);
    [PreserveSig] int SetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid guidValue);
    [PreserveSig] int SetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string wszValue);
    [PreserveSig] int SetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, byte[] pBuf, int cbBufSize);
    [PreserveSig] int SetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.IUnknown)] object pUnknown);
    [PreserveSig] int LockStore();
    [PreserveSig] int UnlockStore();
    [PreserveSig] int GetCount(out uint pcItems);
    [PreserveSig] int GetItemByIndex(uint unIndex, out Guid pguidKey, IntPtr pValue);
    [PreserveSig] int CopyAllItems(IMFAttributes pDest);
    [PreserveSig] int GetStreamDescriptorCount(out uint pdwDescriptorCount);
    [PreserveSig] int GetStreamDescriptorByIndex(uint dwIndex, out bool pfSelected, out IMFStreamDescriptor ppDescriptor);
    [PreserveSig] int SelectStream(uint dwDescriptorIndex);
    [PreserveSig] int DeselectStream(uint dwDescriptorIndex);
    [PreserveSig] int Clone(out IMFPresentationDescriptor ppPresentationDescriptor);
}

[ComImport, Guid("56c03d9c-9dbb-45f5-ab4b-d80f47c05938"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFStreamDescriptor
{
    [PreserveSig] int GetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pValue);
    [PreserveSig] int GetItemType([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out int pType);
    [PreserveSig] int CompareItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value, out int pbResult);
    [PreserveSig] int Compare(IMFAttributes pTheirs, int matchType, out int pbResult);
    [PreserveSig] int GetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint punValue);
    [PreserveSig] int GetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out ulong punValue);
    [PreserveSig] int GetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out double pfValue);
    [PreserveSig] int GetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out Guid pguidValue);
    [PreserveSig] int GetStringLength([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcchLength);
    [PreserveSig] int GetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pwszValue, uint cchBufSize, IntPtr pcchLength);
    [PreserveSig] int GetAllocatedString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr ppwszValue, out uint pcchLength);
    [PreserveSig] int GetBlobSize([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcbBlobSize);
    [PreserveSig] int GetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pBuf, int cbBufSize, IntPtr pcbBlobSize);
    [PreserveSig] int GetAllocatedBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out IntPtr ppBuf, out uint pcbSize);
    [PreserveSig] int GetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv);
    [PreserveSig] int SetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value);
    [PreserveSig] int DeleteItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey);
    [PreserveSig] int DeleteAllItems();
    [PreserveSig] int SetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, uint unValue);
    [PreserveSig] int SetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, ulong unValue);
    [PreserveSig] int SetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, double fValue);
    [PreserveSig] int SetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid guidValue);
    [PreserveSig] int SetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string wszValue);
    [PreserveSig] int SetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, byte[] pBuf, int cbBufSize);
    [PreserveSig] int SetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.IUnknown)] object pUnknown);
    [PreserveSig] int LockStore();
    [PreserveSig] int UnlockStore();
    [PreserveSig] int GetCount(out uint pcItems);
    [PreserveSig] int GetItemByIndex(uint unIndex, out Guid pguidKey, IntPtr pValue);
    [PreserveSig] int CopyAllItems(IMFAttributes pDest);
    [PreserveSig] int GetStreamIdentifier(out uint pdwStreamIdentifier);
    [PreserveSig] int GetMediaTypeHandler([MarshalAs(UnmanagedType.Interface)] out IMFMediaTypeHandler ppMediaTypeHandler);
}

[ComImport, Guid("c40a00f2-b93a-4d80-ae8c-5a1c634f58e4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFSample
{
    [PreserveSig] int GetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pValue);
    [PreserveSig] int GetItemType([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out int pType);
    [PreserveSig] int CompareItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value, out int pbResult);
    [PreserveSig] int Compare(IMFAttributes pTheirs, int matchType, out int pbResult);
    [PreserveSig] int GetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint punValue);
    [PreserveSig] int GetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out ulong punValue);
    [PreserveSig] int GetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out double pfValue);
    [PreserveSig] int GetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out Guid pguidValue);
    [PreserveSig] int GetStringLength([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcchLength);
    [PreserveSig] int GetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pwszValue, uint cchBufSize, IntPtr pcchLength);
    [PreserveSig] int GetAllocatedString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr ppwszValue, out uint pcchLength);
    [PreserveSig] int GetBlobSize([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcbBlobSize);
    [PreserveSig] int GetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pBuf, int cbBufSize, IntPtr pcbBlobSize);
    [PreserveSig] int GetAllocatedBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out IntPtr ppBuf, out uint pcbSize);
    [PreserveSig] int GetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv);
    [PreserveSig] int SetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value);
    [PreserveSig] int DeleteItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey);
    [PreserveSig] int DeleteAllItems();
    [PreserveSig] int SetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, uint unValue);
    [PreserveSig] int SetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, ulong unValue);
    [PreserveSig] int SetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, double fValue);
    [PreserveSig] int SetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid guidValue);
    [PreserveSig] int SetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string wszValue);
    [PreserveSig] int SetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, byte[] pBuf, int cbBufSize);
    [PreserveSig] int SetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.IUnknown)] object pUnknown);
    [PreserveSig] int LockStore();
    [PreserveSig] int UnlockStore();
    [PreserveSig] int GetCount(out uint pcItems);
    [PreserveSig] int GetItemByIndex(uint unIndex, out Guid pguidKey, IntPtr pValue);
    [PreserveSig] int CopyAllItems(IMFAttributes pDest);
    [PreserveSig] int GetSampleFlags(out uint pdwSampleFlags);
    [PreserveSig] int SetSampleFlags(uint dwSampleFlags);
    [PreserveSig] int GetSampleTime(out long phnsSampleTime);
    [PreserveSig] int SetSampleTime(long hnsSampleTime);
    [PreserveSig] int GetSampleDuration(out long phnsSampleDuration);
    [PreserveSig] int SetSampleDuration(long hnsSampleDuration);
    [PreserveSig] int GetBufferCount(out uint pdwBufferCount);
    [PreserveSig] int GetBufferByIndex(uint dwIndex, out IMFMediaBuffer ppBuffer);
    [PreserveSig] int ConvertToContiguousBuffer(out IMFMediaBuffer ppBuffer);
    [PreserveSig] int AddBuffer(IMFMediaBuffer pBuffer);
    [PreserveSig] int RemoveBufferByIndex(uint dwIndex);
    [PreserveSig] int RemoveAllBuffers();
    [PreserveSig] int GetTotalLength(out uint pcbTotalLength);
    [PreserveSig] int CopyToBuffer(IMFMediaBuffer pBuffer);
}

[ComImport, Guid("045fa593-8799-42b8-bc8d-8968c6453507"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaBuffer
{
    [PreserveSig] int Lock(out IntPtr ppbBuffer, IntPtr pcbMaxLength, IntPtr pcbCurrentLength);
    [PreserveSig] int Unlock();
    [PreserveSig] int GetCurrentLength(out uint pcbCurrentLength);
    [PreserveSig] int SetCurrentLength(uint cbCurrentLength);
    [PreserveSig] int GetMaxLength(out uint pcbMaxLength);
}

internal static class MfApi
{
    private const string MfPlat = "mfplat.dll";

    [DllImport(MfPlat, ExactSpelling = true)]
    internal static extern int MFCreateAttributes(out IMFAttributes ppMFAttributes, uint cInitialSize);

    [DllImport(MfPlat, ExactSpelling = true)]
    internal static extern int MFCreateEventQueue(out IMFMediaEventQueue ppMediaEventQueue);

    [DllImport(MfPlat, ExactSpelling = true)]
    internal static extern int MFCreateMediaType(out IMFMediaType ppMFType);

    [DllImport(MfPlat, ExactSpelling = true)]
    internal static extern int MFCreateSample(out IMFSample ppIMFSample);

    [DllImport(MfPlat, ExactSpelling = true)]
    internal static extern int MFCreateMemoryBuffer(uint cbMaxLength, out IMFMediaBuffer ppBuffer);

    [DllImport(MfPlat, ExactSpelling = true)]
    internal static extern int MFCreateStreamDescriptor(
        uint dwStreamIdentifier, int cMediaTypes,
        [MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 1)] IMFMediaType[] apMediaTypes,
        out IMFStreamDescriptor ppDescriptor);

    [DllImport(MfPlat, ExactSpelling = true)]
    internal static extern int MFCreatePresentationDescriptor(
        int cStreamDescriptors,
        [MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 0)] IMFStreamDescriptor[] apStreamDescriptors,
        out IMFPresentationDescriptor ppPresentationDescriptor);

    [DllImport(MfPlat, ExactSpelling = true)]
    internal static extern long MFGetSystemTime();
}

internal static class GuidUtil
{
    public static readonly Guid Empty = Guid.Empty;

    public static bool TryParseClsid(string value, out Guid guid) =>
        Guid.TryParse(value.Trim('{', '}'), out guid);
}

/// <summary>HRESULT helpers shared by the COM objects.</summary>
internal static class HrExt
{
    public static bool Failed(this int hr) => hr < 0;

    public static void ThrowIfFailed(this int hr, string operation)
    {
        if (hr < 0)
            throw new COMException($"{operation} failed with HRESULT 0x{hr:X8}.", hr);
    }
}

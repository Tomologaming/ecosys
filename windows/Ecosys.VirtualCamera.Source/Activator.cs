using System.Runtime.InteropServices;
using Ecosys.Windows.Camera;

namespace Ecosys.VirtualCamera.Source;

/// <summary>
/// COM activation entry point registered under <see cref="VirtualCameraContract.SourceClsid"/>.
/// Windows 11's frame server activates this object through MFCreateVirtualCamera /
/// IMFVirtualCamera.Start and receives the <see cref="MediaSource"/> for the
/// requested media-source interface.
/// </summary>
[ComVisible(true)]
[Guid(VirtualCameraContract.SourceClsid)]
[ClassInterface(ClassInterfaceType.None)]
public sealed class Activator : ComAttributeStore, IMFActivate, IMFAttributes
{
    public Activator()
    {
        SetUINT32(MfGuids.MF_VIRTUALCAMERA_PROVIDE_ASSOCIATED_CAMERA_SOURCES, 1);
        SetGUID(MfGuids.MFT_TRANSFORM_CLSID_Attribute, new Guid(VirtualCameraContract.SourceClsid));
    }

    public int ActivateObject([MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv)
    {
        ppv = IntPtr.Zero;
        Type interfaceType;
        if (riid == typeof(IMFMediaSourceEx).GUID)
            interfaceType = typeof(IMFMediaSourceEx);
        else if (riid == typeof(IMFMediaSource).GUID)
            interfaceType = typeof(IMFMediaSource);
        else
            return Hr.E_NOINTERFACE;

        try
        {
            var source = new MediaSource();
            source.SetVirtualCameraAttributes(new Guid(VirtualCameraContract.SourceClsid));
            ppv = Marshal.GetComInterfaceForObject(source, interfaceType);
            return ppv == IntPtr.Zero ? Hr.E_NOINTERFACE : Hr.S_OK;
        }
        catch (Exception)
        {
            ppv = IntPtr.Zero;
            return Hr.E_FAIL;
        }
    }

    public int ShutdownObject() => Hr.S_OK;

    public int DetachObject() => Hr.S_OK;
}

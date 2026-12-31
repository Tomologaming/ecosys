using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Ecosys.Windows.Camera;

/// <summary>
/// Registers and starts the Windows 11 Media Foundation virtual camera
/// (MFCreateVirtualCamera) that is backed by the COM media source in
/// Ecosys.VirtualCamera.Source. On Windows 10 or when the source COM server is
/// not registered, the host reports that cleanly instead of throwing.
/// </summary>
public sealed class VirtualCameraHost : IDisposable
{
    private const int MfVersion = 0x00020070;
    private const int VirtualCameraTypeSoftware = 0;
    private const int VirtualCameraLifetimeSession = 0;
    private const int VirtualCameraAccessCurrentUser = 0;

    // Vtable slots of IMFVirtualCamera (IUnknown + 30 IMFAttributes methods +
    // AddDeviceSourceInfo, AddProperty, AddRegistryEntry, then the camera API).
    private const int SlotStart = 36;
    private const int SlotStop = 37;
    private const int SlotRemove = 38;
    private const int SlotShutdown = 43;

    private readonly object gate = new();
    private IntPtr camera;
    private bool mfStarted;
    private bool disposed;

    public bool IsSupported { get; }
    public bool IsRegistered { get; }
    public bool IsActive
    {
        get { lock (gate) return camera != IntPtr.Zero; }
    }
    public string? LastError { get; private set; }

    public VirtualCameraHost()
    {
        try
        {
            IsRegistered = Registry.LocalMachine.OpenSubKey(
                $@"Software\Classes\CLSID\{{{VirtualCameraContract.SourceClsid}}}") is not null;
        }
        catch
        {
            IsRegistered = false;
        }

        IsSupported = CheckSupported();
    }

    private static bool CheckSupported()
    {
        try
        {
            if (!NativeLibrary.TryLoad("mfsensorgroup.dll", out var library))
                return false;
            try
            {
                if (NativeLibrary.TryGetExport(library, "MFIsVirtualCameraTypeSupported", out var export))
                {
                    var supportedFn = Marshal.GetDelegateForFunctionPointer<IsSupportedDelegate>(export);
                    return supportedFn(VirtualCameraTypeSoftware, out var supported) >= 0 && supported != 0;
                }
                // The export list differs between builds; the DLL itself only
                // ships with Windows 11, so its presence is the best signal.
                return true;
            }
            finally
            {
                NativeLibrary.Free(library);
            }
        }
        catch
        {
            return false;
        }
    }

    /// <summary>Creates and enables the session-scoped virtual camera.</summary>
    public bool Start()
    {
        lock (gate)
        {
            if (disposed)
                return false;
            if (camera != IntPtr.Zero)
                return true;
            LastError = null;
            if (!IsSupported)
            {
                LastError = "Die virtuelle Kamera benötigt Windows 11 mit Media Foundation Virtual Camera.";
                return false;
            }
            if (!IsRegistered)
            {
                LastError = "Die virtuelle Kamera ist nicht registriert. Führe als Administrator aus: regsvr32 Ecosys.VirtualCamera.Source.comhost.dll";
                return false;
            }
            try
            {
                if (!mfStarted)
                {
                    var startup = NativeMethods.MFStartup(MfVersion, 0);
                    if (startup < 0)
                    {
                        LastError = $"Media Foundation konnte nicht gestartet werden ({FormatHr(startup)}).";
                        return false;
                    }
                    mfStarted = true;
                }

                var sourceId = "{" + VirtualCameraContract.SourceClsid + "}";
                var hr = NativeMethods.MFCreateVirtualCamera(
                    VirtualCameraTypeSoftware,
                    VirtualCameraLifetimeSession,
                    VirtualCameraAccessCurrentUser,
                    VirtualCameraContract.CameraName,
                    sourceId,
                    IntPtr.Zero,
                    0,
                    out var created);
                if (hr < 0 || created == IntPtr.Zero)
                {
                    LastError = $"Virtuelle Kamera konnte nicht erstellt werden ({FormatHr(hr)}).";
                    return false;
                }

                var startResult = InvokeStart(created);
                if (startResult < 0)
                {
                    LastError = $"Virtuelle Kamera konnte nicht gestartet werden ({FormatHr(startResult)}).";
                    SafeRelease(created);
                    return false;
                }
                camera = created;
                return true;
            }
            catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
            {
                LastError = $"Media Foundation Virtual Camera ist nicht verfügbar: {ex.Message}";
                return false;
            }
            catch (Exception ex)
            {
                LastError = $"Virtuelle Kamera konnte nicht gestartet werden: {ex.Message}";
                return false;
            }
        }
    }

    /// <summary>Stops and unregisters the session-scoped virtual camera.</summary>
    public void Stop()
    {
        lock (gate)
        {
            if (camera == IntPtr.Zero)
                return;
            var current = camera;
            camera = IntPtr.Zero;
            try { InvokeSimple(current, SlotStop); } catch { }
            try { InvokeSimple(current, SlotRemove); } catch { }
            try { InvokeSimple(current, SlotShutdown); } catch { }
            SafeRelease(current);
        }
    }

    private static int InvokeStart(IntPtr instance)
    {
        var vtable = Marshal.ReadIntPtr(instance);
        var function = Marshal.ReadIntPtr(vtable, SlotStart * IntPtr.Size);
        var start = Marshal.GetDelegateForFunctionPointer<StartDelegate>(function);
        return start(instance, IntPtr.Zero);
    }

    private static int InvokeSimple(IntPtr instance, int slot)
    {
        var vtable = Marshal.ReadIntPtr(instance);
        var function = Marshal.ReadIntPtr(vtable, slot * IntPtr.Size);
        var method = Marshal.GetDelegateForFunctionPointer<SimpleDelegate>(function);
        return method(instance);
    }

    private static void SafeRelease(IntPtr instance)
    {
        try { Marshal.Release(instance); } catch { }
    }

    private static string FormatHr(int hr) => $"0x{hr:X8} – {new Win32Exception(hr).Message}";

    public void Dispose()
    {
        lock (gate)
        {
            if (disposed)
                return;
            disposed = true;
        }
        Stop();
        lock (gate)
        {
            if (mfStarted)
            {
                try { NativeMethods.MFShutdown(); } catch { }
                mfStarted = false;
            }
        }
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int StartDelegate(IntPtr instance, IntPtr callback);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int SimpleDelegate(IntPtr instance);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int IsSupportedDelegate(int type, out int supported);

    private static class NativeMethods
    {
        [DllImport("mfplat.dll", ExactSpelling = true)]
        internal static extern int MFStartup(int version, int flags);

        [DllImport("mfplat.dll", ExactSpelling = true)]
        internal static extern int MFShutdown();

        [DllImport("mfsensorgroup.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
        internal static extern int MFCreateVirtualCamera(
            int type,
            int lifetime,
            int access,
            string friendlyName,
            string sourceId,
            IntPtr categories,
            uint categoryCount,
            out IntPtr virtualCamera);
    }
}

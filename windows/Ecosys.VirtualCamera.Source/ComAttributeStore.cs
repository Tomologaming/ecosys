using System.Runtime.InteropServices;

namespace Ecosys.VirtualCamera.Source;

/// <summary>
/// Small in-memory IMFAttributes implementation shared by the activator, the
/// media source and the media stream. Media Foundation reads a handful of
/// stream/virtual-camera attributes from these objects; the rest is kept for
/// protocol completeness.
/// </summary>
public class ComAttributeStore
{
    private readonly object sync = new();
    private readonly Dictionary<Guid, object> items = new();

    public int GetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pValue) => Hr.E_NOTIMPL;

    public int GetItemType([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out int pType)
    {
        pType = 0;
        return Hr.E_NOTIMPL;
    }

    public int CompareItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value, out int pbResult)
    {
        pbResult = 0;
        return Hr.E_NOTIMPL;
    }

    public int Compare(IMFAttributes pTheirs, int matchType, out int pbResult)
    {
        pbResult = 0;
        return Hr.E_NOTIMPL;
    }

    public int GetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint punValue)
    {
        lock (sync)
        {
            if (items.TryGetValue(guidKey, out var value) && value is uint number)
            {
                punValue = number;
                return Hr.S_OK;
            }
        }
        punValue = 0;
        return Hr.E_INVALIDARG;
    }

    public int GetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out ulong punValue)
    {
        lock (sync)
        {
            if (items.TryGetValue(guidKey, out var value) && value is ulong number)
            {
                punValue = number;
                return Hr.S_OK;
            }
            if (items.TryGetValue(guidKey, out value) && value is uint small)
            {
                punValue = small;
                return Hr.S_OK;
            }
        }
        punValue = 0;
        return Hr.E_INVALIDARG;
    }

    public int GetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out double pfValue)
    {
        pfValue = 0;
        return Hr.E_NOTIMPL;
    }

    public int GetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out Guid pguidValue)
    {
        lock (sync)
        {
            if (items.TryGetValue(guidKey, out var value) && value is Guid guid)
            {
                pguidValue = guid;
                return Hr.S_OK;
            }
        }
        pguidValue = Guid.Empty;
        return Hr.E_INVALIDARG;
    }

    public int GetStringLength([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcchLength)
    {
        pcchLength = 0;
        return Hr.E_NOTIMPL;
    }

    public int GetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pwszValue, uint cchBufSize, IntPtr pcchLength) => Hr.E_NOTIMPL;

    public int GetAllocatedString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr ppwszValue, out uint pcchLength)
    {
        pcchLength = 0;
        return Hr.E_NOTIMPL;
    }

    public int GetBlobSize([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out uint pcbBlobSize)
    {
        pcbBlobSize = 0;
        return Hr.E_NOTIMPL;
    }

    public int GetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr pBuf, int cbBufSize, IntPtr pcbBlobSize) => Hr.E_NOTIMPL;

    public int GetAllocatedBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, out IntPtr ppBuf, out uint pcbSize)
    {
        ppBuf = IntPtr.Zero;
        pcbSize = 0;
        return Hr.E_NOTIMPL;
    }

    public int GetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IntPtr ppv)
    {
        ppv = IntPtr.Zero;
        return Hr.E_NOTIMPL;
    }

    public int SetItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, IntPtr value) => Hr.E_NOTIMPL;

    public int DeleteItem([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey)
    {
        lock (sync)
        {
            items.Remove(guidKey);
        }
        return Hr.S_OK;
    }

    public int DeleteAllItems()
    {
        lock (sync)
        {
            items.Clear();
        }
        return Hr.S_OK;
    }

    public int SetUINT32([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, uint unValue)
    {
        lock (sync)
        {
            items[guidKey] = unValue;
        }
        return Hr.S_OK;
    }

    public int SetUINT64([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, ulong unValue)
    {
        lock (sync)
        {
            items[guidKey] = unValue;
        }
        return Hr.S_OK;
    }

    public int SetDouble([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, double fValue)
    {
        lock (sync)
        {
            items[guidKey] = fValue;
        }
        return Hr.S_OK;
    }

    public int SetGUID([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPStruct)] Guid guidValue)
    {
        lock (sync)
        {
            items[guidKey] = guidValue;
        }
        return Hr.S_OK;
    }

    public int SetString([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.LPWStr)] string wszValue)
    {
        lock (sync)
        {
            items[guidKey] = wszValue ?? string.Empty;
        }
        return Hr.S_OK;
    }

    public int SetBlob([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, byte[] pBuf, int cbBufSize) => Hr.E_NOTIMPL;

    public int SetUnknown([MarshalAs(UnmanagedType.LPStruct)] Guid guidKey, [MarshalAs(UnmanagedType.IUnknown)] object pUnknown)
    {
        lock (sync)
        {
            if (pUnknown is null)
                items.Remove(guidKey);
            else
                items[guidKey] = pUnknown;
        }
        return Hr.S_OK;
    }

    public int LockStore() => Hr.S_OK;

    public int UnlockStore() => Hr.S_OK;

    public int GetCount(out uint pcItems)
    {
        lock (sync)
        {
            pcItems = (uint)items.Count;
        }
        return Hr.S_OK;
    }

    public int GetItemByIndex(uint unIndex, out Guid pguidKey, IntPtr pValue)
    {
        pguidKey = Guid.Empty;
        return Hr.E_NOTIMPL;
    }

    public int CopyAllItems(IMFAttributes pDest) => Hr.E_NOTIMPL;
}

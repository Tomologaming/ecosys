using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace Ecosys.Windows.Security;

public enum KnownDeviceKeyStatus
{
    Unknown = 0,
    Matches = 1,
    Changed = 2
}

public enum KnownDeviceRememberOutcome
{
    Added = 0,
    Updated = 1,
    Unchanged = 2,
    KeyChangedRequiresConfirmation = 3,
    Failed = -1
}

/// <summary>One previously confirmed device: public metadata only, never a private key.</summary>
public sealed record KnownDevice(
    string Id,
    string Name,
    string Platform,
    byte[] PublicKey,
    string? LastAddress,
    long LastConnectedAt);

/// <summary>
/// Managed wrapper for the shared Rust known-device store. The JSON file lives
/// in the current user profile (never in the repository) and is written
/// atomically by the Rust core. Calls fail non-fatally when the native handle
/// or library is unavailable.
/// </summary>
public sealed class KnownDeviceStore : IDisposable
{
    private const string Library = "ecosys_core";
    private IntPtr handle;
    private bool disposed;

    public string? Path { get; }

    private KnownDeviceStore(IntPtr handle, string? path)
    {
        this.handle = handle;
        Path = path;
    }

    /// <summary>Default per-user store path inside the local profile.</summary>
    public static string DefaultPath()
    {
        var root = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        if (string.IsNullOrWhiteSpace(root))
            root = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        if (string.IsNullOrWhiteSpace(root))
            root = AppContext.BaseDirectory;
        return System.IO.Path.Combine(root, "Ecosys", "known-devices.json");
    }

    /// <summary>Opens the store at <paramref name="path"/>; an empty path keeps it in memory.</summary>
    public static KnownDeviceStore Open(string? path = null)
    {
        var resolved = path ?? DefaultPath();
        try
        {
            var bytes = Encoding.UTF8.GetBytes(resolved);
            byte[]? pathBytes = bytes.Length == 0 ? null : bytes;
            var created = NativeMethods.KnownDevicesNew(pathBytes, (nuint)bytes.Length);
            return new KnownDeviceStore(created, resolved);
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return new KnownDeviceStore(IntPtr.Zero, resolved);
        }
    }

    private bool IsOpen => !disposed && handle != IntPtr.Zero;

    public IReadOnlyList<KnownDevice> List()
    {
        if (!IsOpen)
            return [];

        try
        {
            var status = NativeMethods.KnownDevicesList(handle, out var output);
            var json = ConsumeBuffer(status, output);
            return string.IsNullOrWhiteSpace(json) ? [] : Parse(json);
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return [];
        }
    }

    public KnownDevice? Find(string? id) =>
        string.IsNullOrWhiteSpace(id)
            ? null
            : List().FirstOrDefault(device => string.Equals(device.Id, id.Trim(), StringComparison.Ordinal));

    public KnownDeviceKeyStatus KeyStatus(string? id, byte[]? publicKey)
    {
        if (!IsOpen || string.IsNullOrWhiteSpace(id) || publicKey is null || publicKey.Length != 32)
            return KnownDeviceKeyStatus.Unknown;

        try
        {
            var idBytes = Encoding.UTF8.GetBytes(id.Trim());
            var status = NativeMethods.KnownDevicesKeyStatus(
                handle, idBytes, (nuint)idBytes.Length, publicKey, out var keyStatus);
            if (status != 0)
                return KnownDeviceKeyStatus.Unknown;
            return keyStatus switch
            {
                1 => KnownDeviceKeyStatus.Matches,
                2 => KnownDeviceKeyStatus.Changed,
                _ => KnownDeviceKeyStatus.Unknown
            };
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return KnownDeviceKeyStatus.Unknown;
        }
    }

    /// <summary>
    /// Adds or updates a device after a confirmed Noise session. Pass
    /// <paramref name="replaceChangedKey"/> only after the user saw the
    /// key-change warning and confirmed the new SAS code on both devices.
    /// </summary>
    public KnownDeviceRememberOutcome RememberConfirmed(
        string id,
        string name,
        string platform,
        byte[] publicKey,
        string? lastAddress,
        long nowMs,
        bool replaceChangedKey)
    {
        if (string.IsNullOrWhiteSpace(id) || publicKey.Length != 32)
            return KnownDeviceRememberOutcome.Failed;

        if (!IsOpen)
            return KnownDeviceRememberOutcome.Failed;

        try
        {
            var idBytes = Encoding.UTF8.GetBytes(id.Trim());
            var nameBytes = Encoding.UTF8.GetBytes(name ?? string.Empty);
            var platformBytes = Encoding.UTF8.GetBytes(platform ?? string.Empty);
            var addressBytes = string.IsNullOrWhiteSpace(lastAddress)
                ? []
                : Encoding.UTF8.GetBytes(lastAddress.Trim());
            var status = NativeMethods.KnownDevicesRemember(
                handle,
                idBytes, (nuint)idBytes.Length,
                nameBytes, (nuint)nameBytes.Length,
                platformBytes, (nuint)platformBytes.Length,
                publicKey,
                addressBytes, (nuint)addressBytes.Length,
                nowMs,
                (byte)(replaceChangedKey ? 1 : 0),
                out var outcome);
            if (status != 0)
                return KnownDeviceRememberOutcome.Failed;
            return outcome switch
            {
                0 => KnownDeviceRememberOutcome.Added,
                1 => KnownDeviceRememberOutcome.Updated,
                2 => KnownDeviceRememberOutcome.Unchanged,
                3 => KnownDeviceRememberOutcome.KeyChangedRequiresConfirmation,
                _ => KnownDeviceRememberOutcome.Failed
            };
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return KnownDeviceRememberOutcome.Failed;
        }
    }

    public bool Rename(string? id, string? newName)
    {
        if (!IsOpen || string.IsNullOrWhiteSpace(id) || string.IsNullOrWhiteSpace(newName))
            return false;
        try
        {
            var idBytes = Encoding.UTF8.GetBytes(id.Trim());
            var nameBytes = Encoding.UTF8.GetBytes(newName.Trim());
            return NativeMethods.KnownDevicesRename(
                handle, idBytes, (nuint)idBytes.Length, nameBytes, (nuint)nameBytes.Length) == 0;
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return false;
        }
    }

    public bool Forget(string? id)
    {
        if (!IsOpen || string.IsNullOrWhiteSpace(id))
            return false;
        try
        {
            var idBytes = Encoding.UTF8.GetBytes(id.Trim());
            return NativeMethods.KnownDevicesForget(handle, idBytes, (nuint)idBytes.Length) == 0;
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return false;
        }
    }

    public bool RecordConnection(string? id, string? lastAddress, long nowMs)
    {
        if (!IsOpen || string.IsNullOrWhiteSpace(id))
            return false;
        try
        {
            var idBytes = Encoding.UTF8.GetBytes(id.Trim());
            var addressBytes = string.IsNullOrWhiteSpace(lastAddress)
                ? []
                : Encoding.UTF8.GetBytes(lastAddress.Trim());
            return NativeMethods.KnownDevicesRecordConnection(
                handle, idBytes, (nuint)idBytes.Length,
                addressBytes, (nuint)addressBytes.Length, nowMs) == 0;
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return false;
        }
    }

    private static string ConsumeBuffer(int status, NativeMethods.NativeBuffer buffer)
    {
        try
        {
            if (status != 0 || buffer.Length == 0 || buffer.Data == IntPtr.Zero || buffer.Length > int.MaxValue)
                return string.Empty;
            var bytes = new byte[(int)buffer.Length];
            Marshal.Copy(buffer.Data, bytes, 0, bytes.Length);
            return Encoding.UTF8.GetString(bytes);
        }
        finally
        {
            if (buffer.Data != IntPtr.Zero)
                NativeMethods.BufferFree(buffer);
        }
    }

    private static List<KnownDevice> Parse(string json)
    {
        var result = new List<KnownDevice>();
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.ValueKind != JsonValueKind.Array)
                return result;
            foreach (var entry in document.RootElement.EnumerateArray())
            {
                if (entry.ValueKind != JsonValueKind.Object)
                    continue;
                var id = Text(entry, "id");
                var keyHex = Text(entry, "publicKey");
                if (string.IsNullOrWhiteSpace(id) || keyHex is null || keyHex.Length != 64)
                    continue;
                byte[] key;
                try
                {
                    key = Convert.FromHexString(keyHex);
                }
                catch (FormatException)
                {
                    continue;
                }
                if (key.Length != 32)
                    continue;
                result.Add(new KnownDevice(
                    id,
                    Text(entry, "name") ?? "Unbekanntes Gerät",
                    Text(entry, "platform") ?? "unbekannt",
                    key,
                    Text(entry, "lastAddress"),
                    entry.TryGetProperty("lastConnectedAt", out var at) && at.TryGetInt64(out var parsed) ? parsed : 0));
            }
        }
        catch (JsonException)
        {
            return [];
        }
        return result;
    }

    private static string? Text(JsonElement entry, string name) =>
        entry.TryGetProperty(name, out var element) && element.ValueKind == JsonValueKind.String
            ? element.GetString()
            : null;

    public void Dispose()
    {
        if (disposed)
            return;
        disposed = true;
        var current = Interlocked.Exchange(ref handle, IntPtr.Zero);
        if (current == IntPtr.Zero)
            return;
        try { NativeMethods.KnownDevicesFree(current); }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException) { }
    }

    private static class NativeMethods
    {
        [StructLayout(LayoutKind.Sequential)]
        internal struct NativeBuffer
        {
            public IntPtr Data;
            public nuint Length;
        }

        [DllImport(Library, EntryPoint = "ecosys_windows_known_devices_new", CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr KnownDevicesNew([In] byte[]? path, nuint pathLength);

        [DllImport(Library, EntryPoint = "ecosys_windows_known_devices_list", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int KnownDevicesList(IntPtr handle, out NativeBuffer output);

        [DllImport(Library, EntryPoint = "ecosys_windows_known_devices_key_status", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int KnownDevicesKeyStatus(
            IntPtr handle, [In] byte[] id, nuint idLength, [In] byte[] publicKey, out byte status);

        [DllImport(Library, EntryPoint = "ecosys_windows_known_devices_remember", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int KnownDevicesRemember(
            IntPtr handle,
            [In] byte[] id, nuint idLength,
            [In] byte[] name, nuint nameLength,
            [In] byte[] platform, nuint platformLength,
            [In] byte[] publicKey,
            [In] byte[] address, nuint addressLength,
            long nowMs, byte replaceChangedKey, out byte outcome);

        [DllImport(Library, EntryPoint = "ecosys_windows_known_devices_rename", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int KnownDevicesRename(
            IntPtr handle, [In] byte[] id, nuint idLength, [In] byte[] name, nuint nameLength);

        [DllImport(Library, EntryPoint = "ecosys_windows_known_devices_forget", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int KnownDevicesForget(IntPtr handle, [In] byte[] id, nuint idLength);

        [DllImport(Library, EntryPoint = "ecosys_windows_known_devices_record_connection", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int KnownDevicesRecordConnection(
            IntPtr handle, [In] byte[] id, nuint idLength,
            [In] byte[] address, nuint addressLength, long nowMs);

        [DllImport(Library, EntryPoint = "ecosys_windows_known_devices_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void KnownDevicesFree(IntPtr handle);

        [DllImport(Library, EntryPoint = "ecosys_windows_buffer_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void BufferFree(NativeBuffer buffer);
    }
}

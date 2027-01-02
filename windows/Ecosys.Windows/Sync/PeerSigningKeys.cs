using System.Text.Json;

namespace Ecosys.Windows.Sync;

public enum SigningKeyBindResult
{
    Added,
    Same,
    Changed,
    Invalid
}

/// <summary>
/// Pins each peer's Ed25519 device signing key (announced inside the
/// authenticated Noise session) to its stable `noise-...` device ID. Used to
/// bind file checksums to the device key exchanged during pairing and to verify
/// offline file manifests without a live connection.
/// </summary>
public sealed class PeerSigningKeys
{
    public const int MaxEntries = 256;
    private readonly Dictionary<string, string> keys = new(StringComparer.Ordinal);
    private readonly string? path;

    public PeerSigningKeys(string? path = null)
    {
        this.path = path;
        Load();
    }

    public static string DefaultPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Ecosys",
        "peer-signing-keys.json");

    public static PeerSigningKeys Open(string? path = null) => new(path ?? DefaultPath);

    public bool TryGet(string? deviceId, out string signingKey)
    {
        signingKey = "";
        if (deviceId is null)
            return false;
        if (!keys.TryGetValue(deviceId, out var found) || found is null)
            return false;
        signingKey = found;
        return true;
    }

    /// <summary>Binds a key to a device ID. A different key for an existing ID is not replaced.</summary>
    public SigningKeyBindResult Bind(string deviceId, string signingKey)
    {
        if (!IsDeviceId(deviceId) || !IsHex(signingKey, 32))
            return SigningKeyBindResult.Invalid;
        if (keys.TryGetValue(deviceId, out var existing))
            return string.Equals(existing, signingKey, StringComparison.Ordinal)
                ? SigningKeyBindResult.Same
                : SigningKeyBindResult.Changed;
        if (keys.Count >= MaxEntries)
            return SigningKeyBindResult.Invalid;
        keys[deviceId] = signingKey;
        Save();
        return SigningKeyBindResult.Added;
    }

    public static bool IsDeviceId(string? value) =>
        !string.IsNullOrEmpty(value) && value.StartsWith("noise-", StringComparison.Ordinal) &&
        value.Length == 70 && value.AsSpan(6).ToString().All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');

    public static bool IsHex(string? value, int bytes) =>
        !string.IsNullOrEmpty(value) && value.Length == bytes * 2 &&
        value.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');

    private void Load()
    {
        if (path is null)
            return;
        try
        {
            if (!File.Exists(path))
                return;
            using var document = JsonDocument.Parse(File.ReadAllText(path));
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
                return;
            if (root.TryGetProperty("peers", out var peers) && peers.ValueKind == JsonValueKind.Object)
            {
                foreach (var entry in peers.EnumerateObject())
                {
                    if (keys.Count >= MaxEntries)
                        break;
                    if (IsDeviceId(entry.Name) && entry.Value.ValueKind == JsonValueKind.String &&
                        IsHex(entry.Value.GetString(), 32))
                        keys[entry.Name] = entry.Value.GetString()!;
                }
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            keys.Clear();
        }
    }

    private void Save()
    {
        if (path is null)
            return;
        string? temporary = null;
        try
        {
            var directory = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(directory))
                Directory.CreateDirectory(directory);
            temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            var payload = new Dictionary<string, object>
            {
                ["version"] = 1,
                ["peers"] = keys
            };
            File.WriteAllText(temporary, JsonSerializer.Serialize(payload));
            File.Move(temporary, path, overwrite: true);
            temporary = null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // Pinning stays in memory for this session if disk persistence fails.
        }
        finally
        {
            if (temporary is not null)
            {
                try { if (File.Exists(temporary)) File.Delete(temporary); }
                catch { }
            }
        }
    }
}

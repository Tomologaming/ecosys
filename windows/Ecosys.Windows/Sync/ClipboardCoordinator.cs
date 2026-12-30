using System.Text.Json;

namespace Ecosys.Windows.Sync;

/// <summary>
/// Persistent list of authenticated peer device IDs that the user explicitly
/// allowed to exchange clipboard content. Only the public, key-bound device ID
/// is stored; clipboard text, hashes and message IDs never reach this file.
/// </summary>
public sealed class ClipboardPeerStore
{
    public const int FormatVersion = 1;
    public const int MaxPeers = 128;
    private const int PeerIdLength = 70;

    private readonly HashSet<string> peers = new(StringComparer.Ordinal);
    private readonly string? path;

    public ClipboardPeerStore(string? path = null, string? json = null)
    {
        this.path = path;
        Load(json);
    }

    public IReadOnlyCollection<string> Peers => peers.OrderBy(id => id, StringComparer.Ordinal).ToArray();

    /// <summary>True for the key-bound `noise-` plus 64 lowercase hex characters sender ID.</summary>
    public static bool IsValidPeerId(string? id)
    {
        if (id is null || id.Length != PeerIdLength || !id.StartsWith("noise-", StringComparison.Ordinal))
            return false;
        for (var index = 6; index < id.Length; index++)
        {
            var character = id[index];
            if (!(character is >= '0' and <= '9' or >= 'a' and <= 'f'))
                return false;
        }
        return true;
    }

    public bool IsAllowed(string? id) => id is not null && peers.Contains(id);

    /// <summary>
    /// Changes one peer's consent and writes the allowlist. Returns true only
    /// when the value changed and was persisted. Unknown or malformed IDs are
    /// ignored. A failed write rolls the in-memory change back.
    /// </summary>
    public bool SetAllowed(string? id, bool allowed)
    {
        if (!IsValidPeerId(id))
            return false;
        var peer = id!;
        if (allowed)
        {
            if (peers.Contains(peer))
                return false;
            if (peers.Count >= MaxPeers)
                return false;
            peers.Add(peer);
        }
        else
        {
            if (!peers.Remove(peer))
                return false;
        }

        if (Save())
            return true;

        if (allowed)
            peers.Remove(peer);
        else
            peers.Add(peer);
        return false;
    }

    public void Load(string? json)
    {
        peers.Clear();
        foreach (var peer in Decode(json))
            peers.Add(peer);
    }

    public string Snapshot() => Encode(Peers);

    /// <summary>Writes the allowlist to the file given to the constructor. Failures are reported, never thrown.</summary>
    public bool Save()
    {
        if (path is null)
            return true;

        string? temporary = null;
        try
        {
            var directory = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(directory))
                Directory.CreateDirectory(directory);
            temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllText(temporary, Snapshot());
            File.Move(temporary, path, overwrite: true);
            temporary = null;
            return true;
        }
        catch (IOException)
        {
            return false;
        }
        catch (UnauthorizedAccessException)
        {
            return false;
        }
        finally
        {
            if (temporary is not null)
            {
                try { if (File.Exists(temporary)) File.Delete(temporary); }
                catch { /* Best effort cleanup; the old allowlist stays readable. */ }
            }
        }
    }

    /// <summary>Opens the stored allowlist. A missing, unreadable or corrupt file fails closed to empty.</summary>
    public static ClipboardPeerStore Open(string? path)
    {
        string? json = null;
        if (path is not null)
        {
            try
            {
                if (File.Exists(path))
                    json = File.ReadAllText(path);
            }
            catch (IOException)
            {
                json = null;
            }
            catch (UnauthorizedAccessException)
            {
                json = null;
            }
        }

        return new ClipboardPeerStore(path, json);
    }

    public static string Encode(IEnumerable<string> entries)
    {
        using var buffer = new MemoryStream();
        using (var writer = new Utf8JsonWriter(buffer))
        {
            writer.WriteStartObject();
            writer.WriteNumber("version", FormatVersion);
            writer.WriteStartArray("peers");
            foreach (var peer in entries.Where(IsValidPeerId).Distinct(StringComparer.Ordinal).Take(MaxPeers))
                writer.WriteStringValue(peer);
            writer.WriteEndArray();
            writer.WriteEndObject();
        }
        return System.Text.Encoding.UTF8.GetString(buffer.ToArray());
    }

    /// <summary>Strict decoder: any damaged entry or unknown shape fails closed to an empty allowlist.</summary>
    public static IReadOnlyList<string> Decode(string? json)
    {
        if (string.IsNullOrWhiteSpace(json))
            return [];
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                !root.TryGetProperty("version", out var version) ||
                !version.TryGetInt32(out var versionNumber) ||
                versionNumber != FormatVersion ||
                !root.TryGetProperty("peers", out var peersElement) ||
                peersElement.ValueKind != JsonValueKind.Array ||
                peersElement.GetArrayLength() > MaxPeers)
                return [];

            var result = new List<string>();
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var element in peersElement.EnumerateArray())
            {
                if (element.ValueKind != JsonValueKind.String)
                    return [];
                var peer = element.GetString();
                if (!IsValidPeerId(peer) || !seen.Add(peer!))
                    return [];
                result.Add(peer!);
            }
            return result;
        }
        catch (JsonException)
        {
            return [];
        }
    }
}

public enum ClipboardSendBlock
{
    None,
    NoSession,
    PeerNotAllowed,
    RemoteDisabled,
    Empty,
    TooLarge,
    NotSendable
}

public sealed record ClipboardSendDecision(ClipboardUpdate? Update, ClipboardSendBlock Block)
{
    public bool CanSend => Update is not null && Block == ClipboardSendBlock.None;
}

public sealed record ClipboardStateToSend(bool Enabled, int MaxChars);

/// <summary>
/// Platform-independent clipboard session rules. The UI supplies clipboard I/O
/// and encrypted transport; this class decides what may be sent or applied.
/// All methods are expected to run on the UI thread.
/// </summary>
public sealed class ClipboardCoordinator
{
    private readonly ClipboardPeerStore peerStore;
    private readonly ClipboardSync rules = new();

    private bool sessionReady;
    private string? peerDeviceId;
    private bool remoteEnabled;
    private int remoteMaxChars;

    public ClipboardCoordinator(ClipboardPeerStore peerStore)
    {
        this.peerStore = peerStore ?? throw new ArgumentNullException(nameof(peerStore));
    }

    public bool SessionReady => sessionReady;
    public string? PeerDeviceId => peerDeviceId;
    public bool PeerAllowed => sessionReady && peerDeviceId is not null && peerStore.IsAllowed(peerDeviceId);
    public bool SharingEnabled => rules.Enabled;
    public bool RemoteEnabled => remoteEnabled;
    public int RemoteMaxChars => remoteMaxChars;
    public bool CanToggle => sessionReady && peerDeviceId is not null;
    public bool CanSendNow => PeerAllowed && remoteEnabled && remoteMaxChars > 0 && rules.Enabled;
    public bool CanAutoSend => CanSendNow;

    /// <summary>Starts or ends the authenticated session. Ending clears all in-memory clipboard state.</summary>
    public void SetSession(bool ready)
    {
        if (sessionReady == ready)
            return;

        sessionReady = ready;
        if (!ready)
        {
            peerDeviceId = null;
            remoteEnabled = false;
            remoteMaxChars = 0;
            rules.SetEnabled(false);
            return;
        }

        // The peer identity arrives with the first validated application frame
        // (hello). Until then there is nothing this session may exchange.
        rules.SetEnabled(PeerAllowed);
    }

    /// <summary>
    /// Binds the current session to the authenticated sender device ID. A change
    /// of peer resets the remote clipboard state. Returns true when the sharing
    /// state or peer changed and the UI should refresh.
    /// </summary>
    public bool AttachPeer(string? sender)
    {
        if (!sessionReady || !ClipboardPeerStore.IsValidPeerId(sender))
            return false;
        if (string.Equals(peerDeviceId, sender, StringComparison.Ordinal))
            return false;

        peerDeviceId = sender;
        remoteEnabled = false;
        remoteMaxChars = 0;
        return rules.SetEnabled(PeerAllowed);
    }

    public bool HandleRemoteState(bool enabled, int maxChars)
    {
        if (!sessionReady)
            return false;
        var bounded = Math.Clamp(maxChars, 0, ClipboardSync.MaxChars);
        var nextEnabled = enabled && bounded > 0;
        if (remoteEnabled == nextEnabled && remoteMaxChars == bounded)
            return false;
        remoteEnabled = nextEnabled;
        remoteMaxChars = bounded;
        return true;
    }

    /// <summary>
    /// Toggles explicit clipboard consent for the current authenticated peer.
    /// Returns true when the allowlist changed; stateToSend is then the
    /// clipboard.state message to send if the secure channel is ready.
    /// </summary>
    public bool Toggle(out ClipboardStateToSend? stateToSend)
    {
        stateToSend = null;
        if (!CanToggle)
            return false;

        var peer = peerDeviceId!;
        var allow = !peerStore.IsAllowed(peer);
        if (!peerStore.SetAllowed(peer, allow))
            return false;

        rules.SetEnabled(allow);
        stateToSend = new ClipboardStateToSend(allow, ClipboardSync.MaxChars);
        return true;
    }

    /// <summary>
    /// Applies an already authenticated clipboard.set. Unknown formats, disabled
    /// peers and invalid content are ignored without sending anything back.
    /// </summary>
    public bool HandleIncomingSet(string? format, string? text, string? hash, int bytes, out ClipboardUpdate? update)
    {
        update = null;
        if (!PeerAllowed || !rules.Enabled)
            return false;
        if (!string.Equals(format, ClipboardSync.Format, StringComparison.Ordinal))
            return false;
        update = rules.Incoming(text, hash, bytes);
        return update is not null;
    }

    public ClipboardSendDecision PrepareAutoSend(string? text)
    {
        if (!CanToggle)
            return new ClipboardSendDecision(null, ClipboardSendBlock.NoSession);
        if (!PeerAllowed || !rules.Enabled)
            return new ClipboardSendDecision(null, ClipboardSendBlock.PeerNotAllowed);
        if (!remoteEnabled || remoteMaxChars <= 0)
            return new ClipboardSendDecision(null, ClipboardSendBlock.RemoteDisabled);
        if (!IsWithinRemoteLimit(text))
            return new ClipboardSendDecision(null, ClipboardSendBlock.TooLarge);
        var update = rules.Outgoing(text);
        return update is null
            ? new ClipboardSendDecision(null, ClipboardSendBlock.NotSendable)
            : new ClipboardSendDecision(update, ClipboardSendBlock.None);
    }

    /// <summary>Explicit user action: resends the current local value once when the same gates are open.</summary>
    public ClipboardSendDecision PrepareManualSend(string? text)
    {
        if (!CanToggle)
            return new ClipboardSendDecision(null, ClipboardSendBlock.NoSession);
        if (!PeerAllowed || !rules.Enabled)
            return new ClipboardSendDecision(null, ClipboardSendBlock.PeerNotAllowed);
        if (!remoteEnabled || remoteMaxChars <= 0)
            return new ClipboardSendDecision(null, ClipboardSendBlock.RemoteDisabled);
        if (string.IsNullOrEmpty(text))
            return new ClipboardSendDecision(null, ClipboardSendBlock.Empty);
        if (!IsWithinRemoteLimit(text))
            return new ClipboardSendDecision(null, ClipboardSendBlock.TooLarge);

        var update = rules.OutgoingForced(text);
        return update is null
            ? new ClipboardSendDecision(null, ClipboardSendBlock.NotSendable)
            : new ClipboardSendDecision(update, ClipboardSendBlock.None);
    }

    /// <summary>Lets a failed encrypted send be retried on the next clipboard poll.</summary>
    public void OnSendFailed() => rules.AllowResend();

    /// <summary>Drops in-memory session state without touching the persisted allowlist.</summary>
    public void ClearSensitive()
    {
        sessionReady = false;
        peerDeviceId = null;
        remoteEnabled = false;
        remoteMaxChars = 0;
        rules.SetEnabled(false);
    }

    private bool IsWithinRemoteLimit(string? text)
    {
        if (string.IsNullOrEmpty(text))
            return false;
        var count = 0;
        foreach (var _ in text.EnumerateRunes())
        {
            count++;
            if (count > remoteMaxChars || count > ClipboardSync.MaxChars)
                return false;
        }
        return count > 0;
    }
}

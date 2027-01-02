using System.Text.Json;
using System.Text.Json.Serialization;

namespace Ecosys.Windows.Sync;

/// <summary>
/// Durable intermediate state of an accepted incoming transfer. The JSON shape
/// matches <c>TransferResumeRecord</c> in <c>core/src/file_transfer.rs</c>.
/// </summary>
public sealed class IncomingResumeRecord
{
    public const int CurrentVersion = 1;
    public static readonly TimeSpan MaxAge = TimeSpan.FromDays(7);

    [JsonPropertyName("version")] public int Version { get; set; } = CurrentVersion;
    [JsonPropertyName("transferId")] public string TransferId { get; set; } = string.Empty;
    [JsonPropertyName("fileName")] public string FileName { get; set; } = string.Empty;
    [JsonPropertyName("size")] public long Size { get; set; }
    [JsonPropertyName("chunks")] public uint Chunks { get; set; }
    [JsonPropertyName("sha256")] public string Sha256 { get; set; } = string.Empty;
    [JsonPropertyName("receivedChunks")] public uint ReceivedChunks { get; set; }
    [JsonPropertyName("senderId")] public string SenderId { get; set; } = string.Empty;
    [JsonPropertyName("partialPath")] public string PartialPath { get; set; } = string.Empty;
    [JsonPropertyName("updatedAtMs")] public long UpdatedAtMs { get; set; }

    public long BytesReceived => ExpectedPartialBytes(Size, ReceivedChunks);

    public bool MatchesOffer(IncomingFileOffer offer, string? authenticatedSenderId) =>
        !string.IsNullOrEmpty(authenticatedSenderId) &&
        string.Equals(SenderId, authenticatedSenderId, StringComparison.Ordinal) &&
        string.Equals(TransferId, offer.TransferId, StringComparison.Ordinal) &&
        string.Equals(FileName, offer.FileName, StringComparison.Ordinal) &&
        Size == offer.Size &&
        Chunks == offer.Chunks &&
        string.Equals(Sha256, offer.Sha256, StringComparison.Ordinal);

    public bool IsExpired(long nowMs) =>
        nowMs - UpdatedAtMs > (long)MaxAge.TotalMilliseconds;

    public static long ExpectedPartialBytes(long size, uint receivedChunks)
    {
        if (size < 0 || receivedChunks == 0)
            return 0;
        var bytes = (long)receivedChunks * FileTransferRules.ChunkBytes;
        return Math.Min(bytes, size);
    }
}

/// <summary>
/// Persisted outgoing job. It lets the sender reuse the same transfer ID and
/// offer when the user sends the same unchanged file to the same peer again,
/// so the receiver can answer with its persisted offset.
/// </summary>
public sealed class OutgoingResumeRecord
{
    public const int CurrentVersion = 1;
    public static readonly TimeSpan MaxAge = TimeSpan.FromDays(7);

    [JsonPropertyName("version")] public int Version { get; set; } = CurrentVersion;
    [JsonPropertyName("transferId")] public string TransferId { get; set; } = string.Empty;
    [JsonPropertyName("filePath")] public string FilePath { get; set; } = string.Empty;
    [JsonPropertyName("fileName")] public string FileName { get; set; } = string.Empty;
    [JsonPropertyName("size")] public long Size { get; set; }
    [JsonPropertyName("chunks")] public uint Chunks { get; set; }
    [JsonPropertyName("sha256")] public string Sha256 { get; set; } = string.Empty;
    [JsonPropertyName("senderId")] public string SenderId { get; set; } = string.Empty;
    [JsonPropertyName("confirmedChunks")] public uint ConfirmedChunks { get; set; }
    [JsonPropertyName("updatedAtMs")] public long UpdatedAtMs { get; set; }

    public bool IsExpired(long nowMs) =>
        nowMs - UpdatedAtMs > (long)MaxAge.TotalMilliseconds;
}

/// <summary>
/// File-backed resume store. Incoming records keep their quarantine partial
/// file; every manifest is written atomically and validated again on load.
/// Paths are never trusted: a partial file must stay inside the quarantine
/// directory, and expired records or orphans are pruned after seven days.
/// </summary>
public sealed class TransferResumeStore
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = false,
        DefaultIgnoreCondition = JsonIgnoreCondition.Never
    };

    private readonly string quarantineDirectory;
    private readonly string incomingDirectory;
    private readonly string outgoingDirectory;

    public string QuarantineDirectory => quarantineDirectory;

    public TransferResumeStore(string quarantineDirectory, string resumeDirectory)
    {
        if (string.IsNullOrWhiteSpace(quarantineDirectory))
            throw new ArgumentException("Quarantine directory is required.", nameof(quarantineDirectory));
        if (string.IsNullOrWhiteSpace(resumeDirectory))
            throw new ArgumentException("Resume directory is required.", nameof(resumeDirectory));
        this.quarantineDirectory = Path.GetFullPath(quarantineDirectory);
        incomingDirectory = Path.Combine(Path.GetFullPath(resumeDirectory), "incoming");
        outgoingDirectory = Path.Combine(Path.GetFullPath(resumeDirectory), "outgoing");
        Directory.CreateDirectory(this.quarantineDirectory);
        Directory.CreateDirectory(incomingDirectory);
        Directory.CreateDirectory(outgoingDirectory);
    }

    public static bool IsValidSenderId(string? value)
    {
        if (value is null || value.Length != 70 || !value.StartsWith("noise-", StringComparison.Ordinal))
            return false;
        foreach (var character in value.AsSpan(6))
        {
            if (!(character is >= '0' and <= '9' or >= 'a' and <= 'f'))
                return false;
        }
        return true;
    }

    public static bool IsValidSha256(string? value) =>
        value is { Length: 64 } && value.All(c => char.IsAsciiDigit(c) || c is >= 'a' and <= 'f');

    /// <summary>Confirms a partial path is inside the configured quarantine directory.</summary>
    public bool IsContainedPartialPath(string? path)
    {
        if (string.IsNullOrEmpty(path) || path.Length > 4096 || path.Any(char.IsControl))
            return false;
        string full;
        try
        {
            full = Path.GetFullPath(path);
        }
        catch
        {
            return false;
        }
        var root = quarantineDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            + Path.DirectorySeparatorChar;
        return full.StartsWith(root, StringComparison.OrdinalIgnoreCase);
    }

    public bool ValidateIncoming(IncomingResumeRecord? record, IncomingFileOffer? offer = null)
    {
        if (record is null
            || record.Version != IncomingResumeRecord.CurrentVersion
            || record.UpdatedAtMs <= 0
            || !FileTransferRules.IsValidTransferId(record.TransferId)
            || !FileTransferRules.IsValidFileName(record.FileName)
            || !IsValidSenderId(record.SenderId)
            || !IsValidSha256(record.Sha256)
            || record.Size < 0 || record.Size > FileTransferRules.MaxFileBytes
            || record.Chunks > FileTransferRules.MaxChunks
            || record.Chunks != (uint)FileTransferRules.ChunkCount(record.Size)
            || record.ReceivedChunks > record.Chunks
            || !IsContainedPartialPath(record.PartialPath))
        {
            return false;
        }
        return offer is null || record.MatchesOffer(offer, record.SenderId);
    }

    public bool ValidateOutgoing(OutgoingResumeRecord? record)
    {
        if (record is null
            || record.Version != OutgoingResumeRecord.CurrentVersion
            || record.UpdatedAtMs <= 0
            || !FileTransferRules.IsValidTransferId(record.TransferId)
            || !FileTransferRules.IsValidFileName(record.FileName)
            || !IsValidSenderId(record.SenderId)
            || !IsValidSha256(record.Sha256)
            || record.Size < 0 || record.Size > FileTransferRules.MaxFileBytes
            || record.Chunks > FileTransferRules.MaxChunks
            || record.Chunks != (uint)FileTransferRules.ChunkCount(record.Size)
            || record.ConfirmedChunks > record.Chunks
            || string.IsNullOrWhiteSpace(record.FilePath)
            || record.FilePath.Length > 4096
            || record.FilePath.Any(char.IsControl))
        {
            return false;
        }
        return true;
    }

    // ------------------------------------------------------------ incoming

    public void SaveIncoming(IncomingResumeRecord record)
    {
        if (!ValidateIncoming(record))
            throw new InvalidDataException("Der Zwischenstand ist ungültig.");
        WriteAtomic(Path.Combine(incomingDirectory, record.TransferId + ".json"),
            JsonSerializer.SerializeToUtf8Bytes(record, JsonOptions));
    }

    public IncomingResumeRecord? FindIncoming(string transferId)
    {
        if (!FileTransferRules.IsValidTransferId(transferId))
            return null;
        var path = Path.Combine(incomingDirectory, transferId + ".json");
        var record = ReadIncoming(path);
        if (record is null)
        {
            try { if (File.Exists(path)) File.Delete(path); } catch { }
            return null;
        }
        return record;
    }

    public List<IncomingResumeRecord> ListIncoming()
    {
        var records = new List<IncomingResumeRecord>();
        foreach (var path in SafeEnumerateFiles(incomingDirectory, "*.json"))
        {
            var record = ReadIncoming(path);
            if (record is null)
            {
                try { File.Delete(path); } catch { }
                continue;
            }
            records.Add(record);
        }
        records.Sort((a, b) => b.UpdatedAtMs.CompareTo(a.UpdatedAtMs));
        return records;
    }

    public void DeleteIncoming(string transferId, bool deletePartial)
    {
        if (!FileTransferRules.IsValidTransferId(transferId))
            return;
        var path = Path.Combine(incomingDirectory, transferId + ".json");
        var record = ReadIncoming(path);
        if (deletePartial && record is not null && IsContainedPartialPath(record.PartialPath))
            TryDeleteFile(record.PartialPath);
        TryDeleteFile(path);
    }

    public void DeletePartialIfContained(string? partialPath)
    {
        if (IsContainedPartialPath(partialPath))
            TryDeleteFile(partialPath!);
    }

    private IncomingResumeRecord? ReadIncoming(string path)
    {
        try
        {
            if (!File.Exists(path)) return null;
            var info = new FileInfo(path);
            if (info.Length <= 0 || info.Length > 16 * 1024) return null;
            var record = JsonSerializer.Deserialize<IncomingResumeRecord>(File.ReadAllBytes(path), JsonOptions);
            return ValidateIncoming(record) ? record : null;
        }
        catch
        {
            return null;
        }
    }

    // ------------------------------------------------------------ outgoing

    public void SaveOutgoing(OutgoingResumeRecord record)
    {
        if (!ValidateOutgoing(record))
            throw new InvalidDataException("Der Sendezustand ist ungültig.");
        WriteAtomic(Path.Combine(outgoingDirectory, record.TransferId + ".json"),
            JsonSerializer.SerializeToUtf8Bytes(record, JsonOptions));
    }

    public OutgoingResumeRecord? FindOutgoing(string transferId)
    {
        if (!FileTransferRules.IsValidTransferId(transferId))
            return null;
        var path = Path.Combine(outgoingDirectory, transferId + ".json");
        var record = ReadOutgoing(path);
        if (record is null)
        {
            try { if (File.Exists(path)) File.Delete(path); } catch { }
            return null;
        }
        return record;
    }

    /// <summary>Finds an interrupted outgoing job for the same file and bound peer.</summary>
    public OutgoingResumeRecord? FindOutgoingForFile(string filePath, long size, string sha256, string? senderId)
    {
        if (!IsValidSenderId(senderId))
            return null;
        var full = Path.GetFullPath(filePath);
        foreach (var record in ListOutgoing())
        {
            if (string.Equals(record.SenderId, senderId, StringComparison.Ordinal) &&
                record.Size == size &&
                string.Equals(record.Sha256, sha256, StringComparison.Ordinal) &&
                string.Equals(Path.GetFullPath(record.FilePath), full, StringComparison.OrdinalIgnoreCase))
            {
                return record;
            }
        }
        return null;
    }

    public List<OutgoingResumeRecord> ListOutgoing()
    {
        var records = new List<OutgoingResumeRecord>();
        foreach (var path in SafeEnumerateFiles(outgoingDirectory, "*.json"))
        {
            var record = ReadOutgoing(path);
            if (record is null)
            {
                try { File.Delete(path); } catch { }
                continue;
            }
            records.Add(record);
        }
        records.Sort((a, b) => b.UpdatedAtMs.CompareTo(a.UpdatedAtMs));
        return records;
    }

    public void DeleteOutgoing(string transferId)
    {
        if (!FileTransferRules.IsValidTransferId(transferId))
            return;
        TryDeleteFile(Path.Combine(outgoingDirectory, transferId + ".json"));
    }

    private OutgoingResumeRecord? ReadOutgoing(string path)
    {
        try
        {
            if (!File.Exists(path)) return null;
            var info = new FileInfo(path);
            if (info.Length <= 0 || info.Length > 16 * 1024) return null;
            var record = JsonSerializer.Deserialize<OutgoingResumeRecord>(File.ReadAllBytes(path), JsonOptions);
            return ValidateOutgoing(record) ? record : null;
        }
        catch
        {
            return null;
        }
    }

    // ------------------------------------------------------------ cleanup

    /// <summary>Removes expired records and their partial files/orphaned parts.</summary>
    public void Prune(long nowMs)
    {
        var referenced = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var record in ListIncoming())
        {
            if (record.IsExpired(nowMs) || !PartialFileMatches(record))
            {
                DeleteIncoming(record.TransferId, deletePartial: true);
                continue;
            }
            referenced.Add(Path.GetFullPath(record.PartialPath));
        }
        foreach (var record in ListOutgoing())
        {
            if (record.IsExpired(nowMs))
            {
                if (File.Exists(Path.Combine(outgoingDirectory, record.TransferId + ".json")))
                    DeleteOutgoing(record.TransferId);
            }
        }
        foreach (var part in SafeEnumerateFiles(quarantineDirectory, "*.part"))
        {
            try
            {
                if (referenced.Contains(Path.GetFullPath(part)))
                    continue;
                if (DateTime.UtcNow - File.GetLastWriteTimeUtc(part) > IncomingResumeRecord.MaxAge)
                    TryDeleteFile(part);
            }
            catch
            {
                // Best effort cleanup; never opens the partial file.
            }
        }
    }

    /// <summary>True when the partial file exists and has exactly the expected prefix length.</summary>
    public bool PartialFileMatches(IncomingResumeRecord record)
    {
        if (!IsContainedPartialPath(record.PartialPath))
            return false;
        try
        {
            var info = new FileInfo(record.PartialPath);
            return info.Exists && info.Length == record.BytesReceived;
        }
        catch
        {
            return false;
        }
    }

    private static void WriteAtomic(string path, byte[] data)
    {
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllBytes(temporary, data);
            File.Move(temporary, path, overwrite: true);
        }
        catch
        {
            TryDeleteFile(temporary);
            throw;
        }
    }

    private static IEnumerable<string> SafeEnumerateFiles(string directory, string pattern)
    {
        try
        {
            return Directory.EnumerateFiles(directory, pattern, SearchOption.TopDirectoryOnly).ToArray();
        }
        catch
        {
            return Array.Empty<string>();
        }
    }

    private static void TryDeleteFile(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }
}

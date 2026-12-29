using System.Buffers;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace Ecosys.Windows.Sync;

/// <summary>A validated file offer from an authenticated peer.</summary>
public sealed record IncomingFileOffer(string TransferId, string FileName, long Size, uint Chunks, string Sha256);

/// <summary>
/// Bounded file-transfer rules shared by the Windows sender, receiver and
/// self-test. The Rust core validates every value again; these checks keep the
/// UI honest and make the Windows adapter rules testable without a peer.
/// </summary>
public static class FileTransferRules
{
    public const int ChunkBytes = 32 * 1024;
    public const long MaxFileBytes = 100L * 1024 * 1024;
    public const int MaxChunks = 3200;
    public const int MaxFileNameBytes = 255;
    public const int MaxTransferIdBytes = 128;
    public const int MaxBase64Chars = 44 * 1024;

    /// <summary>
    /// Conservative upper bound for one encoded file.chunk envelope: the 32 KiB
    /// maximum chunk becomes 43,692 Base64 characters, plus a 128-byte transfer
    /// ID and fixed envelope metadata. RFCOMM carries it directly; BLE carries
    /// it through ATT-sized frame fragmentation before the Noise frame is sent.
    /// </summary>
    public const int MaximumChunkEnvelopeBytes = 45_500;

    public static bool IsValidTransferId(string? value) =>
        !string.IsNullOrEmpty(value) &&
        value.Length <= MaxTransferIdBytes &&
        value.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '-' or '.' or ':');

    public static bool IsValidFileName(string? value)
    {
        if (string.IsNullOrEmpty(value) || value is "." or ".." || value.StartsWith('.'))
            return false;
        if (string.IsNullOrWhiteSpace(value))
            return false;
        if (value.Any(c => char.IsControl(c) || c is '/' or '\\' or ':'))
            return false;
        return Encoding.UTF8.GetByteCount(value) <= MaxFileNameBytes;
    }

    public static bool IsValidSha256(string? value) =>
        value is { Length: 64 } && value.All(c => char.IsAsciiDigit(c) || c is >= 'a' and <= 'f');

    /// <summary>Exact 32 KiB chunk count for a valid file size; zero for empty files.</summary>
    public static int ChunkCount(long size)
    {
        if (size < 0 || size > MaxFileBytes)
            throw new ArgumentOutOfRangeException(nameof(size));
        return (int)((size + ChunkBytes - 1) / ChunkBytes);
    }

    public static bool TryCreateOffer(
        string? transferId,
        string? fileName,
        long size,
        long chunks,
        string? sha256,
        out IncomingFileOffer? offer)
    {
        offer = null;
        if (!IsValidTransferId(transferId) || !IsValidFileName(fileName) || !IsValidSha256(sha256))
            return false;
        if (size < 0 || size > MaxFileBytes || chunks < 0 || chunks > MaxChunks)
            return false;
        if (ChunkCount(size) != chunks)
            return false;
        offer = new IncomingFileOffer(transferId!, fileName!, size, (uint)chunks, sha256!);
        return true;
    }

    public static bool IsValidOffer(IncomingFileOffer? offer) =>
        offer is not null &&
        IsValidTransferId(offer.TransferId) &&
        IsValidFileName(offer.FileName) &&
        IsValidSha256(offer.Sha256) &&
        offer.Size is >= 0 and <= MaxFileBytes &&
        offer.Chunks <= MaxChunks &&
        ChunkCount(offer.Size) == offer.Chunks;

    /// <summary>
    /// Strict RFC 4648 Base64 decoding for file.chunk data. Rejects whitespace,
    /// misplaced padding and non-canonical trailing bits before any byte reaches
    /// the quarantine file.
    /// </summary>
    public static bool TryDecodeChunk(string? base64, out byte[]? data)
    {
        data = null;
        if (string.IsNullOrEmpty(base64) || base64.Length > MaxBase64Chars || base64.Length % 4 != 0)
            return false;
        foreach (var character in base64)
        {
            if (!(char.IsAsciiLetterOrDigit(character) || character is '+' or '/' or '='))
                return false;
        }

        var padding = base64.EndsWith("==", StringComparison.Ordinal) ? 2
            : base64.EndsWith('=') ? 1
            : 0;
        for (var index = 0; index < base64.Length - padding; index++)
        {
            if (base64[index] == '=')
                return false;
        }

        byte[] decoded;
        try
        {
            decoded = Convert.FromBase64String(base64);
        }
        catch (FormatException)
        {
            return false;
        }

        if (decoded.Length is < 1 or > ChunkBytes)
        {
            CryptographicOperations.ZeroMemory(decoded);
            return false;
        }

        // Verify canonical Base64 without allocating a new string per chunk.
        var encodedLength = ((decoded.Length + 2) / 3) * 4;
        var rented = ArrayPool<char>.Shared.Rent(encodedLength);
        try
        {
            Span<char> check = rented;
            if (!Convert.TryToBase64Chars(decoded, check, out var written) ||
                written != base64.Length ||
                !check[..written].SequenceEqual(base64.AsSpan()))
            {
                CryptographicOperations.ZeroMemory(decoded);
                return false;
            }
        }
        finally
        {
            ArrayPool<char>.Shared.Return(rented);
        }

        data = decoded;
        return true;
    }

    /// <summary>German file-size text with an explicit culture so every client shows the same value.</summary>
    public static string FormatSize(long bytes)
    {
        if (bytes < 0)
            return "–";
        if (bytes < 1024)
            return $"{bytes} Bytes";
        var culture = CultureInfo.GetCultureInfo("de-DE");
        string[] units = ["KB", "MB", "GB"];
        double value = bytes;
        var unit = -1;
        do
        {
            value /= 1024d;
            unit++;
        }
        while (value >= 1024d && unit < units.Length - 1);
        return string.Format(culture, "{0:0.0} {1}", value, units[unit]);
    }

    /// <summary>
    /// Maps a peer-supplied display name to a safe local Windows file name.
    /// The peer name is never used as a path: path separators, Windows-reserved
    /// characters, trailing dots/spaces, hidden names and device names are
    /// neutralised before the file is published.
    /// </summary>
    public static string SafeLocalFileName(string? peerFileName)
    {
        var builder = new StringBuilder();
        foreach (var character in peerFileName ?? string.Empty)
        {
            if (char.IsControl(character) || character is '<' or '>' or ':' or '"' or '/' or '\\' or '|' or '?' or '*')
                builder.Append('_');
            else
                builder.Append(character);
        }

        var name = builder.ToString().Trim(' ', '.');
        if (name.Length == 0)
            name = "Datei";

        var stem = name;
        var extension = string.Empty;
        var dot = name.LastIndexOf('.');
        if (dot > 0 && name.Length - dot <= 16)
        {
            stem = name[..dot];
            extension = name[dot..];
        }

        if (IsReservedDeviceName(stem))
            stem = "_" + stem;

        const int maxStemLength = 120;
        if (stem.Length > maxStemLength)
        {
            stem = TruncateWithoutSplittingSurrogate(stem, maxStemLength).TrimEnd(' ', '.');
            if (stem.Length == 0)
                stem = "Datei";
        }

        return stem + extension;
    }

    public static string NonCollidingPath(string directory, string safeName, Func<string, bool>? exists = null)
    {
        exists ??= File.Exists;
        var candidate = Path.Combine(directory, safeName);
        if (!exists(candidate))
            return candidate;

        var dot = safeName.LastIndexOf('.');
        var hasExtension = dot > 0 && safeName.Length - dot <= 16;
        var stem = hasExtension ? safeName[..dot] : safeName;
        var extension = hasExtension ? safeName[dot..] : string.Empty;
        for (var suffix = 1; suffix <= 10_000; suffix++)
        {
            candidate = Path.Combine(directory, $"{stem} ({suffix}){extension}");
            if (!exists(candidate))
                return candidate;
        }
        return Path.Combine(directory, $"{stem} ({Guid.NewGuid():N}){extension}");
    }

    private static bool IsReservedDeviceName(string stem)
    {
        var upper = stem.Trim().ToUpperInvariant();
        if (upper is "CON" or "PRN" or "AUX" or "NUL")
            return true;
        if (upper.Length == 4 && (upper.StartsWith("COM", StringComparison.Ordinal) || upper.StartsWith("LPT", StringComparison.Ordinal)))
            return upper[3] is >= '1' and <= '9';
        return false;
    }

    private static string TruncateWithoutSplittingSurrogate(string value, int length)
    {
        if (value.Length <= length)
            return value;
        var cut = length;
        if (cut > 0 && char.IsHighSurrogate(value[cut - 1]))
            cut--;
        return value[..cut];
    }
}

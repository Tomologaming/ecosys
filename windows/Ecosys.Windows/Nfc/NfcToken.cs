using System.Security.Cryptography;
using System.Text;

namespace Ecosys.Windows.Nfc;

public enum NfcTokenKind
{
    Pair,
    Send
}

/// <summary>
/// A short-lived NFC token used as a proximity proof for the SAS comparison
/// or as an explicit file-transfer trigger. The format is shared by the
/// Android, iOS and Windows clients (see docs/nfc-pairing.md).
/// </summary>
public sealed record NfcToken(
    NfcTokenKind Kind,
    string Fingerprint,
    string Sas,
    string NonceHex,
    string MacHex)
{
    public string Raw => Create(Kind, Fingerprint, Sas, NonceHex);

    public const string Protocol = "ecosys-nfc/1";
    public const int TokenLength = 109;
    public const string SendSas = "00000000";

    public const ushort SwOk = 0x9000;
    public const ushort SwConditionsNotSatisfied = 0x6985;
    public const ushort SwNotFound = 0x6A82;

    private static readonly byte[] AidBytes =
    {
        0xF0, 0x45, 0x43, 0x4F, 0x53, 0x59, 0x53, 0x4E, 0x46, 0x43
    };

    /// <summary>Returns a copy of the Ecosys HCE application identifier.</summary>
    public static byte[] BuildAid() => (byte[])AidBytes.Clone();

    /// <summary>SELECT APDU: 00 A4 04 00 0A F045434F5359534E4643.</summary>
    public static byte[] BuildSelectApdu()
    {
        var apdu = new byte[5 + AidBytes.Length];
        apdu[0] = 0x00;
        apdu[1] = 0xA4;
        apdu[2] = 0x04;
        apdu[3] = 0x00;
        apdu[4] = (byte)AidBytes.Length;
        Buffer.BlockCopy(AidBytes, 0, apdu, 5, AidBytes.Length);
        return apdu;
    }

    /// <summary>EXCHANGE APDU: 80 10 00 00 Lc + UTF-8 token.</summary>
    public static byte[] BuildExchangeApdu(string token)
    {
        if (string.IsNullOrEmpty(token) || token.Length > byte.MaxValue)
            throw new ArgumentException("NFC token length is invalid.", nameof(token));
        var payload = Encoding.UTF8.GetBytes(token);
        if (payload.Length > byte.MaxValue)
            throw new ArgumentException("NFC token length is invalid.", nameof(token));
        var apdu = new byte[5 + payload.Length];
        apdu[0] = 0x80;
        apdu[1] = 0x10;
        apdu[2] = 0x00;
        apdu[3] = 0x00;
        apdu[4] = (byte)payload.Length;
        Buffer.BlockCopy(payload, 0, apdu, 5, payload.Length);
        return apdu;
    }

    /// <summary>Splits an APDU response into data bytes and status word.</summary>
    public static bool TryParseResponse(byte[]? raw, out byte[] data, out ushort statusWord)
    {
        if (raw is null || raw.Length < 2)
        {
            data = Array.Empty<byte>();
            statusWord = 0;
            return false;
        }
        statusWord = (ushort)((raw[^2] << 8) | raw[^1]);
        data = new byte[raw.Length - 2];
        Buffer.BlockCopy(raw, 0, data, 0, data.Length);
        return true;
    }

    /// <summary>Parses and verifies a token. Any deviation from the fixed format fails closed.</summary>
    public static bool TryParse(string? raw, out NfcToken? token, out string? error)
    {
        token = null;
        error = null;

        if (string.IsNullOrEmpty(raw))
        {
            error = "NFC-Token ist leer.";
            return false;
        }
        if (raw.Length != TokenLength)
        {
            error = "NFC-Token hat eine ungültige Länge.";
            return false;
        }

        var parts = raw.Split('|');
        if (parts.Length != 6)
        {
            error = "NFC-Token hat ein ungültiges Format.";
            return false;
        }

        if (!string.Equals(parts[0], Protocol, StringComparison.Ordinal))
        {
            error = "NFC-Token hat eine unbekannte Version.";
            return false;
        }

        NfcTokenKind kind;
        switch (parts[1])
        {
            case "pair":
                kind = NfcTokenKind.Pair;
                break;
            case "send":
                kind = NfcTokenKind.Send;
                break;
            default:
                error = "NFC-Token hat einen unbekannten Typ.";
                return false;
        }

        var fingerprint = parts[2];
        var sas = parts[3];
        var nonce = parts[4];
        var mac = parts[5];

        if (!IsLowerHex(fingerprint, 16))
        {
            error = "NFC-Token enthält keinen gültigen Geräteabdruck.";
            return false;
        }
        if (!IsDigits(sas, 8))
        {
            error = "NFC-Token enthält keinen gültigen Sicherheitscode.";
            return false;
        }
        if (kind == NfcTokenKind.Send && !string.Equals(sas, SendSas, StringComparison.Ordinal))
        {
            error = "NFC-Sendetoken enthält einen ungültigen Sicherheitscode.";
            return false;
        }
        if (!IsLowerHex(nonce, 32))
        {
            error = "NFC-Token enthält eine ungültige Nonce.";
            return false;
        }
        if (!IsLowerHex(mac, 32))
        {
            error = "NFC-Token enthält keine gültige Prüfsumme.";
            return false;
        }

        var expectedMac = ComputeMacHex(kind, fingerprint, sas, nonce);
        var actualBytes = Convert.FromHexString(mac);
        var expectedBytes = Convert.FromHexString(expectedMac);
        try
        {
            if (!CryptographicOperations.FixedTimeEquals(actualBytes, expectedBytes))
            {
                error = "NFC-Token-Prüfsumme stimmt nicht.";
                return false;
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(actualBytes);
            CryptographicOperations.ZeroMemory(expectedBytes);
        }

        token = new NfcToken(kind, fingerprint, sas, nonce, mac);
        return true;
    }

    /// <summary>Builds a token with a valid MAC for already validated field values.</summary>
    public static string Create(NfcTokenKind kind, string fingerprint, string sas, string nonceHex)
    {
        if (!IsLowerHex(fingerprint, 16))
            throw new ArgumentException("Invalid NFC fingerprint.", nameof(fingerprint));
        if (!IsDigits(sas, 8))
            throw new ArgumentException("Invalid NFC SAS.", nameof(sas));
        if (kind == NfcTokenKind.Send && !string.Equals(sas, SendSas, StringComparison.Ordinal))
            throw new ArgumentException("Send tokens must use the zero SAS.", nameof(sas));
        if (!IsLowerHex(nonceHex, 32))
            throw new ArgumentException("Invalid NFC nonce.", nameof(nonceHex));

        var mac = ComputeMacHex(kind, fingerprint, sas, nonceHex);
        return $"{Protocol}|{KindName(kind)}|{fingerprint}|{sas}|{nonceHex}|{mac}";
    }

    /// <summary>Creates a pair token using a fresh nonce.</summary>
    public static string CreatePairToken(string fingerprint, string sas)
    {
        var normalized = NormalizedSas(sas)
            ?? throw new ArgumentException("Invalid NFC SAS.", nameof(sas));
        return Create(NfcTokenKind.Pair, fingerprint, normalized, RandomNonceHex());
    }

    /// <summary>Creates a send token using a fresh nonce and the zero SAS.</summary>
    public static string CreateSendToken(string fingerprint) =>
        Create(NfcTokenKind.Send, fingerprint, SendSas, RandomNonceHex());

    /// <summary>Normalizes "1234 5678" to "12345678". Returns null for anything else.</summary>
    public static string? NormalizedSas(string? input)
    {
        if (string.IsNullOrWhiteSpace(input))
            return null;
        var builder = new StringBuilder(8);
        foreach (var ch in input.Trim())
        {
            if (ch == ' ')
                continue;
            if (ch < '0' || ch > '9')
                return null;
            builder.Append(ch);
            if (builder.Length > 8)
                return null;
        }
        return builder.Length == 8 ? builder.ToString() : null;
    }

    /// <summary>Formats "12345678" as "1234 5678" for display.</summary>
    public static string? FormatSas(string? normalized)
    {
        if (normalized is null || !IsDigits(normalized, 8))
            return null;
        return normalized[..4] + " " + normalized[4..];
    }

    /// <summary>First 8 bytes of a 32-byte Noise static public key as lowercase hex.</summary>
    public static string? FingerprintOf(byte[]? publicKey)
    {
        if (publicKey is null || publicKey.Length != 32)
            return null;
        return Convert.ToHexString(publicKey.AsSpan(0, 8)).ToLowerInvariant();
    }

    public static string RandomNonceHex()
    {
        Span<byte> nonce = stackalloc byte[16];
        RandomNumberGenerator.Fill(nonce);
        return Convert.ToHexString(nonce).ToLowerInvariant();
    }

    private static string KindName(NfcTokenKind kind) => kind switch
    {
        NfcTokenKind.Pair => "pair",
        NfcTokenKind.Send => "send",
        _ => throw new ArgumentOutOfRangeException(nameof(kind))
    };

    private static string ComputeMacHex(NfcTokenKind kind, string fingerprint, string sas, string nonceHex)
    {
        var key = Encoding.UTF8.GetBytes($"{Protocol}|mac|{sas}|{fingerprint}");
        var message = Encoding.UTF8.GetBytes($"{Protocol}|{KindName(kind)}|{fingerprint}|{sas}|{nonceHex}");
        Span<byte> mac = stackalloc byte[32];
        try
        {
            HMACSHA256.HashData(key, message, mac);
            return Convert.ToHexString(mac[..16]).ToLowerInvariant();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
            CryptographicOperations.ZeroMemory(message);
            CryptographicOperations.ZeroMemory(mac);
        }
    }

    private static bool IsDigits(string value, int length)
    {
        if (value.Length != length)
            return false;
        foreach (var ch in value)
        {
            if (ch < '0' || ch > '9')
                return false;
        }
        return true;
    }

    private static bool IsLowerHex(string value, int length)
    {
        if (value.Length != length)
            return false;
        foreach (var ch in value)
        {
            if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f')))
                return false;
        }
        return true;
    }
}

/// <summary>Bounded, in-memory replay protection for accepted NFC nonces (5 minutes, 256 entries).</summary>
public sealed class NfcReplayCache
{
    private readonly object sync = new();
    private readonly Dictionary<string, DateTimeOffset> seen = new(StringComparer.Ordinal);
    private readonly int capacity;
    private readonly TimeSpan window;
    private readonly Func<DateTimeOffset> clock;

    public NfcReplayCache(int capacity = 256, TimeSpan? window = null, Func<DateTimeOffset>? clock = null)
    {
        if (capacity <= 0)
            throw new ArgumentOutOfRangeException(nameof(capacity));
        this.capacity = capacity;
        this.window = window ?? TimeSpan.FromMinutes(5);
        this.clock = clock ?? (() => DateTimeOffset.UtcNow);
    }

    /// <summary>Returns true once per fresh nonce inside the window; false for duplicates or blank input.</summary>
    public bool TryAccept(string? nonce, DateTimeOffset? now = null)
    {
        if (string.IsNullOrEmpty(nonce))
            return false;
        var current = now ?? clock();

        lock (sync)
        {
            PruneLocked(current);
            if (seen.TryGetValue(nonce, out var previous))
            {
                if (current - previous < window)
                    return false;
                seen.Remove(nonce);
            }

            if (seen.Count >= capacity)
            {
                // Drop the oldest entries so an attacker cannot grow memory or
                // evict fresh entries by flooding nonces.
                foreach (var oldEntry in seen.OrderBy(entry => entry.Value).Take(seen.Count - capacity + 1).ToList())
                    seen.Remove(oldEntry.Key);
            }

            seen[nonce] = current;
            return true;
        }
    }

    private void PruneLocked(DateTimeOffset now)
    {
        if (seen.Count == 0)
            return;
        foreach (var entry in seen.Where(entry => now - entry.Value >= window).ToList())
            seen.Remove(entry.Key);
    }
}

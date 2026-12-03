using System.Security.Cryptography;
using System.Text;

namespace Ecosys.Windows.Security;

/// <summary>
/// Persists the shared Rust Noise identity and remote static-key pins using
/// Windows DPAPI (CurrentUser). A missing or corrupt protected identity is a
/// hard error; the store never silently rotates a device's cryptographic identity.
/// </summary>
public sealed class NoiseIdentityStore
{
    private const int KeyBytes = 32;
    private const int MaxTrustedKeys = 128;
    private static readonly byte[] IdentityEntropy = Encoding.UTF8.GetBytes("Ecosys/Noise/identity/v1");
    private static readonly byte[] TrustEntropy = Encoding.UTF8.GetBytes("Ecosys/Noise/trust/v1");
    private readonly string identityPath;
    private readonly string identityMarkerPath;
    private readonly string trustPath;

    public NoiseIdentityStore(string? rootDirectory = null)
    {
        var root = rootDirectory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Ecosys",
            "Security");
        if (string.IsNullOrWhiteSpace(root))
            throw new InvalidOperationException("The Windows user profile path is unavailable.");
        Directory.CreateDirectory(root);
        identityPath = Path.Combine(root, "noise-identity.dpapi");
        identityMarkerPath = Path.Combine(root, "noise-identity.present");
        trustPath = Path.Combine(root, "noise-trust.dpapi");
    }

    public NoiseIdentityMaterial LoadOrCreate(NativeNoise core)
    {
        ArgumentNullException.ThrowIfNull(core);
        if (File.Exists(identityPath))
        {
            var existing = ReadIdentity();
            EnsureIdentityMarker();
            return existing;
        }
        if (File.Exists(identityMarkerPath))
            throw new CryptographicException(
                "The saved Noise identity record is missing. Refusing to generate a replacement identity.");

        using var generated = core.GenerateIdentity();
        var plaintext = new byte[1 + KeyBytes + KeyBytes];
        plaintext[0] = 1;
        generated.PublicKey.CopyTo(plaintext, 1);
        generated.WithPrivateKey(key => { key.CopyTo(plaintext, 1 + KeyBytes); return 0; });
        try
        {
            var protectedRecord = ProtectedData.Protect(
                plaintext, IdentityEntropy, DataProtectionScope.CurrentUser);
            try
            {
                WriteAtomically(identityPath, protectedRecord, overwrite: false);
            }
            catch (IOException) when (File.Exists(identityPath))
            {
                // A concurrent first launch won the create race; load its record.
            }
            finally
            {
                CryptographicOperations.ZeroMemory(protectedRecord);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
        }

        var identity = ReadIdentity();
        EnsureIdentityMarker();
        return identity;
    }

    private void EnsureIdentityMarker()
    {
        if (File.Exists(identityMarkerPath)) return;
        try
        {
            WriteAtomically(identityMarkerPath, Encoding.UTF8.GetBytes("Ecosys Noise identity present v1"), overwrite: false);
        }
        catch (IOException) when (File.Exists(identityMarkerPath))
        {
            // Another process completed the same marker write.
        }
    }

    public byte[] LoadTrustedKeysFlat()
    {
        if (!File.Exists(trustPath)) return [];
        var protectedRecord = File.ReadAllBytes(trustPath);
        byte[] plaintext;
        try
        {
            plaintext = ProtectedData.Unprotect(
                protectedRecord, TrustEntropy, DataProtectionScope.CurrentUser);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(protectedRecord);
        }

        try
        {
            ValidatePins(plaintext);
            return plaintext.ToArray();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    /// <summary>Persists one authenticated Noise static key before the caller opens its data gate.</summary>
    public bool RememberTrustedKey(ReadOnlySpan<byte> remoteStaticKey)
    {
        if (remoteStaticKey.Length != KeyBytes)
            throw new ArgumentException("A Noise static public key must be 32 bytes.", nameof(remoteStaticKey));

        var current = LoadTrustedKeysFlat();
        try
        {
            for (var offset = 0; offset < current.Length; offset += KeyBytes)
                if (remoteStaticKey.SequenceEqual(current.AsSpan(offset, KeyBytes)))
                    return false;

            if (current.Length / KeyBytes >= MaxTrustedKeys)
                throw new InvalidOperationException("The Windows Noise trust store is full.");

            var next = new byte[current.Length + KeyBytes];
            current.CopyTo(next, 0);
            remoteStaticKey.CopyTo(next.AsSpan(current.Length));
            try
            {
                var protectedRecord = ProtectedData.Protect(
                    next, TrustEntropy, DataProtectionScope.CurrentUser);
                try { WriteAtomically(trustPath, protectedRecord); }
                finally { CryptographicOperations.ZeroMemory(protectedRecord); }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(next);
            }
            return true;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(current);
        }
    }

    private NoiseIdentityMaterial ReadIdentity()
    {
        var protectedRecord = File.ReadAllBytes(identityPath);
        var plaintext = ProtectedData.Unprotect(
            protectedRecord, IdentityEntropy, DataProtectionScope.CurrentUser);
        try
        {
            if (plaintext.Length != 1 + KeyBytes + KeyBytes || plaintext[0] != 1)
                throw new CryptographicException("The protected Noise identity record is malformed.");
            var publicKey = plaintext.AsSpan(1, KeyBytes).ToArray();
            return new NoiseIdentityMaterial(publicKey, protectedRecord.ToArray());
        }
        catch
        {
            throw;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(protectedRecord);
        }
    }

    private static void ValidatePins(byte[] pins)
    {
        if (pins.Length % KeyBytes != 0 || pins.Length > KeyBytes * MaxTrustedKeys)
            throw new CryptographicException("The protected Noise trust store is malformed.");
    }

    private static void WriteAtomically(string path, byte[] bytes, bool overwrite = true)
    {
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(
                temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                bufferSize: 4096, options: FileOptions.WriteThrough))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, path, overwrite);
        }
        finally
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); }
            catch { /* Best effort cleanup; the protected record remains safe. */ }
        }
    }
}

/// <summary>Holds the public identity and the DPAPI envelope, not a long-lived private key.</summary>
public sealed class NoiseIdentityMaterial : IDisposable
{
    private byte[]? protectedRecord;
    public byte[] PublicKey { get; }

    internal NoiseIdentityMaterial(byte[] publicKey, byte[] protectedRecord)
    {
        PublicKey = publicKey;
        this.protectedRecord = protectedRecord;
    }

    public T WithPrivateKey<T>(Func<byte[], T> action)
    {
        ArgumentNullException.ThrowIfNull(action);
        var record = protectedRecord ?? throw new ObjectDisposedException(nameof(NoiseIdentityMaterial));
        var plaintext = ProtectedData.Unprotect(
            record, Encoding.UTF8.GetBytes("Ecosys/Noise/identity/v1"), DataProtectionScope.CurrentUser);
        try
        {
            if (plaintext.Length != 65 || plaintext[0] != 1)
                throw new CryptographicException("The protected Noise identity record is malformed.");
            var privateKey = plaintext.AsSpan(33, 32).ToArray();
            try { return action(privateKey); }
            finally { CryptographicOperations.ZeroMemory(privateKey); }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    public void Dispose()
    {
        var record = Interlocked.Exchange(ref protectedRecord, null);
        if (record is not null) CryptographicOperations.ZeroMemory(record);
        CryptographicOperations.ZeroMemory(PublicKey);
        GC.SuppressFinalize(this);
    }

    ~NoiseIdentityMaterial() => Dispose();
}

using System.Security.Cryptography;
using Ecosys.Windows.Security;

namespace Ecosys.Windows.Sync;

/// <summary>
/// Owns one Windows private quarantine file for an explicitly accepted offer.
/// The Rust receiver validates and hashes every chunk before this store writes
/// it. Nothing is opened automatically; a verified file is only moved into the
/// user's Received folder.
/// </summary>
public sealed class WindowsFileReceiver : IDisposable
{
    private readonly IncomingFileOffer offer;
    private readonly string quarantineDirectory;
    private readonly string receivedDirectory;
    private NativeNoise.FileReceiverHandle? core;
    private FileStream? stream;
    private string? quarantinePath;
    private bool completed;

    public long ReceivedBytes { get; private set; }
    public string? SavedPath { get; private set; }
    public string? QuarantinePath => quarantinePath;
    public IncomingFileOffer Offer => offer;

    public WindowsFileReceiver(IncomingFileOffer offer, string quarantineDirectory, string receivedDirectory)
    {
        ArgumentNullException.ThrowIfNull(offer);
        if (!FileTransferRules.IsValidOffer(offer))
            throw new InvalidDataException("Das Dateiangebot ist ungültig.");
        if (string.IsNullOrWhiteSpace(quarantineDirectory))
            throw new ArgumentException("Quarantine directory is required.", nameof(quarantineDirectory));
        if (string.IsNullOrWhiteSpace(receivedDirectory))
            throw new ArgumentException("Received directory is required.", nameof(receivedDirectory));

        this.offer = offer;
        this.quarantineDirectory = quarantineDirectory;
        this.receivedDirectory = receivedDirectory;
        core = NativeNoise.CreateFileReceiver(
            offer.TransferId, offer.FileName, (ulong)offer.Size, offer.Chunks, offer.Sha256);
    }

    /// <summary>Call only after the user explicitly accepted the offer.</summary>
    public void Accept()
    {
        var handle = core ?? throw new InvalidOperationException("Das Dateiangebot ist nicht mehr aktiv.");
        if (completed || stream is not null)
            throw new InvalidOperationException("Die Datei wurde bereits angenommen.");

        handle.Accept();
        try
        {
            Directory.CreateDirectory(quarantineDirectory);
            var path = Path.Combine(quarantineDirectory, Guid.NewGuid().ToString("N") + ".part");
            stream = new FileStream(
                path, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                FileTransferRules.ChunkBytes, FileOptions.None);
            quarantinePath = path;
            ReceivedBytes = 0;
        }
        catch
        {
            Discard();
            throw;
        }
    }

    /// <summary>
    /// Strictly decode, validate and hash the next chunk through Rust before
    /// writing exactly those bytes to the quarantine file.
    /// </summary>
    public void AppendChunk(uint index, string base64)
    {
        var handle = core;
        var target = stream;
        if (completed || handle is null || target is null)
            throw new InvalidOperationException("Die Datei wurde noch nicht angenommen.");
        if (!FileTransferRules.TryDecodeChunk(base64, out var bytes) || bytes is null)
        {
            Discard();
            throw new InvalidDataException("Der Datei-Chunk ist ungültig.");
        }

        try
        {
            bool isNew;
            try
            {
                isNew = handle.AcceptChunk(index, bytes);
            }
            catch (InvalidOperationException error)
            {
                throw new InvalidDataException("Der Datei-Chunk wurde vom Sicherheitskern abgelehnt.", error);
            }

            // An exact retransmission of the last chunk is acknowledged again by
            // the caller but must not be appended to the quarantine file twice.
            if (!isNew)
                return;
            target.Write(bytes, 0, bytes.Length);
            ReceivedBytes += bytes.Length;
        }
        catch (InvalidDataException)
        {
            Discard();
            throw;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ObjectDisposedException)
        {
            Discard();
            throw new IOException("Die Datei konnte nicht sicher gespeichert werden.", error);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    /// <summary>
    /// Flush, verify the exact byte count and SHA-256 through Rust, then publish
    /// into the Received folder under a safe non-colliding local name.
    /// </summary>
    public string CompleteAndPublish()
    {
        var handle = core;
        var target = stream;
        if (completed || handle is null || target is null || quarantinePath is null)
            throw new InvalidOperationException("Die Datei wurde noch nicht angenommen.");

        try
        {
            target.Flush(flushToDisk: true);
            target.Dispose();
            stream = null;
            try
            {
                handle.Finish();
            }
            catch (InvalidOperationException error)
            {
                throw new InvalidDataException("Die Datei ist unvollständig oder beschädigt.", error);
            }
            handle.Dispose();
            core = null;

            Directory.CreateDirectory(receivedDirectory);
            var destination = FileTransferRules.NonCollidingPath(
                receivedDirectory,
                FileTransferRules.SafeLocalFileName(offer.FileName));
            Publish(quarantinePath, destination);
            quarantinePath = null;
            completed = true;
            SavedPath = destination;
            return destination;
        }
        catch (Exception error)
        {
            Discard();
            if (error is InvalidDataException or IOException or UnauthorizedAccessException)
                throw;
            throw new IOException("Die Datei konnte nicht sicher gespeichert werden.", error);
        }
    }

    public void Discard()
    {
        try { stream?.Dispose(); } catch { }
        stream = null;
        try
        {
            if (quarantinePath is not null && File.Exists(quarantinePath))
                File.Delete(quarantinePath);
        }
        catch
        {
            // Deleting a partial quarantine file is best effort and never opens it.
        }
        quarantinePath = null;
        core?.Dispose();
        core = null;
        completed = true;
    }

    public void Dispose()
    {
        if (!completed)
        {
            Discard();
        }
        else
        {
            core?.Dispose();
            core = null;
        }
        GC.SuppressFinalize(this);
    }

    private static void Publish(string quarantine, string destination)
    {
        try
        {
            File.Move(quarantine, destination);
            return;
        }
        catch (IOException) when (File.Exists(quarantine))
        {
            // Access denial or cross-volume moves are retried via a temporary
            // copy beside the destination so no partial file is ever exposed.
        }

        var temporary = destination + ".part";
        try
        {
            File.Copy(quarantine, temporary, overwrite: false);
            File.Move(temporary, destination);
            File.Delete(quarantine);
        }
        catch
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); } catch { }
            throw;
        }
    }
}

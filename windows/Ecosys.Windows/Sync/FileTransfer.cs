using System.Security.Cryptography;
using Ecosys.Windows.Security;

namespace Ecosys.Windows.Sync;

/// <summary>
/// Owns one Windows private quarantine file for an explicitly accepted offer.
/// The Rust receiver validates and hashes every chunk before this store writes
/// it. Nothing is opened automatically; a verified file is only moved into the
/// user's Received folder.
///
/// Resume: an interrupted partial file stays in quarantine. On a new offer with
/// the same transfer ID the receiver calls <see cref="AcceptResume"/>, which
/// reopens exactly that file, replays the persisted prefix through the Rust
/// receiver (hash only, no rewrite) and appends the missing chunks.
/// </summary>
public sealed class WindowsFileReceiver : IDisposable
{
    private readonly IncomingFileOffer offer;
    private readonly string quarantineDirectory;
    private readonly string receivedDirectory;
    private NativeNoise.FileReceiverHandle? core;
    private FileStream? stream;
    private string? quarantinePath;
    private uint receivedChunks;
    private bool completed;

    public long ReceivedBytes { get; private set; }
    public uint ReceivedChunks => receivedChunks;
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
        this.quarantineDirectory = Path.GetFullPath(quarantineDirectory);
        this.receivedDirectory = receivedDirectory;
        core = NativeNoise.CreateFileReceiver(
            offer.TransferId, offer.FileName, (ulong)offer.Size, offer.Chunks, offer.Sha256);
    }

    /// <summary>Call only after the user explicitly accepted the offer.</summary>
    public void Accept() => AcceptFresh();

    private void AcceptFresh()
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
            receivedChunks = 0;
        }
        catch
        {
            Discard();
            throw;
        }
    }

    /// <summary>
    /// Resume an existing partial file after explicit user consent. The partial
    /// file must live inside the quarantine directory and have exactly the
    /// persisted prefix length; its chunks are replayed through Rust to rebuild
    /// the running SHA-256 without writing them again.
    /// </summary>
    public void AcceptResume(uint resumeChunks, string existingPartialPath)
    {
        var handle = core ?? throw new InvalidOperationException("Das Dateiangebot ist nicht mehr aktiv.");
        if (completed || stream is not null)
            throw new InvalidOperationException("Die Datei wurde bereits angenommen.");
        if (resumeChunks == 0 || resumeChunks > offer.Chunks)
            throw new InvalidDataException("Der Fortsetzungsstand ist ungültig.");
        var full = RequireContainedPartial(existingPartialPath);
        var expectedBytes = Math.Min((long)resumeChunks * FileTransferRules.ChunkBytes, offer.Size);
        if (!File.Exists(full) || new FileInfo(full).Length != expectedBytes)
            throw new InvalidDataException("Die Teil-Datei passt nicht zum gespeicherten Stand.");

        handle.Accept();
        try
        {
            stream = new FileStream(
                full, FileMode.Open, FileAccess.ReadWrite, FileShare.None,
                FileTransferRules.ChunkBytes, FileOptions.None);
            var buffer = new byte[FileTransferRules.ChunkBytes];
            try
            {
                for (var index = 0u; index < resumeChunks; index++)
                {
                    var offset = (long)index * FileTransferRules.ChunkBytes;
                    var length = (int)Math.Min(FileTransferRules.ChunkBytes, offer.Size - offset);
                    stream.Position = offset;
                    var read = 0;
                    while (read < length)
                    {
                        var count = stream.Read(buffer, read, length - read);
                        if (count == 0)
                            throw new InvalidDataException("Die Teil-Datei ist unvollständig.");
                        read += count;
                    }
                    if (!handle.AcceptChunk(index, buffer.AsSpan(0, length)))
                        throw new InvalidDataException("Die Teil-Datei passt nicht zum Dateiangebot.");
                }
                stream.Position = expectedBytes;
                stream.SetLength(expectedBytes);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(buffer);
            }
            quarantinePath = full;
            receivedChunks = resumeChunks;
            ReceivedBytes = expectedBytes;
        }
        catch (Exception error)
        {
            try { stream?.Dispose(); } catch { }
            stream = null;
            core?.Dispose();
            core = null;
            completed = true;
            if (error is InvalidDataException)
                throw;
            throw new InvalidDataException("Die Teil-Datei konnte nicht fortgesetzt werden.", error);
        }
    }

    private string RequireContainedPartial(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || path.Any(char.IsControl))
            throw new InvalidDataException("Der Pfad der Teil-Datei ist ungültig.");
        string full;
        try { full = Path.GetFullPath(path); }
        catch { throw new InvalidDataException("Der Pfad der Teil-Datei ist ungültig."); }
        var root = quarantineDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            + Path.DirectorySeparatorChar;
        if (!full.StartsWith(root, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Die Teil-Datei liegt nicht im sicheren Empfangsordner.");
        return full;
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
            receivedChunks = index + 1;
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

    /// <summary>
    /// Close handles on interruption (disconnect, standby, app close) but keep
    /// the partial file in quarantine so the transfer can be resumed later.
    /// </summary>
    public void Suspend()
    {
        try { stream?.Flush(); } catch { }
        try { stream?.Dispose(); } catch { }
        stream = null;
        try { core?.Dispose(); } catch { }
        core = null;
        completed = true;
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
            Suspend();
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

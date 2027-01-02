using System.Security.Cryptography;
using Ecosys.Windows.Security;

namespace Ecosys.Windows.Sync;

public enum FileReceiveStage
{
    Idle,
    OfferPending,
    Receiving,
    Completed,
    Failed,
    Aborted
}

public enum FileSendStage
{
    Idle,
    WaitingForAccept,
    Sending,
    Sent,
    Rejected,
    Failed,
    Aborted
}

public sealed record IncomingFileState(
    FileReceiveStage Stage,
    IncomingFileOffer? Offer,
    long ReceivedBytes,
    string? SavedPath,
    string StatusText);

public sealed record OutgoingFileState(
    FileSendStage Stage,
    string? TransferId,
    string? FileName,
    long TotalBytes,
    long SentBytes,
    int ChunksSent,
    int TotalChunks,
    string StatusText);

/// <summary>
/// Windows-side orchestration for the protocol v1 file transfer. All public
/// methods must be called on the UI thread; outbound envelopes come from the
/// shared Rust encoders and every inbound frame has already been authenticated,
/// validated and replay-checked by the Noise coordinator.
/// </summary>
public sealed class FileTransferManager : IDisposable
{
    private readonly Func<byte[]?> localPublicKey;
    private readonly Func<Func<byte[], byte[]>, byte[]>? withLocalPrivateKey;
    private readonly Func<ReadOnlyMemory<byte>, CancellationToken, Task> sendPayload;
    private readonly Func<bool> canSendControl;
    private readonly Func<bool> canTransferFiles;
    private readonly string quarantineDirectory;
    private readonly string receivedDirectory;

    private IncomingFileState incoming = new(FileReceiveStage.Idle, null, 0, null, "Bereit für eingehende Dateien.");
    private OutgoingFileState outgoing = new(FileSendStage.Idle, null, null, 0, 0, 0, 0, "Bereit zum Senden.");
    private WindowsFileReceiver? receiver;
    private FileStream? outgoingStream;
    private string? outgoingDigest;
    private bool disposed;

    public event EventHandler? StateChanged;
    public event EventHandler<IncomingFileOffer>? OfferReceived;
    /// <summary>Technical or protocol notice for the activity log; never used for fake progress.</summary>
    public event EventHandler<string>? Notice;

    public IncomingFileState Incoming => incoming;
    public OutgoingFileState Outgoing => outgoing;
    public bool CanStartSend => outgoing.Stage is not (FileSendStage.WaitingForAccept or FileSendStage.Sending);

    public static string DefaultQuarantineDirectory => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ecosys", "Quarantine");

    public static string DefaultReceivedDirectory
    {
        get
        {
            var profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            if (!string.IsNullOrWhiteSpace(profile))
                return Path.Combine(profile, "Downloads", "Ecosys");
            return Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ecosys", "Received Files");
        }
    }

    public FileTransferManager(
        Func<byte[]?> localPublicKey,
        Func<ReadOnlyMemory<byte>, CancellationToken, Task> sendPayload,
        Func<bool> canSendControl,
        Func<bool> canTransferFiles,
        string quarantineDirectory,
        string receivedDirectory,
        Func<Func<byte[], byte[]>, byte[]>? withLocalPrivateKey = null)
    {
        this.localPublicKey = localPublicKey ?? throw new ArgumentNullException(nameof(localPublicKey));
        this.withLocalPrivateKey = withLocalPrivateKey;
        this.sendPayload = sendPayload ?? throw new ArgumentNullException(nameof(sendPayload));
        this.canSendControl = canSendControl ?? throw new ArgumentNullException(nameof(canSendControl));
        this.canTransferFiles = canTransferFiles ?? throw new ArgumentNullException(nameof(canTransferFiles));
        this.quarantineDirectory = quarantineDirectory ?? throw new ArgumentNullException(nameof(quarantineDirectory));
        this.receivedDirectory = receivedDirectory ?? throw new ArgumentNullException(nameof(receivedDirectory));
    }

    // ------------------------------------------------------------- receiving

    /// <summary>
    /// Marks an incoming offer as rejected because its checksum signature is
    /// missing, invalid or bound to a different device key. The file is never
    /// accepted; the status text says it may be damaged or manipulated.
    /// </summary>
    public void RejectUntrustedOffer(string transferId, string fileName, long size, long chunks, string sha256, string reason)
    {
        if (disposed)
            return;
        IncomingFileOffer? offer = null;
        if (FileTransferRules.TryCreateOffer(transferId, fileName, size, chunks, sha256, out var created))
            offer = created;
        SetIncoming(new IncomingFileState(FileReceiveStage.Failed, offer, 0, null, reason));
        Notify(reason);
        if (canSendControl())
            _ = SendControlBestEffortAsync("reject", transferId, "Ablehnung");
    }

    public void HandleIncomingOffer(string transferId, string fileName, long size, long chunks, string sha256)
    {
        if (disposed)
            return;
        if (!FileTransferRules.TryCreateOffer(transferId, fileName, size, chunks, sha256, out var offer) || offer is null)
        {
            Notify("Ungültiges Dateiangebot verworfen.");
            return;
        }

        if (incoming.Stage is FileReceiveStage.OfferPending or FileReceiveStage.Receiving)
        {
            Notify("Zweites Dateiangebot während eines laufenden Empfangs abgelehnt.");
            if (canSendControl())
                _ = SendControlBestEffortAsync("reject", offer.TransferId, "Ablehnung");
            return;
        }

        if (!canTransferFiles())
        {
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Idle,
                null,
                0,
                null,
                canSendControl()
                    ? "Dateiangebot abgelehnt: Der sichere Dateikanal ist nicht verfügbar."
                    : "Dateiangebot verworfen: kein sicherer Kanal."));
            if (canSendControl())
                _ = SendControlBestEffortAsync("reject", offer.TransferId, "Ablehnung");
            return;
        }

        SetIncoming(new IncomingFileState(
            FileReceiveStage.OfferPending,
            offer,
            0,
            null,
            "Eingehendes Dateiangebot – warte auf deine Entscheidung."));
        OfferReceived?.Invoke(this, offer);
    }

    public async Task AcceptIncomingOfferAsync(string transferId)
    {
        if (disposed)
            return;
        var offer = incoming.Offer;
        if (incoming.Stage != FileReceiveStage.OfferPending || offer is null || offer.TransferId != transferId)
        {
            Notify("Das Dateiangebot ist nicht mehr gültig.");
            return;
        }

        if (!canTransferFiles() || TryKey() is null)
        {
            await RejectInternalAsync(
                transferId,
                "Dateiangebot abgelehnt: Der sichere Dateikanal ist nicht verfügbar.").ConfigureAwait(true);
            return;
        }

        WindowsFileReceiver? next = null;
        try
        {
            next = new WindowsFileReceiver(offer, quarantineDirectory, receivedDirectory);
            next.Accept();
            receiver = next;
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Receiving, offer, 0, null, "Datei wird empfangen und geprüft …"));
            await SendControlAsync("accept", transferId).ConfigureAwait(true);
        }
        catch (Exception error)
        {
            next?.Discard();
            if (ReferenceEquals(receiver, next))
                receiver = null;
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Failed,
                offer,
                next?.ReceivedBytes ?? 0,
                null,
                DescribeFileError(error, "Die Datei konnte nicht angenommen werden.")));
            Notify($"Dateiempfang konnte nicht gestartet werden: {error.Message}");
        }
    }

    public async Task RejectIncomingOfferAsync(string transferId)
    {
        if (disposed)
            return;
        if (incoming.Stage != FileReceiveStage.OfferPending || incoming.Offer?.TransferId != transferId)
            return;
        await RejectInternalAsync(transferId, "Dateiangebot abgelehnt.").ConfigureAwait(true);
    }

    private async Task RejectInternalAsync(string transferId, string statusText)
    {
        SetIncoming(new IncomingFileState(FileReceiveStage.Idle, null, 0, null, statusText));
        if (canSendControl())
            await SendControlBestEffortAsync("reject", transferId, "Ablehnung").ConfigureAwait(true);
    }

    public void HandleIncomingChunk(string transferId, uint index, string data)
    {
        if (disposed)
            return;
        if (incoming.Stage == FileReceiveStage.OfferPending && incoming.Offer?.TransferId == transferId)
        {
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Failed,
                incoming.Offer,
                0,
                null,
                "Protokollfehler: Ein Datei-Chunk kam vor deiner Zustimmung. Es wurde nichts gespeichert."));
            Notify("Datei-Chunk vor Zustimmung verworfen.");
            return;
        }

        if (incoming.Stage != FileReceiveStage.Receiving || incoming.Offer?.TransferId != transferId || receiver is null)
        {
            if (incoming.Stage == FileReceiveStage.Receiving && receiver is not null)
            {
                AbortIncoming(
                    FileReceiveStage.Failed,
                    "Unerwarteter Datei-Chunk für einen anderen Transfer. Empfang abgebrochen, Teil-Datei gelöscht.");
            }
            else
            {
                Notify("Unerwarteter Datei-Chunk ohne aktiven Empfang verworfen.");
            }
            return;
        }

        var activeOffer = incoming.Offer!;
        try
        {
            receiver.AppendChunk(index, data);
            // iOS senders pace chunks on this confirmation; legacy Windows/Android
            // senders ignore it and keep streaming without waiting.
            if (canSendControl())
                _ = SendAckBestEffortAsync(activeOffer.TransferId, index);
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Receiving,
                activeOffer,
                receiver.ReceivedBytes,
                null,
                "Datei wird empfangen und geprüft …"));
        }
        catch (Exception error) when (error is InvalidDataException or IOException or InvalidOperationException)
        {
            var received = receiver.ReceivedBytes;
            AbortIncoming(
                FileReceiveStage.Failed,
                DescribeFileError(error, "Der Datei-Chunk wurde abgelehnt. Teil-Datei gelöscht."),
                received);
            Notify($"Dateiempfang abgebrochen: {error.Message}");
        }
    }

    public void HandleIncomingComplete(string transferId, string sha256)
    {
        if (disposed)
            return;
        if (incoming.Stage != FileReceiveStage.Receiving || incoming.Offer?.TransferId != transferId || receiver is null)
        {
            if (incoming.Stage == FileReceiveStage.Receiving && receiver is not null)
            {
                AbortIncoming(
                    FileReceiveStage.Failed,
                    "Unerwartetes Datei-Ende für einen anderen Transfer. Empfang abgebrochen, Teil-Datei gelöscht.");
            }
            else
            {
                Notify("Unerwartetes Datei-Ende ohne aktiven Empfang verworfen.");
            }
            return;
        }

        var activeOffer = incoming.Offer!;
        if (!string.Equals(sha256, activeOffer.Sha256, StringComparison.Ordinal))
        {
            AbortIncoming(
                FileReceiveStage.Failed,
                "SHA-256-Prüfung fehlgeschlagen: Die Datei ist beschädigt oder manipuliert. Sie wurde gelöscht und nicht gespeichert.");
            Notify("SHA-256-Prüfung fehlgeschlagen: Datei beschädigt oder manipuliert und gelöscht.");
            return;
        }

        CompleteIncomingTransfer(activeOffer, acknowledge: false);
    }

    /// <summary>
    /// iOS senders end a verified transfer with `file.finish` and require an authenticated
    /// `file.complete` before they mark the file as sent. Legacy Windows/Android senders
    /// end with `file.complete` directly and expect no confirmation.
    /// </summary>
    public void HandleIncomingFinish(string transferId, string sha256)
    {
        if (disposed)
            return;
        if (incoming.Stage == FileReceiveStage.Completed &&
            incoming.Offer?.TransferId == transferId &&
            incoming.Offer?.Sha256 == sha256)
        {
            // Duplicate finish after a lost confirmation: resend without rewriting the file.
            if (canSendControl())
                _ = SendCompleteBestEffortAsync(transferId, sha256, "Abschlussbestätigung");
            return;
        }
        if (incoming.Stage != FileReceiveStage.Receiving || incoming.Offer?.TransferId != transferId || receiver is null)
        {
            if (incoming.Stage == FileReceiveStage.Receiving && receiver is not null)
            {
                AbortIncoming(
                    FileReceiveStage.Failed,
                    "Unerwartetes Datei-Ende für einen anderen Transfer. Empfang abgebrochen, Teil-Datei gelöscht.");
            }
            else
            {
                Notify("Unerwartetes Datei-Ende ohne aktiven Empfang verworfen.");
            }
            return;
        }

        var activeOffer = incoming.Offer!;
        if (!string.Equals(sha256, activeOffer.Sha256, StringComparison.Ordinal))
        {
            AbortIncoming(
                FileReceiveStage.Failed,
                "SHA-256-Prüfung fehlgeschlagen: Die Datei ist beschädigt oder manipuliert. Sie wurde gelöscht und nicht gespeichert.");
            Notify("SHA-256-Prüfung fehlgeschlagen: Datei beschädigt oder manipuliert und gelöscht.");
            return;
        }

        CompleteIncomingTransfer(activeOffer, acknowledge: true);
    }

    private void CompleteIncomingTransfer(IncomingFileOffer activeOffer, bool acknowledge)
    {
        var activeReceiver = receiver;
        if (activeReceiver is null)
            return;
        var received = activeReceiver.ReceivedBytes;
        try
        {
            var savedPath = activeReceiver.CompleteAndPublish();
            receiver = null;
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Completed,
                activeOffer,
                activeOffer.Size,
                savedPath,
                "Datei empfangen und per SHA-256 geprüft."));
            if (acknowledge && canSendControl())
                _ = SendCompleteBestEffortAsync(activeOffer.TransferId, activeOffer.Sha256, "Abschlussbestätigung");
        }
        catch (Exception error) when (error is InvalidDataException or IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            receiver = null;
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Failed,
                activeOffer,
                received,
                null,
                DescribeFileError(error, "Die Datei konnte nicht sicher gespeichert werden.")));
            Notify($"Dateiempfang fehlgeschlagen: {error.Message}");
        }
    }

    public void HandleIncomingCancel(string transferId)
    {
        if (disposed)
            return;
        if (incoming.Offer?.TransferId == transferId &&
            (incoming.Stage is FileReceiveStage.OfferPending or FileReceiveStage.Receiving))
        {
            AbortIncoming(
                FileReceiveStage.Aborted,
                "Vom anderen Gerät abgebrochen – Empfang abgebrochen, Teil-Datei gelöscht.");
            return;
        }
        if (outgoing.TransferId == transferId &&
            (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending))
        {
            AbortOutgoing(FileSendStage.Aborted, "Vom anderen Gerät abgebrochen – Senden abgebrochen.");
            return;
        }
        Notify("Datei-Abbruch ohne aktiven Transfer verworfen.");
    }

    public void HandleIncomingError(string transferId, string? message)
    {
        if (disposed)
            return;
        var reason = string.IsNullOrWhiteSpace(message) ? "Das andere Gerät hat einen Fehler gemeldet." : message!;
        if (incoming.Offer?.TransferId == transferId &&
            (incoming.Stage is FileReceiveStage.OfferPending or FileReceiveStage.Receiving))
        {
            AbortIncoming(FileReceiveStage.Failed, $"Vom anderen Gerät abgebrochen: {reason}");
            return;
        }
        if (outgoing.TransferId == transferId &&
            (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending))
        {
            AbortOutgoing(FileSendStage.Failed, $"Der Empfänger hat abgelehnt: {reason}");
            return;
        }
        Notify($"Datei-Fehlermeldung ohne aktiven Transfer: {reason}");
    }

    private void AbortIncoming(FileReceiveStage stage, string statusText, long? receivedOverride = null)
    {
        var offer = incoming.Offer;
        var received = receivedOverride ?? receiver?.ReceivedBytes ?? incoming.ReceivedBytes;
        receiver?.Discard();
        receiver = null;
        SetIncoming(new IncomingFileState(stage, offer, received, null, statusText));
    }

    // -------------------------------------------------------------- sending

    public async Task StartSendAsync(string path)
    {
        if (disposed || !CanStartSend)
            return;

        if (!canTransferFiles() || TryKey() is null)
        {
            SetOutgoing(new OutgoingFileState(
                FileSendStage.Failed,
                null,
                null,
                0,
                0,
                0,
                0,
                canSendControl()
                    ? "Dateiübertragung ist derzeit nicht verfügbar."
                    : "Verbinde zuerst ein Gerät, um eine Datei zu senden."));
            return;
        }

        FileStream? stream = null;
        byte[]? startEnvelope = null;
        try
        {
            var fileName = Path.GetFileName(path);
            if (!FileTransferRules.IsValidFileName(fileName))
                throw new InvalidDataException("Der Dateiname ist für die Übertragung nicht erlaubt.");
            stream = new FileStream(
                path, FileMode.Open, FileAccess.Read, FileShare.Read,
                FileTransferRules.ChunkBytes, FileOptions.SequentialScan);
            var size = stream.Length;
            if (size < 0 || size > FileTransferRules.MaxFileBytes)
                throw new InvalidDataException("Die Datei ist größer als 100 MB und kann nicht übertragen werden.");
            // Hashing up to 100 MB resumed on the UI thread many times and blocked
            // the window (measured up to ~65 ms per large file). Hash on the pool.
            var source = stream;
            var digest = await Task.Run(async () =>
            {
                var hash = await SHA256.HashDataAsync(source).ConfigureAwait(false);
                return Convert.ToHexString(hash).ToLowerInvariant();
            }).ConfigureAwait(true);
            if (disposed)
            {
                source.Dispose();
                return;
            }
            source.Position = 0;

            var chunks = FileTransferRules.ChunkCount(size);
            var transferId = "t-" + Guid.NewGuid().ToString("N");
            if (withLocalPrivateKey is null)
                throw new InvalidOperationException("Die geschützte Geräteidentität ist nicht verfügbar.");
            var publicKey = RequireKey();
            startEnvelope = withLocalPrivateKey(privateKey => NativeNoise.EncodeFileOffer(
                publicKey, privateKey, NewMessageId(), Now(), transferId, fileName,
                (ulong)size, (uint)chunks, digest));

            outgoingStream = stream;
            outgoingDigest = digest;
            stream = null;
            SetOutgoing(new OutgoingFileState(
                FileSendStage.WaitingForAccept,
                transferId,
                fileName,
                size,
                0,
                0,
                chunks,
                "Warte auf die Annahme durch das andere Gerät …"));
            await SendEnvelopeAsync(startEnvelope).ConfigureAwait(true);
            startEnvelope = null;
        }
        catch (Exception error)
        {
            stream?.Dispose();
            if (startEnvelope is not null)
                CryptographicOperations.ZeroMemory(startEnvelope);
            if (outgoing.Stage == FileSendStage.WaitingForAccept && outgoingStream is not null)
                AbortOutgoing(FileSendStage.Failed, DescribeFileError(error, "Die Datei konnte nicht gesendet werden."));
            else
                SetOutgoing(new OutgoingFileState(
                    FileSendStage.Failed, null, null, 0, 0, 0, 0,
                    DescribeFileError(error, "Die Datei konnte nicht gesendet werden.")));
            Notify($"Datei konnte nicht gesendet werden: {error.Message}");
        }
    }

    public void HandleIncomingAccept(string transferId)
    {
        if (disposed)
            return;
        if (outgoing.Stage == FileSendStage.WaitingForAccept &&
            outgoing.TransferId == transferId &&
            outgoingStream is not null)
        {
            SetOutgoing(outgoing with { Stage = FileSendStage.Sending, StatusText = "Datei wird gesendet …" });
            _ = SendChunksAsync(transferId);
            return;
        }

        if (outgoing.Stage == FileSendStage.Sending)
        {
            AbortOutgoing(FileSendStage.Failed, "Doppelte oder unerwartete Datei-Annahme. Senden abgebrochen.");
            Notify("Doppelte Datei-Annahme verworfen.");
            return;
        }

        Notify("Unerwartete Datei-Annahme ohne passendes Angebot verworfen.");
    }

    public void HandleIncomingReject(string transferId)
    {
        if (disposed)
            return;
        if ((outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending) &&
            outgoing.TransferId == transferId)
        {
            AbortOutgoing(FileSendStage.Rejected, "Der Empfänger hat die Datei abgelehnt.");
            return;
        }
        if (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending)
        {
            AbortOutgoing(FileSendStage.Failed, "Unerwartete Datei-Ablehnung. Senden abgebrochen.");
            Notify("Datei-Ablehnung mit unbekannter Transfer-ID verworfen.");
            return;
        }
        Notify("Unerwartete Datei-Ablehnung ohne aktives Angebot verworfen.");
    }

    private async Task SendChunksAsync(string transferId)
    {
        var stream = outgoingStream;
        var digest = outgoingDigest;
        var state = outgoing;
        if (disposed || stream is null || digest is null)
            return;

        var buffer = new byte[FileTransferRules.ChunkBytes];
        try
        {
            var key = RequireKey();
            for (var index = 0; index < state.TotalChunks; index++)
            {
                if (disposed || outgoing.Stage != FileSendStage.Sending || outgoing.TransferId != transferId)
                    return;

                var offset = (long)index * FileTransferRules.ChunkBytes;
                var expected = (int)Math.Min(FileTransferRules.ChunkBytes, state.TotalBytes - offset);
                stream.Position = offset;
                var read = 0;
                while (read < expected)
                {
                    var count = await stream.ReadAsync(buffer.AsMemory(read, expected - read)).ConfigureAwait(true);
                    if (count == 0)
                        throw new IOException("Die Datei hat sich während des Sendens verändert.");
                    read += count;
                }

                var envelope = NativeNoise.EncodeFileChunk(
                    key, NewMessageId(), Now(), transferId, (uint)index, buffer.AsSpan(0, expected));
                await SendEnvelopeAsync(envelope).ConfigureAwait(true);

                if (disposed || outgoing.Stage != FileSendStage.Sending || outgoing.TransferId != transferId)
                    return;

                SetOutgoing(outgoing with
                {
                    SentBytes = offset + expected,
                    ChunksSent = index + 1,
                    StatusText = "Datei wird gesendet …"
                });
            }

            if (disposed || outgoing.Stage != FileSendStage.Sending || outgoing.TransferId != transferId)
                return;

            var complete = NativeNoise.EncodeFileComplete(key, NewMessageId(), Now(), transferId, digest);
            await SendEnvelopeAsync(complete).ConfigureAwait(true);
            if (!disposed && outgoing.Stage == FileSendStage.Sending && outgoing.TransferId == transferId)
            {
                DisposeOutgoingSource();
                SetOutgoing(outgoing with
                {
                    Stage = FileSendStage.Sent,
                    StatusText = "Datei vollständig gesendet. Der Empfänger prüft die Datei; Protokoll v1 kennt keine Empfangsbestätigung."
                });
            }
        }
        catch (Exception error)
        {
            if (!disposed && outgoing.Stage == FileSendStage.Sending && outgoing.TransferId == transferId)
            {
                AbortOutgoing(FileSendStage.Failed, DescribeFileError(error, "Das Senden der Datei ist fehlgeschlagen."));
                Notify($"Dateiversand fehlgeschlagen: {error.Message}");
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(buffer);
        }
    }

    // ------------------------------------------------------------- lifecycle

    /// <summary>Discard partial files and stop active transfers when the secure session ends.</summary>
    public void OnSessionEnded()
    {
        if (disposed)
            return;
        if (receiver is not null)
        {
            AbortIncoming(FileReceiveStage.Aborted, "Verbindung getrennt – Empfang abgebrochen, Teil-Datei gelöscht.");
        }
        else if (incoming.Stage == FileReceiveStage.OfferPending)
        {
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Aborted, incoming.Offer, 0, null, "Verbindung getrennt – Dateiangebot verworfen."));
        }

        if (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending)
            AbortOutgoing(FileSendStage.Aborted, "Verbindung getrennt – Senden abgebrochen.");
    }

    private void AbortOutgoing(FileSendStage stage, string statusText)
    {
        DisposeOutgoingSource();
        SetOutgoing(outgoing with { Stage = stage, StatusText = statusText });
    }

    private void DisposeOutgoingSource()
    {
        try { outgoingStream?.Dispose(); } catch { }
        outgoingStream = null;
        outgoingDigest = null;
    }

    private async Task SendControlAsync(string kind, string transferId)
    {
        var key = RequireKey();
        var envelope = kind switch
        {
            "accept" => NativeNoise.EncodeFileAccept(key, NewMessageId(), Now(), transferId),
            "reject" => NativeNoise.EncodeFileReject(key, NewMessageId(), Now(), transferId),
            _ => throw new ArgumentOutOfRangeException(nameof(kind))
        };
        await SendEnvelopeAsync(envelope).ConfigureAwait(true);
    }

    private async Task SendControlBestEffortAsync(string kind, string transferId, string description)
    {
        try
        {
            await SendControlAsync(kind, transferId).ConfigureAwait(true);
        }
        catch (Exception error)
        {
            Notify($"{description} konnte nicht gesendet werden: {error.Message}");
        }
    }

    private async Task SendAckBestEffortAsync(string transferId, uint index)
    {
        try
        {
            var envelope = NativeNoise.EncodeFileAck(RequireKey(), NewMessageId(), Now(), transferId, index);
            await SendEnvelopeAsync(envelope).ConfigureAwait(true);
        }
        catch (Exception error)
        {
            Notify($"Chunk-Bestätigung konnte nicht gesendet werden: {error.Message}");
        }
    }

    private async Task SendCompleteBestEffortAsync(string transferId, string sha256, string description)
    {
        try
        {
            var envelope = NativeNoise.EncodeFileComplete(RequireKey(), NewMessageId(), Now(), transferId, sha256);
            await SendEnvelopeAsync(envelope).ConfigureAwait(true);
        }
        catch (Exception error)
        {
            Notify($"{description} konnte nicht gesendet werden: {error.Message}");
        }
    }

    private async Task SendEnvelopeAsync(byte[] envelope)
    {
        try
        {
            await sendPayload(envelope, CancellationToken.None).ConfigureAwait(true);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(envelope);
        }
    }

    private byte[] RequireKey() =>
        TryKey() ?? throw new InvalidOperationException("Die geschützte Geräteidentität ist nicht verfügbar.");

    private byte[]? TryKey()
    {
        var key = localPublicKey();
        return key is { Length: 32 } ? key : null;
    }

    private static string NewMessageId() => Guid.NewGuid().ToString("N");

    private static long Now() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    private static string DescribeFileError(Exception error, string fallback) =>
        error is InvalidDataException && !string.IsNullOrWhiteSpace(error.Message) ? error.Message : fallback;

    private void SetIncoming(IncomingFileState next)
    {
        if (disposed)
            return;
        incoming = next;
        StateChanged?.Invoke(this, EventArgs.Empty);
    }

    private void SetOutgoing(OutgoingFileState next)
    {
        if (disposed)
            return;
        outgoing = next;
        StateChanged?.Invoke(this, EventArgs.Empty);
    }

    private void Notify(string message)
    {
        if (disposed)
            return;
        Notice?.Invoke(this, message);
    }

    public void Dispose()
    {
        if (disposed)
            return;
        disposed = true;
        receiver?.Discard();
        receiver = null;
        DisposeOutgoingSource();
    }
}

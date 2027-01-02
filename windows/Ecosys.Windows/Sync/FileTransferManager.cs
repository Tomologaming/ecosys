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
    string StatusText,
    uint ResumeChunks = 0);

public sealed record OutgoingFileState(
    FileSendStage Stage,
    string? TransferId,
    string? FileName,
    long TotalBytes,
    long SentBytes,
    int ChunksSent,
    int TotalChunks,
    string StatusText);

/// <summary>One interrupted transfer shown in the Files page list.</summary>
public sealed record InterruptedTransferInfo(
    string TransferId,
    string FileName,
    long Size,
    long BytesReceived,
    bool IsIncoming,
    string? SenderId,
    bool CanResume,
    long UpdatedAtMs,
    string StatusText);

/// <summary>
/// Windows-side orchestration for the protocol v1 file transfer. All public
/// methods must be called on the UI thread; outbound envelopes come from the
/// shared Rust encoders and every inbound frame has already been authenticated,
/// validated and replay-checked by the Noise coordinator.
///
/// Resume: incoming partial files and outgoing jobs are persisted in
/// <see cref="TransferResumeStore"/>. A resumed incoming offer is accepted with
/// <c>file.accept { offset }</c>; a sender receiving an offset continues at that
/// chunk. The final size and SHA-256 check always covers the whole file.
/// </summary>
public sealed class FileTransferManager : IDisposable
{
    private readonly Func<byte[]?> localPublicKey;
    private readonly Func<ReadOnlyMemory<byte>, CancellationToken, Task> sendPayload;
    private readonly Func<bool> canSendControl;
    private readonly Func<bool> canTransferFiles;
    private readonly Func<string?> remoteSenderId;
    private readonly string quarantineDirectory;
    private readonly string receivedDirectory;
    private readonly TransferResumeStore resumeStore;

    private IncomingFileState incoming = new(FileReceiveStage.Idle, null, 0, null, "Bereit für eingehende Dateien.");
    private OutgoingFileState outgoing = new(FileSendStage.Idle, null, null, 0, 0, 0, 0, "Bereit zum Senden.");
    private WindowsFileReceiver? receiver;
    private FileStream? outgoingStream;
    private string? outgoingDigest;
    private string? outgoingPath;
    private IncomingResumeRecord? activeIncomingRecord;
    private OutgoingResumeRecord? outgoingRecord;
    private string? pendingResumePath;
    private IncomingResumeRecord? pendingResumeRecord;
    private string? armedResumeTransferId;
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
        Func<string?>? remoteSenderId = null)
    {
        this.localPublicKey = localPublicKey ?? throw new ArgumentNullException(nameof(localPublicKey));
        this.sendPayload = sendPayload ?? throw new ArgumentNullException(nameof(sendPayload));
        this.canSendControl = canSendControl ?? throw new ArgumentNullException(nameof(canSendControl));
        this.canTransferFiles = canTransferFiles ?? throw new ArgumentNullException(nameof(canTransferFiles));
        this.quarantineDirectory = quarantineDirectory ?? throw new ArgumentNullException(nameof(quarantineDirectory));
        this.receivedDirectory = receivedDirectory ?? throw new ArgumentNullException(nameof(receivedDirectory));
        this.remoteSenderId = remoteSenderId ?? (() => null);
        var fullQuarantine = Path.GetFullPath(this.quarantineDirectory);
        var parent = Path.GetDirectoryName(fullQuarantine) ?? fullQuarantine;
        resumeStore = new TransferResumeStore(fullQuarantine, Path.Combine(parent, "Resume"));
        try { resumeStore.Prune(Now()); } catch { }
    }

    // ------------------------------------------------------------- receiving

    public void HandleIncomingOffer(
        string transferId, string fileName, long size, long chunks, string sha256, string? senderId = null)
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

        var bindSenderId = senderId ?? TryCurrentSenderId();
        uint resumeChunks = 0;
        string? resumePath = null;
        IncomingResumeRecord? resumeRecord = null;
        var stored = resumeStore.FindIncoming(transferId);
        if (stored is not null)
        {
            if (stored.MatchesOffer(offer, bindSenderId) && resumeStore.PartialFileMatches(stored) && stored.ReceivedChunks > 0)
            {
                resumeChunks = stored.ReceivedChunks;
                resumePath = stored.PartialPath;
                resumeRecord = stored;
            }
            else
            {
                // Foreign device, changed size/hash or missing partial: never
                // reuse the old intermediate state. Discard it and ask again.
                resumeStore.DeleteIncoming(transferId, deletePartial: true);
                Notify("Zwischenstand verworfen: Gerät oder Datei passt nicht mehr. Bitte erneut entscheiden.");
            }
        }

        if (resumeChunks > 0 && resumeRecord is not null)
        {
            var autoResume = armedResumeTransferId == transferId &&
                             string.Equals(TryCurrentSenderId(), bindSenderId, StringComparison.Ordinal);
            pendingResumePath = resumePath;
            pendingResumeRecord = resumeRecord;
            if (autoResume)
            {
                armedResumeTransferId = null;
                SetIncoming(new IncomingFileState(
                    FileReceiveStage.OfferPending,
                    offer,
                    resumeRecord.BytesReceived,
                    null,
                    "Datei wird fortgesetzt …",
                    resumeChunks));
                _ = AcceptIncomingInternalAsync(offer, resumeChunks, resumePath, resumeRecord);
                return;
            }

            var percent = offer.Size <= 0 ? 0 : (int)Math.Clamp(resumeRecord.BytesReceived * 100 / offer.Size, 0, 100);
            SetIncoming(new IncomingFileState(
                FileReceiveStage.OfferPending,
                offer,
                resumeRecord.BytesReceived,
                null,
                $"Abgebrochene Übertragung gefunden – Fortsetzen bei {percent} % (offset {resumeChunks} Chunks).",
                resumeChunks));
            OfferReceived?.Invoke(this, offer);
            return;
        }

        pendingResumePath = null;
        pendingResumeRecord = null;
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
        await AcceptIncomingInternalAsync(offer, incoming.ResumeChunks, pendingResumePath, pendingResumeRecord)
            .ConfigureAwait(true);
    }

    private async Task AcceptIncomingInternalAsync(
        IncomingFileOffer offer,
        uint resumeChunks,
        string? resumePath,
        IncomingResumeRecord? resumeRecord)
    {
        if (!canTransferFiles() || TryKey() is null)
        {
            await RejectInternalAsync(
                offer.TransferId,
                "Dateiangebot abgelehnt: Der sichere Dateikanal ist nicht verfügbar.").ConfigureAwait(true);
            return;
        }

        WindowsFileReceiver? next = null;
        try
        {
            next = new WindowsFileReceiver(offer, quarantineDirectory, receivedDirectory);
            IncomingResumeRecord? record;
            if (resumeChunks > 0 && resumePath is not null && resumeRecord is not null)
            {
                next.AcceptResume(resumeChunks, resumePath);
                record = resumeRecord;
                record.UpdatedAtMs = Now();
                resumeStore.SaveIncoming(record);
            }
            else
            {
                next.Accept();
                var senderId = TryCurrentSenderId();
                record = null;
                if (senderId is not null && next.QuarantinePath is not null)
                {
                    record = new IncomingResumeRecord
                    {
                        TransferId = offer.TransferId,
                        FileName = offer.FileName,
                        Size = offer.Size,
                        Chunks = offer.Chunks,
                        Sha256 = offer.Sha256,
                        ReceivedChunks = 0,
                        SenderId = senderId,
                        PartialPath = next.QuarantinePath,
                        UpdatedAtMs = Now()
                    };
                    resumeStore.SaveIncoming(record);
                }
            }
            receiver = next;
            activeIncomingRecord = record;
            pendingResumePath = null;
            pendingResumeRecord = null;
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Receiving,
                offer,
                next.ReceivedBytes,
                null,
                resumeChunks > 0
                    ? $"Datei wird fortgesetzt (ab Chunk {resumeChunks}) und geprüft …"
                    : "Datei wird empfangen und geprüft …",
                resumeChunks));
            if (resumeChunks > 0)
                await SendAcceptAsync(offer.TransferId, resumeChunks).ConfigureAwait(true);
            else
                await SendControlAsync("accept", offer.TransferId).ConfigureAwait(true);
        }
        catch (Exception error)
        {
            next?.Discard();
            if (ReferenceEquals(receiver, next))
                receiver = null;
            activeIncomingRecord = null;
            pendingResumePath = null;
            pendingResumeRecord = null;
            // The old partial no longer matches or cannot be resumed: discard it.
            resumeStore.DeleteIncoming(offer.TransferId, deletePartial: true);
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
        pendingResumePath = null;
        pendingResumeRecord = null;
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
            PersistIncomingProgress();
            // iOS senders pace chunks on this confirmation; legacy Windows/Android
            // senders ignore it and keep streaming without waiting.
            if (canSendControl())
                _ = SendAckBestEffortAsync(activeOffer.TransferId, index);
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Receiving,
                activeOffer,
                receiver.ReceivedBytes,
                null,
                "Datei wird empfangen und geprüft …",
                incoming.ResumeChunks));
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

    private void PersistIncomingProgress()
    {
        if (activeIncomingRecord is null || receiver is null)
            return;
        try
        {
            activeIncomingRecord.ReceivedChunks = receiver.ReceivedChunks;
            activeIncomingRecord.UpdatedAtMs = Now();
            resumeStore.SaveIncoming(activeIncomingRecord);
        }
        catch (Exception error)
        {
            Notify($"Zwischenstand konnte nicht gespeichert werden: {error.Message}");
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
                "SHA-256-Prüfung fehlgeschlagen. Die unvollständige Datei wurde gelöscht und nicht gespeichert.");
            Notify("Dateiende mit abweichendem SHA-256 verworfen.");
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
                "SHA-256-Prüfung fehlgeschlagen. Die unvollständige Datei wurde gelöscht und nicht gespeichert.");
            Notify("Dateiende mit abweichendem SHA-256 verworfen.");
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
            activeIncomingRecord = null;
            resumeStore.DeleteIncoming(activeOffer.TransferId, deletePartial: true);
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
            activeIncomingRecord = null;
            resumeStore.DeleteIncoming(activeOffer.TransferId, deletePartial: true);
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
            resumeStore.DeleteIncoming(transferId, deletePartial: true);
            return;
        }
        if (outgoing.TransferId == transferId &&
            (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending))
        {
            DeleteOutgoingRecord();
            AbortOutgoing(FileSendStage.Aborted, "Vom anderen Gerät abgebrochen – Senden abgebrochen.", keepRecord: false);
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
            if (incoming.Stage == FileReceiveStage.Receiving)
                SuspendIncoming(FileReceiveStage.Failed, $"Vom anderen Gerät abgebrochen: {reason} – Teil-Datei bleibt zum Fortsetzen erhalten.");
            else
                AbortIncoming(FileReceiveStage.Failed, $"Vom anderen Gerät abgebrochen: {reason}");
            return;
        }
        if (outgoing.TransferId == transferId &&
            (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending))
        {
            AbortOutgoing(FileSendStage.Failed, $"Der Empfänger hat abgelehnt: {reason}", keepRecord: true);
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
        if (offer is not null)
            resumeStore.DeleteIncoming(offer.TransferId, deletePartial: true);
        activeIncomingRecord = null;
        pendingResumePath = null;
        pendingResumeRecord = null;
        SetIncoming(new IncomingFileState(stage, offer, received, null, statusText));
    }

    /// <summary>Close the receiver but keep its partial file and saved progress.</summary>
    private void SuspendIncoming(FileReceiveStage stage, string statusText)
    {
        var offer = incoming.Offer;
        var received = receiver?.ReceivedBytes ?? incoming.ReceivedBytes;
        PersistIncomingProgress();
        var active = receiver;
        receiver = null;
        active?.Suspend();
        activeIncomingRecord = null;
        pendingResumePath = null;
        pendingResumeRecord = null;
        SetIncoming(new IncomingFileState(stage, offer, received, null, statusText));
    }

    // -------------------------------------------------------------- sending

    /// <summary>
    /// Finds an interrupted outgoing job for the same unchanged file and bound
    /// peer. Hashes the file on the thread pool.
    /// </summary>
    public async Task<OutgoingResumeRecord?> FindResumableSendAsync(string path)
    {
        if (disposed)
            return null;
        var senderId = TryCurrentSenderId();
        if (senderId is null || string.IsNullOrWhiteSpace(path) || !File.Exists(path))
            return null;
        try
        {
            var info = new FileInfo(path);
            if (info.Length < 0 || info.Length > FileTransferRules.MaxFileBytes)
                return null;
            var digest = await Task.Run(() =>
            {
                using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, FileTransferRules.ChunkBytes, FileOptions.SequentialScan);
                return Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
            }).ConfigureAwait(true);
            if (disposed)
                return null;
            return resumeStore.FindOutgoingForFile(path, info.Length, digest, senderId);
        }
        catch
        {
            return null;
        }
    }

    public Task StartSendAsync(string path) => StartSendAsync(path, null);

    /// <summary>
    /// Offer a file. When <paramref name="resumeTransferId"/> names a persisted
    /// outgoing job the same transfer ID is reused so the receiver can answer
    /// with its persisted chunk offset. A fresh start discards stale jobs for
    /// the same file and peer.
    /// </summary>
    public async Task StartSendAsync(string path, string? resumeTransferId)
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
            var senderId = TryCurrentSenderId();
            OutgoingResumeRecord? existing = null;
            if (!string.IsNullOrEmpty(resumeTransferId))
            {
                existing = resumeStore.FindOutgoing(resumeTransferId);
                if (existing is null ||
                    !string.Equals(existing.SenderId, senderId, StringComparison.Ordinal) ||
                    existing.Size != size || existing.Chunks != (uint)chunks ||
                    !string.Equals(existing.Sha256, digest, StringComparison.Ordinal) ||
                    !string.Equals(existing.FileName, fileName, StringComparison.Ordinal))
                {
                    if (existing is not null)
                        resumeStore.DeleteOutgoing(existing.TransferId);
                    throw new InvalidDataException("Der Zwischenstand passt nicht mehr zur Datei oder zum Gerät. Die Datei hat sich geändert.");
                }
            }
            else if (senderId is not null)
            {
                // A fresh start replaces stale interrupted jobs for this file/peer.
                foreach (var stale in resumeStore.ListOutgoing())
                {
                    if (string.Equals(stale.SenderId, senderId, StringComparison.Ordinal) &&
                        stale.Size == size &&
                        string.Equals(stale.Sha256, digest, StringComparison.Ordinal) &&
                        string.Equals(Path.GetFullPath(stale.FilePath), Path.GetFullPath(path), StringComparison.OrdinalIgnoreCase))
                    {
                        resumeStore.DeleteOutgoing(stale.TransferId);
                    }
                }
            }

            var transferId = existing?.TransferId ?? "t-" + Guid.NewGuid().ToString("N");
            startEnvelope = NativeNoise.EncodeFileOffer(
                RequireKey(), NewMessageId(), Now(), transferId, fileName,
                (ulong)size, (uint)chunks, digest);

            outgoingStream = stream;
            outgoingDigest = digest;
            outgoingPath = Path.GetFullPath(path);
            stream = null;
            if (senderId is not null)
            {
                outgoingRecord = new OutgoingResumeRecord
                {
                    TransferId = transferId,
                    FilePath = outgoingPath,
                    FileName = fileName,
                    Size = size,
                    Chunks = (uint)chunks,
                    Sha256 = digest,
                    SenderId = senderId,
                    ConfirmedChunks = existing?.ConfirmedChunks ?? 0,
                    UpdatedAtMs = Now()
                };
                resumeStore.SaveOutgoing(outgoingRecord);
            }
            else
            {
                outgoingRecord = null;
            }
            SetOutgoing(new OutgoingFileState(
                FileSendStage.WaitingForAccept,
                transferId,
                fileName,
                size,
                0,
                0,
                chunks,
                existing is not null
                    ? "Warte auf die Annahme – Fortsetzen wird angeboten …"
                    : "Warte auf die Annahme durch das andere Gerät …"));
            await SendEnvelopeAsync(startEnvelope).ConfigureAwait(true);
            startEnvelope = null;
        }
        catch (Exception error)
        {
            stream?.Dispose();
            if (startEnvelope is not null)
                CryptographicOperations.ZeroMemory(startEnvelope);
            if (outgoing.Stage == FileSendStage.WaitingForAccept && outgoingStream is not null)
                AbortOutgoing(FileSendStage.Failed, DescribeFileError(error, "Die Datei konnte nicht gesendet werden."), keepRecord: true);
            else
            {
                DeleteOutgoingRecord();
                SetOutgoing(new OutgoingFileState(
                    FileSendStage.Failed, null, null, 0, 0, 0, 0,
                    DescribeFileError(error, "Die Datei konnte nicht gesendet werden.")));
            }
            Notify($"Datei konnte nicht gesendet werden: {error.Message}");
        }
    }

    public void HandleIncomingAccept(string transferId) => HandleIncomingAccept(transferId, 0);

    /// <summary>
    /// Accept received. <paramref name="offsetChunks"/> is the receiver's
    /// persisted chunk offset (0 for a fresh transfer).
    /// </summary>
    public void HandleIncomingAccept(string transferId, uint offsetChunks)
    {
        if (disposed)
            return;
        if (outgoing.Stage == FileSendStage.WaitingForAccept &&
            outgoing.TransferId == transferId &&
            outgoingStream is not null)
        {
            if (offsetChunks > (uint)outgoing.TotalChunks)
            {
                AbortOutgoing(FileSendStage.Failed, "Ungültiger Fortsetzungsstand vom Empfänger. Senden abgebrochen.", keepRecord: true);
                Notify("Datei-Annahme mit ungültigem Offset verworfen.");
                return;
            }
            if (offsetChunks > 0)
            {
                var record = outgoingRecord;
                if (record is null ||
                    !string.Equals(record.TransferId, transferId, StringComparison.Ordinal) ||
                    record.Chunks != (uint)outgoing.TotalChunks ||
                    record.Size != outgoing.TotalBytes ||
                    !string.Equals(record.SenderId, TryCurrentSenderId(), StringComparison.Ordinal))
                {
                    AbortOutgoing(FileSendStage.Failed, "Fortsetzung passt nicht zum gespeicherten Sendezustand. Senden abgebrochen.", keepRecord: true);
                    Notify("Datei-Annahme mit Offset ohne passenden Zwischenstand verworfen.");
                    return;
                }
            }
            var startBytes = Math.Min((long)offsetChunks * FileTransferRules.ChunkBytes, outgoing.TotalBytes);
            SetOutgoing(outgoing with
            {
                Stage = FileSendStage.Sending,
                SentBytes = startBytes,
                ChunksSent = (int)offsetChunks,
                StatusText = offsetChunks > 0
                    ? $"Datei wird ab Chunk {offsetChunks} fortgesetzt gesendet …"
                    : "Datei wird gesendet …"
            });
            _ = SendChunksAsync(transferId, offsetChunks);
            return;
        }

        if (outgoing.Stage == FileSendStage.Sending)
        {
            AbortOutgoing(FileSendStage.Failed, "Doppelte oder unerwartete Datei-Annahme. Senden abgebrochen.", keepRecord: true);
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
            DeleteOutgoingRecord();
            AbortOutgoing(FileSendStage.Rejected, "Der Empfänger hat die Datei abgelehnt.", keepRecord: false);
            return;
        }
        if (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending)
        {
            AbortOutgoing(FileSendStage.Failed, "Unerwartete Datei-Ablehnung. Senden abgebrochen.", keepRecord: true);
            Notify("Datei-Ablehnung mit unbekannter Transfer-ID verworfen.");
            return;
        }
        Notify("Unerwartete Datei-Ablehnung ohne aktives Angebot verworfen.");
    }

    private async Task SendChunksAsync(string transferId, uint startChunk)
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
            for (var index = (int)startChunk; index < state.TotalChunks; index++)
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
                    StatusText = index + 1 == state.TotalChunks
                        ? "Datei wird gesendet …"
                        : $"Datei wird gesendet … ({index + 1}/{state.TotalChunks})"
                });
                PersistOutgoingProgress(index + 1);
            }

            if (disposed || outgoing.Stage != FileSendStage.Sending || outgoing.TransferId != transferId)
                return;

            var complete = NativeNoise.EncodeFileComplete(key, NewMessageId(), Now(), transferId, digest);
            await SendEnvelopeAsync(complete).ConfigureAwait(true);
            if (!disposed && outgoing.Stage == FileSendStage.Sending && outgoing.TransferId == transferId)
            {
                DisposeOutgoingSource();
                DeleteOutgoingRecord();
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
                AbortOutgoing(FileSendStage.Failed, DescribeFileError(error, "Das Senden der Datei ist fehlgeschlagen."), keepRecord: true);
                Notify($"Dateiversand fehlgeschlagen: {error.Message}");
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(buffer);
        }
    }

    private void PersistOutgoingProgress(int confirmedChunks)
    {
        if (outgoingRecord is null)
            return;
        try
        {
            outgoingRecord.ConfirmedChunks = (uint)confirmedChunks;
            outgoingRecord.UpdatedAtMs = Now();
            resumeStore.SaveOutgoing(outgoingRecord);
        }
        catch (Exception error)
        {
            Notify($"Sendezustand konnte nicht gespeichert werden: {error.Message}");
        }
    }

    private void DeleteOutgoingRecord()
    {
        var record = outgoingRecord;
        outgoingRecord = null;
        if (record is not null)
            resumeStore.DeleteOutgoing(record.TransferId);
    }

    // ------------------------------------------------------ interrupted list

    public IReadOnlyList<InterruptedTransferInfo> GetInterruptedTransfers()
    {
        var list = new List<InterruptedTransferInfo>();
        if (disposed)
            return list;
        var currentSender = TryCurrentSenderId();
        var activeIncomingId = incoming.Stage is FileReceiveStage.Receiving or FileReceiveStage.OfferPending
            ? incoming.Offer?.TransferId
            : null;
        var activeOutgoingId = outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending
            ? outgoing.TransferId
            : null;

        foreach (var record in resumeStore.ListIncoming())
        {
            if (record.TransferId == activeIncomingId || !resumeStore.PartialFileMatches(record))
                continue;
            var peerMatches = currentSender is not null &&
                              string.Equals(record.SenderId, currentSender, StringComparison.Ordinal);
            var percent = record.Size <= 0 ? 0 : (int)Math.Clamp(record.BytesReceived * 100 / record.Size, 0, 100);
            list.Add(new InterruptedTransferInfo(
                record.TransferId,
                record.FileName,
                record.Size,
                record.BytesReceived,
                true,
                record.SenderId,
                peerMatches,
                record.UpdatedAtMs,
                peerMatches
                    ? $"Empfang abgebrochen – {percent} % vorhanden. Mit demselben Gerät fortsetzen."
                    : $"Empfang abgebrochen – {percent} % vorhanden. Fortsetzen nur mit dem ursprünglichen Gerät."));
        }

        foreach (var record in resumeStore.ListOutgoing())
        {
            if (record.TransferId == activeOutgoingId)
                continue;
            var peerMatches = currentSender is not null &&
                              string.Equals(record.SenderId, currentSender, StringComparison.Ordinal);
            var fileOk = false;
            try
            {
                var info = new FileInfo(record.FilePath);
                fileOk = info.Exists && info.Length == record.Size;
            }
            catch { }
            var bytes = IncomingResumeRecord.ExpectedPartialBytes(record.Size, record.ConfirmedChunks);
            var percent = record.Size <= 0 ? 0 : (int)Math.Clamp(bytes * 100 / record.Size, 0, 100);
            list.Add(new InterruptedTransferInfo(
                record.TransferId,
                record.FileName,
                record.Size,
                bytes,
                false,
                record.SenderId,
                peerMatches && fileOk && CanStartSend,
                record.UpdatedAtMs,
                !fileOk
                    ? "Quelldatei fehlt oder hat sich geändert. Verwerfen und neu senden."
                    : peerMatches
                        ? $"Versand abgebrochen – {percent} % gesendet. Fortsetzen möglich."
                        : $"Versand abgebrochen – {percent} % gesendet. Fortsetzen nur mit demselben Gerät."));
        }

        list.Sort((a, b) => b.UpdatedAtMs.CompareTo(a.UpdatedAtMs));
        return list;
    }

    /// <summary>
    /// Resume an interrupted transfer. Incoming records arm an automatic accept
    /// for the next matching offer from the same peer; outgoing records re-offer
    /// the same file with the same transfer ID when the peer is connected.
    /// </summary>
    public async Task<bool> ResumeInterruptedAsync(string transferId)
    {
        if (disposed)
            return false;
        var senderId = TryCurrentSenderId();
        var outgoingItem = resumeStore.FindOutgoing(transferId);
        if (outgoingItem is not null)
        {
            if (!CanStartSend)
            {
                Notify("Es läuft bereits eine Dateiübertragung.");
                return false;
            }
            if (senderId is null)
            {
                Notify("Verbinde zuerst das ursprüngliche Gerät, um den Versand fortzusetzen.");
                return false;
            }
            if (!string.Equals(outgoingItem.SenderId, senderId, StringComparison.Ordinal))
            {
                Notify("Fortsetzen ist nur mit dem ursprünglichen Gerät möglich.");
                return false;
            }
            if (!canTransferFiles() || TryKey() is null)
            {
                Notify("Sichere Dateiübertragung ist nicht verfügbar.");
                return false;
            }
            await StartSendAsync(outgoingItem.FilePath, transferId).ConfigureAwait(true);
            return outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending;
        }

        var incomingItem = resumeStore.FindIncoming(transferId);
        if (incomingItem is not null)
        {
            if (!resumeStore.PartialFileMatches(incomingItem))
            {
                resumeStore.DeleteIncoming(transferId, deletePartial: true);
                Notify("Die Teil-Datei fehlt oder ist beschädigt und wurde verworfen.");
                return false;
            }
            if (senderId is null)
            {
                Notify("Verbinde zuerst das ursprüngliche Gerät. Sobald es die Datei erneut anbietet, setzt Ecosys automatisch fort.");
                armedResumeTransferId = transferId;
                return true;
            }
            if (!string.Equals(incomingItem.SenderId, senderId, StringComparison.Ordinal))
            {
                Notify("Fortsetzen ist nur mit dem ursprünglichen Gerät möglich.");
                return false;
            }
            if (incoming.Stage == FileReceiveStage.OfferPending && incoming.Offer?.TransferId == transferId)
            {
                await AcceptIncomingOfferAsync(transferId).ConfigureAwait(true);
                return true;
            }
            armedResumeTransferId = transferId;
            Notify("Bereit zum Fortsetzen. Sobald das Gerät die Datei erneut anbietet, wird automatisch fortgesetzt.");
            return true;
        }

        Notify("Der Zwischenstand wurde nicht gefunden.");
        return false;
    }

    public bool DiscardInterrupted(string transferId)
    {
        if (disposed)
            return false;
        if (incoming.Offer?.TransferId == transferId &&
            (incoming.Stage is FileReceiveStage.OfferPending or FileReceiveStage.Receiving))
        {
            AbortIncoming(FileReceiveStage.Aborted, "Abgebrochene Übertragung verworfen, Teil-Datei gelöscht.");
            resumeStore.DeleteIncoming(transferId, deletePartial: true);
            Notify("Zwischenstand verworfen.");
            return true;
        }
        if (outgoing.TransferId == transferId &&
            (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending))
        {
            DeleteOutgoingRecord();
            AbortOutgoing(FileSendStage.Aborted, "Versand verworfen.", keepRecord: false);
            Notify("Sendezustand verworfen.");
            return true;
        }
        var removed = false;
        if (resumeStore.FindIncoming(transferId) is not null)
        {
            resumeStore.DeleteIncoming(transferId, deletePartial: true);
            removed = true;
        }
        if (resumeStore.FindOutgoing(transferId) is not null)
        {
            resumeStore.DeleteOutgoing(transferId);
            removed = true;
        }
        if (armedResumeTransferId == transferId)
            armedResumeTransferId = null;
        if (removed)
            Notify("Zwischenstand verworfen.");
        Notify("Bereit für eingehende Dateien.");
        return removed;
    }

    // ------------------------------------------------------------- lifecycle

    /// <summary>
    /// Keep partial files and persisted jobs when the secure session ends so a
    /// reconnect can resume. Only explicit discard/cancel or a failed digest
    /// deletes intermediate state.
    /// </summary>
    public void OnSessionEnded()
    {
        if (disposed)
            return;
        if (receiver is not null)
        {
            SuspendIncoming(FileReceiveStage.Aborted, "Verbindung getrennt – Teil-Datei bleibt zum Fortsetzen erhalten.");
        }
        else if (incoming.Stage == FileReceiveStage.OfferPending)
        {
            pendingResumePath = null;
            pendingResumeRecord = null;
            SetIncoming(new IncomingFileState(
                FileReceiveStage.Aborted, incoming.Offer, 0, null, "Verbindung getrennt – Dateiangebot verworfen."));
        }

        if (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending)
        {
            PersistOutgoingProgress(outgoing.ChunksSent);
            AbortOutgoing(FileSendStage.Aborted, "Verbindung getrennt – Senden abgebrochen. Fortsetzen bleibt möglich.", keepRecord: true);
        }
    }

    private void AbortOutgoing(FileSendStage stage, string statusText, bool keepRecord)
    {
        if (!keepRecord)
            DeleteOutgoingRecord();
        else if (outgoingRecord is not null &&
                 (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending))
            PersistOutgoingProgress(outgoing.ChunksSent);
        DisposeOutgoingSource();
        SetOutgoing(outgoing with { Stage = stage, StatusText = statusText });
    }

    private void DisposeOutgoingSource()
    {
        try { outgoingStream?.Dispose(); } catch { }
        outgoingStream = null;
        outgoingDigest = null;
        outgoingPath = null;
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

    private async Task SendAcceptAsync(string transferId, uint offsetChunks)
    {
        var envelope = offsetChunks > 0
            ? NativeNoise.EncodeFileAcceptOffset(RequireKey(), NewMessageId(), Now(), transferId, offsetChunks)
            : NativeNoise.EncodeFileAccept(RequireKey(), NewMessageId(), Now(), transferId);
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

    private string? TryCurrentSenderId()
    {
        var value = remoteSenderId();
        return TransferResumeStore.IsValidSenderId(value) ? value : null;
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
        // Persist and suspend before disposed=true so no partial file is lost.
        if (receiver is not null)
        {
            PersistIncomingProgress();
            receiver.Suspend();
            receiver = null;
        }
        if (outgoing.Stage is FileSendStage.WaitingForAccept or FileSendStage.Sending)
            PersistOutgoingProgress(outgoing.ChunksSent);
        disposed = true;
        receiver?.Discard();
        receiver = null;
        DisposeOutgoingSource();
    }
}

namespace Ecosys.Windows.Nfc;

/// <summary>
/// Explicit, user-armed NFC exchange. It never polls the reader in the
/// background: every call starts only after the user asked for NFC
/// authentication or NFC-triggered sending, and ends on success, cancellation,
/// reader loss or the 60-second timeout.
/// </summary>
public sealed class NfcPairingService : IDisposable
{
    private static readonly TimeSpan DefaultTimeout = TimeSpan.FromSeconds(60);
    private static readonly TimeSpan DefaultPollInterval = TimeSpan.FromMilliseconds(250);

    private readonly TimeSpan timeout;
    private readonly TimeSpan pollInterval;
    private readonly NfcReplayCache replayCache = new();
    private readonly object gate = new();
    private CancellationTokenSource? activeArm;
    private bool disposed;

    public NfcPairingService(TimeSpan? timeout = null, TimeSpan? pollInterval = null)
    {
        this.timeout = timeout ?? DefaultTimeout;
        this.pollInterval = pollInterval ?? DefaultPollInterval;
    }

    /// <summary>Last peer token accepted by a successful NFC exchange.</summary>
    public NfcToken? LastPeerToken { get; private set; }

    /// <summary>Arms NFC in pairing mode and waits for a matching pair token.</summary>
    public async Task<(bool ok, string message)> WaitForPairingAsync(
        string pairingSasDigits,
        string localFingerprint,
        CancellationToken cancellationToken = default)
    {
        var normalized = NfcToken.NormalizedSas(pairingSasDigits);
        if (normalized is null)
            return (false, "Ungültiger Sicherheitscode für NFC.");

        string localToken;
        try
        {
            localToken = NfcToken.CreatePairToken(localFingerprint, normalized);
        }
        catch (ArgumentException)
        {
            return (false, "Lokale Geräteidentität ist für NFC nicht verfügbar.");
        }

        return await RunArmAsync(NfcTokenKind.Pair, localToken, normalized, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Arms NFC as a transfer trigger and waits for a valid send token.</summary>
    public async Task<(bool ok, string message)> WaitForSendAsync(
        string localFingerprint,
        CancellationToken cancellationToken = default)
    {
        string localToken;
        try
        {
            localToken = NfcToken.CreateSendToken(localFingerprint);
        }
        catch (ArgumentException)
        {
            return (false, "Lokale Geräteidentität ist für NFC nicht verfügbar.");
        }

        return await RunArmAsync(NfcTokenKind.Send, localToken, null, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Cancels an active NFC arm without disposing the service.</summary>
    public void Cancel()
    {
        lock (gate)
        {
            try { activeArm?.Cancel(); }
            catch (ObjectDisposedException) { }
        }
    }

    private async Task<(bool ok, string message)> RunArmAsync(
        NfcTokenKind expectedKind,
        string localToken,
        string? expectedSas,
        CancellationToken cancellationToken)
    {
        var arm = new CancellationTokenSource();
        lock (gate)
        {
            if (disposed)
                return (false, "NFC ist nicht verfügbar.");
            if (activeArm is not null)
                return (false, "NFC ist bereits aktiv.");
            activeArm = arm;
        }

        using var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, arm.Token);
        var abortedByUser = false;
        try
        {
            linked.CancelAfter(timeout);

            var readers = NfcPcscReader.ListReaders(out var readerError);
            if (readerError is not null)
                return (false, readerError);
            if (readers.Count == 0)
                return (false, "Kein NFC-Leser gefunden. Bitte einen PC/SC-NFC-Leser (z. B. ACR122U) anschließen.");

            var readerName = readers[0];
            while (!linked.IsCancellationRequested)
            {
                var (outcome, peerToken, error) = await Task.Run(() =>
                {
                    var exchange = NfcPcscReader.ExchangeDetailed(
                        readerName, localToken, out var token, out var message, linked.Token);
                    return (exchange, token, message);
                }, CancellationToken.None).ConfigureAwait(false);

                if (outcome == NfcExchangeOutcome.Success)
                {
                    if (peerToken is null)
                        return (false, "Antwort des NFC-Gegenübers ist ungültig.");
                    if (peerToken.Kind != expectedKind)
                        return (false, "NFC-Typ passt nicht: Das andere Gerät hat einen anderen NFC-Vorgang gestartet.");
                    if (expectedKind == NfcTokenKind.Pair &&
                        !string.Equals(peerToken.Sas, expectedSas, StringComparison.Ordinal))
                    {
                        return (false, "NFC-Ablehnung: Der Sicherheitscode des Gegenübers passt nicht.");
                    }
                    if (!replayCache.TryAccept(peerToken.NonceHex))
                        return (false, "NFC-Ablehnung: Diese NFC-Nachricht wurde bereits verwendet.");

                    LastPeerToken = peerToken;
                    return (true, expectedKind == NfcTokenKind.Pair
                        ? "NFC bestätigt – Sicherheitscode stimmt auf beiden Geräten überein."
                        : "NFC bestätigt – Gerät angetippt, Übertragung wird über die bestehende Verbindung gestartet.");
                }

                if (outcome is NfcExchangeOutcome.NotArmed or NfcExchangeOutcome.Rejected or NfcExchangeOutcome.ReaderError)
                    return (false, error ?? "NFC ist fehlgeschlagen.");

                // Transient (no tag in the field yet, removed card, sharing
                // violation): keep polling until the user taps or the timeout ends.
                if (linked.IsCancellationRequested)
                    break;
                await Task.Delay(pollInterval, linked.Token).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException)
        {
            return (false, IsAborted(cancellationToken, arm) ? "NFC abgebrochen." : "NFC-Zeitüberschreitung – bitte erneut antippen.");
        }
        finally
        {
            abortedByUser = IsAborted(cancellationToken, arm);
            lock (gate)
            {
                if (ReferenceEquals(activeArm, arm))
                    activeArm = null;
            }
            arm.Dispose();
        }

        return (false, abortedByUser ? "NFC abgebrochen." : "NFC-Zeitüberschreitung – bitte erneut antippen.");
    }

    private bool IsAborted(CancellationToken callerToken, CancellationTokenSource arm)
    {
        if (callerToken.IsCancellationRequested || arm.IsCancellationRequested)
            return true;
        lock (gate)
        {
            return disposed;
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            if (disposed)
                return;
            disposed = true;
            try { activeArm?.Cancel(); }
            catch (ObjectDisposedException) { }
            activeArm = null;
        }
    }
}

using System.Security.Cryptography;

namespace Ecosys.Windows.Security;

/// <summary>
/// Drives the shared Rust Noise XX handshake and encrypted mutual pairing
/// confirmation over a message-oriented transport, then routes all application frames through Rust.
/// </summary>
internal sealed class NoisePairingCoordinator : IDisposable
{
    private static readonly TimeSpan HandshakeTimeout = TimeSpan.FromSeconds(90);
    private readonly NativeNoise core;
    private readonly NoiseIdentityMaterial identity;
    private readonly NoiseIdentityStore identityStore;
    private readonly SecureSessionGate gate;
    private readonly Func<ReadOnlyMemory<byte>, CancellationToken, Task> send;
    private readonly Func<string, string?, CancellationToken, Task<bool>> requestApproval;
    private readonly Func<byte[], string?>? describePairingWarning;
    private readonly SemaphoreSlim serial = new(1, 1);
    private CancellationTokenSource? timeout;
    private NativeNoise.NoiseHandshake? handshake;
    private NativeNoise.NoisePendingSession? pending;
    private NativeNoise.NoiseSecureSession? session;
    private bool localConfirmed;
    private bool remoteConfirmed;
    private string? peerDeviceId;
    private byte[]? peerStaticKey;
    private bool disposed;

    public event EventHandler<string>? StatusChanged;
    public event EventHandler<string>? Failed;
    public event EventHandler? Authenticated;
    /// <summary>Plaintext is valid only for the duration of this synchronous callback.</summary>
    public event Action<ReadOnlyMemory<byte>>? SecurePayloadReceived;

    public bool IsAuthenticated => session is not null;
    /// <summary>Noise-key-bound `noise-...` ID of the authenticated peer, or null before authentication.</summary>
    public string? PeerDeviceId => session is not null ? peerDeviceId : null;

    /// <summary>Copy of the authenticated peer's 32-byte Noise static public key, or null before authentication.</summary>
    public byte[]? CopyPeerStaticKey() =>
        session is not null && peerStaticKey is not null ? peerStaticKey.ToArray() : null;

    public NoisePairingCoordinator(
        NativeNoise core,
        NoiseIdentityMaterial identity,
        NoiseIdentityStore identityStore,
        SecureSessionGate gate,
        Func<ReadOnlyMemory<byte>, CancellationToken, Task> send,
        Func<string, string?, CancellationToken, Task<bool>> requestApproval,
        Func<byte[], string?>? describePairingWarning = null)
    {
        this.core = core ?? throw new ArgumentNullException(nameof(core));
        this.identity = identity ?? throw new ArgumentNullException(nameof(identity));
        this.identityStore = identityStore ?? throw new ArgumentNullException(nameof(identityStore));
        this.gate = gate ?? throw new ArgumentNullException(nameof(gate));
        this.send = send ?? throw new ArgumentNullException(nameof(send));
        this.requestApproval = requestApproval ?? throw new ArgumentNullException(nameof(requestApproval));
        this.describePairingWarning = describePairingWarning;
    }

    public async Task StartInitiatorAsync(CancellationToken cancellationToken = default)
    {
        await serial.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            ThrowIfDisposed();
            if (handshake is not null || pending is not null || session is not null)
                throw new InvalidOperationException("A Noise pairing attempt is already active.");

            BeginTimeout();
            initiatorRole = true;
            gate.OnNoiseHandshakeStarted();
            handshake = identity.WithPrivateKey(key => core.CreateHandshake(NativeNoise.Initiator, key));
            Report("Noise XX gestartet. Sende ersten Handshake-Schritt …");
            var first = handshake.Write(ReadOnlySpan<byte>.Empty);
            using var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, timeout!.Token);
            await SendAndZeroAsync(first, linked.Token).ConfigureAwait(false);
        }
        catch
        {
            Reset();
            throw;
        }
        finally
        {
            serial.Release();
        }
    }

    public async Task StartResponderAsync(CancellationToken cancellationToken = default)
    {
        await serial.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            ThrowIfDisposed();
            if (handshake is not null || pending is not null || session is not null)
                return;
            BeginTimeout();
            initiatorRole = false;
            gate.OnNoiseHandshakeStarted();
            handshake = identity.WithPrivateKey(key => core.CreateHandshake(NativeNoise.Responder, key));
            Report("Noise XX bereit. Warte auf den ersten Handshake-Schritt …");
        }
        catch
        {
            Reset();
            throw;
        }
        finally
        {
            serial.Release();
        }
    }

    public async Task ReceiveAsync(ReadOnlyMemory<byte> message, CancellationToken cancellationToken = default)
    {
        if (message.IsEmpty || message.Length > 65_535)
            throw new InvalidDataException("Bluetooth message length is invalid.");

        await serial.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            ThrowIfDisposed();
            var operationToken = timeout?.Token ?? cancellationToken;
            if (session is not null)
            {
                var plaintext = session.DecryptFrame(message.Span);
                try
                {
                    if (!session.ValidateMessage(plaintext))
                        throw new InvalidDataException("Authenticated ecosys/1 message is invalid or its sender does not match the Noise peer.");
                    SecurePayloadReceived?.Invoke(plaintext);
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(plaintext);
                }
                return;
            }

            if (pending is not null)
            {
                pending.ReceiveConfirmation(message.Span);
                remoteConfirmed = true;
                Report("Verschlüsselte Gegenbestätigung empfangen.");
                AuthorizeIfReady();
                return;
            }

            var active = handshake ?? throw new InvalidOperationException("Noise data arrived without an active handshake.");
            var payload = active.Read(message.Span);
            try
            {
                if (payload.Length != 0)
                    throw new CryptographicException("Noise handshake payloads must be empty.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(payload);
            }

            if (active.IsFinished)
            {
                if (IsResponder())
                {
                    await CompleteHandshakeAsync(operationToken).ConfigureAwait(false);
                }
                else
                {
                    throw new CryptographicException("Unexpected completed Noise handshake state.");
                }
            }
            else if (IsResponder())
            {
                var response = active.Write(ReadOnlySpan<byte>.Empty);
                await SendAndZeroAsync(response, operationToken).ConfigureAwait(false);
            }
            else
            {
                var finalMessage = active.Write(ReadOnlySpan<byte>.Empty);
                await SendAndZeroAsync(finalMessage, operationToken).ConfigureAwait(false);
                await CompleteHandshakeAsync(operationToken).ConfigureAwait(false);
            }
        }
        catch (Exception ex)
        {
            Reset();
            Failed?.Invoke(this, $"Noise-Pairing fehlgeschlagen: {ex.Message}");
            throw;
        }
        finally
        {
            serial.Release();
        }
    }

    private bool IsResponder()
    {
        // The initiator has sent message 1 before it can receive anything.
        // The responder's first inbound message arrives before it has written.
        return !initiatorRole;
    }

    private bool initiatorRole;

    private void BeginTimeout()
    {
        timeout?.Cancel();
        timeout?.Dispose();
        timeout = new CancellationTokenSource();
        _ = WatchTimeoutAsync(timeout);
    }

    private async Task WatchTimeoutAsync(CancellationTokenSource source)
    {
        try
        {
            await Task.Delay(HandshakeTimeout).ConfigureAwait(false);
            if (source.IsCancellationRequested)
                return;
            try { source.Cancel(); }
            catch (ObjectDisposedException) { return; }
            await serial.WaitAsync().ConfigureAwait(false);
            try
            {
                if (session is null && (handshake is not null || pending is not null))
                {
                    Reset();
                    Failed?.Invoke(this, "Noise-Pairing abgelaufen. Bitte erneut verbinden.");
                }
            }
            finally
            {
                serial.Release();
            }
        }
        catch (ObjectDisposedException) { }
    }

    private async Task CompleteHandshakeAsync(CancellationToken cancellationToken)
    {
        var active = handshake ?? throw new InvalidOperationException("Noise handshake is not active.");
        pending = active.Finish();
        handshake = null;
        Report("Noise XX abgeschlossen. Prüfe Geräteidentität …");

        var remoteKey = pending.RemoteStaticKey;
        byte[] pins = [];
        string? pairingWarning = null;
        try
        {
            pins = identityStore.LoadTrustedKeysFlat();
            var known = false;
            for (var offset = 0; offset < pins.Length; offset += 32)
            {
                if (CryptographicOperations.FixedTimeEquals(remoteKey, pins.AsSpan(offset, 32)))
                {
                    known = true;
                    break;
                }
            }

            if (known)
            {
                gate.OnKnownPeerKeyMatched();
                localConfirmed = true;
                var confirmation = pending.SendConfirmation(localUserConfirmed: true);
                await SendAndZeroAsync(confirmation, cancellationToken).ConfigureAwait(false);
                Report("Bekannter Noise-Schlüssel erkannt. Warte auf verschlüsselte Gegenbestätigung …");
                AuthorizeIfReady();
                return;
            }

            // A changed key never matches the pinned keys above, so it always
            // falls through to the explicit SAS confirmation. The warning tells
            // the user why this known device asks for a new comparison.
            pairingWarning = describePairingWarning?.Invoke(remoteKey);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(remoteKey);
            CryptographicOperations.ZeroMemory(pins);
        }

        gate.OnPairingPending();
        Report(pairingWarning is null
            ? "Neues Gerät: SAS-Code auf beiden Geräten vergleichen und nur bei Übereinstimmung bestätigen."
            : "Geänderter Schlüssel: SAS-Code auf beiden Geräten vergleichen und nur bei Übereinstimmung neu bestätigen.");
        var approved = await requestApproval(pending.PairingCode, pairingWarning, timeout?.Token ?? cancellationToken)
            .ConfigureAwait(false);
        if (!approved)
        {
            // Send an explicit encrypted rejection so the other device aborts
            // immediately instead of waiting for the pairing timeout.
            try
            {
                var rejection = pending.SendRejection();
                await SendAndZeroAsync(rejection, cancellationToken).ConfigureAwait(false);
            }
            catch
            {
                // The local rejection still aborts the session below.
            }
            throw new CryptographicException("SAS-Vergleich wurde lokal abgelehnt oder abgebrochen.");
        }

        gate.OnPairingApproved();
        localConfirmed = true;
        var response = pending.SendConfirmation(localUserConfirmed: true);
        await SendAndZeroAsync(response, cancellationToken).ConfigureAwait(false);
        Report("SAS lokal bestätigt. Warte auf verschlüsselte Gegenbestätigung …");
        AuthorizeIfReady();
    }

    private void AuthorizeIfReady()
    {
        if (!localConfirmed || !remoteConfirmed || pending is null)
            return;

        var completing = pending;
        pending = null;
        try
        {
            session = completing.Authorize(identityStore);
        }
        finally
        {
            // Authorize consumes the native handle; Dispose also zeroes the
            // managed copy of the remote static key immediately.
            completing.Dispose();
        }
        peerDeviceId = null;
        peerStaticKey = null;
        byte[]? remoteKey = null;
        try
        {
            remoteKey = session.RemoteStaticKey;
            peerDeviceId = NativeNoise.DeriveDeviceId(remoteKey);
            peerStaticKey = remoteKey.ToArray();
        }
        catch
        {
            // The session stays authenticated; clipboard consent simply waits for
            // the peer's first validated application frame instead.
        }
        finally
        {
            if (remoteKey is not null)
                CryptographicOperations.ZeroMemory(remoteKey);
        }
        gate.OnAuthenticatedAfterNoiseCore();
        timeout?.Cancel();
        Report("Noise XX und gegenseitige Gerätebestätigung erfolgreich.");
        Authenticated?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>
    /// Encrypts one application payload with the authorized Rust session and sends
    /// the complete authenticated frame over the already-selected Bluetooth path.
    /// </summary>
    public async Task SendApplicationPayloadAsync(
        ReadOnlyMemory<byte> payload,
        CancellationToken cancellationToken = default,
        string? outgoingTextId = null)
    {
        if (payload.IsEmpty)
            throw new InvalidDataException("Application payload must not be empty.");

        await serial.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            ThrowIfDisposed();
            var active = session ?? throw new InvalidOperationException("Noise session is not authenticated.");
            var frame = active.EncryptFrame(payload.Span);
            await SendAndZeroAsync(frame, cancellationToken).ConfigureAwait(false);
            if (outgoingTextId is not null) active.RecordOutgoingText(outgoingTextId);
        }
        catch (Exception ex)
        {
            // Encryption advances the Noise send nonce. If transport delivery fails,
            // never reuse that session or risk a peer nonce/state mismatch.
            Reset();
            gate.OnDisconnected();
            Failed?.Invoke(this, $"Sicherer Frame-Versand fehlgeschlagen: {ex.Message}");
            throw;
        }
        finally
        {
            serial.Release();
        }
    }

    private async Task SendAndZeroAsync(byte[] message, CancellationToken cancellationToken)
    {
        try
        {
            await send(message, cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(message);
        }
    }

    private void Report(string message) => StatusChanged?.Invoke(this, message);

    private void Reset()
    {
        timeout?.Cancel();
        timeout?.Dispose();
        timeout = null;
        handshake?.Dispose();
        handshake = null;
        pending?.Dispose();
        pending = null;
        session?.Close();
        session = null;
        localConfirmed = false;
        remoteConfirmed = false;
        initiatorRole = false;
        peerDeviceId = null;
        if (peerStaticKey is not null)
        {
            CryptographicOperations.ZeroMemory(peerStaticKey);
            peerStaticKey = null;
        }
    }

    public async Task AbortAsync()
    {
        // May race with Dispose; a fire-and-forget abort must never throw.
        try { timeout?.Cancel(); }
        catch (ObjectDisposedException) { }
        var acquired = false;
        try
        {
            await serial.WaitAsync().ConfigureAwait(false);
            acquired = true;
            Reset();
        }
        catch (ObjectDisposedException) { }
        finally
        {
            if (acquired) serial.Release();
        }
    }

    private void ThrowIfDisposed()
    {
        if (disposed) throw new ObjectDisposedException(nameof(NoisePairingCoordinator));
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        Reset();
        // The semaphore is intentionally not disposed: fire-and-forget AbortAsync
        // calls may still release it. SemaphoreSlim holds no OS handle here.
    }
}

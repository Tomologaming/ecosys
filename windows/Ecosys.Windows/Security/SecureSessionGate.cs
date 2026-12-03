namespace Ecosys.Windows.Security;

/// <summary>
/// Fail-closed application-data gate for Bluetooth transports.
/// A connected socket is not an authenticated Ecosys session. The Rust Noise XX
/// adapter may open the gate only after a pinned-key match or explicit SAS approval.
/// </summary>
public sealed class SecureSessionGate
{
    public enum SessionState
    {
        Disconnected,
        TransportConnected,
        Handshaking,
        PairingPending,
        AuthorizationGranted,
        Authenticated
    }

    public const string BlockedReason =
        "Sicherer Kanal nicht verfügbar: Noise-XX-Authentifizierung fehlt. Nutzdaten bleiben blockiert.";
    public const string FramesNotReadyReason =
        "Gerät authentifiziert; verschlüsselte App-Frame-Ein-/Ausgabe ist noch nicht integriert. Nutzdaten bleiben blockiert.";

    private bool applicationFramesReady;
    public SessionState State { get; private set; } = SessionState.Disconnected;

    // Noise authentication alone never opens the app-data path. The live encrypted
    // frame reader and writer must explicitly mark themselves ready in a later milestone.
    public bool CanExchangeApplicationData => State == SessionState.Authenticated && applicationFramesReady;

    public void OnTransportConnected() => State = SessionState.TransportConnected;

    public void OnDisconnected()
    {
        applicationFramesReady = false;
        State = SessionState.Disconnected;
    }

    internal void OnNoiseHandshakeStarted()
    {
        if (State != SessionState.TransportConnected)
            throw new InvalidOperationException("Transport is not connected.");
        State = SessionState.Handshaking;
    }

    /// <summary>Call only after Noise's remote static key matches an existing pin.</summary>
    internal void OnKnownPeerKeyMatched()
    {
        if (State != SessionState.Handshaking)
            throw new InvalidOperationException("Noise handshake is not active.");
        State = SessionState.AuthorizationGranted;
    }

    internal void OnPairingPending()
    {
        if (State != SessionState.Handshaking)
            throw new InvalidOperationException("Noise handshake is not complete.");
        State = SessionState.PairingPending;
    }

    /// <summary>Call only after the user explicitly approves the Noise-derived SAS.</summary>
    internal void OnPairingApproved()
    {
        if (State != SessionState.PairingPending)
            throw new InvalidOperationException("Pairing is not pending.");
        State = SessionState.AuthorizationGranted;
    }

    internal void OnAuthenticatedAfterNoiseCore()
    {
        if (State != SessionState.AuthorizationGranted)
            throw new InvalidOperationException(
                "A verified pinned key or explicit pairing approval is required.");
        State = SessionState.Authenticated;
        applicationFramesReady = false;
    }

    /// <summary>Call only after both authenticated encrypted-frame directions are connected.</summary>
    internal void OnApplicationFramesReady()
    {
        if (State != SessionState.Authenticated)
            throw new InvalidOperationException("Noise authentication is not complete.");
        applicationFramesReady = true;
    }
}

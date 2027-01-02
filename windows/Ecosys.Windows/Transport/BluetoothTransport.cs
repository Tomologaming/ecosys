using Ecosys.Windows.Security;
using System.Globalization;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Devices.Bluetooth.Rfcomm;
using Windows.Devices.Enumeration;
using Windows.Networking.Sockets;
using Windows.Storage.Streams;

namespace Ecosys.Windows.Transport;

public sealed class BluetoothTransport : ITransport
{
    private StreamSocket? socket;
    private GattDeviceService? gattService;
    private BluetoothLEDevice? bleDevice;
    private GattCharacteristic? gattTx;
    private GattCharacteristic? gattRx;
    private GattServiceProvider? gattServer;
    private GattLocalCharacteristic? gattServerTx;
    private GattLocalCharacteristic? gattServerRx;
    private BluetoothLEAdvertisementPublisher? discoveryPublisher;
    private GattSubscribedClient? activeGattClient;
    private bool gattServerSessionActive;
    private DataWriter? rfcommWriter;
    private readonly SemaphoreSlim rfcommWriteLock = new(1, 1);
    private readonly SecureSessionGate sessionGate = new();
    private NoisePairingCoordinator? noiseCoordinator;
    private NativeNoise? noiseCore;
    private NoiseIdentityMaterial? noiseIdentity;
    private NoiseIdentityStore? noiseIdentityStore;
    private Func<string, CancellationToken, Task<bool>>? requestPairingApproval;
    private bool running;
    private bool legacyPayloadWarningReported;
    private readonly SemaphoreSlim bleReceiveLock = new(1, 1);
    private NativeNoise.BleFrameReassembler? bleReassembler;

    // WLAN/LAN fast path (LocalSend-inspired, Ecosys Noise-authenticated).
    // A small TCP listener answers HTTP-style discovery probes and accepts
    // Noise sessions on the same port; the existing Noise coordinator and file
    // transfer state machines handle every byte after the connection is made.
    private const int LanPort = 53318;
    private readonly SemaphoreSlim lanListenerLock = new(1, 1);
    private StreamSocketListener? lanListener;
    private bool lanTransportActive;

    public bool CanExchangeApplicationData => sessionGate.CanExchangeApplicationData;
    public bool CanSendSecurePayload => sessionGate.CanExchangeApplicationData && noiseCoordinator?.IsAuthenticated == true;
    /// <summary>The current Noise-key-bound peer ID, or null until the secure session is authenticated.</summary>
    public string? AuthenticatedPeerDeviceId => CanSendSecurePayload ? noiseCoordinator?.PeerDeviceId : null;
    /// <summary>Envelope limit for both RFCOMM and fragmented BLE application frames.</summary>
    public int MaximumSecurePayloadBytes => 60 * 1024;
    public bool IsBleConnection => gattTx is not null || (gattServerRx is not null && activeGattClient is not null);
    public bool IsLanConnection => lanTransportActive;
    public SecureSessionGate.SessionState SecurityState => sessionGate.State;

    public event EventHandler<string>? StatusChanged;
    public event EventHandler<string>? MessageReceived;
    /// <summary>Raised after the Noise session is authorized and app frames are ready.</summary>
    public event EventHandler? Authenticated;
    /// <summary>Raised whenever an active secure session ends or is aborted.</summary>
    public event EventHandler? Disconnected;
    /// <summary>Authenticated plaintext; consume synchronously and never retain the memory.</summary>
    public event Action<ReadOnlyMemory<byte>>? SecurePayloadReceived;
    public event EventHandler<DeviceScanResult>? DevicesChanged;

    public bool IsConnected =>
        gattTx is not null ||
        socket is not null ||
        lanTransportActive ||
        (gattServerRx is not null && gattServerRx.SubscribedClients.Count > 0);

    public void ConfigureNoise(
        NativeNoise core,
        NoiseIdentityMaterial identity,
        NoiseIdentityStore identityStore,
        Func<string, CancellationToken, Task<bool>> approval)
    {
        noiseCoordinator?.Dispose();
        noiseCore = core ?? throw new ArgumentNullException(nameof(core));
        noiseIdentity = identity ?? throw new ArgumentNullException(nameof(identity));
        noiseIdentityStore = identityStore ?? throw new ArgumentNullException(nameof(identityStore));
        requestPairingApproval = approval ?? throw new ArgumentNullException(nameof(approval));
        noiseCoordinator = new NoisePairingCoordinator(
            noiseCore,
            noiseIdentity,
            noiseIdentityStore,
            sessionGate,
            SendNoiseMessageAsync,
            requestPairingApproval);
        noiseCoordinator.StatusChanged += (_, message) => ReportStatus(message);
        noiseCoordinator.Authenticated += (_, _) =>
        {
            sessionGate.OnApplicationFramesReady();
            ReportStatus("Noise XX authentifiziert · verschlüsselte App-Frames bereit.");
            Authenticated?.Invoke(this, EventArgs.Empty);
        };
        noiseCoordinator.SecurePayloadReceived += payload =>
        {
            // Subscribers must consume synchronously; the coordinator zeroes plaintext on callback return.
            SecurePayloadReceived?.Invoke(payload);
            // The coordinator has already authenticated, schema-validated and peer-bound this envelope.
            // Raise the legacy-shaped event only with this validated secure payload, never raw transport bytes.
            var message = new UTF8Encoding(false, true).GetString(payload.Span);
            MessageReceived?.Invoke(this, message);
        };
        noiseCoordinator.Failed += (_, message) =>
        {
            sessionGate.OnDisconnected();
            ReportStatus(message);
            CloseActiveTransport();
        };
    }

    private void CloseActiveTransport()
    {
        // Detach the notify handler before the GATT objects are disposed so a
        // failed session can never deliver callbacks into a closed transport.
        if (gattRx is not null)
        {
            try { gattRx.ValueChanged -= OnBleValueChanged; } catch { }
        }
        try { rfcommWriter?.Dispose(); } catch { }
        rfcommWriter = null;
        try { socket?.Dispose(); } catch { }
        socket = null;
        try { gattService?.Dispose(); } catch { }
        gattService = null;
        try { bleDevice?.Dispose(); } catch { }
        bleDevice = null;
        gattTx = null;
        gattRx = null;
        activeGattClient = null;
        gattServerSessionActive = false;
        lanTransportActive = false;
        ResetBleReassembler();
        sessionGate.OnDisconnected();
        Disconnected?.Invoke(this, EventArgs.Empty);
    }

    private void ResetBleReassembler()
    {
        Interlocked.Exchange(ref bleReassembler, null)?.Dispose();
    }

    private int GetBleMaxPacketBytes()
    {
        try
        {
            var pdu = 23;
            if (gattTx is not null)
            {
                var session = gattTx.Service?.Session;
                if (session is not null && session.MaxPduSize >= 23)
                    pdu = session.MaxPduSize;
            }
            else if (activeGattClient is not null)
            {
                var session = activeGattClient.Session;
                if (session is not null && session.MaxPduSize >= 23)
                    pdu = session.MaxPduSize;
            }
            return Math.Clamp(pdu - 3, 20, 512);
        }
        catch
        {
            return 20;
        }
    }

    private async Task SendBlePacketAsync(byte[] packet, CancellationToken cancellationToken)
    {
        if (gattTx is not null)
        {
            // Unacknowledged writes avoid one ATT round trip per fragment when the
            // peer characteristic supports them (iOS and Windows both do).
            var writeOption = gattTx.CharacteristicProperties.HasFlag(GattCharacteristicProperties.WriteWithoutResponse)
                ? GattWriteOption.WriteWithoutResponse
                : GattWriteOption.WriteWithResponse;
            var result = await gattTx.WriteValueWithResultAsync(ToBuffer(packet), writeOption)
                .AsTask(cancellationToken).ConfigureAwait(false);
            if (result.Status != GattCommunicationStatus.Success)
                throw new IOException($"BLE-Noise-Nachricht konnte nicht geschrieben werden ({result.Status}).");
            return;
        }
        if (gattServerRx is not null && activeGattClient is not null)
        {
            var result = await gattServerRx.NotifyValueAsync(ToBuffer(packet), activeGattClient)
                .AsTask(cancellationToken).ConfigureAwait(false);
            if (result.Status != GattCommunicationStatus.Success)
                throw new IOException($"BLE-Noise-Benachrichtigung fehlgeschlagen ({result.Status}).");
            return;
        }
        throw new IOException("Kein aktiver BLE-Kanal für Noise-Nachrichten.");
    }

    private static IBuffer ToBuffer(ReadOnlyMemory<byte> bytes)
    {
        using var writer = new DataWriter();
        var copy = bytes.ToArray();
        try
        {
            writer.WriteBytes(copy);
            return writer.DetachBuffer();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(copy);
        }
    }

    private async Task SendNoiseMessageAsync(ReadOnlyMemory<byte> message, CancellationToken cancellationToken)
    {
        if (message.IsEmpty || message.Length > 65_535)
            throw new InvalidDataException("Noise handshake message length is invalid.");

        if (socket is not null && rfcommWriter is not null)
        {
            var frame = RfcommNoiseFraming.Encode(message.Span);
            await rfcommWriteLock.WaitAsync(cancellationToken).ConfigureAwait(false);
            try
            {
                var writer = rfcommWriter ?? throw new IOException("RFCOMM writer is closed.");
                writer.WriteBytes(frame);
                await writer.StoreAsync().AsTask(cancellationToken).ConfigureAwait(false);
                await writer.FlushAsync().AsTask(cancellationToken).ConfigureAwait(false);
            }
            finally
            {
                rfcommWriteLock.Release();
                CryptographicOperations.ZeroMemory(frame);
            }
            return;
        }

        if (gattTx is not null || (gattServerRx is not null && activeGattClient is not null))
        {
            var copy = message.ToArray();
            try
            {
                // Every Noise message (handshake control message and encrypted
                // application frame) uses the shared Rust BLE framing that iOS
                // implements as well. No unfragmented fallback is allowed.
                using var writer = NativeNoise.BleFrameWriter.Create(copy);
                var maxPacket = GetBleMaxPacketBytes();
                while (true)
                {
                    var packet = writer.NextPacket(maxPacket);
                    if (packet is null)
                        break;
                    try
                    {
                        await SendBlePacketAsync(packet, cancellationToken).ConfigureAwait(false);
                    }
                    finally
                    {
                        CryptographicOperations.ZeroMemory(packet);
                    }
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(copy);
            }
            return;
        }

        throw new IOException("Kein aktiver Transport für Noise-Nachrichten.");
    }

    private void ReportStatus(string message) => StatusChanged?.Invoke(this, message);

    private void ReportUntrustedPayload()
    {
        // Raw transport bytes are discarded at the boundary. No frame assembler,
        // JSON parser, or application callback sees legacy payload bytes.
        if (legacyPayloadWarningReported)
            return;

        legacyPayloadWarningReported = true;
        ReportStatus(SecureSessionGate.BlockedReason);
    }

    private async Task EnsureGattServerAsync()
    {
        if (gattServer is not null)
            return;

        try
        {
            var result = await GattServiceProvider.CreateAsync(BluetoothTransportUuids.BleServiceUuid);
            if (result.Error != BluetoothError.Success)
            {
                ReportStatus($"BLE-Server konnte nicht erstellt werden: {result.Error}");
                return;
            }

            gattServer = result.ServiceProvider;

            var txParameters = new GattLocalCharacteristicParameters
            {
                UserDescription = "Ecosys messages (in)",
                CharacteristicProperties =
                    GattCharacteristicProperties.Write | GattCharacteristicProperties.WriteWithoutResponse,
                WriteProtectionLevel = GattProtectionLevel.Plain
            };
            var txResult = await gattServer.Service.CreateCharacteristicAsync(
                BluetoothTransportUuids.BleTxUuid, txParameters);
            if (txResult.Error != BluetoothError.Success)
                throw new InvalidOperationException($"BLE-TX konnte nicht erstellt werden: {txResult.Error}");

            gattServerTx = txResult.Characteristic;
            gattServerTx.WriteRequested += OnGattServerWriteRequested;

            var rxParameters = new GattLocalCharacteristicParameters
            {
                UserDescription = "Ecosys messages (out)",
                CharacteristicProperties = GattCharacteristicProperties.Notify,
                ReadProtectionLevel = GattProtectionLevel.Plain
            };
            var rxResult = await gattServer.Service.CreateCharacteristicAsync(
                BluetoothTransportUuids.BleRxUuid, rxParameters);
            if (rxResult.Error != BluetoothError.Success)
                throw new InvalidOperationException($"BLE-RX konnte nicht erstellt werden: {rxResult.Error}");

            gattServerRx = rxResult.Characteristic;
            gattServerRx.SubscribedClientsChanged += OnGattServerSubscribedClientsChanged;

            var advertisingParameters = new GattServiceProviderAdvertisingParameters
            {
                IsDiscoverable = true,
                IsConnectable = true
            };
            gattServer.StartAdvertising(advertisingParameters);

            // GattServiceProvider advertises the service, but Windows does not expose the
            // local advertisement name through that API. Publish the Ecosys name separately
            // so iOS can identify the app even when the service UUID is missing from a packet.
            try
            {
                discoveryPublisher = new BluetoothLEAdvertisementPublisher();
                discoveryPublisher.Advertisement.LocalName = "Ecosys";
                discoveryPublisher.Advertisement.ServiceUuids.Add(BluetoothTransportUuids.BleServiceUuid);
                discoveryPublisher.Start();
            }
            catch (Exception ex)
            {
                discoveryPublisher = null;
                ReportStatus($"BLE-Name konnte nicht beworben werden: {ex.Message}");
            }

            ReportStatus("Ecosys BLE ist für andere Geräte sichtbar");
        }
        catch (Exception ex)
        {
            try { if (gattServerTx is not null) gattServerTx.WriteRequested -= OnGattServerWriteRequested; } catch { }
            try { if (gattServerRx is not null) gattServerRx.SubscribedClientsChanged -= OnGattServerSubscribedClientsChanged; } catch { }
            try { gattServer?.StopAdvertising(); } catch { }
            try { discoveryPublisher?.Stop(); } catch { }
            discoveryPublisher = null;
            gattServer = null;
            gattServerTx = null;
            gattServerRx = null;
            ReportStatus($"BLE-Server konnte nicht gestartet werden: {ex.Message}");
        }
    }

    private void OnGattServerSubscribedClientsChanged(GattLocalCharacteristic sender, object args)
    {
        try
        {
            HandleGattServerSubscribedClientsChanged(sender);
        }
        catch (Exception ex)
        {
            // Never let a WinRT callback exception escape to the OS thread.
            ReportStatus($"BLE-Verbindungsstatus fehlgeschlagen: {ex.Message}");
            activeGattClient = null;
            gattServerSessionActive = false;
            ResetBleReassembler();
            try { _ = noiseCoordinator?.AbortAsync(); }
            catch { }
            sessionGate.OnDisconnected();
        }
    }

    private void HandleGattServerSubscribedClientsChanged(GattLocalCharacteristic sender)
    {
        var count = sender.SubscribedClients.Count;
        if (count == 0)
        {
            if (gattServerSessionActive)
            {
                _ = noiseCoordinator?.AbortAsync();
                activeGattClient = null;
                gattServerSessionActive = false;
                ResetBleReassembler();
                sessionGate.OnDisconnected();
                legacyPayloadWarningReported = false;
            }
        }
        else
        {
            if (socket is not null || gattTx is not null)
            {
                ReportStatus("Eine andere Bluetooth-Verbindung ist bereits aktiv. Die zusätzliche BLE-Verbindung wird nicht für Noise-Pairing verwendet.");
                return;
            }
            if (count > 1)
            {
                // Do not guess which subscribed central owns the handshake. Reject
                // the entire server-side session rather than mixing two peers.
                if (gattServerSessionActive)
                {
                    activeGattClient = null;
                    gattServerSessionActive = false;
                    ResetBleReassembler();
                    _ = noiseCoordinator?.AbortAsync();
                    sessionGate.OnDisconnected();
                }
                ReportStatus("Mehrere BLE-Geräte verbunden. Aus Sicherheitsgründen wurde die Pairing-Sitzung verworfen; nur ein Gerät gleichzeitig ist erlaubt.");
                return;
            }
            activeGattClient = sender.SubscribedClients.FirstOrDefault();
            gattServerSessionActive = activeGattClient is not null;
            if (gattServerSessionActive && activeGattClient is not null)
            {
                // GattSubscribedClient.Session and GattSession.DeviceId are not
                // guaranteed while the link is still settling. Reading them
                // unchecked threw a NullReferenceException inside the WinRT
                // callback and aborted the whole pairing session.
                string? peerId = null;
                try
                {
                    var session = activeGattClient.Session;
                    peerId = session?.DeviceId?.Id;
                }
                catch (Exception)
                {
                    peerId = null;
                }
                // Without an identifier this attempt is not rate-limited, but
                // the session still runs; Noise authentication stays mandatory.
                if (!string.IsNullOrWhiteSpace(peerId) && !PairingAttemptLimiter.TryAcquire(peerId))
                {
                    activeGattClient = null;
                    gattServerSessionActive = false;
                    ReportStatus("Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten.");
                    return;
                }
            }
            if (gattServerSessionActive)
            {
                sessionGate.OnTransportConnected();
                legacyPayloadWarningReported = false;
                _ = StartGattResponderAsync();
            }
        }
        ReportStatus(count == 0
            ? "Kein BLE-Gerät mehr verbunden"
            : "BLE-Gerät verbunden. Starte authentifizierten Noise-XX-Responder …");
    }

    private async void OnGattServerWriteRequested(
        GattLocalCharacteristic sender,
        GattWriteRequestedEventArgs args)
    {
        GattWriteRequest? request = null;
        var responded = false;
        global::Windows.Foundation.Deferral? deferral = null;
        try
        {
            if (args is null)
                return;
            deferral = args.GetDeferral();
            request = await args.GetRequestAsync();
            if (request is null)
                return;
            if (noiseCoordinator is null || activeGattClient is null)
            {
                if (request.Option == GattWriteOption.WriteWithResponse)
                    request.RespondWithProtocolError(GattProtocolError.InsufficientAuthentication);
                return;
            }

            using var reader = DataReader.FromBuffer(request.Value);
            var message = new byte[checked((int)reader.UnconsumedBufferLength)];
            reader.ReadBytes(message);
            try
            {
                if (message.Length == 0)
                    throw new InvalidDataException("BLE Noise message is empty.");
                var processing = ProcessBlePacketAsync(message);
                if (request.Option == GattWriteOption.WriteWithResponse)
                {
                    // ATT acknowledges receipt of a control message or encrypted frame, not
                    // application-level delivery. Do not hold the transaction open
                    // while the user compares the SAS dialog.
                    request.Respond();
                    responded = true;
                }
                await processing;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(message);
            }
        }
        catch (Exception ex)
        {
            if (!responded && request?.Option == GattWriteOption.WriteWithResponse)
            {
                try { request.RespondWithProtocolError(GattProtocolError.InsufficientAuthentication); }
                catch { }
            }
            ReportStatus($"BLE-Empfang fehlgeschlagen: {ex.Message}");
            _ = noiseCoordinator?.AbortAsync();
            ResetBleReassembler();
            sessionGate.OnDisconnected();
        }
        finally
        {
            if (deferral is not null)
            {
                // An async-void WinRT callback must not throw from Complete().
                try { deferral.Complete(); }
                catch { }
            }
        }
    }

    private async Task StartGattResponderAsync()
    {
        try
        {
            if (activeGattClient is null)
                return;
            if (noiseCoordinator is null)
                throw new InvalidOperationException("Rust Noise oder DPAPI-Identität ist nicht verfügbar.");
            await noiseCoordinator.StartResponderAsync();
        }
        catch (Exception ex)
        {
            ReportStatus($"BLE-Noise-Responder konnte nicht starten: {ex.Message}");
            sessionGate.OnDisconnected();
        }
    }

    // ---------------------------------------------------------------- WLAN/LAN

    private async Task EnsureLanListenerAsync()
    {
        await lanListenerLock.WaitAsync().ConfigureAwait(false);
        try
        {
            if (lanListener is not null)
                return;
            var listener = new StreamSocketListener();
            listener.ConnectionReceived += OnLanConnectionReceived;
            try
            {
                await listener.BindServiceNameAsync(LanPort.ToString(CultureInfo.InvariantCulture))
                    .AsTask().ConfigureAwait(false);
                lanListener = listener;
            }
            catch (Exception ex)
            {
                listener.ConnectionReceived -= OnLanConnectionReceived;
                try { listener.Dispose(); } catch { }
                ReportStatus($"WLAN-Empfang nicht verfügbar: {ex.Message}");
            }
        }
        finally
        {
            lanListenerLock.Release();
        }
    }

    private async void OnLanConnectionReceived(StreamSocketListener sender, StreamSocketListenerConnectionReceivedEventArgs args)
    {
        var connection = args.Socket;
        DataReader? reader = null;
        var ownershipTransferred = false;
        try
        {
            reader = new DataReader(connection.InputStream) { InputStreamOptions = InputStreamOptions.Partial };
            var loaded = await reader.LoadAsync(1).AsTask().ConfigureAwait(false);
            if (loaded == 0)
                return;
            var first = new byte[1];
            reader.ReadBytes(first);
            if (first[0] == (byte)'G')
            {
                // Discovery probes are plain HTTP-like requests. Noise handshake
                // messages always start with a length byte that is 0x00 here, so
                // real Noise connections never take this branch.
                await HandleLanDiscoveryProbeAsync(connection, reader, first).ConfigureAwait(false);
                return;
            }
            if (await TryAttachLanResponderAsync(connection, reader, first).ConfigureAwait(false))
            {
                ownershipTransferred = true;
                return;
            }
        }
        catch (Exception ex)
        {
            ReportStatus($"WLAN-Verbindung fehlgeschlagen: {ex.Message}");
        }
        finally
        {
            if (!ownershipTransferred)
            {
                try { reader?.Dispose(); } catch { }
                try { connection.Dispose(); } catch { }
            }
        }
    }

    private async Task HandleLanDiscoveryProbeAsync(StreamSocket connection, DataReader reader, byte[] first)
    {
        using var timeoutCts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
        var received = new List<byte>(first);
        var marker = new byte[] { 13, 10, 13, 10 };
        while (received.Count < 1024 && !ContainsSequence(received, marker))
        {
            var loaded = await reader.LoadAsync(256).AsTask(timeoutCts.Token).ConfigureAwait(false);
            if (loaded == 0)
                break;
            var chunk = new byte[checked((int)loaded)];
            reader.ReadBytes(chunk);
            received.AddRange(chunk);
        }
        var body = BuildLanInfoBody();
        var header = $"HTTP/1.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n";
        using var writer = new DataWriter(connection.OutputStream);
        writer.WriteBytes(Encoding.ASCII.GetBytes(header));
        writer.WriteBytes(body);
        await writer.StoreAsync().AsTask(timeoutCts.Token).ConfigureAwait(false);
        await writer.FlushAsync().AsTask(timeoutCts.Token).ConfigureAwait(false);
    }

    private async Task<bool> TryAttachLanResponderAsync(StreamSocket connection, DataReader reader, byte[] first)
    {
        if (socket is not null || gattTx is not null || gattServerSessionActive || IsConnected)
        {
            ReportStatus("WLAN-Verbindung abgelehnt: Es ist bereits ein Gerät verbunden.");
            return false;
        }
        if (!PairingAttemptLimiter.TryAcquire("lan-inbound"))
        {
            ReportStatus("Zu viele Pairing-Versuche. Bitte zehn Minuten warten.");
            return false;
        }
        try
        {
            await DisconnectAsync().ConfigureAwait(false);
            running = true;
            socket = connection;
            lanTransportActive = true;
            rfcommWriter = new DataWriter(connection.OutputStream);
            sessionGate.OnTransportConnected();
            legacyPayloadWarningReported = false;
            var coordinator = noiseCoordinator
                ?? throw new InvalidOperationException("Rust Noise oder DPAPI-Identität ist nicht verfügbar.");
            ReportStatus("WLAN-Verbindung von einem Gerät. Starte Noise-XX-Responder …");
            await coordinator.StartResponderAsync().ConfigureAwait(false);
            _ = ReadLanLoopAsync(connection, reader, first);
            return true;
        }
        catch
        {
            try { await DisconnectAsync().ConfigureAwait(false); } catch { }
            throw;
        }
    }

    private async Task ReadLanLoopAsync(StreamSocket connectedSocket, DataReader reader, byte[] initial)
    {
        try
        {
            var pending = new List<byte>(initial);
            while (running && ReferenceEquals(socket, connectedSocket))
            {
                while (pending.Count < 2)
                {
                    if (!await LoadMoreLanAsync(reader, pending).ConfigureAwait(false))
                        throw new EndOfStreamException("WLAN stream ended inside a Noise length prefix.");
                }
                var length = (pending[0] << 8) | pending[1];
                if (length == 0)
                    throw new InvalidDataException("WLAN Noise message length is invalid.");
                while (pending.Count < 2 + length)
                {
                    if (!await LoadMoreLanAsync(reader, pending).ConfigureAwait(false))
                        throw new EndOfStreamException("WLAN stream ended inside a Noise message.");
                }
                var message = new byte[length];
                pending.CopyTo(2, message, 0, length);
                pending.RemoveRange(0, 2 + length);
                try
                {
                    if (noiseCoordinator is null)
                        throw new InvalidOperationException("Noise pairing coordinator is unavailable.");
                    await noiseCoordinator.ReceiveAsync(message).ConfigureAwait(false);
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(message);
                }
            }
        }
        catch (Exception ex)
        {
            if (running && ReferenceEquals(socket, connectedSocket))
                ReportStatus($"WLAN-Noise-Verbindung beendet: {ex.Message}");
        }
        finally
        {
            try { reader.Dispose(); } catch { }
            if (ReferenceEquals(socket, connectedSocket))
            {
                await (noiseCoordinator?.AbortAsync() ?? Task.CompletedTask).ConfigureAwait(false);
                sessionGate.OnDisconnected();
                socket = null;
                lanTransportActive = false;
                rfcommWriter?.Dispose();
                rfcommWriter = null;
                connectedSocket.Dispose();
                ReportStatus("WLAN-Verbindung getrennt. Noise-Sitzung geschlossen.");
            }
        }
    }

    private static async Task<bool> LoadMoreLanAsync(DataReader reader, List<byte> pending)
    {
        var loaded = await reader.LoadAsync(64 * 1024).AsTask().ConfigureAwait(false);
        if (loaded == 0)
            return false;
        var chunk = new byte[checked((int)loaded)];
        reader.ReadBytes(chunk);
        pending.AddRange(chunk);
        CryptographicOperations.ZeroMemory(chunk);
        return true;
    }

    private static byte[] BuildLanInfoBody()
    {
        var payload = new Dictionary<string, object>
        {
            ["service"] = "ecosys-lan",
            ["version"] = 1,
            ["name"] = SanitizeDeviceName(Environment.MachineName),
            ["platform"] = "windows",
            ["port"] = LanPort
        };
        return JsonSerializer.SerializeToUtf8Bytes(payload);
    }

    private static string SanitizeDeviceName(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
            return "Ecosys-Gerät";
        var cleaned = new string(raw.Where(c => !char.IsControl(c)).ToArray()).Trim();
        if (cleaned.Length == 0)
            return "Ecosys-Gerät";
        return cleaned.Length <= 64 ? cleaned : cleaned[..64];
    }

    private static bool ContainsSequence(List<byte> buffer, byte[] sequence)
    {
        if (buffer.Count < sequence.Length)
            return false;
        for (var i = 0; i <= buffer.Count - sequence.Length; i++)
        {
            var match = true;
            for (var j = 0; j < sequence.Length; j++)
            {
                if (buffer[i + j] == sequence[j])
                    continue;
                match = false;
                break;
            }
            if (match)
                return true;
        }
        return false;
    }

    private async Task<List<BluetoothDeviceInfo>> DiscoverLanDevicesAsync(TimeSpan probeTimeout, CancellationToken cancellationToken)
    {
        var results = new List<BluetoothDeviceInfo>();
        try
        {
            var hosts = GetLocalSubnetHosts();
            if (hosts.Count == 0)
                return results;
            using var gate = new SemaphoreSlim(64, 64);
            var found = new System.Collections.Concurrent.ConcurrentDictionary<string, BluetoothDeviceInfo>(StringComparer.Ordinal);
            var tasks = hosts.Select(async host =>
            {
                await gate.WaitAsync(cancellationToken).ConfigureAwait(false);
                try
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    var device = await ProbeLanHostAsync(host, LanPort, probeTimeout, cancellationToken).ConfigureAwait(false);
                    if (device is not null)
                        found.TryAdd(device.Id, device);
                }
                catch (OperationCanceledException) { }
                catch { }
                finally
                {
                    gate.Release();
                }
            }).ToList();
            await Task.WhenAll(tasks).ConfigureAwait(false);
            results.AddRange(found.Values.OrderBy(d => d.Name, StringComparer.OrdinalIgnoreCase));
        }
        catch (OperationCanceledException) { }
        catch (Exception ex)
        {
            ReportStatus($"WLAN-Suche nicht verfügbar: {ex.Message}");
        }
        return results;
    }

    private static async Task<BluetoothDeviceInfo?> ProbeLanHostAsync(string host, int port, TimeSpan timeout, CancellationToken cancellationToken)
    {
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutCts.CancelAfter(timeout);
        try
        {
            if (!IPAddress.TryParse(host, out var address))
                return null;
            using var client = new System.Net.Sockets.TcpClient(AddressFamily.InterNetwork);
            await client.ConnectAsync(address, port, timeoutCts.Token).ConfigureAwait(false);
            using var stream = client.GetStream();
            var request = Encoding.ASCII.GetBytes("GET /ecosys/info HTTP/1.0\r\nHost: ecosys.local\r\nUser-Agent: Ecosys-LAN/1\r\n\r\n");
            await stream.WriteAsync(request.AsMemory(), timeoutCts.Token).ConfigureAwait(false);
            await stream.FlushAsync(timeoutCts.Token).ConfigureAwait(false);
            var buffer = new byte[4096];
            var total = 0;
            while (total < buffer.Length)
            {
                var read = await stream.ReadAsync(buffer.AsMemory(total, buffer.Length - total), timeoutCts.Token).ConfigureAwait(false);
                if (read <= 0)
                    break;
                total += read;
                var headerEnd = FindHeaderEnd(buffer, total);
                if (headerEnd < 0)
                    continue;
                var header = Encoding.ASCII.GetString(buffer, 0, headerEnd);
                var lines = header.Split("\r\n");
                if (lines.Length == 0 || !lines[0].StartsWith("HTTP/1.", StringComparison.Ordinal) || !lines[0].Contains(" 200", StringComparison.Ordinal))
                    return null;
                var contentLength = -1;
                foreach (var line in lines.Skip(1))
                {
                    if (!line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
                        continue;
                    if (!int.TryParse(line["Content-Length:".Length..].Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out contentLength))
                        return null;
                }
                var bodyStart = headerEnd + 4;
                if (contentLength is < 0 or > 8192)
                    return null;
                if (total < bodyStart + contentLength)
                    continue;
                var json = Encoding.UTF8.GetString(buffer, bodyStart, contentLength);
                using var document = JsonDocument.Parse(json);
                var root = document.RootElement;
                if (!root.TryGetProperty("service", out var service) || service.GetString() != "ecosys-lan")
                    return null;
                if (!root.TryGetProperty("version", out var version) || !version.TryGetInt32(out var versionValue) || versionValue != 1)
                    return null;
                if (!root.TryGetProperty("port", out var remotePortElement) || !remotePortElement.TryGetInt32(out var remotePort))
                    return null;
                if (remotePort is < 1 or > 65535)
                    return null;
                var name = root.TryGetProperty("name", out var nameElement) ? nameElement.GetString() : null;
                return new BluetoothDeviceInfo(
                    $"lan:{host}:{remotePort}",
                    SanitizeDeviceName(name),
                    "WLAN · schnelles lokales Netz");
            }
            return null;
        }
        catch
        {
            return null;
        }
    }

    private static int FindHeaderEnd(byte[] buffer, int length)
    {
        for (var i = 0; i + 3 < length; i++)
        {
            if (buffer[i] == 13 && buffer[i + 1] == 10 && buffer[i + 2] == 13 && buffer[i + 3] == 10)
                return i;
        }
        return -1;
    }

    private static List<string> GetLocalSubnetHosts()
    {
        var candidates = new List<(int Priority, uint Network, uint Broadcast, uint Self)>();
        NetworkInterface[] interfaces;
        try
        {
            interfaces = NetworkInterface.GetAllNetworkInterfaces();
        }
        catch
        {
            return new List<string>();
        }
        foreach (var nic in interfaces)
        {
            if (nic.OperationalStatus != OperationalStatus.Up)
                continue;
            if (nic.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel)
                continue;
            IPInterfaceProperties properties;
            try
            {
                properties = nic.GetIPProperties();
            }
            catch
            {
                continue;
            }
            var hasGateway = properties.GatewayAddresses.Any(g =>
                g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any));
            var isPhysical = nic.NetworkInterfaceType is NetworkInterfaceType.Wireless80211 or NetworkInterfaceType.Ethernet;
            // Prefer Wi-Fi/Ethernet over VPN and virtual adapters so they cannot
            // push the real LAN subnet out of the four probed candidates.
            var priority = isPhysical ? (hasGateway ? 0 : 1) : (hasGateway ? 2 : 3);
            foreach (var unicast in properties.UnicastAddresses)
            {
                if (unicast.Address.AddressFamily != AddressFamily.InterNetwork || unicast.IPv4Mask is null)
                    continue;
                var bytes = unicast.Address.GetAddressBytes();
                if (bytes[0] == 127 || (bytes[0] == 169 && bytes[1] == 254))
                    continue;
                var maskBytes = unicast.IPv4Mask.GetAddressBytes();
                if (bytes.Length != 4 || maskBytes.Length != 4)
                    continue;
                var ip = ((uint)bytes[0] << 24) | ((uint)bytes[1] << 16) | ((uint)bytes[2] << 8) | bytes[3];
                var mask = ((uint)maskBytes[0] << 24) | ((uint)maskBytes[1] << 16) | ((uint)maskBytes[2] << 8) | maskBytes[3];
                if (mask == 0)
                    continue;
                var network = ip & mask;
                var broadcast = network | ~mask;
                candidates.Add((priority, network, broadcast, ip));
            }
        }
        var hosts = new List<string>();
        var seen = new HashSet<uint>();
        foreach (var candidate in candidates.OrderBy(c => c.Priority).Take(4))
        {
            var start = candidate.Network + 1;
            var end = candidate.Broadcast - 1;
            if (candidate.Broadcast <= candidate.Network + 1 || end < start)
                continue;
            if ((ulong)end - start > 253)
            {
                var baseAddress = candidate.Self & 0xFFFFFF00u;
                start = baseAddress + 1;
                end = baseAddress + 254;
            }
            for (var address = start; address <= end; address++)
            {
                if (address == candidate.Self)
                    continue;
                if (!seen.Add(address))
                    continue;
                hosts.Add($"{(address >> 24) & 0xFF}.{(address >> 16) & 0xFF}.{(address >> 8) & 0xFF}.{address & 0xFF}");
                if (hosts.Count >= 508)
                    return hosts;
            }
        }
        return hosts;
    }

    /// <summary>
    /// Starts the BLE GATT peripheral (and its advertisement) without running a
    /// device scan, so a browser on /web can connect to this PC directly.
    /// </summary>
    public async Task EnsureBleAdvertisingAsync(CancellationToken cancellationToken = default)
    {
        running = true;
        await EnsureGattServerAsync().ConfigureAwait(false);
    }

    /// <summary>Scans exactly one path. Bluetooth and network results are never mixed.</summary>
    public Task<IReadOnlyList<BluetoothDeviceInfo>> ScanAsync(TransportKind path, CancellationToken cancellationToken = default) =>
        path == TransportKind.Network
            ? ScanLanAsync(cancellationToken)
            : ScanBluetoothAsync(cancellationToken);

    private async Task<IReadOnlyList<BluetoothDeviceInfo>> ScanLanAsync(CancellationToken cancellationToken)
    {
        running = true;
        await EnsureLanListenerAsync();
        ReportStatus("Suche nach Ecosys-Geräten im lokalen Netzwerk …");
        var result = await DiscoverLanDevicesAsync(TimeSpan.FromMilliseconds(450), cancellationToken)
            .ConfigureAwait(false);
        DevicesChanged?.Invoke(this, new DeviceScanResult(TransportKind.Network, result));
        ReportStatus(result.Count == 0
            ? "Keine Ecosys-Geräte im lokalen Netzwerk gefunden"
            : $"{result.Count} Ecosys-Gerät{(result.Count == 1 ? "" : "e")} im lokalen Netzwerk gefunden");
        return result;
    }

    private async Task<IReadOnlyList<BluetoothDeviceInfo>> ScanBluetoothAsync(CancellationToken cancellationToken)
    {
        running = true;
        await EnsureGattServerAsync();
        // Keep the LAN listener available for inbound connections, but only
        // return devices found through Bluetooth in this scan.
        await EnsureLanListenerAsync();
        ReportStatus("Suche nach Ecosys-Geräten über Bluetooth …");

        var classicSelector = RfcommDeviceService.GetDeviceSelector(
            RfcommServiceId.FromUuid(BluetoothTransportUuids.ServiceUuid));
        var bleSelector = GattDeviceService.GetDeviceSelectorFromUuid(
            BluetoothTransportUuids.BleServiceUuid);

        var classic = await DeviceInformation.FindAllAsync(classicSelector).AsTask(cancellationToken);
        var ble = await DeviceInformation.FindAllAsync(bleSelector).AsTask(cancellationToken);
        // The GATT service selectors only return devices Windows already knows or
        // has cached. An unpaired iPhone is only visible through an active BLE
        // advertisement watcher, so discover nearby advertisers as well.
        var advertised = await DiscoverBleAdvertisementsAsync(TimeSpan.FromSeconds(2.5), cancellationToken)
            .ConfigureAwait(false);
        var cachedBleAddresses = new HashSet<ulong>();
        foreach (var device in ble)
        {
            if (TryGetRemoteBluetoothAddress(device.Id, out var address))
                cachedBleAddresses.Add(address);
        }

        // Both selectors are scoped to the private Ecosys RFCOMM/BLE service UUIDs.
        // Keep identities distinct: two devices may legitimately share a display name.
        var result = classic
            .Select(device => new BluetoothDeviceInfo(
                "rfcomm:" + device.Id,
                string.IsNullOrWhiteSpace(device.Name) ? "Ecosys-Gerät" : device.Name,
                "Bluetooth Classic · RFCOMM"))
            .Concat(ble.Select(device => new BluetoothDeviceInfo(
                "gatt:" + device.Id,
                string.IsNullOrWhiteSpace(device.Name) ? "Ecosys-BLE-Gerät" : device.Name,
                "Bluetooth Low Energy")))
            .Concat(advertised
                .Where(pair => !cachedBleAddresses.Contains(pair.Key))
                .Select(pair => new BluetoothDeviceInfo(
                    "ble:" + pair.Key.ToString("X12", CultureInfo.InvariantCulture),
                    pair.Value,
                    "Bluetooth Low Energy · in der Nähe")))
            .GroupBy(device => device.Id, StringComparer.OrdinalIgnoreCase)
            .Select(group => group.First())
            .ToList();

        DevicesChanged?.Invoke(this, new DeviceScanResult(TransportKind.Bluetooth, result));
        ReportStatus(result.Count == 0
            ? "Keine Ecosys-Geräte über Bluetooth gefunden"
            : $"{result.Count} Ecosys-Gerät{(result.Count == 1 ? "" : "e")} über Bluetooth gefunden");

        return result;
    }

    private async Task<Dictionary<ulong, string>> DiscoverBleAdvertisementsAsync(
        TimeSpan duration, CancellationToken cancellationToken)
    {
        var found = new Dictionary<ulong, string>();
        var gate = new object();
        var watcher = new BluetoothLEAdvertisementWatcher
        {
            ScanningMode = BluetoothLEScanningMode.Active
        };
        watcher.Received += (_, args) =>
        {
            try
            {
                var advertisement = args.Advertisement;
                var matchesService = advertisement.ServiceUuids.Any(uuid => uuid == BluetoothTransportUuids.BleServiceUuid);
                var localName = advertisement.LocalName?.Trim();
                var matchesName = string.Equals(localName, "Ecosys", StringComparison.OrdinalIgnoreCase);
                if (!matchesService && !matchesName)
                    return;
                lock (gate)
                {
                    if (!found.TryGetValue(args.BluetoothAddress, out var existing) ||
                        string.IsNullOrWhiteSpace(existing) ||
                        (existing == "Ecosys-BLE-Gerät" && !string.IsNullOrWhiteSpace(localName)))
                    {
                        found[args.BluetoothAddress] = string.IsNullOrWhiteSpace(localName)
                            ? "Ecosys-BLE-Gerät"
                            : localName!;
                    }
                }
            }
            catch
            {
                // A malformed advertisement must never abort discovery.
            }
        };
        try
        {
            watcher.Start();
        }
        catch (Exception ex)
        {
            ReportStatus($"BLE-Suche nicht verfügbar: {ex.Message}");
            lock (gate) { return new Dictionary<ulong, string>(found); }
        }
        try
        {
            await Task.Delay(duration, cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            // Return what was found so far when the caller cancels.
        }
        finally
        {
            try { watcher.Stop(); } catch { }
        }
        lock (gate)
        {
            return new Dictionary<ulong, string>(found);
        }
    }

    private static bool TryGetRemoteBluetoothAddress(string deviceId, out ulong address)
    {
        address = 0;
        var separator = deviceId.LastIndexOf('-');
        if (separator < 0)
            return false;
        var suffix = deviceId[(separator + 1)..].Replace(":", string.Empty).Replace("-", string.Empty);
        if (suffix.Length != 12)
            return false;
        return ulong.TryParse(suffix, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out address);
    }

    public async Task ConnectAsync(BluetoothDeviceInfo deviceInfo, CancellationToken cancellationToken = default)
    {
        await DisconnectAsync();
        if (!PairingAttemptLimiter.TryAcquire(deviceInfo.Id))
            throw new InvalidOperationException("Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten.");

        running = true;

        try
        {
            if (deviceInfo.Id.StartsWith("lan:", StringComparison.Ordinal))
            {
                await ConnectLanAsync(deviceInfo, cancellationToken);
                return;
            }
            if (deviceInfo.Id.StartsWith("gatt:", StringComparison.Ordinal) ||
                deviceInfo.Id.StartsWith("ble:", StringComparison.Ordinal))
            {
                await ConnectBleAsync(deviceInfo, cancellationToken);
                return;
            }

            await ConnectRfcommAsync(deviceInfo, cancellationToken);
        }
        catch
        {
            // A failed partial connection must never leave the transport gate open
            // or retain a stale socket/GATT session for the next attempt.
            await DisconnectAsync();
            throw;
        }
    }

    private async Task ConnectLanAsync(BluetoothDeviceInfo deviceInfo, CancellationToken cancellationToken)
    {
        var suffix = deviceInfo.Id["lan:".Length..];
        var separator = suffix.LastIndexOf(':');
        if (separator <= 0 ||
            !int.TryParse(suffix[(separator + 1)..], NumberStyles.None, CultureInfo.InvariantCulture, out var port) ||
            port is < 1 or > 65535)
            throw new InvalidOperationException("Die WLAN-Adresse des Geräts ist ungültig.");
        var host = suffix[..separator];
        if (!IPAddress.TryParse(host, out var address) || address.AddressFamily != AddressFamily.InterNetwork)
            throw new InvalidOperationException("Die WLAN-Adresse des Geräts ist ungültig.");
        ReportStatus($"Verbinde per WLAN mit {deviceInfo.Name} …");
        socket = new StreamSocket();
        lanTransportActive = true;
        using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        connectCts.CancelAfter(TimeSpan.FromSeconds(8));
        try
        {
            await socket.ConnectAsync(new global::Windows.Networking.HostName(address.ToString()), port.ToString(CultureInfo.InvariantCulture))
                .AsTask(connectCts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            socket.Dispose();
            socket = null;
            lanTransportActive = false;
            throw new TimeoutException("Die WLAN-Verbindung konnte innerhalb von 8 Sekunden nicht aufgebaut werden.");
        }
        catch
        {
            lanTransportActive = false;
            throw;
        }
        var connectedSocket = socket;
        if (connectedSocket is null)
        {
            lanTransportActive = false;
            throw new InvalidOperationException("Die WLAN-Verbindung wurde nicht aufgebaut.");
        }
        sessionGate.OnTransportConnected();
        legacyPayloadWarningReported = false;
        if (noiseCoordinator is null)
            throw new InvalidOperationException("Rust Noise oder DPAPI-Identität ist nicht verfügbar.");
        rfcommWriter = new DataWriter(connectedSocket.OutputStream);
        ReportStatus($"WLAN verbunden mit {deviceInfo.Name}. Starte Noise-XX-Initiator …");
        _ = ReadLoopAsync(connectedSocket);
        await noiseCoordinator.StartInitiatorAsync(cancellationToken).ConfigureAwait(false);
    }

    private async Task ConnectRfcommAsync(BluetoothDeviceInfo deviceInfo, CancellationToken cancellationToken)
    {
        var id = deviceInfo.Id["rfcomm:".Length..];
        ReportStatus($"Verbinde mit {deviceInfo.Name} …");

        var service = await RfcommDeviceService.FromIdAsync(id);
        if (service is null)
            throw new InvalidOperationException("Der Bluetooth-Dienst ist nicht mehr verfügbar.");

        var access = await service.RequestAccessAsync();
        if (access != DeviceAccessStatus.Allowed)
            throw new UnauthorizedAccessException(
                $"Windows hat den Zugriff auf den Bluetooth-Dienst nicht freigegeben ({access}).");

        socket = new StreamSocket();
        using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        connectCts.CancelAfter(TimeSpan.FromSeconds(15));

        try
        {
            await socket.ConnectAsync(service.ConnectionHostName, service.ConnectionServiceName)
                .AsTask(connectCts.Token);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            socket.Dispose();
            socket = null;
            throw new TimeoutException("Die Bluetooth-Verbindung konnte innerhalb von 15 Sekunden nicht aufgebaut werden.");
        }

        var connectedSocket = socket;
        if (connectedSocket is null)
            throw new InvalidOperationException("Die Bluetooth-Verbindung wurde nicht aufgebaut.");

        sessionGate.OnTransportConnected();
        legacyPayloadWarningReported = false;
        if (noiseCoordinator is null)
            throw new InvalidOperationException("Rust Noise oder DPAPI-Identität ist nicht verfügbar.");
        rfcommWriter = new DataWriter(connectedSocket.OutputStream);
        ReportStatus($"Verbunden mit {deviceInfo.Name}. Starte Noise-XX-Initiator …");
        _ = ReadLoopAsync(connectedSocket);
        await noiseCoordinator.StartInitiatorAsync(cancellationToken).ConfigureAwait(false);
    }

    private async Task ConnectBleAsync(BluetoothDeviceInfo deviceInfo, CancellationToken cancellationToken)
    {
        ReportStatus($"Verbinde per BLE mit {deviceInfo.Name} …");

        if (deviceInfo.Id.StartsWith("ble:", StringComparison.Ordinal))
        {
            // A device found through the advertisement watcher may not be paired
            // or cached yet. Connect by Bluetooth address and resolve the service.
            var addressText = deviceInfo.Id["ble:".Length..];
            if (!ulong.TryParse(addressText, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var address))
                throw new InvalidOperationException("Die BLE-Adresse des Geräts ist ungültig.");
            bleDevice = await BluetoothLEDevice.FromBluetoothAddressAsync(address);
            if (bleDevice is null)
                throw new InvalidOperationException("Das BLE-Gerät ist nicht mehr in der Nähe.");
            var servicesResult = await bleDevice.GetGattServicesForUuidAsync(
                BluetoothTransportUuids.BleServiceUuid, BluetoothCacheMode.Uncached);
            if (servicesResult.Status != GattCommunicationStatus.Success || servicesResult.Services.Count == 0)
                throw new InvalidOperationException(
                    $"Der Ecosys-BLE-Dienst wurde nicht gefunden ({servicesResult.Status}).");
            gattService = servicesResult.Services[0];
        }
        else
        {
            var id = deviceInfo.Id["gatt:".Length..];
            // Force a fresh GATT lookup: Windows can keep stale service/characteristic
            // metadata between scans, which makes valid peer services appear missing.
            gattService = await GattDeviceService.FromIdAsync(id, GattSharingMode.Exclusive);
        }
        if (gattService is null)
            throw new InvalidOperationException("Der Ecosys-BLE-Dienst ist nicht mehr verfügbar.");

        var access = await gattService.RequestAccessAsync();
        if (access != DeviceAccessStatus.Allowed)
            throw new UnauthorizedAccessException(
                $"Windows hat den Zugriff auf den BLE-Dienst nicht freigegeben ({access}).");

        var characteristicsResult = await gattService.GetCharacteristicsAsync(BluetoothCacheMode.Uncached);
        if (characteristicsResult.Status != GattCommunicationStatus.Success)
            throw new InvalidOperationException(
                $"Windows konnte die BLE-Characteristics nicht lesen ({characteristicsResult.Status}).");

        var characteristics = characteristicsResult.Characteristics;
        gattTx = characteristics.FirstOrDefault(c => c.Uuid == BluetoothTransportUuids.BleTxUuid);
        gattRx = characteristics.FirstOrDefault(c => c.Uuid == BluetoothTransportUuids.BleRxUuid);

        if (gattTx is null)
            throw new InvalidOperationException(
                $"Der Ecosys-BLE-Dienst wurde gefunden, aber TX ({BluetoothTransportUuids.BleTxUuid}) fehlt. " +
                $"Gefundene Characteristics: {string.Join(", ", characteristics.Select(c => c.Uuid))}");

        if (gattRx is null)
            throw new InvalidOperationException("Der Ecosys-BLE-RX-Notify-Kanal fehlt.");
        gattRx.ValueChanged += OnBleValueChanged;
        var notifyStatus = await gattRx.WriteClientCharacteristicConfigurationDescriptorAsync(
            GattClientCharacteristicConfigurationDescriptorValue.Notify);
        if (notifyStatus != GattCommunicationStatus.Success)
            throw new IOException($"BLE-Benachrichtigungen konnten nicht aktiviert werden ({notifyStatus}).");

        sessionGate.OnTransportConnected();
        legacyPayloadWarningReported = false;
        if (noiseCoordinator is null)
            throw new InvalidOperationException("Rust Noise oder DPAPI-Identität ist nicht verfügbar.");
        ReportStatus($"BLE verbunden mit {deviceInfo.Name}. Starte Noise-XX-Initiator …");
        await noiseCoordinator.StartInitiatorAsync(cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Legacy plaintext/string API stays disabled; use SendSecurePayloadAsync.</summary>
    public Task SendAsync(string message, CancellationToken cancellationToken = default) =>
        Task.FromException(new InvalidOperationException(SecureSessionGate.BlockedReason));

    /// <summary>Sends one opaque payload inside a Rust-authenticated Noise frame.</summary>
    public Task SendSecureTextAsync(ReadOnlyMemory<byte> payload, string messageId, CancellationToken cancellationToken = default)
    {
        if (payload.Length + 18 > MaximumSecurePayloadBytes)
            throw new InvalidDataException("Application payload exceeds the active Bluetooth frame limit.");
        if (!sessionGate.CanExchangeApplicationData)
            throw new InvalidOperationException(SecureSessionGate.BlockedReason);
        var coordinator = noiseCoordinator ?? throw new InvalidOperationException("Noise coordinator is unavailable.");
        return coordinator.SendApplicationPayloadAsync(payload, cancellationToken, messageId);
    }

    public Task SendSecurePayloadAsync(ReadOnlyMemory<byte> payload, CancellationToken cancellationToken = default)
    {
        if (payload.Length + 18 > MaximumSecurePayloadBytes)
            throw new InvalidDataException("Application payload exceeds the active Bluetooth frame limit.");
        if (!sessionGate.CanExchangeApplicationData)
            throw new InvalidOperationException(
                sessionGate.State == SecureSessionGate.SessionState.Authenticated
                    ? SecureSessionGate.FramesNotReadyReason
                    : SecureSessionGate.BlockedReason);
        var coordinator = noiseCoordinator ?? throw new InvalidOperationException("Noise coordinator is unavailable.");
        return coordinator.SendApplicationPayloadAsync(payload, cancellationToken);
    }

    public async Task DisconnectAsync()
    {
        running = false;
        await (noiseCoordinator?.AbortAsync() ?? Task.CompletedTask).ConfigureAwait(false);
        rfcommWriter?.Dispose();
        rfcommWriter = null;
        activeGattClient = null;
        gattServerSessionActive = false;
        lanTransportActive = false;

        if (gattRx is not null)
        {
            gattRx.ValueChanged -= OnBleValueChanged;
            try
            {
                await gattRx.WriteClientCharacteristicConfigurationDescriptorAsync(
                    GattClientCharacteristicConfigurationDescriptorValue.None);
            }
            catch
            {
                // The peer may already be gone.
            }
        }

        gattTx = null;
        gattRx = null;
        ResetBleReassembler();
        sessionGate.OnDisconnected();
        Disconnected?.Invoke(this, EventArgs.Empty);
        legacyPayloadWarningReported = false;
        gattService?.Dispose();
        gattService = null;
        bleDevice?.Dispose();
        bleDevice = null;

        socket?.Dispose();
        socket = null;
    }

    private void OnBleValueChanged(GattCharacteristic sender, GattValueChangedEventArgs args)
    {
        try
        {
            if (noiseCoordinator is null)
            {
                ReportUntrustedPayload();
                return;
            }
            using var reader = DataReader.FromBuffer(args.CharacteristicValue);
            var message = new byte[checked((int)reader.UnconsumedBufferLength)];
            reader.ReadBytes(message);
            _ = ReceiveBleMessageAsync(message);
        }
        catch (Exception ex)
        {
            // A WinRT callback must never throw into the OS event thread.
            ReportStatus($"BLE-Frame konnte nicht gelesen werden: {ex.Message}");
            ResetBleReassembler();
            sessionGate.OnDisconnected();
            _ = noiseCoordinator?.AbortAsync();
        }
    }

    private async Task ReceiveBleMessageAsync(byte[] message)
    {
        try
        {
            await ProcessBlePacketAsync(message).ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            ReportStatus($"BLE-Frame oder Noise-Nachricht ungültig: {ex.Message}");
            sessionGate.OnDisconnected();
            CloseActiveTransport();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(message);
        }
    }

    /// <summary>
    /// Feeds one BLE packet into Noise. Before authentication packets are raw
    /// handshake/confirmation messages; afterwards they are ordered fragments
    /// that must reassemble to exactly one encrypted frame before decryption.
    /// </summary>
    private async Task ProcessBlePacketAsync(byte[] packet)
    {
        await bleReceiveLock.WaitAsync().ConfigureAwait(false);
        try
        {
            var coordinator = noiseCoordinator
                ?? throw new InvalidOperationException("Noise coordinator is unavailable.");
            // Handshake control messages and encrypted application frames use the
            // same shared Rust BLE framing. Reassemble first, then hand the complete
            // Noise message to the coordinator; never feed raw fragments to Noise.
            bleReassembler ??= new NativeNoise.BleFrameReassembler();
            var message = bleReassembler.Push(packet);
            if (message is null)
                return;
            try
            {
                await coordinator.ReceiveAsync(message).ConfigureAwait(false);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(message);
            }
        }
        finally
        {
            bleReceiveLock.Release();
        }
    }

    private async Task ReadLoopAsync(StreamSocket connectedSocket)
    {
        using var reader = new DataReader(connectedSocket.InputStream)
        {
            InputStreamOptions = InputStreamOptions.Partial
        };

        try
        {
            while (running && ReferenceEquals(socket, connectedSocket))
            {
                var prefix = new byte[2];
                if (!await ReadExactAsync(reader, prefix, CancellationToken.None).ConfigureAwait(false))
                    break;
                var length = RfcommNoiseFraming.DecodeLength(prefix);

                var message = new byte[length];
                try
                {
                    if (!await ReadExactAsync(reader, message, CancellationToken.None).ConfigureAwait(false))
                        throw new EndOfStreamException("RFCOMM stream ended inside a Noise message.");
                    if (noiseCoordinator is null)
                        throw new InvalidOperationException("Noise pairing coordinator is unavailable.");
                    await noiseCoordinator.ReceiveAsync(message).ConfigureAwait(false);
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(message);
                    CryptographicOperations.ZeroMemory(prefix);
                }
            }
        }
        catch (Exception ex)
        {
            if (running && ReferenceEquals(socket, connectedSocket))
                ReportStatus($"Noise-Verbindung beendet: {ex.Message}");
        }
        finally
        {
            if (ReferenceEquals(socket, connectedSocket))
            {
                await (noiseCoordinator?.AbortAsync() ?? Task.CompletedTask).ConfigureAwait(false);
                sessionGate.OnDisconnected();
                socket = null;
                lanTransportActive = false;
                rfcommWriter?.Dispose();
                rfcommWriter = null;
                connectedSocket.Dispose();
                ReportStatus("Verbindung getrennt. Noise-Sitzung geschlossen.");
            }
        }
    }

    private static async Task<bool> ReadExactAsync(DataReader reader, byte[] destination, CancellationToken cancellationToken)
    {
        var offset = 0;
        while (offset < destination.Length)
        {
            var loaded = await reader.LoadAsync((uint)(destination.Length - offset))
                .AsTask(cancellationToken).ConfigureAwait(false);
            if (loaded == 0)
                return offset == 0 ? false : throw new EndOfStreamException("RFCOMM stream ended inside a message.");
            var chunk = new byte[checked((int)loaded)];
            reader.ReadBytes(chunk);
            chunk.CopyTo(destination, offset);
            CryptographicOperations.ZeroMemory(chunk);
            offset += (int)loaded;
        }
        return true;
    }

    public async ValueTask DisposeAsync()
    {
        running = false;
        if (lanListener is not null)
        {
            lanListener.ConnectionReceived -= OnLanConnectionReceived;
            try { lanListener.Dispose(); } catch { }
            lanListener = null;
        }
        lanTransportActive = false;
        var coordinator = noiseCoordinator;
        noiseCoordinator = null;
        if (coordinator is not null)
        {
            // Wait for an in-flight handshake or receive before freeing native handles.
            try { await coordinator.AbortAsync(); } catch { }
            coordinator.Dispose();
        }
        rfcommWriter?.Dispose();
        rfcommWriter = null;
        activeGattClient = null;
        gattServerSessionActive = false;
        sessionGate.OnDisconnected();
        if (gattServerTx is not null)
            gattServerTx.WriteRequested -= OnGattServerWriteRequested;
        if (gattServerRx is not null)
            gattServerRx.SubscribedClientsChanged -= OnGattServerSubscribedClientsChanged;
        try
        {
            gattServer?.StopAdvertising();
            discoveryPublisher?.Stop();
        }
        catch
        {
            // Shutdown is best effort.
        }

        discoveryPublisher = null;
        gattServer = null;
        gattServerTx = null;
        gattServerRx = null;
        ResetBleReassembler();
        if (gattRx is not null)
            gattRx.ValueChanged -= OnBleValueChanged;
        gattRx = null;
        gattTx = null;
        gattService?.Dispose();
        gattService = null;
        bleDevice?.Dispose();
        bleDevice = null;
        socket?.Dispose();
        socket = null;
    }
}

internal static class BluetoothTransportUuids
{
    public static readonly Guid ServiceUuid =
        Guid.Parse("6e6f4d4f-0001-4d4f-4d4f-45434f595300");

    public static readonly Guid BleServiceUuid =
        Guid.Parse("6e6f4d4f-0002-4d4f-4d4f-45434f595300");

    public static readonly Guid BleTxUuid =
        Guid.Parse("6e6f4d4f-0003-4d4f-4d4f-45434f595300");

    public static readonly Guid BleRxUuid =
        Guid.Parse("6e6f4d4f-0004-4d4f-4d4f-45434f595300");
}

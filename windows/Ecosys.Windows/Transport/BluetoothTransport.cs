using Ecosys.Windows.Security;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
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

    public bool CanExchangeApplicationData => sessionGate.CanExchangeApplicationData;
    public bool CanSendSecurePayload => sessionGate.CanExchangeApplicationData && noiseCoordinator?.IsAuthenticated == true;
    /// <summary>Envelope limit for both RFCOMM and fragmented BLE application frames.</summary>
    public int MaximumSecurePayloadBytes => 60 * 1024;
    public bool IsBleConnection => gattTx is not null || (gattServerRx is not null && activeGattClient is not null);
    public SecureSessionGate.SessionState SecurityState => sessionGate.State;

    public event EventHandler<string>? StatusChanged;
    public event EventHandler<string>? MessageReceived;
    /// <summary>Authenticated plaintext; consume synchronously and never retain the memory.</summary>
    public event Action<ReadOnlyMemory<byte>>? SecurePayloadReceived;
    public event EventHandler<IReadOnlyList<BluetoothDeviceInfo>>? DevicesChanged;

    public bool IsConnected =>
        gattTx is not null ||
        socket is not null ||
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
            ReportStatus("Noise XX authentifiziert · verschlüsselte App-Frames über Bluetooth bereit.");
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
        ResetBleReassembler();
        sessionGate.OnDisconnected();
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

        throw new IOException("Kein aktiver Bluetooth-Kanal für Noise-Nachrichten.");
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

    public async Task<IReadOnlyList<BluetoothDeviceInfo>> ScanAsync(CancellationToken cancellationToken = default)
    {
        running = true;
        await EnsureGattServerAsync();
        ReportStatus("Bluetooth-Geräte werden gesucht …");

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

        DevicesChanged?.Invoke(this, result);
        ReportStatus(result.Count == 0
            ? "Keine Ecosys-Geräte gefunden"
            : $"{result.Count} Ecosys-Gerät{(result.Count == 1 ? "" : "e")} gefunden");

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
                ReportStatus($"RFCOMM-Noise-Verbindung beendet: {ex.Message}");
        }
        finally
        {
            if (ReferenceEquals(socket, connectedSocket))
            {
                await (noiseCoordinator?.AbortAsync() ?? Task.CompletedTask).ConfigureAwait(false);
                sessionGate.OnDisconnected();
                socket = null;
                rfcommWriter?.Dispose();
                rfcommWriter = null;
                connectedSocket.Dispose();
                ReportStatus("Bluetooth-Verbindung getrennt. Noise-Sitzung geschlossen.");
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

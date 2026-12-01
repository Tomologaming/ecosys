using Ecosys.Windows.Security;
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
    private GattCharacteristic? gattTx;
    private GattCharacteristic? gattRx;
    private GattServiceProvider? gattServer;
    private GattLocalCharacteristic? gattServerTx;
    private GattLocalCharacteristic? gattServerRx;
    private BluetoothLEAdvertisementPublisher? discoveryPublisher;
    private readonly SecureSessionGate sessionGate = new();
    private bool running;
    private bool legacyPayloadWarningReported;

    public bool CanExchangeApplicationData => sessionGate.CanExchangeApplicationData;

    public event EventHandler<string>? StatusChanged;
    public event EventHandler<string>? MessageReceived;
    public event EventHandler<IReadOnlyList<BluetoothDeviceInfo>>? DevicesChanged;

    public bool IsConnected =>
        gattTx is not null ||
        socket is not null ||
        (gattServerRx is not null && gattServerRx.SubscribedClients.Count > 0);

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
            gattServer = null;
            gattServerTx = null;
            gattServerRx = null;
            ReportStatus($"BLE-Server konnte nicht gestartet werden: {ex.Message}");
        }
    }

    private void OnGattServerSubscribedClientsChanged(GattLocalCharacteristic sender, object args)
    {
        var count = sender.SubscribedClients.Count;
        if (count == 0)
        {
            sessionGate.OnDisconnected();
            legacyPayloadWarningReported = false;
        }
        else
        {
            sessionGate.OnTransportConnected();
            legacyPayloadWarningReported = false;
        }
        ReportStatus(count == 0
            ? "Kein BLE-Gerät mehr verbunden"
            : $"{count} BLE-Gerät{(count == 1 ? "" : "e")} verbunden. {SecureSessionGate.BlockedReason}");
    }

    private async void OnGattServerWriteRequested(
        GattLocalCharacteristic sender,
        GattWriteRequestedEventArgs args)
    {
        var deferral = args.GetDeferral();
        try
        {
            var request = await args.GetRequestAsync();
            if (request is null)
                return;

            ReportUntrustedPayload();

            // Explicitly reject a write that is not part of an authenticated
            // Noise session, instead of acknowledging discarded app data.
            if (request.Option == GattWriteOption.WriteWithResponse)
                request.RespondWithProtocolError(GattProtocolError.InsufficientAuthentication);
        }
        catch (Exception ex)
        {
            // Completing the deferral without Respond() answers the write with an error.
            ReportStatus($"BLE-Empfang fehlgeschlagen: {ex.Message}");
        }
        finally
        {
            deferral.Complete();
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
            .GroupBy(device => device.Id, StringComparer.OrdinalIgnoreCase)
            .Select(group => group.First())
            .ToList();

        DevicesChanged?.Invoke(this, result);
        ReportStatus(result.Count == 0
            ? "Keine Ecosys-Geräte gefunden"
            : $"{result.Count} Ecosys-Gerät{(result.Count == 1 ? "" : "e")} gefunden");

        return result;
    }

    public async Task ConnectAsync(BluetoothDeviceInfo deviceInfo, CancellationToken cancellationToken = default)
    {
        await DisconnectAsync();
        running = true;

        try
        {
            if (deviceInfo.Id.StartsWith("gatt:", StringComparison.Ordinal))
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
        ReportStatus($"Verbunden mit {deviceInfo.Name}. {SecureSessionGate.BlockedReason}");

        _ = ReadLoopAsync(connectedSocket);
    }

    private async Task ConnectBleAsync(BluetoothDeviceInfo deviceInfo, CancellationToken cancellationToken)
    {
        var id = deviceInfo.Id["gatt:".Length..];
        ReportStatus($"Verbinde per BLE mit {deviceInfo.Name} …");

        // Force a fresh GATT lookup: Windows can keep stale service/characteristic
        // metadata between scans, which makes valid peer services appear missing.
        gattService = await GattDeviceService.FromIdAsync(id, GattSharingMode.Exclusive);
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

        if (gattRx is not null)
        {
            gattRx.ValueChanged += OnBleValueChanged;
            var notifyStatus = await gattRx.WriteClientCharacteristicConfigurationDescriptorAsync(
                GattClientCharacteristicConfigurationDescriptorValue.Notify);
            if (notifyStatus != GattCommunicationStatus.Success)
                ReportStatus($"BLE verbunden, Benachrichtigungen konnten nicht aktiviert werden ({notifyStatus}).");
        }

        sessionGate.OnTransportConnected();
        legacyPayloadWarningReported = false;
        ReportStatus($"Verbunden mit {deviceInfo.Name}. {SecureSessionGate.BlockedReason}");
    }

    public Task SendAsync(string message, CancellationToken cancellationToken = default)
    {
        var reason = !sessionGate.CanExchangeApplicationData
            ? SecureSessionGate.BlockedReason
            : "Der verschlüsselte Ecosys-Frame-Writer ist noch nicht integriert.";
        return Task.FromException(new InvalidOperationException(reason));
    }

    public async Task DisconnectAsync()
    {
        running = false;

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
        sessionGate.OnDisconnected();
        legacyPayloadWarningReported = false;
        gattService?.Dispose();
        gattService = null;

        socket?.Dispose();
        socket = null;
    }

    private void OnBleValueChanged(GattCharacteristic sender, GattValueChangedEventArgs args)
    {
        ReportUntrustedPayload();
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
                var loaded = await reader.LoadAsync(4096);
                if (loaded == 0)
                    break;

                // Consume bytes without accumulating lines or allocating payload buffers.
                for (var index = 0u; index < loaded; index++)
                    _ = reader.ReadByte();

                ReportUntrustedPayload();
            }
        }
        catch (Exception ex)
        {
            if (running && ReferenceEquals(socket, connectedSocket))
                ReportStatus($"Bluetooth-Verbindung beendet: {ex.Message}");
        }
        finally
        {
            // Do not tear down a newer connection if an older read loop finishes late.
            if (ReferenceEquals(socket, connectedSocket))
            {
                sessionGate.OnDisconnected();
                socket = null;
                connectedSocket.Dispose();
                ReportStatus("Bluetooth-Verbindung getrennt. Sicherer Kanal geschlossen.");
            }
        }
    }

    public ValueTask DisposeAsync()
    {
        running = false;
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
        if (gattRx is not null)
            gattRx.ValueChanged -= OnBleValueChanged;
        gattRx = null;
        gattTx = null;
        gattService?.Dispose();
        gattService = null;
        socket?.Dispose();
        socket = null;
        return ValueTask.CompletedTask;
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

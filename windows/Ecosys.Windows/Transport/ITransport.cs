namespace Ecosys.Windows.Transport;

public sealed record BluetoothDeviceInfo(string Id, string Name, string Detail);

/// <summary>Explicit discovery and sending path. Bluetooth and network are never mixed automatically.</summary>
public enum TransportKind
{
    Bluetooth,
    Network
}

/// <summary>Scan result of exactly one transport path.</summary>
public sealed record DeviceScanResult(TransportKind Path, IReadOnlyList<BluetoothDeviceInfo> Devices);

public interface ITransport : IAsyncDisposable
{
    event EventHandler<string>? StatusChanged;
    /// <summary>Raised only for authenticated and decrypted application messages.</summary>
    event EventHandler<string>? MessageReceived;
    /// <summary>Raised per path with only the devices found through that path.</summary>
    event EventHandler<DeviceScanResult>? DevicesChanged;

    bool IsConnected { get; }

    /// <summary>True only after the Rust Noise XX session has authorized application data.</summary>
    bool CanExchangeApplicationData { get; }

    /// <summary>Scans only the selected path (Bluetooth/RFCOMM+BLE or local network).</summary>
    Task<IReadOnlyList<BluetoothDeviceInfo>> ScanAsync(TransportKind path, CancellationToken cancellationToken = default);
    Task ConnectAsync(BluetoothDeviceInfo device, CancellationToken cancellationToken = default);
    Task DisconnectAsync();
    Task SendAsync(string message, CancellationToken cancellationToken = default);
}

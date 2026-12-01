namespace Ecosys.Windows.Transport;

public sealed record BluetoothDeviceInfo(string Id, string Name, string Detail);

public interface ITransport : IAsyncDisposable
{
    event EventHandler<string>? StatusChanged;
    /// <summary>Raised only for authenticated and decrypted application messages.</summary>
    event EventHandler<string>? MessageReceived;
    event EventHandler<IReadOnlyList<BluetoothDeviceInfo>>? DevicesChanged;

    bool IsConnected { get; }

    /// <summary>True only after the Rust Noise XX session has authorized application data.</summary>
    bool CanExchangeApplicationData { get; }

    Task<IReadOnlyList<BluetoothDeviceInfo>> ScanAsync(CancellationToken cancellationToken = default);
    Task ConnectAsync(BluetoothDeviceInfo device, CancellationToken cancellationToken = default);
    Task DisconnectAsync();
    Task SendAsync(string message, CancellationToken cancellationToken = default);
}

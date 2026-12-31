using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text.Json;
using Ecosys.Windows.Security;

namespace Ecosys.Windows.Camera;

public enum ContinuityCameraState
{
    Idle,
    Starting,
    Streaming,
    Interrupted,
    Error
}

/// <summary>Validated `video.start` metadata.</summary>
public sealed record ContinuityVideoStartInfo(string StreamId, string Codec, int Width, int Height, int Fps);

/// <summary>
/// Orchestrates the Windows side of the Continuity Camera: sends the encrypted
/// start/stop request over the existing Noise session, reassembles and decodes
/// incoming H.264 access units, publishes NV12 frames to the shared memory used
/// by the Media Foundation virtual camera and raises preview frames for the UI.
/// </summary>
public sealed class ContinuityCameraController : IDisposable
{
    private sealed record DecodeItem(byte[]? Data, long TimestampMs, long Generation, bool Reset);

    private readonly object gate = new();
    private readonly Func<ReadOnlyMemory<byte>, CancellationToken, Task> sendSecurePayload;
    private readonly Func<bool> canSendSecurePayload;
    private readonly Func<byte[]?> localPublicKey;
    private readonly VirtualCameraFrameWriter writer;
    private readonly VirtualCameraHost host;
    private readonly VideoFrameChunkReassembler reassembler = new();
    private readonly BlockingCollection<DecodeItem> decodeQueue = new(new ConcurrentQueue<DecodeItem>(), 8);
    private readonly Thread decodeThread;
    private readonly Queue<long> decodeTicks = new();
    private readonly byte[] previewBgra = new byte[VirtualCameraContract.FrameWidth * VirtualCameraContract.FrameHeight * 4];

    private ContinuityCameraState state = ContinuityCameraState.Idle;
    private string statusDetail = "Bereit";
    private string? lastError;
    private ContinuityVideoStartInfo? streamInfo;
    private string? peerName;
    private bool connectionReady;
    private bool disposed;
    private long generation;
    private long framesReceived;
    private long framesDropped;
    private double framesPerSecond;
    private long lastReassemblerDrops;
    private System.Threading.Timer? startTimer;
    private long lastPreviewTicks;
    private int resetRequested;

    public event EventHandler? StateChanged;
    public event Action<byte[], int, int>? PreviewFrame;

    public ContinuityCameraController(
        Func<ReadOnlyMemory<byte>, CancellationToken, Task> sendSecurePayload,
        Func<bool> canSendSecurePayload,
        Func<byte[]?> localPublicKey)
    {
        this.sendSecurePayload = sendSecurePayload ?? throw new ArgumentNullException(nameof(sendSecurePayload));
        this.canSendSecurePayload = canSendSecurePayload ?? throw new ArgumentNullException(nameof(canSendSecurePayload));
        this.localPublicKey = localPublicKey ?? throw new ArgumentNullException(nameof(localPublicKey));
        writer = new VirtualCameraFrameWriter();
        host = new VirtualCameraHost();
        decodeThread = new Thread(DecodeLoop)
        {
            IsBackground = true,
            Name = "Ecosys H.264 Decoder"
        };
        decodeThread.Start();
    }

    public ContinuityCameraState State
    {
        get { lock (gate) return state; }
    }

    public string StatusDetail
    {
        get { lock (gate) return statusDetail; }
    }

    public string? LastError
    {
        get { lock (gate) return lastError; }
    }

    public ContinuityVideoStartInfo? StreamInfo
    {
        get { lock (gate) return streamInfo; }
    }

    public bool VirtualCameraSupported => host.IsSupported;
    public bool VirtualCameraRegistered => host.IsRegistered;
    public bool VirtualCameraActive => host.IsActive && writer.IsAvailable;
    public string VirtualCameraName => VirtualCameraContract.CameraName;

    public string VirtualCameraHint
    {
        get
        {
            if (!host.IsSupported)
                return "Die virtuelle Kamera benötigt Windows 11 (Media Foundation Virtual Camera). Vorschau und Empfang funktionieren auch ohne sie.";
            if (!host.IsRegistered)
                return "Virtuelle Kamera nicht registriert. Einmalig als Administrator ausführen: regsvr32 Ecosys.VirtualCamera.Source.comhost.dll";
            if (!writer.IsAvailable)
                return writer.LastError ?? "Der gemeinsame Bildspeicher ist nicht verfügbar.";
            if (!host.IsActive && host.LastError is not null)
                return host.LastError;
            return "Bereit als Kamera „Ecosys Continuity-Kamera“.";
        }
    }

    public double FramesPerSecond
    {
        get { lock (gate) return framesPerSecond; }
    }

    public long FramesReceived
    {
        get { lock (gate) return framesReceived; }
    }

    public long FramesDropped
    {
        get { lock (gate) return framesDropped; }
    }

    public bool CanStart
    {
        get
        {
            lock (gate)
            {
                if (disposed || !connectionReady || !canSendSecurePayload())
                    return false;
                return state is ContinuityCameraState.Idle or ContinuityCameraState.Interrupted or ContinuityCameraState.Error;
            }
        }
    }

    public void AttachPeer(string? peerName, bool connectionReady)
    {
        var raise = false;
        lock (gate)
        {
            if (disposed)
                return;
            this.peerName = peerName;
            this.connectionReady = connectionReady;
            if (!connectionReady && state is ContinuityCameraState.Streaming or ContinuityCameraState.Starting)
            {
                InterruptLocked("Verbindung zum iPhone getrennt – die virtuelle Kamera zeigt ein schwarzes Bild.");
                raise = true;
            }
        }
        if (raise)
            RaiseStateChanged();
    }

    public void DetachPeer(string reason)
    {
        var raise = false;
        lock (gate)
        {
            if (disposed)
                return;
            connectionReady = false;
            var wasActive = state is ContinuityCameraState.Streaming or ContinuityCameraState.Starting or ContinuityCameraState.Error;
            generation++;
            reassembler.Reset();
            lastReassemblerDrops = reassembler.DroppedFrames;
            CancelTimerLocked();
            streamInfo = null;
            RequestDecoderReset();
            writer.WriteBlack();
            if (wasActive || host.IsActive)
            {
                state = ContinuityCameraState.Interrupted;
                statusDetail = string.IsNullOrWhiteSpace(reason)
                    ? "Verbindung unterbrochen – die virtuelle Kamera zeigt ein schwarzes Bild."
                    : reason;
                raise = true;
            }
        }
        if (raise)
            RaiseStateChanged();
    }

    public async Task StartAsync(CancellationToken cancellationToken = default)
    {
        lock (gate)
        {
            if (disposed)
                return;
            if (!connectionReady || !canSendSecurePayload())
            {
                lastError = "Keine sichere Verbindung zum iPhone.";
                statusDetail = "Verbinde zuerst ein iPhone über die Geräteübersicht.";
                state = ContinuityCameraState.Error;
                RaiseStateChangedOutsideLock();
                return;
            }
            if (state is ContinuityCameraState.Starting or ContinuityCameraState.Streaming)
                return;
            state = ContinuityCameraState.Starting;
            lastError = null;
            streamInfo = null;
            statusDetail = "Kamera wird beim iPhone angefordert…";
            generation++;
            reassembler.Reset();
            lastReassemblerDrops = reassembler.DroppedFrames;
            RequestDecoderReset();
            writer.WriteBlack();
            try { host.Start(); } catch { /* hint reports the reason */ }
            ScheduleStartTimeoutLocked();
        }
        RaiseStateChanged();

        byte[] envelope;
        try
        {
            envelope = BuildRequestEnvelope(true);
        }
        catch (Exception ex)
        {
            FailLocked("Anfrage konnte nicht verschlüsselt werden.", ex.Message);
            return;
        }
        try
        {
            await sendSecurePayload(envelope, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            lock (gate)
            {
                if (disposed || state != ContinuityCameraState.Starting)
                    return;
                CancelTimerLocked();
                state = ContinuityCameraState.Interrupted;
                lastError = $"Anfrage konnte nicht gesendet werden: {ex.Message}";
                statusDetail = "Die Startanfrage konnte nicht gesendet werden.";
                writer.WriteBlack();
            }
            RaiseStateChanged();
        }
    }

    public async Task StopAsync(CancellationToken cancellationToken = default)
    {
        bool shouldNotifyPeer;
        lock (gate)
        {
            if (disposed)
                return;
            shouldNotifyPeer = state is ContinuityCameraState.Starting or ContinuityCameraState.Streaming;
            CancelTimerLocked();
            generation++;
            streamInfo = null;
            reassembler.Reset();
            lastReassemblerDrops = reassembler.DroppedFrames;
            RequestDecoderReset();
            writer.WriteBlack();
            state = ContinuityCameraState.Idle;
            lastError = null;
            statusDetail = "Kamera gestoppt.";
        }
        try { host.Stop(); } catch { }
        RaiseStateChanged();

        if (!shouldNotifyPeer)
            return;
        try
        {
            if (!canSendSecurePayload())
                return;
            var envelope = BuildRequestEnvelope(false);
            await sendSecurePayload(envelope, cancellationToken).ConfigureAwait(false);
        }
        catch
        {
            // The iPhone also stops when the session closes or the app goes inactive.
        }
    }

    public void HandleVideoMessage(string messageType, JsonElement payload)
    {
        if (disposed || payload.ValueKind != JsonValueKind.Object)
            return;
        switch (messageType)
        {
            case "video.start":
                HandleVideoStart(payload);
                break;
            case "video.frame":
                HandleVideoFrame(payload);
                break;
            case "video.stop":
                HandleVideoStop(payload);
                break;
        }
    }

    private void HandleVideoStart(JsonElement payload)
    {
        if (!ContinuityCameraProtocol.TryParseVideoStart(payload, out var info) || info is null)
            return;
        var raise = false;
        lock (gate)
        {
            if (disposed)
                return;
            if (streamInfo is not null && state == ContinuityCameraState.Streaming &&
                string.Equals(streamInfo.StreamId, info.StreamId, StringComparison.Ordinal))
                return;
            CancelTimerLocked();
            generation++;
            reassembler.Reset();
            lastReassemblerDrops = reassembler.DroppedFrames;
            RequestDecoderReset();
            lastError = null;
            if (!string.Equals(info.Codec, ContinuityCameraProtocol.CodecH264, StringComparison.Ordinal) ||
                info.Width != VirtualCameraContract.FrameWidth || info.Height != VirtualCameraContract.FrameHeight)
            {
                streamInfo = null;
                state = ContinuityCameraState.Error;
                lastError = $"Nicht unterstützter Videostream ({info.Codec}, {info.Width}×{info.Height}). Erwartet wird H.264 mit 1280×720.";
                statusDetail = "Der iPhone-Stream hat ein nicht unterstütztes Format.";
                writer.WriteBlack();
            }
            else
            {
                streamInfo = info;
                state = ContinuityCameraState.Streaming;
                statusDetail = $"Streaming: {info.Width}×{info.Height} · {info.Fps} fps";
            }
            raise = true;
        }
        if (raise)
            RaiseStateChanged();
    }

    private void HandleVideoFrame(JsonElement payload)
    {
        if (!ContinuityCameraProtocol.TryParseVideoFrame(payload, out var chunk) || chunk is null)
        {
            IncrementDropped();
            return;
        }

        var raiseError = false;
        lock (gate)
        {
            if (disposed)
                return;
            if (streamInfo is null || state != ContinuityCameraState.Streaming ||
                !string.Equals(chunk.StreamId, streamInfo.StreamId, StringComparison.Ordinal))
            {
                framesDropped++;
                return;
            }
            if (reassembler.TryAdd(chunk, out var accessUnit, out _, out var timestampMs) && accessUnit is not null)
            {
                framesReceived++;
                var item = new DecodeItem(accessUnit, timestampMs, generation, false);
                if (!decodeQueue.TryAdd(item))
                    framesDropped++;
                if (state == ContinuityCameraState.Error)
                {
                    // A new complete access unit can recover a failed decoder.
                    state = ContinuityCameraState.Streaming;
                    raiseError = true;
                }
            }
            else if (reassembler.DroppedFrames > lastReassemblerDrops)
            {
                framesDropped += reassembler.DroppedFrames - lastReassemblerDrops;
                lastReassemblerDrops = reassembler.DroppedFrames;
            }
        }
        if (raiseError)
            RaiseStateChanged();
    }

    private void HandleVideoStop(JsonElement payload)
    {
        if (!ContinuityCameraProtocol.TryParseVideoStop(payload, out var streamId) || streamId is null)
            return;
        var raise = false;
        lock (gate)
        {
            if (disposed || streamInfo is null ||
                !string.Equals(streamInfo.StreamId, streamId, StringComparison.Ordinal))
                return;
            CancelTimerLocked();
            generation++;
            streamInfo = null;
            reassembler.Reset();
            lastReassemblerDrops = reassembler.DroppedFrames;
            RequestDecoderReset();
            writer.WriteBlack();
            state = ContinuityCameraState.Interrupted;
            statusDetail = "Das iPhone hat die Kamera beendet. Die virtuelle Kamera zeigt ein schwarzes Bild.";
            raise = true;
        }
        if (raise)
            RaiseStateChanged();
    }

    private void DecodeLoop()
    {
        H264FrameDecoder? decoder = null;
        try
        {
            foreach (var item in decodeQueue.GetConsumingEnumerable())
            {
                if (Interlocked.Exchange(ref resetRequested, 0) == 1)
                {
                    DisposeDecoder(ref decoder);
                }
                if (item.Reset)
                {
                    DisposeDecoder(ref decoder);
                    continue;
                }
                if (item.Data is null || item.Generation != Volatile.Read(ref generation))
                    continue;

                if (decoder is null)
                {
                    try
                    {
                        decoder = new H264FrameDecoder(VirtualCameraContract.FrameWidth, VirtualCameraContract.FrameHeight);
                    }
                    catch (Exception ex)
                    {
                        ReportDecodeFailure(item.Generation, $"H.264-Decoder nicht verfügbar: {ex.Message}");
                        continue;
                    }
                    if (!decoder.IsAvailable)
                    {
                        ReportDecodeFailure(item.Generation, decoder.LastError ?? "H.264-Decoder nicht verfügbar.");
                        DisposeDecoder(ref decoder);
                        continue;
                    }
                }

                var current = decoder;
                bool ok;
                try
                {
                    ok = current.Decode(item.Data, item.TimestampMs, (nv12, ts) => OnDecodedFrame(nv12, ts, item.Generation));
                }
                catch (Exception ex)
                {
                    ReportDecodeFailure(item.Generation, $"H.264-Decodierung fehlgeschlagen: {ex.Message}");
                    DisposeDecoder(ref decoder);
                    continue;
                }
                if (!ok)
                {
                    ReportDecodeFailure(item.Generation, current.LastError ?? "H.264-Decodierung fehlgeschlagen.");
                    DisposeDecoder(ref decoder);
                }
            }
        }
        catch (ObjectDisposedException)
        {
            // Queue completed during shutdown.
        }
        finally
        {
            DisposeDecoder(ref decoder);
        }
    }

    private void OnDecodedFrame(byte[] nv12, long timestampMs, long frameGeneration)
    {
        if (disposed || frameGeneration != Volatile.Read(ref generation))
            return;
        writer.WriteFrame(nv12);

        var now = Stopwatch.GetTimestamp();
        var raise = false;
        lock (gate)
        {
            decodeTicks.Enqueue(now);
            var cutoff = now - Stopwatch.Frequency;
            while (decodeTicks.Count > 0 && decodeTicks.Peek() < cutoff)
                decodeTicks.Dequeue();
            framesPerSecond = decodeTicks.Count;
            if (now - lastPreviewTicks >= Stopwatch.Frequency / 15)
            {
                lastPreviewTicks = now;
                raise = true;
            }
        }
        if (!raise)
            return;
        if (!H264FrameDecoder.Nv12ToBgra(nv12, VirtualCameraContract.FrameWidth, VirtualCameraContract.FrameHeight, previewBgra))
            return;
        try
        {
            PreviewFrame?.Invoke((byte[])previewBgra.Clone(), VirtualCameraContract.FrameWidth, VirtualCameraContract.FrameHeight);
        }
        catch
        {
            // A preview subscriber must never terminate the decoder loop.
        }
    }

    private void ReportDecodeFailure(long frameGeneration, string message)
    {
        writer.WriteBlack();
        var raise = false;
        lock (gate)
        {
            if (disposed || frameGeneration != generation)
                return;
            lastError = message;
            if (state == ContinuityCameraState.Streaming)
            {
                state = ContinuityCameraState.Error;
                statusDetail = "Bild konnte nicht dekodiert werden – die virtuelle Kamera zeigt ein schwarzes Bild.";
                raise = true;
            }
        }
        if (raise)
            RaiseStateChanged();
    }

    private static void DisposeDecoder(ref H264FrameDecoder? decoder)
    {
        if (decoder is null)
            return;
        try { decoder.Dispose(); } catch { }
        decoder = null;
    }

    private byte[] BuildRequestEnvelope(bool active)
    {
        var key = localPublicKey();
        if (key is null || key.Length != 32)
            throw new InvalidOperationException("Lokaler Noise-Schlüssel ist nicht verfügbar.");
        var messageId = Guid.NewGuid().ToString("N");
        var timestamp = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        return NativeNoise.EncodeVideoMessage(
            key,
            messageId,
            timestamp,
            "video.request",
            ContinuityCameraProtocol.BuildVideoRequestPayload(active));
    }

    private void ScheduleStartTimeoutLocked()
    {
        CancelTimerLocked();
        var expectedGeneration = generation;
        startTimer = new System.Threading.Timer(_ => OnStartTimeout(expectedGeneration), null, 5000, Timeout.Infinite);
    }

    private void CancelTimerLocked()
    {
        try { startTimer?.Dispose(); } catch { }
        startTimer = null;
    }

    private void OnStartTimeout(long expectedGeneration)
    {
        var raise = false;
        lock (gate)
        {
            if (disposed || state != ContinuityCameraState.Starting || generation != expectedGeneration)
                return;
            state = ContinuityCameraState.Interrupted;
            lastError = "Das iPhone hat nicht auf die Kameraanfrage geantwortet.";
            statusDetail = "Keine Antwort vom iPhone. Ist Ecosys dort geöffnet und die Kamerafreigabe erteilt?";
            writer.WriteBlack();
            raise = true;
        }
        if (raise)
            RaiseStateChanged();
    }

    private void InterruptLocked(string detail)
    {
        CancelTimerLocked();
        generation++;
        streamInfo = null;
        reassembler.Reset();
        lastReassemblerDrops = reassembler.DroppedFrames;
        RequestDecoderReset();
        writer.WriteBlack();
        state = ContinuityCameraState.Interrupted;
        statusDetail = detail;
    }

    private void IncrementDropped()
    {
        lock (gate)
        {
            framesDropped++;
        }
    }

    private void RequestDecoderReset()
    {
        Interlocked.Exchange(ref resetRequested, 1);
        decodeQueue.TryAdd(new DecodeItem(null, 0, 0, true));
    }

    private void FailLocked(string detail, string? error)
    {
        lock (gate)
        {
            if (disposed)
                return;
            CancelTimerLocked();
            state = ContinuityCameraState.Error;
            lastError = error;
            statusDetail = detail;
            writer.WriteBlack();
        }
        RaiseStateChanged();
    }

    private void RaiseStateChanged()
    {
        try
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
        catch
        {
            // UI subscribers must never break the camera pipeline.
        }
    }

    private void RaiseStateChangedOutsideLock() => RaiseStateChanged();

    public void Dispose()
    {
        lock (gate)
        {
            if (disposed)
                return;
            disposed = true;
            CancelTimerLocked();
            generation++;
            streamInfo = null;
            connectionReady = false;
        }
        try { decodeQueue.CompleteAdding(); } catch { }
        try { decodeThread.Join(1500); } catch { }
        try { host.Dispose(); } catch { }
        try { writer.Dispose(); } catch { }
        try { decodeQueue.Dispose(); } catch { }
    }
}

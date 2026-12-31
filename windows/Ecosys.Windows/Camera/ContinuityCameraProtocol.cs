using System.Text.Json;

namespace Ecosys.Windows.Camera;

/// <summary>One validated `video.frame` chunk of an H.264 Annex B access unit.</summary>
public sealed record VideoFrameChunk(
    string StreamId,
    int FrameId,
    int ChunkIndex,
    int ChunkCount,
    bool Keyframe,
    long TimestampMs,
    byte[] Data);

/// <summary>
/// Pure, bounded parsing and reassembly for the Continuity Camera protocol.
/// Every input here is already Noise-authenticated and Rust-validated; these
/// helpers repeat the size rules so a malformed payload cannot allocate or
/// corrupt decoder input.
/// </summary>
public static class ContinuityCameraProtocol
{
    public const int MaximumIdentifierBytes = 128;
    public const int MaximumChunkBytes = 24 * 1024;
    public const int MaximumFrameChunks = 64;
    public const int MaximumAccessUnitBytes = 512 * 1024;
    public const int MaximumTimestampMs = 24 * 60 * 60 * 1000;
    public const int MaximumDimension = 3840;
    public const int MaximumFps = 60;
    public const string CodecH264 = "h264";
    public const string CodecHevc = "hevc";

    public static string BuildVideoRequestPayload(bool active) => active ? "{\"active\":true}" : "{\"active\":false}";

    public static bool IsValidIdentifier(string? value) =>
        !string.IsNullOrEmpty(value) &&
        value.Length <= MaximumIdentifierBytes &&
        value.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '-' or '.' or ':');

    public static bool TryParseVideoStart(JsonElement payload, out ContinuityVideoStartInfo? info)
    {
        info = null;
        if (payload.ValueKind != JsonValueKind.Object)
            return false;
        var streamId = ReadString(payload, "streamId");
        var codec = ReadString(payload, "codec");
        if (!IsValidIdentifier(streamId) || codec is null)
            return false;
        if (codec != CodecH264 && codec != CodecHevc)
            return false;
        if (!TryReadInt(payload, "width", out var width) ||
            !TryReadInt(payload, "height", out var height) ||
            !TryReadInt(payload, "fps", out var fps))
            return false;
        if (width < 160 || width > MaximumDimension || height < 120 || height > MaximumDimension || fps < 1 || fps > MaximumFps)
            return false;
        info = new ContinuityVideoStartInfo(streamId!, codec, width, height, fps);
        return true;
    }

    public static bool TryParseVideoStop(JsonElement payload, out string? streamId)
    {
        streamId = null;
        if (payload.ValueKind != JsonValueKind.Object)
            return false;
        var id = ReadString(payload, "streamId");
        if (!IsValidIdentifier(id))
            return false;
        streamId = id;
        return true;
    }

    public static bool TryParseVideoFrame(JsonElement payload, out VideoFrameChunk? chunk)
    {
        chunk = null;
        if (payload.ValueKind != JsonValueKind.Object)
            return false;
        var streamId = ReadString(payload, "streamId");
        if (!IsValidIdentifier(streamId))
            return false;
        if (!TryReadLong(payload, "frameId", out var frameId) || frameId < 0 || frameId > uint.MaxValue)
            return false;
        if (!TryReadLong(payload, "chunkIndex", out var chunkIndex) ||
            !TryReadLong(payload, "chunkCount", out var chunkCount) ||
            !TryReadLong(payload, "timestampMs", out var timestampMs))
            return false;
        if (chunkCount < 1 || chunkCount > MaximumFrameChunks || chunkIndex < 0 || chunkIndex >= chunkCount)
            return false;
        if (timestampMs < 0 || timestampMs > MaximumTimestampMs)
            return false;
        if (!payload.TryGetProperty("keyframe", out var keyframeElement) ||
            keyframeElement.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
            return false;
        var encoded = ReadString(payload, "data");
        if (!TryDecodeVideoChunk(encoded, out var data))
            return false;
        chunk = new VideoFrameChunk(streamId!, (int)frameId, (int)chunkIndex, (int)chunkCount, keyframeElement.GetBoolean(), timestampMs, data!);
        return true;
    }

    /// <summary>Strict canonical Base64 decode with the 24 KiB raw chunk limit.</summary>
    public static bool TryDecodeVideoChunk(string? encoded, out byte[]? data)
    {
        data = null;
        if (string.IsNullOrEmpty(encoded) || encoded.Length > 32 * 1024 + 64 || encoded.Length % 4 != 0)
            return false;
        foreach (var c in encoded)
        {
            if (!(char.IsAsciiLetterOrDigit(c) || c is '+' or '/' or '='))
                return false;
        }
        byte[] decoded;
        try
        {
            decoded = Convert.FromBase64String(encoded);
        }
        catch (FormatException)
        {
            return false;
        }
        if (decoded.Length == 0 || decoded.Length > MaximumChunkBytes)
            return false;
        // Reject non-canonical padding bits.
        if (!string.Equals(Convert.ToBase64String(decoded), encoded, StringComparison.Ordinal))
            return false;
        data = decoded;
        return true;
    }

    private static string? ReadString(JsonElement obj, string name) =>
        obj.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static bool TryReadLong(JsonElement obj, string name, out long value)
    {
        value = 0;
        return obj.TryGetProperty(name, out var element) &&
               element.ValueKind == JsonValueKind.Number &&
               element.TryGetInt64(out value);
    }

    private static bool TryReadInt(JsonElement obj, string name, out int value)
    {
        value = 0;
        if (!TryReadLong(obj, name, out var parsed) || parsed < int.MinValue || parsed > int.MaxValue)
            return false;
        value = (int)parsed;
        return true;
    }
}

/// <summary>
/// Reassembles the ordered chunks of exactly one H.264 access unit at a time.
/// A gap, a stream change, an oversized access unit or out-of-order chunks
/// discard the partial frame; the decoder then simply waits for the next
/// self-contained keyframe instead of receiving corrupted bitstream data.
/// </summary>
public sealed class VideoFrameChunkReassembler
{
    private readonly byte[]?[] chunks = new byte[]?[ContinuityCameraProtocol.MaximumFrameChunks];
    private string? streamId;
    private int pendingFrameId = -1;
    private int expectedChunks;
    private int totalBytes;
    private int receivedChunks;
    private bool keyframe;
    private long timestampMs;

    public int DroppedFrames { get; private set; }

    public int PendingChunkCount => receivedChunks;

    public void Reset()
    {
        Array.Clear(chunks);
        streamId = null;
        pendingFrameId = -1;
        expectedChunks = 0;
        totalBytes = 0;
        receivedChunks = 0;
        keyframe = false;
        timestampMs = 0;
    }

    /// <summary>
    /// Adds one chunk. Returns true only when the complete access unit is ready.
    /// </summary>
    public bool TryAdd(VideoFrameChunk chunk, out byte[]? accessUnit, out bool isKeyframe, out long frameTimestampMs)
    {
        accessUnit = null;
        isKeyframe = false;
        frameTimestampMs = 0;

        if (!ContinuityCameraProtocol.IsValidIdentifier(chunk.StreamId) ||
            chunk.ChunkCount < 1 || chunk.ChunkCount > ContinuityCameraProtocol.MaximumFrameChunks ||
            chunk.ChunkIndex < 0 || chunk.ChunkIndex >= chunk.ChunkCount || chunk.Data.Length == 0)
            return Drop();

        var newFrame = pendingFrameId != chunk.FrameId || !string.Equals(streamId, chunk.StreamId, StringComparison.Ordinal);
        if (newFrame)
        {
            if (chunk.ChunkIndex != 0)
            {
                // Tail of a frame we never started: ignore until the next
                // complete frame begins with chunk 0.
                ResetPending();
                DroppedFrames++;
                return false;
            }
            ResetPending();
            streamId = chunk.StreamId;
            pendingFrameId = chunk.FrameId;
            expectedChunks = chunk.ChunkCount;
            keyframe = chunk.Keyframe;
            timestampMs = chunk.TimestampMs;
        }
        else if (chunk.ChunkCount != expectedChunks || chunk.Keyframe != keyframe)
        {
            return Drop();
        }

        if (chunks[chunk.ChunkIndex] is not null)
            return Drop(); // duplicate chunk: discard the whole access unit

        if (totalBytes + chunk.Data.Length > ContinuityCameraProtocol.MaximumAccessUnitBytes)
            return Drop();

        chunks[chunk.ChunkIndex] = chunk.Data;
        totalBytes += chunk.Data.Length;
        receivedChunks++;

        if (receivedChunks < expectedChunks)
            return false;

        var result = new byte[totalBytes];
        var offset = 0;
        for (var index = 0; index < expectedChunks; index++)
        {
            var part = chunks[index];
            if (part is null)
                return Drop();
            Buffer.BlockCopy(part, 0, result, offset, part.Length);
            offset += part.Length;
        }
        accessUnit = result;
        isKeyframe = keyframe;
        frameTimestampMs = timestampMs;
        ResetPending();
        return true;
    }

    private bool Drop()
    {
        ResetPending();
        DroppedFrames++;
        return false;
    }

    private void ResetPending()
    {
        Array.Clear(chunks);
        streamId = null;
        pendingFrameId = -1;
        expectedChunks = 0;
        totalBytes = 0;
        receivedChunks = 0;
        keyframe = false;
        timestampMs = 0;
    }
}

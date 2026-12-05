namespace Ecosys.Windows.Transport;

/// <summary>Two-byte big-endian envelope used only to delimit Noise messages on RFCOMM streams.</summary>
public static class RfcommNoiseFraming
{
    public const int MaximumMessageLength = ushort.MaxValue;

    public static byte[] Encode(ReadOnlySpan<byte> message)
    {
        if (message.IsEmpty || message.Length > MaximumMessageLength)
            throw new InvalidDataException("RFCOMM Noise message length is invalid.");

        var frame = new byte[message.Length + 2];
        frame[0] = (byte)(message.Length >> 8);
        frame[1] = (byte)message.Length;
        message.CopyTo(frame.AsSpan(2));
        return frame;
    }

    public static int DecodeLength(ReadOnlySpan<byte> prefix)
    {
        if (prefix.Length != 2)
            throw new InvalidDataException("RFCOMM Noise length prefix must contain exactly two bytes.");

        var length = (prefix[0] << 8) | prefix[1];
        if (length is < 1 or > MaximumMessageLength)
            throw new InvalidDataException("RFCOMM Noise message length is invalid.");
        return length;
    }
}

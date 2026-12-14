using System.Diagnostics;

namespace Ecosys.Windows.Security;

/// <summary>
/// Process-local throttle for repeated pairing attempts. The OS Bluetooth device
/// identifier is only a throttle key; it is not an authenticated identity or trust pin.
/// Five attempts per peer per ten minutes are allowed. The table is bounded and
/// expired entries are pruned to prevent attacker-controlled identifiers growing it.
/// </summary>
public static class PairingAttemptLimiter
{
    private const int MaximumAttempts = 5;
    private const int MaximumPeers = 256;
    private static readonly long WindowTicks = (long)(Stopwatch.Frequency * 600d);
    private static readonly object Sync = new();
    private static readonly Dictionary<string, Queue<long>> Attempts =
        new(StringComparer.OrdinalIgnoreCase);

    public static bool TryAcquire(string peerId) => TryAcquire(peerId, Stopwatch.GetTimestamp());

    // Timestamp overload keeps the policy deterministic in platform self-tests.
    public static bool TryAcquire(string peerId, long now)
    {
        if (string.IsNullOrWhiteSpace(peerId))
            return false;

        var key = peerId.Trim();
        lock (Sync)
        {
            foreach (var existingKey in Attempts.Keys.ToArray())
            {
                var history = Attempts[existingKey];
                while (history.Count > 0 && now - history.Peek() >= WindowTicks)
                    history.Dequeue();
                if (history.Count == 0)
                    Attempts.Remove(existingKey);
            }

            if (!Attempts.TryGetValue(key, out var recent))
            {
                if (Attempts.Count >= MaximumPeers)
                    return false;
                recent = new Queue<long>();
                Attempts.Add(key, recent);
            }

            if (recent.Count >= MaximumAttempts)
                return false;

            recent.Enqueue(now);
            return true;
        }
    }
}

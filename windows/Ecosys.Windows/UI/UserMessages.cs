namespace Ecosys.Windows.UI;

internal sealed record FriendlyError(string Title, string Message, string? Detail);

/// <summary>Maps transport exceptions to short, actionable copy. The original
/// message stays available as technical detail for support and logs.</summary>
internal static class UserMessages
{
    public static FriendlyError ForScan(Exception error) => error switch
    {
        UnauthorizedAccessException => new(
            "Bluetooth-Zugriff fehlt",
            "Windows hat Ecosys den Zugriff auf Bluetooth nicht erlaubt. Prüfe die Bluetooth-Berechtigungen in den Windows-Einstellungen.",
            error.Message),
        _ => new(
            "Bluetooth-Suche nicht möglich",
            "Ecosys konnte nicht nach Geräten suchen. Prüfe, ob Bluetooth eingeschaltet ist und Ecosys Bluetooth verwenden darf.",
            error.Message)
    };

    public static FriendlyError ForConnect(Exception error)
    {
        if (error.Message.Contains("zehn Minuten", StringComparison.OrdinalIgnoreCase))
        {
            return new(
                "Zu viele Versuche",
                "Für dieses Gerät wurden zu viele Kopplungsversuche gestartet. Warte zehn Minuten und versuche es dann erneut.",
                error.Message);
        }

        return error switch
        {
            TimeoutException => new(
                "Gerät antwortet nicht",
                "Das Gerät hat nicht rechtzeitig geantwortet. Stelle sicher, dass es in der Nähe ist und Ecosys geöffnet hat.",
                error.Message),
            UnauthorizedAccessException => new(
                "Zugriff verweigert",
                "Windows hat den Zugriff auf dieses Bluetooth-Gerät nicht erlaubt. Prüfe die Bluetooth-Berechtigungen in den Windows-Einstellungen.",
                error.Message),
            _ => new(
                "Verbindung nicht möglich",
                "Ecosys konnte keine sichere Verbindung zu diesem Gerät aufbauen. Prüfe, ob beide Geräte Bluetooth aktiviert haben und öffne Ecosys auf dem anderen Gerät.",
                error.Message)
        };
    }

    public static FriendlyError ForSend(Exception error) => error switch
    {
        InvalidDataException => new(
            "Nachricht zu lang",
            "Die Nachricht überschreitet das Limit des aktuellen Bluetooth-Kanals. Kürze den Text und versuche es erneut.",
            error.Message),
        _ => new(
            "Versand nicht möglich",
            "Die Nachricht konnte nicht sicher gesendet werden. Prüfe die Verbindung und versuche es erneut.",
            error.Message)
    };
}

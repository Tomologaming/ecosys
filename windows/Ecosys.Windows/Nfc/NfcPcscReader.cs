using System.Runtime.InteropServices;
using System.Text;

namespace Ecosys.Windows.Nfc;

public enum NfcExchangeOutcome
{
    /// <summary>The peer returned a valid token (still needs kind/SAS/replay checks).</summary>
    Success,
    /// <summary>No tag answered yet (timeout / removed) – the caller may retry until its timeout.</summary>
    Transient,
    /// <summary>No Ecosys HCE app selected (6A82) or no reader answered.</summary>
    NotArmed,
    /// <summary>The peer rejected the reader token (6985) or returned an invalid token.</summary>
    Rejected,
    /// <summary>PC/SC is unavailable or the reader failed.</summary>
    ReaderError
}

/// <summary>
/// Minimal PC/SC (winscard.dll) reader for NFC tokens. Windows has no card
/// emulation, so this is a reader only and talks to an ISO-DEP card such as
/// the Android Ecosys HCE service.
/// </summary>
public static class NfcPcscReader
{
    private const uint SCardScopeUser = 0x0000;
    private const uint SCardShareShared = 0x0002;
    private const uint SCardProtocolT0 = 0x0001;
    private const uint SCardProtocolT1 = 0x0002;
    private const uint SCardLeaveCard = 0x0000;

    private static readonly IntPtr SCardSuccess = IntPtr.Zero;
    private const int ScardENoReadersAvailable = unchecked((int)0x8010002E);
    private const int ScardENoService = unchecked((int)0x8010001D);
    private const int ScardEServiceStopped = unchecked((int)0x8010001E);
    private const int ScardESharingViolation = unchecked((int)0x8010000B);
    private const int ScardECancelled = unchecked((int)0x80100002);
    private const int ScardWRemovedCard = unchecked((int)0x80100069);
    private const int ScardETimeout = unchecked((int)0x8010000A);
    private const int ScardENotTransacted = unchecked((int)0x80100016);
    private const int ScardEResetCard = unchecked((int)0x80100068);

    private static int winscardUnavailable;

    [StructLayout(LayoutKind.Sequential)]
    private struct ScardIoRequest
    {
        public uint dwProtocol;
        public uint cbPciLength;
    }

    [DllImport("winscard.dll", EntryPoint = "SCardEstablishContext", ExactSpelling = true)]
    private static extern int SCardEstablishContext(uint dwScope, IntPtr pvReserved1, IntPtr pvReserved2, out IntPtr phContext);

    [DllImport("winscard.dll", EntryPoint = "SCardReleaseContext", ExactSpelling = true)]
    private static extern int SCardReleaseContext(IntPtr hContext);

    [DllImport("winscard.dll", EntryPoint = "SCardListReadersW", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern int SCardListReaders(IntPtr hContext, string? mszGroups, byte[]? mszReaders, ref uint pcchReaders);

    [DllImport("winscard.dll", EntryPoint = "SCardConnectW", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern int SCardConnect(
        IntPtr hContext,
        string szReader,
        uint dwShareMode,
        uint dwPreferredProtocols,
        out IntPtr phCard,
        out uint pdwActiveProtocol);

    [DllImport("winscard.dll", EntryPoint = "SCardDisconnect", ExactSpelling = true)]
    private static extern int SCardDisconnect(IntPtr hCard, uint dwDisposition);

    [DllImport("winscard.dll", EntryPoint = "SCardTransmit", ExactSpelling = true)]
    private static extern int SCardTransmit(
        IntPtr hCard,
        ref ScardIoRequest pioSendPci,
        byte[] pbSendBuffer,
        uint cbSendLength,
        ref ScardIoRequest pioRecvPci,
        byte[]? pbRecvBuffer,
        ref uint pcbRecvLength);

    /// <summary>True when a PC/SC service is available on the build target.</summary>
    public static bool IsSupportedPlatform => OperatingSystem.IsWindows();

    /// <summary>Lists PC/SC readers. On failure returns an empty list and a German error message.</summary>
    public static IReadOnlyList<string> ListReaders(out string? error)
    {
        error = null;
        if (!OperatingSystem.IsWindows())
        {
            error = "PC/SC-NFC ist nur unter Windows verfügbar.";
            return Array.Empty<string>();
        }
        if (Volatile.Read(ref winscardUnavailable) != 0)
        {
            error = "PC/SC-NFC ist auf diesem System nicht verfügbar (winscard.dll fehlt).";
            return Array.Empty<string>();
        }

        IntPtr context = IntPtr.Zero;
        try
        {
            int result = SCardEstablishContext(SCardScopeUser, IntPtr.Zero, IntPtr.Zero, out context);
            if (result != 0)
            {
                error = DescribeError(result, "Der PC/SC-Dienst konnte nicht gestartet werden.");
                return Array.Empty<string>();
            }

            uint length = 0;
            result = SCardListReaders(context, null, null, ref length);
            if (result == ScardENoReadersAvailable)
                return Array.Empty<string>();
            if (result != 0 || length == 0)
            {
                error = DescribeError(result, "NFC-Leser konnten nicht gelesen werden.");
                return Array.Empty<string>();
            }

            var buffer = new byte[length];
            result = SCardListReaders(context, null, buffer, ref length);
            if (result == ScardENoReadersAvailable)
                return Array.Empty<string>();
            if (result != 0)
            {
                error = DescribeError(result, "NFC-Leser konnten nicht gelesen werden.");
                return Array.Empty<string>();
            }

            var text = Encoding.Unicode.GetString(buffer, 0, (int)Math.Min(length, (uint)buffer.Length));
            var readers = text.Split('\0', StringSplitOptions.RemoveEmptyEntries)
                .Select(name => name.Trim())
                .Where(name => name.Length > 0)
                .ToArray();
            return readers;
        }
        catch (Exception ex) when (IsNativeUnavailable(ex))
        {
            Volatile.Write(ref winscardUnavailable, 1);
            error = "PC/SC-NFC ist auf diesem System nicht verfügbar (winscard.dll fehlt).";
            return Array.Empty<string>();
        }
        catch (Exception ex)
        {
            error = $"NFC-Leser konnten nicht gelesen werden ({ex.GetType().Name}).";
            return Array.Empty<string>();
        }
        finally
        {
            if (context != IntPtr.Zero)
            {
                try { _ = SCardReleaseContext(context); }
                catch (Exception ex) when (IsNativeUnavailable(ex)) { }
            }
        }
    }

    /// <summary>Returns true when at least one PC/SC reader is present.</summary>
    public static bool HasReader(out string? readerName, out string? error)
    {
        readerName = null;
        var readers = ListReaders(out error);
        if (readers.Count == 0)
            return false;
        readerName = readers[0];
        return true;
    }

    /// <summary>
    /// Performs one SELECT + EXCHANGE against the reader and parses the peer token.
    /// Returns true only when the peer answered 9000 with a structurally valid token.
    /// </summary>
    public static bool Exchange(
        string readerName,
        string localToken,
        out NfcToken? peerToken,
        out string? error,
        CancellationToken cancellationToken = default)
    {
        var outcome = ExchangeDetailed(readerName, localToken, out peerToken, out error, cancellationToken);
        return outcome == NfcExchangeOutcome.Success;
    }

    /// <summary>Detailed exchange used by the pairing service to decide between retry and fail.</summary>
    public static NfcExchangeOutcome ExchangeDetailed(
        string readerName,
        string localToken,
        out NfcToken? peerToken,
        out string? error,
        CancellationToken cancellationToken = default)
    {
        peerToken = null;
        error = null;

        if (string.IsNullOrWhiteSpace(readerName))
        {
            error = "Kein NFC-Leser ausgewählt.";
            return NfcExchangeOutcome.ReaderError;
        }
        if (!NfcToken.TryParse(localToken, out _, out var localError))
        {
            error = localError ?? "Lokaler NFC-Token ist ungültig.";
            return NfcExchangeOutcome.ReaderError;
        }
        if (cancellationToken.IsCancellationRequested)
        {
            error = "NFC abgebrochen.";
            return NfcExchangeOutcome.Transient;
        }
        if (!OperatingSystem.IsWindows())
        {
            error = "PC/SC-NFC ist nur unter Windows verfügbar.";
            return NfcExchangeOutcome.ReaderError;
        }
        if (Volatile.Read(ref winscardUnavailable) != 0)
        {
            error = "PC/SC-NFC ist auf diesem System nicht verfügbar (winscard.dll fehlt).";
            return NfcExchangeOutcome.ReaderError;
        }

        IntPtr context = IntPtr.Zero;
        IntPtr card = IntPtr.Zero;
        var connected = false;
        try
        {
            int result = SCardEstablishContext(SCardScopeUser, IntPtr.Zero, IntPtr.Zero, out context);
            if (result != 0)
            {
                error = DescribeError(result, "Der PC/SC-Dienst konnte nicht gestartet werden.");
                return NfcExchangeOutcome.ReaderError;
            }

            result = SCardConnect(
                context,
                readerName,
                SCardShareShared,
                SCardProtocolT0 | SCardProtocolT1,
                out card,
                out _);
            if (result != 0)
            {
                error = DescribeError(result, "Der NFC-Leser ist nicht erreichbar.");
                return IsTransientCardError(result) ? NfcExchangeOutcome.Transient : NfcExchangeOutcome.ReaderError;
            }
            connected = true;

            // SELECT the Ecosys HCE AID.
            var selectResponse = Transmit(card, NfcToken.BuildSelectApdu(), out result);
            if (selectResponse is null)
            {
                error = DescribeError(result, "NFC-Leser antwortet nicht.");
                return IsTransientCardError(result) ? NfcExchangeOutcome.Transient : NfcExchangeOutcome.ReaderError;
            }
            if (!NfcToken.TryParseResponse(selectResponse, out _, out var selectSw))
            {
                error = "Ungültige Antwort des NFC-Lesers.";
                return NfcExchangeOutcome.Rejected;
            }
            if (selectSw == NfcToken.SwNotFound)
            {
                error = "Kein Ecosys-Gegenüber erkannt. Aktiviere am anderen Gerät den NFC-Pairing-Modus und tippe erneut.";
                return NfcExchangeOutcome.NotArmed;
            }
            if (selectSw != NfcToken.SwOk)
            {
                error = $"NFC-Auswahl abgelehnt (Status {selectSw:X4}).";
                return NfcExchangeOutcome.Rejected;
            }

            cancellationToken.ThrowIfCancellationRequested();

            // EXCHANGE our token and receive the peer token in the same tap.
            var exchangeResponse = Transmit(card, NfcToken.BuildExchangeApdu(localToken), out result);
            if (exchangeResponse is null)
            {
                error = DescribeError(result, "NFC-Leser antwortet nicht.");
                return IsTransientCardError(result) ? NfcExchangeOutcome.Transient : NfcExchangeOutcome.ReaderError;
            }
            if (!NfcToken.TryParseResponse(exchangeResponse, out var data, out var exchangeSw))
            {
                error = "Ungültige Antwort des NFC-Lesers.";
                return NfcExchangeOutcome.Rejected;
            }
            if (exchangeSw == NfcToken.SwConditionsNotSatisfied)
            {
                error = "NFC-Ablehnung: Sicherheitscode oder NFC-Modus passt nicht zum anderen Gerät.";
                return NfcExchangeOutcome.Rejected;
            }
            if (exchangeSw != NfcToken.SwOk)
            {
                error = $"NFC-Austausch abgelehnt (Status {exchangeSw:X4}).";
                return NfcExchangeOutcome.Rejected;
            }

            string peerRaw;
            try
            {
                peerRaw = Encoding.UTF8.GetString(data);
            }
            catch (Exception)
            {
                error = "Antwort des NFC-Gegenübers ist nicht lesbar.";
                return NfcExchangeOutcome.Rejected;
            }

            if (!NfcToken.TryParse(peerRaw, out var parsed, out var peerError) || parsed is null)
            {
                error = peerError ?? "Antwort des NFC-Gegenübers ist ungültig.";
                return NfcExchangeOutcome.Rejected;
            }

            peerToken = parsed;
            return NfcExchangeOutcome.Success;
        }
        catch (OperationCanceledException)
        {
            error = "NFC abgebrochen.";
            return NfcExchangeOutcome.Transient;
        }
        catch (Exception ex) when (IsNativeUnavailable(ex))
        {
            Volatile.Write(ref winscardUnavailable, 1);
            error = "PC/SC-NFC ist auf diesem System nicht verfügbar (winscard.dll fehlt).";
            return NfcExchangeOutcome.ReaderError;
        }
        catch (Exception ex)
        {
            error = $"NFC-Leserfehler ({ex.GetType().Name}).";
            return NfcExchangeOutcome.ReaderError;
        }
        finally
        {
            if (connected)
            {
                try { _ = SCardDisconnect(card, SCardLeaveCard); }
                catch (Exception ex) when (IsNativeUnavailable(ex)) { }
            }
            if (context != IntPtr.Zero)
            {
                try { _ = SCardReleaseContext(context); }
                catch (Exception ex) when (IsNativeUnavailable(ex)) { }
            }
        }
    }

    private static byte[]? Transmit(IntPtr card, byte[] command, out int result)
    {
        var sendPci = new ScardIoRequest
        {
            dwProtocol = SCardProtocolT1,
            cbPciLength = (uint)Marshal.SizeOf<ScardIoRequest>()
        };
        var recvPci = sendPci;
        var receiveBuffer = new byte[260];
        uint receiveLength = (uint)receiveBuffer.Length;
        result = SCardTransmit(
            card,
            ref sendPci,
            command,
            (uint)command.Length,
            ref recvPci,
            receiveBuffer,
            ref receiveLength);
        if (result != 0)
            return null;
        if (receiveLength < 2 || receiveLength > receiveBuffer.Length)
            return null;
        var response = new byte[receiveLength];
        Buffer.BlockCopy(receiveBuffer, 0, response, 0, response.Length);
        return response;
    }

    private static bool IsNativeUnavailable(Exception ex) =>
        ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException or PlatformNotSupportedException;

    private static bool IsTransientCardError(int code) =>
        code == ScardETimeout ||
        code == ScardWRemovedCard ||
        code == ScardESharingViolation ||
        code == ScardENotTransacted ||
        code == ScardEResetCard ||
        code == ScardECancelled;

    private static string DescribeError(int code, string fallback)
    {
        if (code == 0)
            return fallback;
        return code switch
        {
            ScardENoReadersAvailable => "Kein NFC-Leser gefunden. Bitte einen PC/SC-NFC-Leser (z. B. ACR122U) anschließen.",
            ScardESharingViolation => "Der NFC-Leser wird gerade von einem anderen Programm verwendet.",
            ScardWRemovedCard => "Das NFC-Gerät wurde vom Leser entfernt.",
            ScardETimeout or ScardENotTransacted or ScardEResetCard => "Kein NFC-Gerät im Feld erkannt.",
            ScardENoService or ScardEServiceStopped => "Der Windows-PC/SC-Dienst läuft nicht.",
            _ => $"{fallback} (Fehler 0x{code:X8})"
        };
    }
}

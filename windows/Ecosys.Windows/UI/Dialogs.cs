using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms.Automation;
using Ecosys.Windows.Nfc;
using Ecosys.Windows.Sync;
using Ecosys.Windows.Transport;

namespace Ecosys.Windows.UI;

internal enum NoticeKind
{
    Info,
    Success,
    Warning,
    Error
}

/// <summary>Borderless Ecosys dialog with a draggable title bar, visible focus and Esc support.</summary>
internal abstract class EcosysDialog : Form
{
    protected readonly Panel TitleBar = new();
    protected readonly RoundedButton CloseButton;

    protected EcosysDialog(string title, Size clientSize)
    {
        Text = title;
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.CenterParent;
        ShowInTaskbar = false;
        MinimizeBox = false;
        MaximizeBox = false;
        ClientSize = clientSize;
        BackColor = Theme.Card;
        DoubleBuffered = true;
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = Theme.Body;
        KeyPreview = true;
        Icon = LogoArt.AppIcon;

        TitleBar.BackColor = Theme.CardDeep;
        TitleBar.Height = 44;
        TitleBar.Dock = DockStyle.None;

        var titleLabel = new Label
        {
            Text = title,
            Font = Theme.Semibold,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(20, 13)
        };
        var border = new Panel
        {
            Dock = DockStyle.Bottom,
            Height = 1,
            BackColor = Theme.Line
        };

        CloseButton = RoundedButton.Window(Glyph.Close, "Dialog schließen", true);
        CloseButton.Size = new Size(36, 28);
        CloseButton.Location = new Point(ClientSize.Width - 44, 8);
        CloseButton.Click += (_, _) => CloseDialog();

        TitleBar.Controls.Add(titleLabel);
        TitleBar.Controls.Add(CloseButton);
        TitleBar.Controls.Add(border);
        TitleBar.MouseDown += DragWindow;
        titleLabel.MouseDown += DragWindow;
        Controls.Add(TitleBar);

        Resize += (_, _) => LayoutTitleBar();
        KeyDown += (_, e) =>
        {
            if (e.KeyCode == Keys.Escape)
            {
                e.SuppressKeyPress = true;
                CloseDialog();
            }
        };
        LayoutTitleBar();
    }

    protected virtual void CloseDialog()
    {
        DialogResult = DialogResult.Cancel;
        Close();
    }

    protected void LayoutTitleBar()
    {
        TitleBar.SetBounds(0, 0, ClientSize.Width, 44);
        CloseButton.Location = new Point(Math.Max(8, ClientSize.Width - 44), 8);
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        try
        {
            var preference = 2; // DWMWCP_ROUND
            _ = DwmSetWindowAttribute(Handle, 33, ref preference, sizeof(int));
        }
        catch
        {
            // Windows 10 keeps square dialog corners.
        }
    }

    private void DragWindow(object? sender, MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left)
            return;
        ReleaseCapture();
        SendMessage(Handle, 0xA1, 0x2, 0);
    }

    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
}

internal sealed class NoticeDialog : EcosysDialog
{
    private NoticeDialog(
        string title,
        string heading,
        string message,
        string? detail,
        NoticeKind kind)
        : base(title, new Size(520, 300))
    {
        var (glyph, tone) = kind switch
        {
            NoticeKind.Success => (Glyph.Check, StatusTone.Success),
            NoticeKind.Warning => (Glyph.Warning, StatusTone.Warning),
            NoticeKind.Error => (Glyph.Warning, StatusTone.Error),
            _ => (Glyph.Info, StatusTone.Neutral)
        };

        var badge = new IconBadge
        {
            Glyph = glyph,
            Size = new Size(46, 46),
            Location = new Point(28, 64)
        };
        if (kind == NoticeKind.Info)
        {
            badge.IconColor = Theme.Info;
            badge.BadgeColor = Theme.InfoSurface;
            badge.BorderColor = Theme.LineStrong;
        }
        else
        {
            badge.SetTone(tone);
        }

        var headingLabel = new Label
        {
            Text = heading,
            Font = Theme.Heading,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(90, 68),
            Size = new Size(402, 30)
        };

        const int textWidth = 464;
        var messageSize = TextRenderer.MeasureText(
            message,
            Theme.Body,
            new Size(textWidth, 0),
            TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
        var messageHeight = Math.Max(24, messageSize.Height + 4);
        var messageLabel = new Label
        {
            Text = message,
            Font = Theme.Body,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            Location = new Point(28, 128),
            Size = new Size(textWidth, messageHeight)
        };

        var contentBottom = 128 + messageHeight;
        Label? detailLabel = null;
        if (!string.IsNullOrWhiteSpace(detail))
        {
            var detailSize = TextRenderer.MeasureText(
                detail,
                Theme.MonoSmall,
                new Size(textWidth, 0),
                TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
            var detailHeight = Math.Clamp(detailSize.Height + 4, 22, 64);
            detailLabel = new Label
            {
                Text = detail,
                Font = Theme.MonoSmall,
                ForeColor = Theme.Faint,
                BackColor = Color.Transparent,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(28, contentBottom + 12),
                Size = new Size(textWidth, detailHeight)
            };
            contentBottom += 12 + detailHeight;
        }

        var ok = RoundedButton.Primary("Verstanden");
        ok.Size = new Size(136, 40);
        ok.Location = new Point(ClientSize.Width - 28 - ok.Width, contentBottom + 24);
        ok.DialogResult = DialogResult.OK;
        ok.AccessibleName = "Hinweis schließen";
        AcceptButton = ok;
        CancelButton = ok;

        ClientSize = new Size(520, ok.Bottom + 24);
        AccessibleDescription = string.IsNullOrWhiteSpace(detail)
            ? $"{heading}. {message}"
            : $"{heading}. {message} {detail}";
        Controls.Add(badge);
        Controls.Add(headingLabel);
        Controls.Add(messageLabel);
        if (detailLabel is not null)
            Controls.Add(detailLabel);
        Controls.Add(ok);
        LayoutTitleBar();
    }

    public static void Show(
        IWin32Window? owner,
        string title,
        string heading,
        string message,
        string? detail = null,
        NoticeKind kind = NoticeKind.Info)
    {
        using var dialog = new NoticeDialog(title, heading, message, detail, kind);
        if (owner is not null)
            dialog.ShowDialog(owner);
        else
            dialog.ShowDialog();
    }
}

internal sealed class PairingDialog : EcosysDialog
{
    private readonly CancellationTokenRegistration registration;
    private readonly CancellationTokenSource nfcCancellation = new();

    public PairingDialog(
        string pairingCode,
        CancellationToken cancellationToken,
        NfcPairingService? nfcService = null,
        string? localFingerprint = null,
        string? warning = null)
        : base("Sicheres Gerät koppeln", new Size(520, 426))
    {
        var nfcAvailable = nfcService is not null && !string.IsNullOrWhiteSpace(localFingerprint);
        var extra = warning is null ? 0 : 34;
        if (nfcAvailable || extra > 0)
            ClientSize = new Size(520, 426 + extra + (nfcAvailable ? 80 : 0));
        var keyChanged = warning is not null;
        var badge = new IconBadge
        {
            Glyph = Glyph.ShieldCheck,
            Size = new Size(48, 48),
            Location = new Point(28, 64)
        };
        badge.SetTone(keyChanged ? StatusTone.Error : StatusTone.Success);

        var eyebrow = new Label
        {
            Text = keyChanged ? "GEÄNDERTER SCHLÜSSEL" : "NEUES GERÄT",
            Font = Theme.Section,
            ForeColor = keyChanged ? Theme.Danger : Theme.Accent,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(90, 64)
        };
        var heading = new Label
        {
            Text = keyChanged ? "Sicherheitsschlüssel hat sich geändert" : "Sicherheitscode vergleichen",
            Font = Theme.Heading,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(90, 82),
            Size = new Size(402, 30)
        };
        var body = new Label
        {
            Text = warning ?? "Öffne Ecosys auf dem anderen Gerät und vergleiche die Anzeige. Beide Geräte müssen exakt denselben Code zeigen und ihn bestätigen. Erst dann wird die Verbindung hergestellt.",
            Font = Theme.Body,
            ForeColor = keyChanged ? Theme.Danger : Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            Location = new Point(28, 132),
            Size = new Size(464, 48 + extra),
            AccessibleRole = keyChanged ? AccessibleRole.Alert : AccessibleRole.StaticText
        };

        var codePanel = new GlassPanel
        {
            FillColor = Theme.Surface,
            BorderColor = keyChanged ? Theme.DangerLine : Theme.AccentSoftLine,
            Radius = Theme.RadiusInner,
            Location = new Point(28, 196 + extra),
            Size = new Size(464, 92)
        };
        var code = new Label
        {
            Text = pairingCode,
            Dock = DockStyle.Fill,
            TextAlign = ContentAlignment.MiddleCenter,
            Font = Theme.MonoLarge,
            ForeColor = Theme.Accent,
            BackColor = Color.Transparent,
            AccessibleName = $"Sicherheitscode {pairingCode}"
        };
        codePanel.Controls.Add(code);

        var note = new Label
        {
            Text = keyChanged
                ? "Bestätige nur, wenn du das Gerät selbst neu eingerichtet hast und den Code auf beiden Geräten siehst. Sonst lehne ab."
                : "Bestätige nur, wenn du die Verbindung selbst auf dem anderen Gerät gestartet hast.",
            Font = Theme.BodySmall,
            ForeColor = keyChanged ? Theme.Danger : Theme.Faint,
            BackColor = Color.Transparent,
            AutoSize = false,
            Location = new Point(28, 304 + extra),
            Size = new Size(464, 36)
        };

        var actionTop = (nfcAvailable ? 436 : 360) + extra;
        var reject = RoundedButton.Secondary("Ablehnen");
        reject.Size = new Size(128, 42);
        reject.Location = new Point(ClientSize.Width - 28 - 196 - 12 - 128, actionTop);
        reject.DialogResult = DialogResult.No;
        reject.AccessibleName = "Kopplung ablehnen";
        reject.AccessibleDescription = "Lehnt die Verbindung ab. Der Sicherheitscode wird nicht bestätigt.";

        var approve = RoundedButton.Primary("Code stimmt überein", Glyph.Check);
        approve.Size = new Size(196, 42);
        approve.Location = new Point(ClientSize.Width - 28 - approve.Width, actionTop);
        approve.DialogResult = DialogResult.Yes;
        approve.AccessibleName = "Sicherheitscode bestätigen";
        approve.AccessibleDescription = "Bestätigt den Code und gibt die verschlüsselte Sitzung frei.";

        // Enter must never approve a pairing by accident.
        AcceptButton = reject;
        CancelButton = reject;

        Controls.Add(badge);
        Controls.Add(eyebrow);
        Controls.Add(heading);
        Controls.Add(body);
        Controls.Add(codePanel);
        Controls.Add(note);

        if (nfcAvailable)
        {
            var nfcButton = RoundedButton.Secondary("Mit NFC authentifizieren", Glyph.Sync);
            nfcButton.Size = new Size(260, 42);
            nfcButton.Location = new Point(28, 356 + extra);
            nfcButton.AccessibleName = "Mit NFC authentifizieren";
            nfcButton.AccessibleDescription = "Startet den NFC-Lesevorgang. Halte das Android-Gerät mit aktivem NFC-Pairing-Modus an den NFC-Leser.";

            var nfcStatus = new Label
            {
                Text = "Optional: Alternativ zum Codevergleich den NFC-Leser nutzen.",
                Font = Theme.BodySmall,
                ForeColor = Theme.Faint,
                BackColor = Color.Transparent,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(28, 406 + extra),
                Size = new Size(464, 20),
                AccessibleName = "NFC-Status"
            };

            nfcButton.Click += async (_, _) =>
            {
                if (!nfcButton.Enabled)
                    return;
                nfcButton.Enabled = false;
                nfcStatus.Text = "NFC aktiv – halte das Android-Gerät an den NFC-Leser …";
                try
                {
                    using var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, nfcCancellation.Token);
                    var (ok, message) = await nfcService!.WaitForPairingAsync(pairingCode, localFingerprint!, linked.Token);
                    if (IsDisposed || Disposing)
                        return;
                    if (ok)
                    {
                        nfcStatus.Text = message;
                        DialogResult = DialogResult.Yes;
                        Close();
                        return;
                    }
                    nfcStatus.Text = message;
                }
                catch (Exception)
                {
                    if (!IsDisposed && !Disposing)
                        nfcStatus.Text = "NFC ist fehlgeschlagen. Bitte erneut versuchen oder den Code vergleichen.";
                }
                if (!IsDisposed && !Disposing)
                    nfcButton.Enabled = true;
            };

            Controls.Add(nfcButton);
            Controls.Add(nfcStatus);
        }

        Controls.Add(reject);
        Controls.Add(approve);

        registration = cancellationToken.Register(() =>
        {
            if (IsDisposed || !IsHandleCreated)
                return;
            try { BeginInvoke((Action)Close); }
            catch (InvalidOperationException) { }
        });
        Shown += (_, _) =>
        {
            if (cancellationToken.IsCancellationRequested)
            {
                Close();
                return;
            }
            reject.Focus();
        };
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        try { nfcCancellation.Cancel(); }
        catch (ObjectDisposedException) { }
        base.OnFormClosed(e);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            registration.Dispose();
            try { nfcCancellation.Cancel(); }
            catch (ObjectDisposedException) { }
            nfcCancellation.Dispose();
        }
        base.Dispose(disposing);
    }
}

internal sealed class InputShell : Panel
{
    private bool focused;

    public TextBox Editor { get; }

    public InputShell()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Theme.Input;
        Padding = new Padding(12);

        Editor = new TextBox
        {
            Multiline = true,
            AcceptsReturn = true,
            ScrollBars = ScrollBars.Vertical,
            MaxLength = 16 * 1024,
            BorderStyle = BorderStyle.None,
            BackColor = Theme.Input,
            ForeColor = Theme.Ink,
            Font = Theme.Body,
            Dock = DockStyle.Fill,
            PlaceholderText = "Nachricht eingeben …",
            AccessibleName = "Nachrichtentext",
            AccessibleDescription = "Maximal 16.000 Zeichen. Strg und Enter senden die Nachricht."
        };
        Editor.GotFocus += (_, _) =>
        {
            focused = true;
            Invalidate();
        };
        Editor.LostFocus += (_, _) =>
        {
            focused = false;
            Invalidate();
        };
        Controls.Add(Editor);
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(Parent?.BackColor ?? Theme.Card);
        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using var path = Theme.RoundRect(bounds, Theme.RadiusInner);
        using var fill = new SolidBrush(Theme.Input);
        using var border = new Pen(focused ? Theme.Accent : Theme.LineStrong, focused ? 1.6f : 1f);
        graphics.FillPath(fill, path);
        graphics.DrawPath(border, path);
    }
}

internal sealed class MessageComposerDialog : EcosysDialog
{
    private readonly InputShell input = new();
    private readonly Label error = new();

    public string MessageText => input.Editor.Text.Trim();

    public MessageComposerDialog()
        : base("Sichere Nachricht", new Size(580, 436))
    {
        var heading = new Label
        {
            Text = "Nachricht senden",
            Font = Theme.Heading,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(28, 64)
        };
        var subtitle = new Label
        {
            Text = "Die Nachricht wird über den authentifizierten Noise-XX-Kanal verschlüsselt übertragen.",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(28, 96),
            Size = new Size(524, 22)
        };

        input.Location = new Point(28, 132);
        input.Size = new Size(524, 190);

        error.Text = "";
        error.Font = Theme.BodySmall;
        error.ForeColor = Theme.Danger;
        error.BackColor = Color.Transparent;
        error.AutoSize = false;
        error.AutoEllipsis = true;
        error.Location = new Point(28, 332);
        error.Size = new Size(340, 20);
        error.AccessibleRole = AccessibleRole.Alert;
        error.LiveSetting = AutomationLiveSetting.Assertive;

        var hint = new Label
        {
            Text = "Strg + Enter zum Senden",
            Font = Theme.BodySmall,
            ForeColor = Theme.Faint,
            BackColor = Color.Transparent,
            AutoSize = false,
            TextAlign = ContentAlignment.MiddleRight,
            Location = new Point(368, 332),
            Size = new Size(184, 20)
        };

        var cancel = RoundedButton.Secondary("Abbrechen");
        cancel.Size = new Size(120, 42);
        cancel.Location = new Point(ClientSize.Width - 28 - 206 - 12 - 120, 370);
        cancel.DialogResult = DialogResult.Cancel;
        cancel.AccessibleName = "Nachricht verwerfen";

        var send = RoundedButton.Primary("Verschlüsselt senden", Glyph.Lock);
        send.Size = new Size(206, 42);
        send.Location = new Point(ClientSize.Width - 28 - send.Width, 370);
        send.AccessibleName = "Nachricht verschlüsselt senden";
        send.AccessibleDescription = "Sendet den Text über die authentifizierte Noise-XX-Sitzung.";
        send.Click += (_, _) => TrySend();

        AcceptButton = send;
        CancelButton = cancel;
        input.Editor.KeyDown += (_, e) =>
        {
            if (e.Control && e.KeyCode == Keys.Enter)
            {
                e.SuppressKeyPress = true;
                TrySend();
            }
        };

        Controls.Add(heading);
        Controls.Add(subtitle);
        Controls.Add(input);
        Controls.Add(error);
        Controls.Add(hint);
        Controls.Add(cancel);
        Controls.Add(send);
        Shown += (_, _) => input.Editor.Focus();
    }

    private void TrySend()
    {
        if (string.IsNullOrWhiteSpace(input.Editor.Text))
        {
            const string message = "Bitte gib zuerst eine Nachricht ein.";
            error.Text = message;
            input.Editor.AccessibleDescription = $"Fehler: {message} Maximal 16.000 Zeichen. Strg und Enter senden die Nachricht.";
            input.Editor.Focus();
            return;
        }

        error.Text = "";
        input.Editor.AccessibleDescription = "Maximal 16.000 Zeichen. Strg und Enter senden die Nachricht.";
        DialogResult = DialogResult.OK;
    }
}

/// <summary>Explicit consent prompt for one incoming file offer. Enter rejects by default.</summary>
internal sealed class FileOfferDialog : EcosysDialog
{
    public FileOfferDialog(IncomingFileOffer offer, string senderName)
        : base("Datei empfangen", new Size(540, 442))
    {
        var badge = new IconBadge
        {
            Glyph = Glyph.Folder,
            Size = new Size(48, 48),
            Location = new Point(28, 64)
        };
        badge.SetTone(StatusTone.Success);

        var eyebrow = new Label
        {
            Text = "EINGEHENDE DATEI",
            Font = Theme.Section,
            ForeColor = Theme.Accent,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(90, 64)
        };
        var heading = new Label
        {
            Text = "Datei annehmen?",
            Font = Theme.Heading,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(90, 82),
            Size = new Size(402, 30)
        };

        var sender = string.IsNullOrWhiteSpace(senderName) ? "Das andere Gerät" : senderName.Trim();
        var body = new Label
        {
            Text = $"{sender} möchte dir eine Datei senden. Nimm nur Dateien an, die du erwartest.",
            Font = Theme.Body,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            UseMnemonic = false,
            Location = new Point(28, 128),
            Size = new Size(484, 44)
        };

        var filePanel = new GlassPanel
        {
            FillColor = Theme.Surface,
            BorderColor = Theme.AccentSoftLine,
            Radius = Theme.RadiusInner,
            Location = new Point(28, 184),
            Size = new Size(484, 86)
        };
        var fileName = new Label
        {
            Text = offer.FileName,
            Font = Theme.BodyStrong,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            UseMnemonic = false,
            Location = new Point(16, 16),
            Size = new Size(452, 22),
            AccessibleName = $"Dateiname {offer.FileName}"
        };
        var fileMeta = new Label
        {
            Text = $"{FileTransferRules.FormatSize(offer.Size)} · {offer.Chunks} Chunk{(offer.Chunks == 1 ? "" : "s")} · SHA-256-geprüft",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            UseMnemonic = false,
            Location = new Point(16, 44),
            Size = new Size(452, 20)
        };
        filePanel.Controls.Add(fileName);
        filePanel.Controls.Add(fileMeta);

        var note = new Label
        {
            Text = "Erst nach deiner Zustimmung wird eine private Teil-Datei angelegt. Ecosys speichert die Datei nur, wenn Größe und SHA-256 stimmen; sonst wird sie gelöscht.",
            Font = Theme.BodySmall,
            ForeColor = Theme.Faint,
            BackColor = Color.Transparent,
            AutoSize = false,
            Location = new Point(28, 286),
            Size = new Size(484, 48)
        };

        var reject = RoundedButton.Secondary("Ablehnen");
        reject.Size = new Size(128, 42);
        reject.Location = new Point(ClientSize.Width - 28 - 150 - 12 - 128, 376);
        reject.DialogResult = DialogResult.No;
        reject.AccessibleName = "Datei ablehnen";
        reject.AccessibleDescription = "Lehnt das Dateiangebot ab. Es wird keine Datei gespeichert.";

        var accept = RoundedButton.Primary("Annehmen", Glyph.Check);
        accept.Size = new Size(150, 42);
        accept.Location = new Point(ClientSize.Width - 28 - accept.Width, 376);
        accept.DialogResult = DialogResult.Yes;
        accept.AccessibleName = "Datei annehmen";
        accept.AccessibleDescription = "Nimmt das Dateiangebot an. Die Datei wird geprüft und im Downloads-Ordner gespeichert.";

        // Enter must never accept an incoming file by accident.
        AcceptButton = reject;
        CancelButton = reject;

        Controls.Add(badge);
        Controls.Add(eyebrow);
        Controls.Add(heading);
        Controls.Add(body);
        Controls.Add(filePanel);
        Controls.Add(note);
        Controls.Add(reject);
        Controls.Add(accept);
        Shown += (_, _) => reject.Focus();
    }
}

/// <summary>
/// Explicit send path chooser. The user must choose Bluetooth or local network
/// first, then a device that was found through exactly that path.
/// </summary>
internal sealed class SendTargetDialog : EcosysDialog
{
    private readonly IReadOnlyList<BluetoothDeviceInfo> bluetoothDevices;
    private readonly IReadOnlyList<BluetoothDeviceInfo> networkDevices;
    private readonly string? connectedDeviceId;
    private readonly RoundedButton bluetoothRoute;
    private readonly RoundedButton networkRoute;
    private readonly Label pathHint = new();
    private readonly FlowLayoutPanel devicePanel = new();

    public TransportKind? SelectedPath { get; private set; }
    public BluetoothDeviceInfo? SelectedDevice { get; private set; }

    public SendTargetDialog(
        IReadOnlyList<BluetoothDeviceInfo> bluetoothDevices,
        IReadOnlyList<BluetoothDeviceInfo> networkDevices,
        string? connectedDeviceId)
        : base("Senden über", new Size(560, 520))
    {
        this.bluetoothDevices = bluetoothDevices;
        this.networkDevices = networkDevices;
        this.connectedDeviceId = connectedDeviceId;

        var heading = new Label
        {
            Text = "Weg für das Senden wählen",
            Font = Theme.Heading,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(28, 64),
            Size = new Size(504, 30)
        };
        var body = new Label
        {
            Text = "Ecosys entscheidet nicht automatisch. Wähle ausdrücklich Bluetooth oder das lokale Netzwerk und danach ein Gerät, das über diesen Weg gefunden wurde.",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            Location = new Point(28, 96),
            Size = new Size(504, 40)
        };

        bluetoothRoute = RoundedButton.Primary("Bluetooth", Glyph.Bluetooth);
        bluetoothRoute.Size = new Size(220, 42);
        bluetoothRoute.Location = new Point(28, 146);
        bluetoothRoute.AccessibleName = "Senden über Bluetooth";
        bluetoothRoute.AccessibleDescription = "Wählt Bluetooth als Sendeweg und zeigt nur per Bluetooth gefundene Geräte.";
        bluetoothRoute.Click += (_, _) => SelectPath(TransportKind.Bluetooth);

        networkRoute = RoundedButton.Secondary("Netzwerk", Glyph.Wlan);
        networkRoute.Size = new Size(220, 42);
        networkRoute.Location = new Point(bluetoothRoute.Right + 12, 146);
        networkRoute.AccessibleName = "Senden über Netzwerk";
        networkRoute.AccessibleDescription = "Wählt das lokale Netzwerk als Sendeweg und zeigt nur im Netzwerk gefundene Geräte.";
        networkRoute.Click += (_, _) => SelectPath(TransportKind.Network);

        pathHint.Text = "Noch kein Weg gewählt.";
        pathHint.Font = Theme.BodySmall;
        pathHint.ForeColor = Theme.Muted;
        pathHint.BackColor = Color.Transparent;
        pathHint.AutoSize = false;
        pathHint.AutoEllipsis = true;
        pathHint.Location = new Point(28, 198);
        pathHint.Size = new Size(504, 20);

        devicePanel.FlowDirection = FlowDirection.TopDown;
        devicePanel.WrapContents = false;
        devicePanel.AutoScroll = true;
        devicePanel.BackColor = Color.Transparent;
        devicePanel.Location = new Point(28, 226);
        devicePanel.Size = new Size(504, 216);

        var cancel = RoundedButton.Secondary("Abbrechen");
        cancel.Size = new Size(120, 42);
        cancel.Location = new Point(ClientSize.Width - 28 - cancel.Width, 460);
        cancel.DialogResult = DialogResult.Cancel;
        cancel.AccessibleName = "Senden abbrechen";
        CancelButton = cancel;

        Controls.Add(heading);
        Controls.Add(body);
        Controls.Add(bluetoothRoute);
        Controls.Add(networkRoute);
        Controls.Add(pathHint);
        Controls.Add(devicePanel);
        Controls.Add(cancel);

        // No path is preselected: the user must choose the send path explicitly.
        ApplyRouteStyle(bluetoothRoute, false);
        ApplyRouteStyle(networkRoute, false);
        pathHint.Text = "Noch kein Weg gewählt.";
        var initialHint = new Label
        {
            Text = "Wähle zuerst Bluetooth oder Netzwerk. Danach werden nur die über diesen Weg gefundenen Geräte angezeigt.",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            Size = new Size(468, 48)
        };
        devicePanel.Controls.Add(initialHint);
    }

    private void SelectPath(TransportKind path)
    {
        SelectedPath = path;
        SelectedDevice = null;
        ApplyRouteStyle(bluetoothRoute, path == TransportKind.Bluetooth);
        ApplyRouteStyle(networkRoute, path == TransportKind.Network);
        var devices = path == TransportKind.Network ? networkDevices : bluetoothDevices;
        var pathLabel = path == TransportKind.Network ? "Netzwerk" : "Bluetooth";
        pathHint.Text = devices.Count == 0
            ? $"Keine Geräte über {pathLabel} gefunden."
            : $"{devices.Count} Gerät{(devices.Count == 1 ? "" : "e")} über {pathLabel} gefunden – wähle eines aus.";
        devicePanel.SuspendLayout();
        // Disposing a control removes it from Controls, so iterate over a copy;
        // otherwise every second control is skipped and never disposed.
        var previous = devicePanel.Controls.Cast<Control>().ToArray();
        devicePanel.Controls.Clear();
        foreach (var control in previous)
            control.Dispose();

        if (devices.Count == 0)
        {
            var empty = new Label
            {
                Text = $"Suche zuerst in der Geräteübersicht über „{pathLabel}“ und starte das Senden danach erneut.",
                Font = Theme.BodySmall,
                ForeColor = Theme.Muted,
                BackColor = Color.Transparent,
                AutoSize = false,
                Size = new Size(468, 48)
            };
            devicePanel.Controls.Add(empty);
        }
        else
        {
            foreach (var device in devices)
            {
                var isConnected = connectedDeviceId is not null &&
                    string.Equals(device.Id, connectedDeviceId, StringComparison.Ordinal);
                var button = RoundedButton.Quiet(device.Name, Glyph.ArrowRight);
                button.Size = new Size(468, 44);
                button.Margin = new Padding(0, 0, 0, 8);
                button.Text = $"{device.Name} · {device.Detail}{(isConnected ? " · verbunden" : "")}";
                button.AccessibleName = $"{device.Name} für das Senden über {pathLabel} auswählen";
                button.AccessibleDescription = $"Wählt {device.Name} ({device.Detail}) als Ziel. Verbindet zuerst sicher, falls nötig.";
                var chosen = device;
                button.Click += (_, _) =>
                {
                    SelectedPath = path;
                    SelectedDevice = chosen;
                    DialogResult = DialogResult.OK;
                    Close();
                };
                devicePanel.Controls.Add(button);
            }
        }
        devicePanel.ResumeLayout(true);
    }

    private static void ApplyRouteStyle(RoundedButton button, bool selected)
    {
        if (selected)
        {
            button.FillColor = Theme.Accent;
            button.HoverColor = Theme.AccentHover;
            button.PressedColor = Theme.AccentPressed;
            button.TextColor = Theme.AccentText;
            button.HoverTextColor = Theme.AccentText;
            button.OutlineColor = Color.Transparent;
        }
        else
        {
            button.FillColor = Theme.SurfaceRaised;
            button.HoverColor = Theme.SurfaceHover;
            button.PressedColor = Theme.Surface;
            button.TextColor = Theme.Ink;
            button.HoverTextColor = Theme.Ink;
            button.OutlineColor = Theme.LineStrong;
        }
        button.Invalidate();
    }
}

/// <summary>Small yes/no dialog for destructive or sensitive actions.</summary>
internal sealed class ConfirmDialog : EcosysDialog
{
    public ConfirmDialog(string title, string heading, string message, string confirmLabel)
        : base(title, new Size(520, 330))
    {
        var headingLabel = new Label
        {
            Text = heading,
            Font = Theme.Heading,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(28, 66),
            Size = new Size(464, 32)
        };
        var messageLabel = new Label
        {
            Text = message,
            Font = Theme.Body,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            Location = new Point(28, 110),
            Size = new Size(464, 104)
        };
        var cancel = RoundedButton.Secondary("Abbrechen");
        cancel.Size = new Size(128, 42);
        cancel.Location = new Point(ClientSize.Width - 28 - 196 - 12 - 128, 264);
        cancel.DialogResult = DialogResult.Cancel;
        AcceptButton = cancel;
        CancelButton = cancel;

        var confirm = RoundedButton.Primary(confirmLabel, Glyph.Check);
        confirm.Size = new Size(196, 42);
        confirm.Location = new Point(ClientSize.Width - 28 - confirm.Width, 264);
        confirm.DialogResult = DialogResult.OK;
        confirm.AccessibleName = confirmLabel;

        Controls.Add(headingLabel);
        Controls.Add(messageLabel);
        Controls.Add(cancel);
        Controls.Add(confirm);
        Shown += (_, _) => cancel.Focus();
    }
}

/// <summary>Single-line text prompt used to rename a known device.</summary>
internal sealed class RenameDialog : EcosysDialog
{
    private readonly TextBox editor = new();
    private readonly Label error = new();

    public string NewName => editor.Text.Trim();

    public RenameDialog(string currentName)
        : base("Gerät umbenennen", new Size(520, 300))
    {
        var heading = new Label
        {
            Text = "Anzeigename festlegen",
            Font = Theme.Heading,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(28, 66),
            Size = new Size(464, 32)
        };
        var hint = new Label
        {
            Text = "Der Name gilt nur auf diesem Gerät und ändert nicht die Noise-Schlüsselbindung.",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            Location = new Point(28, 104),
            Size = new Size(464, 36)
        };

        editor.Text = currentName;
        editor.MaxLength = 64;
        editor.Font = Theme.Body;
        editor.BackColor = Theme.Input;
        editor.ForeColor = Theme.Ink;
        editor.BorderStyle = BorderStyle.FixedSingle;
        editor.Location = new Point(28, 152);
        editor.Size = new Size(464, 32);
        editor.AccessibleName = "Neuer Anzeigename";
        editor.AccessibleDescription = "Maximal 64 Zeichen. Enter übernimmt den Namen.";

        error.Text = "";
        error.Font = Theme.BodySmall;
        error.ForeColor = Theme.Danger;
        error.BackColor = Color.Transparent;
        error.AutoSize = false;
        error.AutoEllipsis = true;
        error.Location = new Point(28, 194);
        error.Size = new Size(464, 20);
        error.AccessibleRole = AccessibleRole.Alert;

        var cancel = RoundedButton.Secondary("Abbrechen");
        cancel.Size = new Size(128, 42);
        cancel.Location = new Point(ClientSize.Width - 28 - 196 - 12 - 128, 234);
        cancel.DialogResult = DialogResult.Cancel;
        CancelButton = cancel;

        var save = RoundedButton.Primary("Übernehmen", Glyph.Check);
        save.Size = new Size(196, 42);
        save.Location = new Point(ClientSize.Width - 28 - save.Width, 234);
        save.AccessibleName = "Namen übernehmen";
        save.Click += (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(editor.Text))
            {
                error.Text = "Bitte einen Namen eingeben.";
                editor.Focus();
                return;
            }
            DialogResult = DialogResult.OK;
            Close();
        };
        AcceptButton = save;

        Controls.Add(heading);
        Controls.Add(hint);
        Controls.Add(editor);
        Controls.Add(error);
        Controls.Add(cancel);
        Controls.Add(save);
        Shown += (_, _) =>
        {
            editor.Focus();
            editor.SelectAll();
        };
    }
}

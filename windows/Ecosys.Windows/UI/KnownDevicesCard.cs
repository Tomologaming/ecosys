using System.Drawing.Drawing2D;
using Ecosys.Windows.Security;
using Ecosys.Windows.Sync;

namespace Ecosys.Windows.UI;

/// <summary>One confirmed known device with direct connect, rename and forget actions.</summary>
internal sealed class KnownDeviceRow : Control
{
    private readonly KnownDevice device;
    private readonly bool isConnected;
    private readonly RoundedButton connectButton;
    private readonly RoundedButton renameButton;
    private readonly RoundedButton forgetButton;

    public event EventHandler<KnownDevice>? ConnectRequested;
    public event EventHandler<KnownDevice>? RenameRequested;
    public event EventHandler<KnownDevice>? ForgetRequested;

    public string DeviceId => device.Id;

    public void FocusConnect() => connectButton.Focus();

    public KnownDeviceRow(KnownDevice device, bool isConnected)
    {
        this.device = device;
        this.isConnected = isConnected;
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Card;
        TabStop = false;
        AccessibleRole = AccessibleRole.Grouping;
        AccessibleName = $"{device.Name}. {Meta(device, isConnected)}";
        AccessibleDescription = "Bekanntes, zuvor bestätigtes Gerät. Verbinden nutzt die vorhandene Noise-Authentifizierung.";

        connectButton = RoundedButton.Tint(isConnected ? "Verbunden" : "Verbinden", Glyph.Sync);
        connectButton.Size = new Size(132, 34);
        connectButton.AccessibleName = isConnected
            ? $"{device.Name} ist verbunden"
            : $"Mit {device.Name} verbinden";
        connectButton.AccessibleDescription = "Verbindet direkt über die gespeicherte Adresse und eine kurze Suche. Der SAS-Code wird wie gewohnt bestätigt.";
        connectButton.Enabled = !isConnected;
        connectButton.Click += (_, _) => ConnectRequested?.Invoke(this, device);

        renameButton = RoundedButton.Secondary("Umbenennen");
        renameButton.Size = new Size(120, 34);
        renameButton.AccessibleName = $"{device.Name} umbenennen";
        renameButton.Click += (_, _) => RenameRequested?.Invoke(this, device);

        forgetButton = RoundedButton.Quiet("Entfernen", Glyph.Trash);
        forgetButton.Size = new Size(118, 34);
        forgetButton.AccessibleName = $"{device.Name} entfernen";
        forgetButton.AccessibleDescription = "Entfernt das Gerät aus der Liste der bekannten Geräte.";
        forgetButton.Click += (_, _) => ForgetRequested?.Invoke(this, device);

        Controls.Add(connectButton);
        Controls.Add(renameButton);
        Controls.Add(forgetButton);
        Height = 72;
        PositionButtons();
    }

    public static string Meta(KnownDevice device, bool connected)
    {
        var platform = PlatformPresentation.DisplayName(device.Platform);
        var seen = KnownPeers.DescribeLastSeen(DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), device.LastConnectedAt);
        var parts = new List<string> { platform, $"zuletzt verbunden {seen}" };
        if (!string.IsNullOrWhiteSpace(device.LastAddress))
        {
            var route = device.LastAddress.StartsWith("lan:", StringComparison.Ordinal)
                ? "WLAN"
                : "Bluetooth";
            parts.Add(route);
        }
        if (connected)
            parts.Add("verbunden");
        return string.Join(" · ", parts);
    }

    private void PositionButtons()
    {
        if (connectButton is null || renameButton is null || forgetButton is null)
            return;
        var right = Math.Max(8, Width - 14);
        forgetButton.Location = new Point(right - forgetButton.Width, (Height - forgetButton.Height) / 2);
        renameButton.Location = new Point(forgetButton.Left - 8 - renameButton.Width, (Height - renameButton.Height) / 2);
        connectButton.Location = new Point(renameButton.Left - 8 - connectButton.Width, (Height - connectButton.Height) / 2);
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        PositionButtons();
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(BackColor);
        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using (var path = Theme.RoundRect(bounds, Theme.RadiusInner))
        using (var fill = new SolidBrush(Theme.Surface))
        using (var border = new Pen(isConnected ? Theme.AccentSoftLine : Theme.Line))
        {
            graphics.FillPath(fill, path);
            graphics.DrawPath(border, path);
        }

        var badge = 38;
        var badgeRect = new RectangleF(16, (Height - badge) / 2f, badge, badge);
        using (var badgePath = Theme.RoundRect(badgeRect, 11))
        using (var badgeFill = new SolidBrush(Theme.AccentSoft))
        using (var badgeBorder = new Pen(Theme.AccentSoftLine))
        {
            graphics.FillPath(badgeFill, badgePath);
            graphics.DrawPath(badgeBorder, badgePath);
        }
        IconPainter.Draw(
            graphics,
            PlatformPresentation.GlyphFor(device.Platform),
            new RectangleF(badgeRect.X + 9, badgeRect.Y + 9, badge - 18, badge - 18),
            Theme.Accent);

        var textX = 68;
        if (isConnected)
        {
            using var dot = new SolidBrush(Theme.Accent);
            graphics.FillEllipse(dot, textX, 21, 6, 6);
            textX += 12;
        }

        var textWidth = Math.Max(40, connectButton.Left - textX - 14);
        TextRenderer.DrawText(
            graphics,
            device.Name,
            Theme.CardTitle,
            new Rectangle(textX, 13, textWidth, 24),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            Meta(device, isConnected),
            Theme.BodySmall,
            new Rectangle(68, 37, Math.Max(40, connectButton.Left - 68 - 14), 20),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

/// <summary>Card listing confirmed known devices stored by the shared Rust core.</summary>
internal sealed class KnownDevicesCard : GlassPanel
{
    private const int HeaderHeight = 74;
    private const int RowHeight = 72;
    private const int RowGap = 8;

    private readonly Label detail = new();
    private readonly Panel rows = new();
    private int rowsHeight;

    public event EventHandler<KnownDevice>? ConnectRequested;
    public event EventHandler<KnownDevice>? RenameRequested;
    public event EventHandler<KnownDevice>? ForgetRequested;

    public KnownDevicesCard()
    {
        Radius = Theme.RadiusCard;
        AccessibleName = "Bekannte Geräte";

        var title = new Label
        {
            Text = "Bekannte Geräte",
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(24, 18),
            Size = new Size(360, 26)
        };

        detail.Text = "Noch keine bestätigten Geräte gespeichert.";
        detail.Font = Theme.BodySmall;
        detail.ForeColor = Theme.Muted;
        detail.BackColor = Color.Transparent;
        detail.AutoSize = false;
        detail.AutoEllipsis = true;
        detail.Location = new Point(24, 44);
        detail.Size = new Size(360, 20);

        rows.BackColor = Theme.Card;
        rows.Location = new Point(24, HeaderHeight);

        Controls.Add(title);
        Controls.Add(detail);
        Controls.Add(rows);
        Resize += (_, _) => LayoutCard();
        LayoutCard();
    }

    public void Refresh(IReadOnlyList<KnownDevice> devices, string? connectedId)
    {
        string? focusedId = null;
        foreach (Control control in rows.Controls)
        {
            if (control is KnownDeviceRow row && row.ContainsFocus)
            {
                focusedId = row.DeviceId;
                break;
            }
        }

        detail.Text = devices.Count == 0
            ? "Noch keine bestätigten Geräte. Ein Eintrag entsteht nach einer erfolgreichen Noise-Verbindung mit SAS-Bestätigung."
            : $"{devices.Count} {(devices.Count == 1 ? "bestätigtes Gerät" : "bestätigte Geräte")} · Verbindung über gespeicherte Adresse und kurze Suche";

        foreach (Control control in rows.Controls)
            control.Dispose();
        rows.Controls.Clear();

        var y = 0;
        foreach (var device in devices)
        {
            var row = new KnownDeviceRow(device, string.Equals(connectedId, device.Id, StringComparison.Ordinal))
            {
                Location = new Point(0, y),
                Width = Math.Max(300, rows.Width)
            };
            row.ConnectRequested += (_, value) => ConnectRequested?.Invoke(this, value);
            row.RenameRequested += (_, value) => RenameRequested?.Invoke(this, value);
            row.ForgetRequested += (_, value) => ForgetRequested?.Invoke(this, value);
            rows.Controls.Add(row);
            y += RowHeight + RowGap;
        }

        rowsHeight = devices.Count == 0 ? 0 : devices.Count * (RowHeight + RowGap) - RowGap;
        LayoutCard();

        if (focusedId is not null && IsHandleCreated)
        {
            var targetId = focusedId;
            try
            {
                BeginInvoke((Action)(() =>
                {
                    if (IsDisposed)
                        return;
                    foreach (Control control in rows.Controls)
                    {
                        if (control is KnownDeviceRow row && row.DeviceId == targetId)
                        {
                            row.FocusConnect();
                            return;
                        }
                    }
                }));
            }
            catch (InvalidOperationException)
            {
                // The card closed between the check and the call.
            }
        }
    }

    private void LayoutCard()
    {
        var width = Math.Max(320, ClientSize.Width);
        detail.SetBounds(24, 44, Math.Max(160, width - 48), 20);
        rows.SetBounds(24, HeaderHeight, Math.Max(200, width - 48), Math.Max(0, rowsHeight));

        foreach (Control row in rows.Controls)
            row.SetBounds(0, row.Top, Math.Max(200, rows.Width), RowHeight);

        var targetHeight = HeaderHeight + rowsHeight + (rowsHeight > 0 ? 20 : 14);
        if (Height != targetHeight)
            Height = targetHeight;
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        LayoutCard();
    }
}

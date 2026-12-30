using System.Drawing.Drawing2D;
using Ecosys.Windows.Transport;

namespace Ecosys.Windows.UI;

internal sealed class EmptyState : Control
{
    private string title = "";
    private string detail = "";
    private Glyph glyph = Glyph.Search;

    public EmptyState()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Card;
        Height = 86;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
    }

    public void SetContent(Glyph newGlyph, string newTitle, string newDetail)
    {
        if (glyph == newGlyph &&
            string.Equals(title, newTitle, StringComparison.Ordinal) &&
            string.Equals(detail, newDetail, StringComparison.Ordinal))
            return;
        glyph = newGlyph;
        title = newTitle;
        detail = newDetail;
        AccessibleName = $"{title}. {detail}";
        AccessibleDescription = detail;
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(BackColor);
        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using var path = Theme.RoundRect(bounds, Theme.RadiusInner);
        using var fill = new SolidBrush(Theme.Surface);
        using var border = new Pen(Theme.Line);
        graphics.FillPath(fill, path);
        graphics.DrawPath(border, path);

        var badge = 36;
        var badgeRect = new RectangleF(16, (Height - badge) / 2f, badge, badge);
        using (var badgePath = Theme.RoundRect(badgeRect, 10))
        using (var badgeFill = new SolidBrush(Theme.AccentSoft))
        {
            graphics.FillPath(badgeFill, badgePath);
        }
        IconPainter.Draw(graphics, glyph, new RectangleF(badgeRect.X + 9, badgeRect.Y + 9, badge - 18, badge - 18), Theme.Accent);

        var textX = 66;
        var textWidth = Math.Max(40, Width - textX - 18);
        TextRenderer.DrawText(
            graphics,
            title,
            Theme.BodyStrong,
            new Rectangle(textX, 17, textWidth, 22),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            detail,
            Theme.BodySmall,
            new Rectangle(textX, 39, textWidth, 20),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

internal sealed class DeviceRow : Control
{
    private readonly BluetoothDeviceInfo device;
    private readonly RoundedButton connectButton;

    public event EventHandler<BluetoothDeviceInfo>? ConnectRequested;

    public DeviceRow(BluetoothDeviceInfo device)
    {
        this.device = device;
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Card;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
        AccessibleName = $"{device.Name}, {device.Detail}";
        AccessibleDescription = "Erkanntes Ecosys-Gerät. Mit der Schaltfläche Verbinden starten.";

        connectButton = RoundedButton.Primary("Verbinden");
        connectButton.Size = new Size(108, 36);
        connectButton.AccessibleName = $"Mit {device.Name} verbinden";
        connectButton.AccessibleDescription = "Startet den sicheren Verbindungsaufbau zu diesem Gerät.";
        connectButton.Click += (_, _) => ConnectRequested?.Invoke(this, this.device);
        Controls.Add(connectButton);
        // OnSizeChanged raises OnResize, which positions the button. Set the
        // height only after connectButton exists; otherwise returning scan
        // results threw NullReferenceException in PositionButton.
        Height = 74;
        PositionButton();
    }

    private void PositionButton()
    {
        if (connectButton is null)
            return;
        connectButton.Location = new Point(Math.Max(8, Width - 16 - connectButton.Width), (Height - connectButton.Height) / 2);
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        PositionButton();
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
        using (var border = new Pen(Theme.Line))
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
        var rowGlyph = device.Id.StartsWith("lan:", StringComparison.Ordinal) ? Glyph.Wlan : Glyph.Bluetooth;
        IconPainter.Draw(graphics, rowGlyph, new RectangleF(badgeRect.X + 9, badgeRect.Y + 9, badge - 18, badge - 18), Theme.Accent);

        var textX = 68;
        var textWidth = Math.Max(40, connectButton.Left - textX - 14);
        TextRenderer.DrawText(
            graphics,
            device.Name,
            Theme.CardTitle,
            new Rectangle(textX, 14, textWidth, 24),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            device.Detail,
            Theme.BodySmall,
            new Rectangle(textX, 38, textWidth, 20),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

internal sealed class DeviceListPanel : Panel
{
    private readonly List<BluetoothDeviceInfo> devices = new();
    private const int RowHeight = 74;
    private const int RowGap = 8;
    private string emptyTitle = "Noch nicht gesucht";
    private string emptyDetail = "Tippe auf „Suchen“, um Ecosys-Geräte in der Nähe zu finden.";

    public event EventHandler<BluetoothDeviceInfo>? ConnectRequested;

    public bool HasDevices => devices.Count > 0;

    public DeviceListPanel()
    {
        DoubleBuffered = true;
        BackColor = Theme.Card;
    }

    public void SetDevices(IReadOnlyList<BluetoothDeviceInfo> items, string newEmptyTitle, string newEmptyDetail)
    {
        devices.Clear();
        devices.AddRange(items);
        emptyTitle = newEmptyTitle;
        emptyDetail = newEmptyDetail;
        Rebuild();
    }

    public void SetEmptyText(string newEmptyTitle, string newEmptyDetail)
    {
        emptyTitle = newEmptyTitle;
        emptyDetail = newEmptyDetail;
        if (devices.Count == 0)
            Rebuild();
    }

    private void Rebuild()
    {
        SuspendLayout();
        foreach (Control control in Controls)
            control.Dispose();
        Controls.Clear();

        if (devices.Count == 0)
        {
            var empty = new EmptyState { Width = Math.Max(260, Width) };
            empty.SetContent(Glyph.Search, emptyTitle, emptyDetail);
            empty.Location = new Point(0, 0);
            Controls.Add(empty);
            Height = empty.Height;
        }
        else
        {
            foreach (var device in devices)
            {
                var row = new DeviceRow(device) { Width = Math.Max(260, Width) };
                row.ConnectRequested += (_, info) => ConnectRequested?.Invoke(this, info);
                Controls.Add(row);
            }
            Height = devices.Count * RowHeight + (devices.Count - 1) * RowGap;
        }

        ResumeLayout(false);
        LayoutRows();
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        LayoutRows();
    }

    private void LayoutRows()
    {
        if (devices.Count == 0)
        {
            foreach (Control control in Controls)
                control.SetBounds(0, 0, Math.Max(260, Width), 86);
            return;
        }

        var y = 0;
        foreach (Control control in Controls)
        {
            control.SetBounds(0, y, Math.Max(260, Width), RowHeight);
            y += RowHeight + RowGap;
        }
    }
}

internal sealed class NearbyDevicesCard : GlassPanel
{
    private readonly Label countLabel = new();
    private readonly RoundedButton scanButton;
    private readonly DeviceListPanel list = new();

    public event EventHandler? ScanRequested;
    public event EventHandler<BluetoothDeviceInfo>? ConnectRequested;

    public RoundedButton ScanButton => scanButton;

    public NearbyDevicesCard()
    {
        Radius = Theme.RadiusCard;
        Height = 200;

        var title = new Label
        {
            Text = "Ecosys-Geräte in der Nähe",
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(24, 18),
            Size = new Size(400, 26)
        };
        countLabel.Text = "Noch nicht gesucht";
        countLabel.Font = Theme.BodySmall;
        countLabel.ForeColor = Theme.Muted;
        countLabel.BackColor = Color.Transparent;
        countLabel.AutoSize = false;
        countLabel.AutoEllipsis = true;
        countLabel.Location = new Point(24, 44);
        countLabel.Size = new Size(400, 20);

        scanButton = RoundedButton.Primary("Suchen", Glyph.Search);
        scanButton.Size = new Size(160, 38);
        scanButton.AccessibleName = "Nach Ecosys-Geräten suchen";
        scanButton.AccessibleDescription = "Sucht in der Nähe nach Ecosys-Geräten über WLAN und Bluetooth.";
        scanButton.Click += (_, _) => ScanRequested?.Invoke(this, EventArgs.Empty);

        list.Location = new Point(24, 74);
        list.ConnectRequested += (_, device) => ConnectRequested?.Invoke(this, device);

        Controls.Add(title);
        Controls.Add(countLabel);
        Controls.Add(scanButton);
        Controls.Add(list);
        Resize += (_, _) => LayoutCard();
        LayoutCard();
    }

    public void SetCount(string text)
    {
        if (string.Equals(countLabel.Text, text, StringComparison.Ordinal))
            return;
        countLabel.Text = text;
        countLabel.AccessibleName = text;
    }

    public void SetDevices(IReadOnlyList<BluetoothDeviceInfo> devices, string emptyTitle, string emptyDetail)
    {
        list.SetDevices(devices, emptyTitle, emptyDetail);
        LayoutCard();
    }

    public void SetEmptyText(string title, string detail)
    {
        list.SetEmptyText(title, detail);
        LayoutCard();
    }

    public void SetScanning(bool scanning)
    {
        scanButton.Enabled = !scanning;
        scanButton.Text = scanning ? "Suche läuft …" : "Suchen";
    }

    private void LayoutCard()
    {
        var width = Math.Max(320, ClientSize.Width);
        scanButton.Location = new Point(Math.Max(24, width - 24 - scanButton.Width), 18);
        var countWidth = Math.Max(140, width - 48 - scanButton.Width - 16);
        countLabel.SetBounds(24, 44, countWidth, 20);
        list.SetBounds(24, 74, Math.Max(200, width - 48), list.Height);
        var targetHeight = 74 + list.Height + 20;
        if (Height != targetHeight)
            Height = targetHeight;
    }
}

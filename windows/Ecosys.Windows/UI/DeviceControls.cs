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
    private readonly Label bluetoothCountLabel = new();
    private readonly Label networkCountLabel = new();
    private readonly Label bluetoothSectionLabel = new();
    private readonly Label networkSectionLabel = new();
    private readonly RoundedButton bluetoothScanButton;
    private readonly RoundedButton networkScanButton;
    private readonly DeviceListPanel bluetoothList = new();
    private readonly DeviceListPanel networkList = new();

    public event EventHandler<TransportKind>? ScanRequested;
    public event EventHandler<BluetoothDeviceInfo>? ConnectRequested;

    public NearbyDevicesCard()
    {
        Radius = Theme.RadiusCard;
        Height = 320;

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
        var subtitle = new Label
        {
            Text = "Bluetooth und Netzwerk werden getrennt gesucht und getrennt angezeigt.",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(24, 44),
            Size = new Size(400, 20)
        };

        bluetoothScanButton = RoundedButton.Primary("Bluetooth", Glyph.Bluetooth);
        bluetoothScanButton.Size = new Size(170, 38);
        bluetoothScanButton.AccessibleName = "Nach Ecosys-Geräten über Bluetooth suchen";
        bluetoothScanButton.AccessibleDescription = "Sucht nur über Bluetooth und zeigt nur die so gefundenen Geräte an.";
        bluetoothScanButton.Click += (_, _) => ScanRequested?.Invoke(this, TransportKind.Bluetooth);

        networkScanButton = RoundedButton.Secondary("Netzwerk", Glyph.Wlan);
        networkScanButton.Size = new Size(170, 38);
        networkScanButton.AccessibleName = "Nach Ecosys-Geräten im lokalen Netzwerk suchen";
        networkScanButton.AccessibleDescription = "Sucht nur im selben lokalen Netzwerk und zeigt nur die so gefundenen Geräte an.";
        networkScanButton.Click += (_, _) => ScanRequested?.Invoke(this, TransportKind.Network);

        ConfigureSectionLabel(bluetoothSectionLabel, "BLUETOOTH");
        ConfigureSectionLabel(networkSectionLabel, "NETZWERK");
        ConfigureCountLabel(bluetoothCountLabel);
        ConfigureCountLabel(networkCountLabel);

        bluetoothList.Location = new Point(24, 172);
        bluetoothList.ConnectRequested += (_, device) => ConnectRequested?.Invoke(this, device);
        networkList.Location = new Point(24, 276);
        networkList.ConnectRequested += (_, device) => ConnectRequested?.Invoke(this, device);

        Controls.Add(title);
        Controls.Add(subtitle);
        Controls.Add(bluetoothScanButton);
        Controls.Add(networkScanButton);
        Controls.Add(bluetoothSectionLabel);
        Controls.Add(bluetoothCountLabel);
        Controls.Add(bluetoothList);
        Controls.Add(networkSectionLabel);
        Controls.Add(networkCountLabel);
        Controls.Add(networkList);
        Resize += (_, _) => LayoutCard();
        LayoutCard();
    }

    private static void ConfigureSectionLabel(Label label, string text)
    {
        label.Text = text;
        label.Font = Theme.Section;
        label.ForeColor = Theme.Faint;
        label.BackColor = Color.Transparent;
        label.AutoSize = false;
        label.AutoEllipsis = true;
    }

    private static void ConfigureCountLabel(Label label)
    {
        label.Text = "Noch nicht gesucht";
        label.Font = Theme.BodySmall;
        label.ForeColor = Theme.Muted;
        label.BackColor = Color.Transparent;
        label.AutoSize = false;
        label.AutoEllipsis = true;
    }

    public void SetCount(TransportKind path, string text)
    {
        var label = path == TransportKind.Network ? networkCountLabel : bluetoothCountLabel;
        if (string.Equals(label.Text, text, StringComparison.Ordinal))
            return;
        label.Text = text;
        label.AccessibleName = text;
    }

    public void SetDevices(
        TransportKind path,
        IReadOnlyList<BluetoothDeviceInfo> devices,
        string emptyTitle,
        string emptyDetail)
    {
        var list = path == TransportKind.Network ? networkList : bluetoothList;
        list.SetDevices(devices, emptyTitle, emptyDetail);
        LayoutCard();
    }

    public void SetEmptyText(TransportKind path, string title, string detail)
    {
        var list = path == TransportKind.Network ? networkList : bluetoothList;
        list.SetEmptyText(title, detail);
        LayoutCard();
    }

    public void SetScanning(TransportKind path, bool scanning)
    {
        if (path == TransportKind.Network)
        {
            networkScanButton.Enabled = !scanning;
            networkScanButton.Text = scanning ? "Suche läuft …" : "Netzwerk";
        }
        else
        {
            bluetoothScanButton.Enabled = !scanning;
            bluetoothScanButton.Text = scanning ? "Suche läuft …" : "Bluetooth";
        }
    }

    private void LayoutCard()
    {
        var width = Math.Max(320, ClientSize.Width);
        var contentWidth = Math.Max(200, width - 48);
        bluetoothScanButton.Location = new Point(24, 74);
        networkScanButton.Location = new Point(bluetoothScanButton.Right + 10, 74);

        var y = 126;
        bluetoothSectionLabel.SetBounds(24, y, contentWidth, 18);
        bluetoothCountLabel.SetBounds(24, y + 18, contentWidth, 20);
        y += 42;
        bluetoothList.SetBounds(24, y, contentWidth, bluetoothList.Height);
        y += bluetoothList.Height + 16;

        networkSectionLabel.SetBounds(24, y, contentWidth, 18);
        networkCountLabel.SetBounds(24, y + 18, contentWidth, 20);
        y += 42;
        networkList.SetBounds(24, y, contentWidth, networkList.Height);
        y += networkList.Height + 20;

        if (Height != y)
            Height = y;
    }
}

using System.Drawing.Drawing2D;
using Ecosys.Windows.Transport;

namespace Ecosys.Windows.UI;

/// <summary>Maps protocol platform identifiers to user-facing labels and glyphs.</summary>
internal static class PlatformPresentation
{
    public static string DisplayName(string? platform)
    {
        var key = (platform ?? string.Empty).Trim().ToLowerInvariant();
        return key switch
        {
            "windows" => "Windows",
            "android" => "Android",
            "ios" or "ipados" => "iOS",
            "macos" or "osx" => "macOS",
            "linux" => "Linux",
            "" or "unbekannt" => "Unbekannt",
            _ => char.ToUpperInvariant(key[0]) + key[1..]
        };
    }

    public static Glyph GlyphFor(string? platform)
    {
        var key = (platform ?? string.Empty).Trim().ToLowerInvariant();
        return key switch
        {
            "android" or "ios" or "ipados" => Glyph.Phone,
            "windows" or "macos" or "linux" => Glyph.Computer,
            _ => Glyph.Devices
        };
    }
}

/// <summary>One selectable target in the device switcher.</summary>
internal sealed record DeviceChoice(
    string? Id,
    string Name,
    string Platform,
    string Route,
    string State,
    bool IsConnected,
    bool IsKnownPeer,
    BluetoothDeviceInfo? Discoverable,
    bool IsConfirmedKnown = false,
    string? KnownAddress = null);

/// <summary>
/// Fixed device bar shown at the top of every page. It shows the connected or
/// selected target device with platform and connection state. A click or
/// Enter/Space opens the device switcher.
/// </summary>
internal sealed class DeviceBar : Control
{
    private string? deviceName;
    private string? platform;
    private string? route;
    private string stateText = "Nicht verbunden";
    private StatusTone tone = StatusTone.Neutral;
    private bool expanded;

    public event EventHandler? SwitchRequested;

    public bool Expanded
    {
        get => expanded;
        set
        {
            if (expanded == value)
                return;
            expanded = value;
            Invalidate();
        }
    }

    public DeviceBar()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Page;
        TabStop = true;
        Cursor = Cursors.Hand;
        AccessibleRole = AccessibleRole.PushButton;
        AccessibleName = "Geräteleiste";
        AccessibleDescription = "Zeigt das Zielgerät. Öffnet mit Klick, Eingabetaste oder Leertaste die Geräteauswahl.";
    }

    public void SetDevice(string? newName, string? newPlatform, string? newRoute, string newState, StatusTone newTone)
    {
        if (string.Equals(deviceName, newName, StringComparison.Ordinal) &&
            string.Equals(platform, newPlatform, StringComparison.Ordinal) &&
            string.Equals(route, newRoute, StringComparison.Ordinal) &&
            string.Equals(stateText, newState, StringComparison.Ordinal) &&
            tone == newTone)
            return;

        deviceName = newName;
        platform = newPlatform;
        route = newRoute;
        stateText = newState;
        tone = newTone;

        AccessibleName = newName is null
            ? $"Geräteleiste: kein Gerät ausgewählt. {newState}"
            : $"Geräteleiste: {newName}, {PlatformPresentation.DisplayName(newPlatform)}, {newState}";
        AccessibleDescription = "Öffnet die Geräteauswahl. Dort lässt sich das Zielgerät wechseln oder ein neues Gerät gesucht werden.";
        Invalidate();
    }

    private string MetaText()
    {
        if (deviceName is null)
            return stateText;
        var parts = new List<string>
        {
            PlatformPresentation.DisplayName(platform)
        };
        if (!string.IsNullOrEmpty(route))
            parts.Add(route);
        if (!string.IsNullOrEmpty(stateText))
            parts.Add(stateText);
        return string.Join(" · ", parts);
    }

    protected override void OnClick(EventArgs e)
    {
        base.OnClick(e);
        SwitchRequested?.Invoke(this, EventArgs.Empty);
    }

    protected override bool IsInputKey(Keys keyData) =>
        keyData is Keys.Enter or Keys.Space || base.IsInputKey(keyData);

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.KeyCode is Keys.Enter or Keys.Space)
        {
            e.Handled = true;
            SwitchRequested?.Invoke(this, EventArgs.Empty);
        }
    }

    protected override void OnGotFocus(EventArgs e)
    {
        base.OnGotFocus(e);
        Invalidate();
    }

    protected override void OnLostFocus(EventArgs e)
    {
        base.OnLostFocus(e);
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(BackColor);

        if (Width <= 2 || Height <= 2)
            return;

        var bounds = new RectangleF(12, 8, Width - 24, Height - 16);
        using var path = Theme.RoundRect(bounds, Theme.RadiusInner);
        using (var fill = new SolidBrush(Theme.Card))
            graphics.FillPath(fill, path);
        using (var border = new Pen(expanded || Focused ? Theme.AccentSoftLine : Theme.Line))
            graphics.DrawPath(border, path);

        var badge = 38;
        var badgeRect = new RectangleF(bounds.X + 12, bounds.Y + (bounds.Height - badge) / 2f, badge, badge);
        using (var badgePath = Theme.RoundRect(badgeRect, 11))
        using (var badgeFill = new SolidBrush(deviceName is null ? Theme.Surface : Theme.AccentSoft))
        using (var badgeBorder = new Pen(deviceName is null ? Theme.Line : Theme.AccentSoftLine))
        {
            graphics.FillPath(badgeFill, badgePath);
            graphics.DrawPath(badgeBorder, badgePath);
        }
        IconPainter.Draw(
            graphics,
            deviceName is null ? Glyph.Devices : PlatformPresentation.GlyphFor(platform),
            new RectangleF(badgeRect.X + 9, badgeRect.Y + 9, badge - 18, badge - 18),
            deviceName is null ? Theme.Muted : Theme.Accent);

        var hintText = expanded ? "Schließen" : "Gerät wechseln";
        var hintWidth = TextRenderer.MeasureText(
            hintText,
            Theme.Semibold,
            new Size(int.MaxValue, int.MaxValue),
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width;
        var hintRight = (int)bounds.Right - 18;
        var hintLeft = hintRight - hintWidth;
        TextRenderer.DrawText(
            graphics,
            hintText,
            Theme.Semibold,
            new Rectangle(hintLeft, (int)bounds.Y, hintWidth, (int)bounds.Height),
            Theme.Accent,
            TextFormatFlags.NoPrefix | TextFormatFlags.Right | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine);

        using (var dot = new SolidBrush(Theme.ToneText(tone)))
            graphics.FillEllipse(dot, hintLeft - 16, bounds.Y + (bounds.Height - 8) / 2f, 8, 8);

        var textX = (int)badgeRect.Right + 12;
        var textWidth = Math.Max(40, hintLeft - 30 - textX);
        TextRenderer.DrawText(
            graphics,
            deviceName ?? "Kein Gerät ausgewählt",
            Theme.CardTitle,
            new Rectangle(textX, (int)bounds.Y + 8, textWidth, 22),
            deviceName is null ? Theme.Muted : Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            MetaText(),
            Theme.BodySmall,
            new Rectangle(textX, (int)bounds.Y + 30, textWidth, 20),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

/// <summary>Selectable row inside the device switcher.</summary>
internal sealed class DeviceChoiceRow : Control
{
    private readonly DeviceChoice choice;
    private bool hovered;

    public event EventHandler<DeviceChoice>? Chosen;

    public DeviceChoice Choice => choice;

    public DeviceChoiceRow(DeviceChoice choice)
    {
        this.choice = choice;
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Card;
        TabStop = true;
        Cursor = Cursors.Hand;
        AccessibleRole = AccessibleRole.PushButton;
        AccessibleName = $"{choice.Name}, {choice.Platform}, {choice.State}";
        AccessibleDescription = choice.IsConnected
            ? "Dieses Gerät ist das aktuelle Zielgerät."
            : choice.IsConfirmedKnown
                ? "Bekanntes, zuvor bestätigtes Gerät. Verbindet direkt über die gespeicherte Adresse und bei Bedarf eine kurze Suche."
                : choice.Discoverable is not null
                    ? "Verbindet dieses Gerät als Zielgerät."
                    : "Öffnet die Suche, um dieses Gerät erneut zu finden.";
        Height = 62;
    }

    protected override void OnClick(EventArgs e)
    {
        base.OnClick(e);
        Chosen?.Invoke(this, choice);
    }

    protected override void OnMouseEnter(EventArgs e)
    {
        base.OnMouseEnter(e);
        hovered = true;
        Invalidate();
    }

    protected override void OnMouseLeave(EventArgs e)
    {
        base.OnMouseLeave(e);
        hovered = false;
        Invalidate();
    }

    protected override void OnGotFocus(EventArgs e)
    {
        base.OnGotFocus(e);
        Invalidate();
    }

    protected override void OnLostFocus(EventArgs e)
    {
        base.OnLostFocus(e);
        Invalidate();
    }

    protected override bool IsInputKey(Keys keyData) =>
        keyData is Keys.Enter or Keys.Space || base.IsInputKey(keyData);

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.KeyCode is Keys.Enter or Keys.Space)
        {
            e.Handled = true;
            Chosen?.Invoke(this, choice);
        }
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(BackColor);

        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using (var path = Theme.RoundRect(bounds, Theme.RadiusInner))
        using (var fill = new SolidBrush(hovered || Focused ? Theme.SurfaceHover : Theme.Surface))
        using (var border = new Pen(choice.IsConnected ? Theme.AccentSoftLine : Theme.Line))
        {
            graphics.FillPath(fill, path);
            graphics.DrawPath(border, path);
        }

        var badge = 34;
        var badgeRect = new RectangleF(12, (Height - badge) / 2f, badge, badge);
        using (var badgePath = Theme.RoundRect(badgeRect, 10))
        using (var badgeFill = new SolidBrush(choice.IsConnected ? Theme.AccentSoft : Theme.CardDeep))
        {
            graphics.FillPath(badgeFill, badgePath);
        }
        IconPainter.Draw(
            graphics,
            PlatformPresentation.GlyphFor(choice.Platform),
            new RectangleF(badgeRect.X + 8, badgeRect.Y + 8, badge - 16, badge - 16),
            choice.IsConnected ? Theme.Accent : Theme.Muted);

        var action = choice.IsConnected
            ? "Aktiv"
            : choice.IsConfirmedKnown || choice.Discoverable is not null
                ? "Verbinden"
                : "Suchen";
        var actionWidth = TextRenderer.MeasureText(
            action,
            Theme.Value,
            new Size(int.MaxValue, int.MaxValue),
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width;
        var actionLeft = Width - 14 - actionWidth;
        TextRenderer.DrawText(
            graphics,
            action,
            Theme.Value,
            new Rectangle(actionLeft, 0, actionWidth, Height),
            choice.IsConnected ? Theme.Accent : Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Right | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine);

        var textX = (int)badgeRect.Right + 12;
        var textWidth = Math.Max(40, actionLeft - 12 - textX);
        if (choice.IsConnected)
        {
            using var dot = new SolidBrush(Theme.Accent);
            graphics.FillEllipse(dot, textX, 18, 6, 6);
            textX += 12;
            textWidth = Math.Max(40, textWidth - 12);
        }

        TextRenderer.DrawText(
            graphics,
            choice.Name,
            Theme.BodyStrong,
            new Rectangle(textX, 10, textWidth, 22),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);

        var metaParts = new List<string> { choice.Platform };
        if (!string.IsNullOrEmpty(choice.Route))
            metaParts.Add(choice.Route);
        if (!string.IsNullOrEmpty(choice.State))
            metaParts.Add(choice.State);
        TextRenderer.DrawText(
            graphics,
            string.Join(" · ", metaParts),
            Theme.BodySmall,
            new Rectangle((int)badgeRect.Right + 12, 32, Math.Max(40, actionLeft - 12 - ((int)badgeRect.Right + 12)), 20),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

/// <summary>Overlay listing connected, discovered and known devices plus a search action.</summary>
internal sealed class DeviceSwitcherPanel : GlassPanel
{
    private const int HeaderHeight = 72;
    private const int RowHeight = 62;
    private const int RowGap = 6;
    private const int FooterHeight = 64;

    private readonly Label title = new();
    private readonly Label subtitle = new();
    private readonly Label emptyLabel = new();
    private readonly List<DeviceChoiceRow> rows = new();
    private readonly RoundedButton newDeviceButton = RoundedButton.Primary("Neues Gerät suchen", Glyph.Search);
    private readonly RoundedButton closeButton = RoundedButton.Quiet("Schließen", Glyph.Close);

    public event EventHandler<DeviceChoice>? ChoiceRequested;
    public event EventHandler? NewDeviceRequested;
    public event EventHandler? DismissRequested;

    public int PreferredHeight { get; private set; } = 240;

    public DeviceSwitcherPanel()
    {
        Radius = Theme.RadiusCard;
        FillColor = Theme.Card;
        BorderColor = Theme.AccentSoftLine;
        ShowBorder = true;
        Visible = false;

        title.Text = "Zielgerät wechseln";
        title.Font = Theme.CardTitle;
        title.ForeColor = Theme.Ink;
        title.BackColor = Color.Transparent;
        title.AutoSize = false;
        title.AutoEllipsis = true;
        title.Location = new Point(22, 16);
        title.Size = new Size(360, 24);

        subtitle.Text = "Tippe auf ein Gerät, um das Ziel zu wechseln. Suche nur, wenn du ein neues Gerät brauchst.";
        subtitle.Font = Theme.BodySmall;
        subtitle.ForeColor = Theme.Muted;
        subtitle.BackColor = Color.Transparent;
        subtitle.AutoSize = false;
        subtitle.AutoEllipsis = true;
        subtitle.Location = new Point(22, 40);
        subtitle.Size = new Size(440, 20);

        emptyLabel.Text = "Noch kein Gerät verbunden oder bekannt.";
        emptyLabel.Font = Theme.BodySmall;
        emptyLabel.ForeColor = Theme.Muted;
        emptyLabel.BackColor = Color.Transparent;
        emptyLabel.AutoSize = false;
        emptyLabel.AutoEllipsis = true;
        emptyLabel.Visible = false;

        newDeviceButton.Size = new Size(210, 40);
        newDeviceButton.AccessibleName = "Neues Gerät suchen";
        newDeviceButton.AccessibleDescription = "Öffnet die Gerätesuche mit getrennten Knöpfen für Bluetooth und Netzwerk.";
        newDeviceButton.Click += (_, _) => NewDeviceRequested?.Invoke(this, EventArgs.Empty);

        closeButton.Size = new Size(130, 40);
        closeButton.AccessibleName = "Geräteauswahl schließen";
        closeButton.Click += (_, _) => DismissRequested?.Invoke(this, EventArgs.Empty);

        Controls.Add(title);
        Controls.Add(subtitle);
        Controls.Add(emptyLabel);
        Controls.Add(newDeviceButton);
        Controls.Add(closeButton);
        Resize += (_, _) => LayoutPanel();
    }

    public void SetChoices(IReadOnlyList<DeviceChoice> choices)
    {
        SuspendLayout();
        foreach (var row in rows)
        {
            row.Chosen -= OnRowChosen;
            Controls.Remove(row);
            row.Dispose();
        }
        rows.Clear();

        foreach (var choice in choices)
        {
            var row = new DeviceChoiceRow(choice);
            row.Chosen += OnRowChosen;
            rows.Add(row);
            Controls.Add(row);
        }

        emptyLabel.Visible = rows.Count == 0;
        var contentHeight = rows.Count == 0 ? 56 : rows.Count * RowHeight + Math.Max(0, rows.Count - 1) * RowGap;
        PreferredHeight = HeaderHeight + contentHeight + 12 + 40 + 22;
        ResumeLayout(false);
        LayoutPanel();
    }

    private void OnRowChosen(object? sender, DeviceChoice choice) =>
        ChoiceRequested?.Invoke(this, choice);

    public void FocusFirst()
    {
        if (rows.Count > 0)
            rows[0].Focus();
        else
            newDeviceButton.Focus();
    }

    private void LayoutPanel()
    {
        var width = Math.Max(280, ClientSize.Width);
        title.Width = Math.Max(120, width - 44);
        subtitle.Width = Math.Max(120, width - 44);

        var y = HeaderHeight;
        if (emptyLabel.Visible)
        {
            emptyLabel.SetBounds(22, y + 4, Math.Max(120, width - 44), 22);
            y += 56;
        }
        foreach (var row in rows)
        {
            row.SetBounds(22, y, Math.Max(200, width - 44), RowHeight);
            y += RowHeight + RowGap;
        }

        var buttonTop = y + 12;
        newDeviceButton.Location = new Point(22, buttonTop);
        closeButton.Location = new Point(Math.Max(22, width - 22 - closeButton.Width), buttonTop);
    }
}

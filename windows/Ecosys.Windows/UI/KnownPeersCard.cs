using System.Drawing.Drawing2D;
using Ecosys.Windows.Sync;

namespace Ecosys.Windows.UI;

internal sealed class KnownPeerRow : Control
{
    private readonly KnownPeer peer;
    private readonly bool isConnected;
    private readonly RoundedButton toggle;

    public event EventHandler<string>? TrustToggled;

    public string PeerId => peer.Id;

    public void FocusToggle() => toggle.Focus();

    public KnownPeerRow(KnownPeer peer, bool isConnected)
    {
        this.peer = peer;
        this.isConnected = isConnected;
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Card;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
        AccessibleName = $"{peer.Name}. {Meta(peer, isConnected)}";
        AccessibleDescription = "Bekanntes Gerät. Die lokale Freigabe ist keine kryptografische Bestätigung.";

        toggle = peer.Trusted
            ? RoundedButton.Secondary("Freigabe entziehen")
            : RoundedButton.Tint("Lokal freigeben", Glyph.Check);
        toggle.Size = new Size(peer.Trusted ? 166 : 150, 34);
        toggle.AccessibleName = peer.Trusted
            ? $"Lokale Freigabe für {peer.Name} entziehen"
            : $"{peer.Name} lokal freigeben";
        toggle.AccessibleDescription = "Die lokale Freigabe ist eine UI-Erinnerung und kein kryptografischer Nachweis.";
        toggle.Click += (_, _) => TrustToggled?.Invoke(this, peer.Id);
        Controls.Add(toggle);
        // OnSizeChanged raises OnResize; set the height only after toggle exists.
        Height = 72;
        PositionToggle();
    }

    public static string Meta(KnownPeer peer, bool connected)
    {
        var platform = peer.Platform switch
        {
            "windows" => "Windows",
            "android" => "Android",
            "ios" => "iOS",
            "macos" => "macOS",
            _ => "Unbekannt"
        };

        var seen = KnownPeers.DescribeLastSeen(DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), peer.LastSeen);
        var parts = new List<string> { platform, $"zuletzt {seen}" };
        if (peer.Trusted)
            parts.Add("lokal freigegeben, nicht kryptografisch");
        if (connected)
            parts.Add("verbunden");
        return string.Join(" · ", parts);
    }

    private static Glyph PlatformGlyph(string platform) => platform switch
    {
        "android" or "ios" => Glyph.Phone,
        "macos" => Glyph.Computer,
        "windows" => Glyph.Computer,
        _ => Glyph.Devices
    };

    private void PositionToggle()
    {
        if (toggle is null)
            return;
        toggle.Location = new Point(Math.Max(8, Width - 16 - toggle.Width), (Height - toggle.Height) / 2);
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        PositionToggle();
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
        IconPainter.Draw(
            graphics,
            PlatformGlyph(peer.Platform),
            new RectangleF(badgeRect.X + 9, badgeRect.Y + 9, badge - 18, badge - 18),
            Theme.Accent);

        var textX = 68;
        if (isConnected)
        {
            using var dot = new SolidBrush(Theme.Accent);
            graphics.FillEllipse(dot, textX, 21, 6, 6);
            textX += 12;
        }

        var textWidth = Math.Max(40, toggle.Left - textX - 14);
        TextRenderer.DrawText(
            graphics,
            peer.Name,
            Theme.CardTitle,
            new Rectangle(textX, 13, textWidth, 24),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            Meta(peer, isConnected),
            Theme.BodySmall,
            new Rectangle(68, 37, Math.Max(40, toggle.Left - 68 - 14), 20),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

/// <summary>Card listing remembered peers with their confirmation state.</summary>
internal sealed class KnownPeersCard : GlassPanel
{
    private const int RowHeight = 72;
    private const int RowGap = 8;
    private const int HeaderHeight = 74;

    private readonly Label detail = new();
    private readonly Panel rows = new();
    private readonly RoundedButton clearButton;

    private int rowsHeight;

    public event EventHandler<string>? TrustToggled;
    public event EventHandler? ClearRequested;

    public KnownPeersCard()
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

        detail.Text = "Noch keine Geräte bekannt.";
        detail.Font = Theme.BodySmall;
        detail.ForeColor = Theme.Muted;
        detail.BackColor = Color.Transparent;
        detail.AutoSize = false;
        detail.AutoEllipsis = true;
        detail.Location = new Point(24, 44);
        detail.Size = new Size(360, 20);

        rows.BackColor = Theme.Card;
        rows.Location = new Point(24, HeaderHeight);

        clearButton = RoundedButton.Quiet("Verlauf leeren", Glyph.Trash);
        clearButton.Size = new Size(158, 36);
        clearButton.AccessibleName = "Verlauf der bekannten Geräte leeren";
        clearButton.AccessibleDescription = "Entfernt nur Geräte ohne lokale Freigabe. Kryptografische Schlüssel bleiben unberührt.";
        clearButton.Click += (_, _) => ClearRequested?.Invoke(this, EventArgs.Empty);

        Controls.Add(title);
        Controls.Add(detail);
        Controls.Add(rows);
        Controls.Add(clearButton);
        Resize += (_, _) => LayoutCard();
        LayoutCard();
    }

    public void Refresh(IReadOnlyList<KnownPeer> peers, string? connectedId)
    {
        string? focusedPeerId = null;
        foreach (Control control in rows.Controls)
        {
            if (control is KnownPeerRow row && row.ContainsFocus)
            {
                focusedPeerId = row.PeerId;
                break;
            }
        }

        var locallyApproved = peers.Count(peer => peer.Trusted);
        detail.Text = peers.Count == 0
            ? "Noch keine Geräte bekannt. Ein Eintrag entsteht erst nach einer Verbindung."
            : $"{peers.Count} Gerät{(peers.Count == 1 ? "" : "e")} im Verlauf · {locallyApproved} lokal freigegeben (kein kryptografischer Nachweis)";

        foreach (Control control in rows.Controls)
            control.Dispose();
        rows.Controls.Clear();

        var y = 0;
        foreach (var peer in peers)
        {
            var row = new KnownPeerRow(peer, connectedId == peer.Id)
            {
                Location = new Point(0, y),
                Width = Math.Max(280, rows.Width)
            };
            row.TrustToggled += (_, id) => TrustToggled?.Invoke(this, id);
            rows.Controls.Add(row);
            y += RowHeight + RowGap;
        }

        rowsHeight = peers.Count == 0 ? 0 : peers.Count * (RowHeight + RowGap) - RowGap;
        LayoutCard();

        // Rebuilding the rows must not drop keyboard focus. Put it back on the
        // same device, or on the clear button when that device is gone.
        if (focusedPeerId is not null && IsHandleCreated)
        {
            var targetId = focusedPeerId;
            try
            {
                BeginInvoke((Action)(() =>
                {
                    if (IsDisposed)
                        return;
                    foreach (Control control in rows.Controls)
                    {
                        if (control is KnownPeerRow row && row.PeerId == targetId)
                        {
                            row.FocusToggle();
                            return;
                        }
                    }
                    if (clearButton.CanFocus)
                        clearButton.Focus();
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
        clearButton.Location = new Point(Math.Max(24, width - 24 - clearButton.Width), 18);
        var detailWidth = Math.Max(160, width - 48 - clearButton.Width - 16);
        detail.SetBounds(24, 44, detailWidth, 20);
        rows.SetBounds(24, HeaderHeight, Math.Max(200, width - 48), Math.Max(0, rowsHeight));

        foreach (Control row in rows.Controls)
        {
            row.SetBounds(0, row.Top, Math.Max(200, rows.Width), RowHeight);
        }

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

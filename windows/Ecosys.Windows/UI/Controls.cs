using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms.Automation;

namespace Ecosys.Windows.UI;

/// <summary>Best-effort screen reader announcement for status changes (WCAG 4.1.3).</summary>
internal static class AccessibilityAnnouncer
{
    public static void Announce(Control control, string message)
    {
        if (string.IsNullOrEmpty(message) || !control.Visible || control.IsDisposed || !control.IsHandleCreated)
            return;
        try
        {
            control.AccessibilityObject.RaiseAutomationNotification(
                AutomationNotificationKind.Other,
                AutomationNotificationProcessing.MostRecent,
                message);
        }
        catch
        {
            // Older Windows versions or screen readers may not support notifications.
        }
    }
}

/// <summary>Rounded glass surface. Children with transparent labels inherit the
/// card colour because the background is painted in OnPaintBackground.</summary>
internal class GlassPanel : Panel
{
    private Color fillColor = Theme.Card;

    public Color FillColor
    {
        get => fillColor;
        set
        {
            fillColor = value;
            BackColor = value;
            Invalidate();
        }
    }

    public Color BorderColor { get; set; } = Theme.Line;
    public Color GlowColor { get; set; } = Color.Transparent;
    public int Radius { get; set; } = Theme.RadiusCard;
    public bool ShowBorder { get; set; } = true;

    public GlassPanel()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Theme.Card;
    }

    private Color ParentSurfaceColor()
    {
        for (Control? parent = Parent; parent is not null; parent = parent.Parent)
        {
            if (parent.BackColor.A == 255)
                return parent.BackColor;
        }
        return Theme.Page;
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(ParentSurfaceColor());
        if (Width <= 1 || Height <= 1)
            return;

        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using var path = Theme.RoundRect(bounds, Radius);
        using (var brush = new SolidBrush(fillColor))
            graphics.FillPath(brush, path);

        graphics.SetClip(path);
        var sheenHeight = Math.Min(46f, bounds.Height * 0.45f);
        if (sheenHeight > 1f)
        {
            var sheenRect = new RectangleF(bounds.X, bounds.Y, bounds.Width, sheenHeight);
            using var sheen = new LinearGradientBrush(
                sheenRect,
                Color.FromArgb(18, 255, 255, 255),
                Color.FromArgb(0, 255, 255, 255),
                90f);
            graphics.FillRectangle(sheen, bounds.X, bounds.Y, bounds.Width, sheenHeight);
        }

        if (GlowColor.A > 0)
        {
            using var glow = new SolidBrush(GlowColor);
            graphics.FillEllipse(glow, bounds.Width * 0.55f, -bounds.Height * 0.55f, bounds.Width * 0.7f, bounds.Height * 1.3f);
        }
        graphics.ResetClip();

        if (ShowBorder && BorderColor.A > 0)
        {
            using var pen = new Pen(BorderColor);
            graphics.DrawPath(pen, path);
        }
    }
}

internal sealed class RoundedButton : Button
{
    private bool hovered;
    private bool pressed;
    private bool keyboardPressed;

    public Color FillColor { get; set; } = Theme.Accent;
    public Color HoverColor { get; set; } = Theme.AccentHover;
    public Color PressedColor { get; set; } = Theme.AccentPressed;
    public Color TextColor { get; set; } = Theme.AccentText;
    public Color HoverTextColor { get; set; } = Theme.AccentText;
    public Color OutlineColor { get; set; } = Color.Transparent;
    public int Radius { get; set; } = Theme.RadiusControl;
    private Glyph? icon;
    public Glyph? Icon
    {
        get => icon;
        set
        {
            if (icon == value)
                return;
            icon = value;
            Invalidate();
        }
    }
    public int IconSize { get; set; } = 18;
    public bool IconOnly { get; set; }

    public RoundedButton()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        // ButtonBase marks buttons as Opaque, which skips OnPaintBackground. Since
        // OnPaint does not erase the surface, every repaint would draw over the old
        // pixels. Clear the flag so the parent background is painted first.
        SetStyle(ControlStyles.Opaque, false);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        UseVisualStyleBackColor = false;
        Cursor = Cursors.Hand;
        Font = Theme.Semibold;
        BackColor = Color.Transparent;
        Size = new Size(140, 40);
        TabStop = true;
    }

    public static RoundedButton Primary(string text, Glyph? icon = null) => new()
    {
        Text = text,
        Icon = icon,
        FillColor = Theme.Accent,
        HoverColor = Theme.AccentHover,
        PressedColor = Theme.AccentPressed,
        TextColor = Theme.AccentText,
        HoverTextColor = Theme.AccentText
    };

    public static RoundedButton Secondary(string text, Glyph? icon = null) => new()
    {
        Text = text,
        Icon = icon,
        FillColor = Theme.SurfaceRaised,
        HoverColor = Theme.SurfaceHover,
        PressedColor = Theme.Surface,
        TextColor = Theme.Ink,
        HoverTextColor = Theme.Ink,
        OutlineColor = Theme.LineStrong
    };

    public static RoundedButton Quiet(string text, Glyph? icon = null) => new()
    {
        Text = text,
        Icon = icon,
        FillColor = Theme.CardDeep,
        HoverColor = Theme.Surface,
        PressedColor = Theme.CardDeep,
        TextColor = Theme.Muted,
        HoverTextColor = Theme.Ink,
        OutlineColor = Theme.LineStrong
    };

    public static RoundedButton Tint(string text, Glyph? icon = null) => new()
    {
        Text = text,
        Icon = icon,
        FillColor = Theme.AccentSoft,
        HoverColor = Theme.AccentSoftHover,
        PressedColor = Theme.SurfaceHover,
        TextColor = Theme.Accent,
        HoverTextColor = Theme.Ink,
        OutlineColor = Theme.AccentSoftLine
    };

    public static RoundedButton Window(Glyph icon, string accessibleName, bool close = false)
    {
        var button = new RoundedButton
        {
            Icon = icon,
            IconOnly = true,
            IconSize = 15,
            Text = accessibleName,
            AccessibleName = accessibleName,
            FillColor = Color.Transparent,
            HoverColor = close ? Theme.DangerSolid : Theme.SurfaceHover,
            PressedColor = close ? Color.FromArgb(196, 58, 64) : Theme.SurfaceRaised,
            TextColor = Theme.Muted,
            HoverTextColor = Color.White,
            Radius = 9,
            Size = new Size(40, 32)
        };
        return button;
    }

    private bool IsPressed => pressed || keyboardPressed;

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;

        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        var fill = !Enabled
            ? Theme.Surface
            : IsPressed
                ? PressedColor
                : hovered
                    ? HoverColor
                    : FillColor;
        var effectiveText = !Enabled
            ? Theme.Faint
            : hovered
                ? HoverTextColor
                : TextColor;
        var outline = !Enabled ? Theme.Line : OutlineColor;

        if (fill.A > 0)
        {
            using var path = Theme.RoundRect(bounds, Radius);
            using var brush = new SolidBrush(fill);
            graphics.FillPath(brush, path);
            if (outline.A > 0)
            {
                using var pen = new Pen(outline);
                graphics.DrawPath(pen, path);
            }
        }
        else if (outline.A > 0)
        {
            using var path = Theme.RoundRect(bounds, Radius);
            using var pen = new Pen(outline);
            graphics.DrawPath(pen, path);
        }

        if (IconOnly && Icon.HasValue)
        {
            var iconSize = Math.Min(IconSize, Math.Max(10, Math.Min(Width, Height) - 12));
            IconPainter.Draw(
                graphics,
                Icon.Value,
                new RectangleF((Width - iconSize) / 2f, (Height - iconSize) / 2f, iconSize, iconSize),
                effectiveText);
        }
        else
        {
            const TextFormatFlags flags =
                TextFormatFlags.NoPrefix |
                TextFormatFlags.VerticalCenter |
                TextFormatFlags.SingleLine |
                TextFormatFlags.EndEllipsis |
                TextFormatFlags.Left;

            var textSize = TextRenderer.MeasureText(
                graphics,
                Text,
                Font,
                new Size(int.MaxValue, int.MaxValue),
                flags);
            var iconWidth = Icon.HasValue ? IconSize : 0;
            var gap = Icon.HasValue && Text.Length > 0 ? 7 : 0;
            var total = iconWidth + gap + textSize.Width;
            var startX = Math.Max(10, (Width - total) / 2);

            if (Icon.HasValue)
            {
                IconPainter.Draw(
                    graphics,
                    Icon.Value,
                    new RectangleF(startX, (Height - IconSize) / 2f, IconSize, IconSize),
                    effectiveText);
            }

            var textX = startX + iconWidth + gap;
            var textRect = new Rectangle(textX, 0, Math.Max(0, Width - textX - 6), Height);
            if (textRect.Width > 0)
            {
                TextRenderer.DrawText(graphics, Text, Font, textRect, effectiveText, flags);
            }
        }

        if (Focused && ShowFocusCues)
        {
            var ringColor = fill.A > 0 && Theme.IsLight(fill) ? Theme.AccentText : Theme.Accent;
            using var ring = Theme.RoundRect(
                new RectangleF(2.3f, 2.3f, Width - 4.6f, Height - 4.6f),
                Math.Max(4, Radius - 2));
            using var pen = new Pen(Theme.Alpha(ringColor, 235), 1.8f);
            graphics.DrawPath(pen, ring);
        }
    }

    protected override void OnMouseEnter(EventArgs e)
    {
        hovered = true;
        Invalidate();
        base.OnMouseEnter(e);
    }

    protected override void OnMouseLeave(EventArgs e)
    {
        hovered = false;
        pressed = false;
        Invalidate();
        base.OnMouseLeave(e);
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        if (e.Button == MouseButtons.Left)
        {
            pressed = true;
            Invalidate();
        }
        base.OnMouseDown(e);
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        pressed = false;
        Invalidate();
        base.OnMouseUp(e);
    }

    protected override void OnEnabledChanged(EventArgs e)
    {
        hovered = false;
        pressed = false;
        keyboardPressed = false;
        Invalidate();
        base.OnEnabledChanged(e);
    }

    protected override void OnGotFocus(EventArgs e)
    {
        base.OnGotFocus(e);
        Invalidate();
    }

    protected override void OnLostFocus(EventArgs e)
    {
        keyboardPressed = false;
        Invalidate();
        base.OnLostFocus(e);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.KeyCode is Keys.Space or Keys.Enter)
        {
            keyboardPressed = true;
            Invalidate();
        }
        base.OnKeyDown(e);
    }

    protected override void OnKeyUp(KeyEventArgs e)
    {
        if (keyboardPressed)
        {
            keyboardPressed = false;
            Invalidate();
        }
        base.OnKeyUp(e);
    }
}

internal sealed class GlyphView : Control
{
    private Glyph glyph;

    public Glyph Glyph
    {
        get => glyph;
        set
        {
            glyph = value;
            Invalidate();
        }
    }

    private Color glyphColor = Theme.Muted;

    public Color GlyphColor
    {
        get => glyphColor;
        set
        {
            glyphColor = value;
            Invalidate();
        }
    }

    public float Stroke { get; set; } = 1.9f;

    public GlyphView()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
        TabStop = false;
        AccessibleRole = AccessibleRole.Graphic;
        Size = new Size(20, 20);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        IconPainter.Draw(e.Graphics, Glyph, new RectangleF(0, 0, Width, Height), GlyphColor, Stroke);
    }
}

internal sealed class IconBadge : Control
{
    private Glyph glyph;
    private Color iconColor = Theme.Accent;
    private Color badgeColor = Theme.AccentSoft;
    private Color borderColor = Theme.AccentSoftLine;

    public Glyph Glyph
    {
        get => glyph;
        set
        {
            glyph = value;
            Invalidate();
        }
    }

    public Color IconColor
    {
        get => iconColor;
        set
        {
            iconColor = value;
            Invalidate();
        }
    }

    public Color BadgeColor
    {
        get => badgeColor;
        set
        {
            badgeColor = value;
            Invalidate();
        }
    }

    public Color BorderColor
    {
        get => borderColor;
        set
        {
            borderColor = value;
            Invalidate();
        }
    }

    public int Radius { get; set; } = 12;

    public IconBadge()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
        TabStop = false;
        AccessibleRole = AccessibleRole.Graphic;
        Size = new Size(38, 38);
    }

    public void SetTone(StatusTone tone)
    {
        IconColor = Theme.ToneText(tone);
        BadgeColor = Theme.ToneSurface(tone);
        BorderColor = Theme.ToneBorder(tone);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using var path = Theme.RoundRect(bounds, Radius);
        using var fill = new SolidBrush(BadgeColor);
        graphics.FillPath(fill, path);
        using var pen = new Pen(BorderColor);
        graphics.DrawPath(pen, path);

        var pad = Math.Max(7f, Width * 0.24f);
        IconPainter.Draw(
            graphics,
            Glyph,
            new RectangleF(pad, pad, Width - pad * 2f, Height - pad * 2f),
            IconColor,
            1.9f);
    }
}

internal sealed class PulseDot : Control
{
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 40 };
    private Color fill = Theme.Faint;
    private bool active;
    private float phase;

    public Color Fill
    {
        get => fill;
        set
        {
            fill = value;
            Invalidate();
        }
    }

    public bool Active
    {
        get => active;
        set
        {
            if (active == value)
                return;
            active = value;
            if (active && Theme.AnimationsEnabled)
                timer.Start();
            else
                timer.Stop();
            Invalidate();
        }
    }

    public PulseDot()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
        Size = new Size(12, 12);
        TabStop = false;
        AccessibleRole = AccessibleRole.Graphic;
        timer.Tick += (_, _) =>
        {
            phase += 0.12f;
            if (phase > 1f)
                phase -= 1f;
            Invalidate();
        };
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        var cx = Width / 2f;
        var cy = Height / 2f;

        if (active)
        {
            var pulse = Theme.AnimationsEnabled ? phase : 0.45f;
            var radius = 3.2f + pulse * 2.6f;
            var alpha = (int)(150 * (1f - pulse));
            using var ring = new Pen(Theme.Alpha(fill, Math.Max(20, alpha)), 1.4f);
            graphics.DrawEllipse(ring, cx - radius, cy - radius, radius * 2f, radius * 2f);
        }

        using var brush = new SolidBrush(fill);
        graphics.FillEllipse(brush, cx - 3.1f, cy - 3.1f, 6.2f, 6.2f);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
            timer.Dispose();
        base.Dispose(disposing);
    }
}

/// <summary>Determinate progress bar that only displays real byte ratios.</summary>
internal sealed class FileProgressBar : Control
{
    private double value;

    public double Value
    {
        get => value;
        set
        {
            var next = double.IsFinite(value) ? Math.Clamp(value, 0d, 1d) : 0d;
            if (Math.Abs(next - this.value) < 0.0001d)
                return;
            this.value = next;
            Invalidate();
        }
    }

    public FileProgressBar()
    {
        SetStyle(
            ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
        Height = 10;
        TabStop = false;
        AccessibleRole = AccessibleRole.ProgressBar;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(Parent?.BackColor ?? Theme.Card);
        if (Width <= 2 || Height <= 2)
            return;

        var track = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using var trackPath = Theme.RoundRect(track, Height / 2f);
        using var trackFill = new SolidBrush(Theme.Surface);
        using var border = new Pen(Theme.LineStrong);
        graphics.FillPath(trackFill, trackPath);
        graphics.DrawPath(border, trackPath);

        if (value <= 0d)
            return;
        var fillWidth = Math.Min(Width - 1f, Math.Max(Height - 1f, (float)((Width - 1) * value)));
        var fill = new RectangleF(0.5f, 0.5f, fillWidth, Height - 1f);
        using var fillPath = Theme.RoundRect(fill, Height / 2f);
        using var fillBrush = new SolidBrush(Theme.Accent);
        graphics.FillPath(fillBrush, fillPath);
    }
}

internal sealed class StatusPill : Control
{
    private StatusTone tone = StatusTone.Neutral;

    public StatusTone Tone
    {
        get => tone;
        set
        {
            tone = value;
            Invalidate();
        }
    }

    public bool ShowDot { get; set; } = true;

    public StatusPill()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
        Font = Theme.Semibold;
        Size = new Size(120, 28);
    }

    public bool SetState(string text, StatusTone newTone)
    {
        if (tone == newTone && string.Equals(Text, text, StringComparison.Ordinal))
            return false;
        tone = newTone;
        if (Text != text)
            Text = text;
        UpdateSize();
        UpdateAccessible();
        Invalidate();
        AccessibilityAnnouncer.Announce(this, $"{AccessibleName}. {AccessibleDescription}");
        return true;
    }

    public void SetSummary(string text, StatusTone newTone)
    {
        SetState(text, newTone);
    }

    private void UpdateAccessible()
    {
        AccessibleName = Text;
        AccessibleDescription = tone switch
        {
            StatusTone.Success => "Status: in Ordnung",
            StatusTone.Warning => "Status: Aufmerksamkeit erforderlich",
            StatusTone.Error => "Status: Fehler",
            _ => "Status: neutral"
        };
    }

    private void UpdateSize()
    {
        var textWidth = TextRenderer.MeasureText(Text, Font, new Size(int.MaxValue, int.MaxValue), TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width;
        var height = Math.Max(26, Font.Height + 11);
        var width = textWidth + 22 + (ShowDot ? 13 : 0);
        Size = new Size(Math.Max(44, width), height);
        UpdateAccessible();
    }

    protected override void OnTextChanged(EventArgs e)
    {
        base.OnTextChanged(e);
        UpdateSize();
        Invalidate();
    }

    protected override void OnCreateControl()
    {
        base.OnCreateControl();
        UpdateSize();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using var path = Theme.RoundRect(bounds, Height / 2f);
        using var fill = new SolidBrush(Theme.ToneSurface(tone));
        using var border = new Pen(Theme.ToneBorder(tone));
        graphics.FillPath(fill, path);
        graphics.DrawPath(border, path);

        var textColor = Theme.ToneText(tone);
        var x = 11;
        if (ShowDot)
        {
            var dot = Math.Max(6, Height / 4);
            using var dotBrush = new SolidBrush(textColor);
            graphics.FillEllipse(dotBrush, x, (Height - dot) / 2f, dot, dot);
            x += dot + 7;
        }

        TextRenderer.DrawText(
            graphics,
            Text,
            Font,
            new Rectangle(x, 0, Math.Max(0, Width - x - 8), Height),
            textColor,
            TextFormatFlags.NoPrefix | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis);
    }
}

/// <summary>Compact summary tile for the dashboard (not interactive).</summary>
internal sealed class MetricTile : Control
{
    private string caption = "";
    private string valueText = "";
    private string detail = "";
    private Glyph glyph = Glyph.Info;
    private StatusTone tone = StatusTone.Neutral;

    public MetricTile()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Page;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
        Height = 102;
    }

    public void SetContent(string newCaption, Glyph newGlyph, string newValue, string newDetail, StatusTone newTone)
    {
        if (glyph == newGlyph && tone == newTone &&
            string.Equals(caption, newCaption, StringComparison.Ordinal) &&
            string.Equals(valueText, newValue, StringComparison.Ordinal) &&
            string.Equals(detail, newDetail, StringComparison.Ordinal))
            return;
        caption = newCaption;
        glyph = newGlyph;
        valueText = newValue;
        detail = newDetail;
        tone = newTone;
        AccessibleName = $"{caption}: {valueText}. {detail}";
        AccessibleDescription = detail;
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(Theme.Page);

        if (Width <= 2 || Height <= 2)
            return;

        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using (var path = Theme.RoundRect(bounds, Theme.RadiusCard))
        using (var fill = new SolidBrush(Theme.Card))
        using (var border = new Pen(Theme.Line))
        {
            graphics.FillPath(fill, path);
            graphics.DrawPath(border, path);
        }

        var badge = 34;
        var badgeRect = new RectangleF(Width - 18 - badge, 16, badge, badge);
        using (var badgePath = Theme.RoundRect(badgeRect, 10))
        using (var badgeFill = new SolidBrush(Theme.ToneSurface(tone)))
        using (var badgeBorder = new Pen(Theme.ToneBorder(tone)))
        {
            graphics.FillPath(badgeFill, badgePath);
            graphics.DrawPath(badgeBorder, badgePath);
        }
        IconPainter.Draw(
            graphics,
            glyph,
            new RectangleF(badgeRect.X + 8, badgeRect.Y + 8, badge - 16, badge - 16),
            Theme.ToneText(tone),
            1.9f);

        var textWidth = Math.Max(20, Width - 18 - badge - 10);
        TextRenderer.DrawText(
            graphics,
            caption.ToUpperInvariant(),
            Theme.Section,
            new Rectangle(18, 14, textWidth, 16),
            Theme.Faint,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            valueText,
            Theme.Heading,
            new Rectangle(18, 34, Math.Max(20, Width - 36), 28),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            detail,
            Theme.BodySmall,
            new Rectangle(18, 66, Math.Max(20, Width - 36), 20),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

/// <summary>Settings/security/file status row with an optional vector icon and trailing value or pill.</summary>
internal sealed class InfoRow : Control
{
    public const int RowHeight = 66;

    private string title = "";
    private string detail = "";
    private string trailing = "";
    private Glyph glyph = Glyph.None;
    private bool trailingIsPill = true;
    private StatusTone tone = StatusTone.Neutral;

    public bool ShowSeparator { get; set; } = true;

    public InfoRow()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Card;
        Height = RowHeight;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
    }

    public void SetContent(string newTitle, string newDetail, string newTrailing, StatusTone newTone, bool pill) =>
        SetContentCore(newTitle, glyph, newDetail, newTrailing, newTone, pill);

    public void SetContent(string newTitle, Glyph newGlyph, string newDetail, string newTrailing, StatusTone newTone, bool pill) =>
        SetContentCore(newTitle, newGlyph, newDetail, newTrailing, newTone, pill);

    private void SetContentCore(string newTitle, Glyph newGlyph, string newDetail, string newTrailing, StatusTone newTone, bool pill)
    {
        if (glyph == newGlyph && tone == newTone && trailingIsPill == pill &&
            string.Equals(title, newTitle, StringComparison.Ordinal) &&
            string.Equals(detail, newDetail, StringComparison.Ordinal) &&
            string.Equals(trailing, newTrailing, StringComparison.Ordinal))
            return;
        title = newTitle;
        glyph = newGlyph;
        detail = newDetail;
        trailing = newTrailing;
        tone = newTone;
        trailingIsPill = pill;
        AccessibleName = string.IsNullOrEmpty(trailing) ? $"{title}: {detail}" : $"{title}: {detail} {trailing}";
        AccessibleDescription = detail;
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(BackColor);

        var textX = 4;
        if (glyph != Glyph.None)
        {
            var badge = 36;
            var badgeRect = new RectangleF(2, (Height - badge) / 2f, badge, badge);
            using var badgePath = Theme.RoundRect(badgeRect, 10);
            using var badgeFill = new SolidBrush(Theme.ToneSurface(tone));
            using var badgeBorder = new Pen(Theme.ToneBorder(tone));
            graphics.FillPath(badgeFill, badgePath);
            graphics.DrawPath(badgeBorder, badgePath);
            IconPainter.Draw(
                graphics,
                glyph,
                new RectangleF(badgeRect.X + 9, badgeRect.Y + 9, badge - 18, badge - 18),
                Theme.ToneText(tone));
            textX = 52;
        }

        var trailingWidth = 0;
        if (!string.IsNullOrEmpty(trailing))
        {
            if (trailingIsPill)
            {
                var pillFont = Theme.Section;
                var pillTextWidth = TextRenderer.MeasureText(trailing, pillFont, new Size(int.MaxValue, int.MaxValue), TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width;
                trailingWidth = pillTextWidth + 20;
                var pillRect = new RectangleF(Width - trailingWidth, (Height - 24) / 2f, trailingWidth, 24);
                using var pillPath = Theme.RoundRect(pillRect, 12);
                using var pillFill = new SolidBrush(Theme.ToneSurface(tone));
                using var pillBorder = new Pen(Theme.ToneBorder(tone));
                graphics.FillPath(pillFill, pillPath);
                graphics.DrawPath(pillBorder, pillPath);
                TextRenderer.DrawText(
                    graphics,
                    trailing,
                    pillFont,
                    Rectangle.Round(pillRect),
                    Theme.ToneText(tone),
                    TextFormatFlags.NoPrefix | TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis);
            }
            else
            {
                var trailingFont = Theme.Value;
                var measured = TextRenderer.MeasureText(trailing, trailingFont, new Size(int.MaxValue, int.MaxValue), TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
                trailingWidth = measured.Width;
                TextRenderer.DrawText(
                    graphics,
                    trailing,
                    trailingFont,
                    new Rectangle(Width - trailingWidth, 0, trailingWidth, Height),
                    Theme.Muted,
                    TextFormatFlags.NoPrefix | TextFormatFlags.Right | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis);
            }
        }

        var textRight = Width - (trailingWidth > 0 ? trailingWidth + 14 : 4);
        var textWidth = Math.Max(40, textRight - textX);
        TextRenderer.DrawText(
            graphics,
            title,
            Theme.BodyStrong,
            new Rectangle(textX, 11, textWidth, 21),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            detail,
            Theme.BodySmall,
            new Rectangle(textX, 33, textWidth, 20),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);

        if (ShowSeparator)
        {
            using var separator = new Pen(Theme.Alpha(Theme.Line, 150));
            graphics.DrawLine(separator, 0, Height - 1, Width, Height - 1);
        }
    }
}

/// <summary>Rounded hint card with a vector badge, title and one line of detail.</summary>
internal sealed class CalloutCard : Control
{
    private string title = "";
    private string detail = "";
    private Glyph glyph = Glyph.Info;

    public CalloutCard()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Page;
        Height = 78;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
    }

    public void SetContent(Glyph newGlyph, string newTitle, string newDetail)
    {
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
        graphics.Clear(Theme.Page);
        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using var path = Theme.RoundRect(bounds, Theme.RadiusInner);
        using var fill = new SolidBrush(Theme.MintTint);
        using var border = new Pen(Theme.MintLine);
        graphics.FillPath(fill, path);
        graphics.DrawPath(border, path);

        var badge = 36;
        var badgeRect = new RectangleF(18, (Height - badge) / 2f, badge, badge);
        using (var badgePath = Theme.RoundRect(badgeRect, 10))
        using (var badgeFill = new SolidBrush(Theme.AccentSoft))
        {
            graphics.FillPath(badgeFill, badgePath);
        }
        IconPainter.Draw(graphics, glyph, new RectangleF(badgeRect.X + 9, badgeRect.Y + 9, badge - 18, badge - 18), Theme.Accent);

        var textX = 68;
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

internal sealed class ActivityList : Control
{
    private readonly List<string> entries = new();

    public ActivityList()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw,
            true);
        BackColor = Theme.Card;
        Height = 162;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
        AccessibleName = "Aktuelle Aktivität";
    }

    public void SetEntries(IReadOnlyList<string> items)
    {
        var count = Math.Min(items.Count, 6);
        var same = count == entries.Count;
        for (var index = 0; same && index < count; index++)
            same = string.Equals(entries[index], items[index], StringComparison.Ordinal);
        if (same)
            return;
        entries.Clear();
        for (var index = 0; index < count; index++)
            entries.Add(items[index]);
        AccessibleDescription = entries.Count == 0 ? "Noch keine Aktivität." : string.Join("; ", entries);
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.Clear(BackColor);
        if (entries.Count == 0)
        {
            TextRenderer.DrawText(
                graphics,
                "Noch keine Aktivität.",
                Theme.BodySmall,
                new Rectangle(0, 4, Width, 24),
                Theme.Faint,
                TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
            return;
        }

        const int rowHeight = 26;
        for (var index = 0; index < entries.Count; index++)
        {
            var top = index * rowHeight;
            if (top + rowHeight > Height)
                break;
            if (index > 0)
            {
                using var line = new Pen(Theme.Alpha(Theme.Line, 120));
                graphics.DrawLine(line, 0, top, Width, top);
            }

            var entry = entries[index];
            var time = entry.Length >= 8 ? entry[..8] : "";
            var message = entry.Length > 10 ? entry[10..] : entry;
            TextRenderer.DrawText(
                graphics,
                time,
                Theme.MonoSmall,
                new Rectangle(0, top, 68, rowHeight),
                Theme.Faint,
                TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
            TextRenderer.DrawText(
                graphics,
                message,
                Theme.BodySmall,
                new Rectangle(72, top, Math.Max(20, Width - 72), rowHeight),
                Theme.Muted,
                TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        }
    }
}

internal sealed class SidebarPanel : Panel
{
    public SidebarPanel()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Theme.Sidebar;
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        if (Width <= 0 || Height <= 0)
            return;
        using var gradient = new LinearGradientBrush(
            new Rectangle(0, 0, Width, Math.Max(1, Height)),
            Theme.Sidebar,
            Theme.SidebarDeep,
            90f);
        graphics.FillRectangle(gradient, ClientRectangle);

        if (Width > 1)
        {
            using var border = new Pen(Theme.Alpha(Theme.Line, 190));
            graphics.DrawLine(border, Width - 1, 0, Width - 1, Height);
        }
    }
}

internal sealed class SidebarNavButton : Button
{
    private bool hovered;
    private bool pressed;
    private bool selected;

    public Glyph Glyph { get; set; } = Glyph.Dashboard;

    public bool Selected
    {
        get => selected;
        set
        {
            selected = value;
            Invalidate();
        }
    }

    public bool Compact { get; set; }

    public SidebarNavButton()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        // ButtonBase marks buttons as Opaque, which skips OnPaintBackground. Since
        // OnPaint does not erase the surface, every repaint would draw over the old
        // pixels. Clear the flag so the sidebar background is painted first.
        SetStyle(ControlStyles.Opaque, false);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        UseVisualStyleBackColor = false;
        BackColor = Color.Transparent;
        Font = Theme.Semibold;
        Cursor = Cursors.Hand;
        TabStop = true;
        Size = new Size(200, 46);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);

        if (selected || hovered || pressed)
        {
            var fillColor = selected
                ? pressed ? Theme.SurfaceHover : Theme.AccentSoft
                : pressed ? Theme.SurfaceRaised : Theme.Surface;
            using var path = Theme.RoundRect(bounds, Theme.RadiusControl);
            using var fill = new SolidBrush(fillColor);
            graphics.FillPath(fill, path);
            if (selected)
            {
                using var border = new Pen(Theme.AccentSoftLine);
                graphics.DrawPath(border, path);
            }
        }

        var iconColor = selected ? Theme.Accent : hovered ? Theme.Ink : Theme.Muted;
        if (Compact)
        {
            IconPainter.Draw(
                graphics,
                Glyph,
                new RectangleF((Width - 22) / 2f, (Height - 22) / 2f, 22, 22),
                iconColor);
        }
        else
        {
            IconPainter.Draw(graphics, Glyph, new RectangleF(15, (Height - 21) / 2f, 21, 21), iconColor);
            TextRenderer.DrawText(
                graphics,
                Text,
                Font,
                new Rectangle(48, 0, Math.Max(20, Width - 58), Height),
                selected ? Theme.Ink : hovered ? Theme.Ink : Theme.Muted,
                TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        }

        if (Focused && ShowFocusCues)
        {
            using var ring = Theme.RoundRect(
                new RectangleF(2.3f, 2.3f, Width - 4.6f, Height - 4.6f),
                Math.Max(4, Theme.RadiusControl - 2));
            using var pen = new Pen(Theme.Alpha(Theme.Accent, 230), 1.8f);
            graphics.DrawPath(pen, ring);
        }
    }

    protected override void OnMouseEnter(EventArgs e)
    {
        hovered = true;
        Invalidate();
        base.OnMouseEnter(e);
    }

    protected override void OnMouseLeave(EventArgs e)
    {
        hovered = false;
        pressed = false;
        Invalidate();
        base.OnMouseLeave(e);
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        if (e.Button == MouseButtons.Left)
        {
            pressed = true;
            Invalidate();
        }
        base.OnMouseDown(e);
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        pressed = false;
        Invalidate();
        base.OnMouseUp(e);
    }

    protected override void OnGotFocus(EventArgs e)
    {
        base.OnGotFocus(e);
        Invalidate();
    }

    protected override void OnLostFocus(EventArgs e)
    {
        pressed = false;
        Invalidate();
        base.OnLostFocus(e);
    }
}

internal sealed class SidebarFooter : Control
{
    public bool Compact { get; set; }

    public SidebarFooter()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
        TabStop = false;
        AccessibleRole = AccessibleRole.StaticText;
        AccessibleName = "Lokal und privat. Keine Cloud. Kein Konto.";
        Size = new Size(200, 66);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;

        if (Compact)
        {
            var size = 44;
            var badgeRect = new RectangleF((Width - size) / 2f, (Height - size) / 2f, size, size);
            using var path = Theme.RoundRect(badgeRect, 13);
            using var fill = new SolidBrush(Theme.Surface);
            using var border = new Pen(Theme.Line);
            graphics.FillPath(fill, path);
            graphics.DrawPath(border, path);
            IconPainter.Draw(graphics, Glyph.Lock, new RectangleF(badgeRect.X + 12, badgeRect.Y + 12, size - 24, size - 24), Theme.Accent);
            return;
        }

        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using (var path = Theme.RoundRect(bounds, Theme.RadiusInner))
        using (var fill = new SolidBrush(Theme.Surface))
        using (var border = new Pen(Theme.Line))
        {
            graphics.FillPath(fill, path);
            graphics.DrawPath(border, path);
        }

        var badge = 34;
        var iconRect = new RectangleF(12, (Height - badge) / 2f, badge, badge);
        using (var iconPath = Theme.RoundRect(iconRect, 10))
        using (var iconFill = new SolidBrush(Theme.AccentSoft))
        {
            graphics.FillPath(iconFill, iconPath);
        }
        IconPainter.Draw(graphics, Glyph.Lock, new RectangleF(iconRect.X + 8, iconRect.Y + 8, badge - 16, badge - 16), Theme.Accent);

        var textX = 54;
        var textWidth = Math.Max(20, Width - textX - 8);
        TextRenderer.DrawText(
            graphics,
            "Lokal & privat",
            Theme.Semibold,
            new Rectangle(textX, 13, textWidth, 20),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            graphics,
            "Keine Cloud. Kein Konto.",
            Theme.Tiny,
            new Rectangle(textX, 33, textWidth, 18),
            Theme.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

/// <summary>Dashboard hero with a deep emerald gradient, soft glows and exactly one rounded clip.</summary>
internal sealed class HeroPanel : GlassPanel
{
    public HeroPanel()
    {
        Radius = 22;
        ShowBorder = false;
        BackColor = Theme.CardDeep;
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(Theme.Page);
        if (Width <= 1 || Height <= 1)
            return;

        var bounds = new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f);
        using var path = Theme.RoundRect(bounds, Radius);
        using (var gradient = new LinearGradientBrush(
                   bounds,
                   Color.FromArgb(21, 68, 52),
                   Color.FromArgb(6, 28, 22),
                   22f))
        {
            graphics.FillPath(gradient, path);
        }

        graphics.SetClip(path);
        DrawGlow(graphics, new RectangleF(-150, -210, 520, 470), Color.FromArgb(62, Theme.Accent));
        DrawGlow(graphics, new RectangleF(Width - 360, Height - 230, 480, 420), Color.FromArgb(42, Theme.Teal));
        DrawGlow(graphics, new RectangleF(Width * 0.42f, -160, 420, 420), Color.FromArgb(34, Theme.Emerald));

        using (var edge = new LinearGradientBrush(
                   new RectangleF(bounds.X, bounds.Y, bounds.Width, 2f),
                   Color.FromArgb(95, Theme.Accent),
                   Color.FromArgb(0, Theme.Accent),
                   0f))
        {
            graphics.FillRectangle(edge, bounds.X, bounds.Y, bounds.Width, 2f);
        }
        graphics.ResetClip();

        using var border = new Pen(Color.FromArgb(180, Theme.AccentSoftLine));
        graphics.DrawPath(border, path);
    }

    private static void DrawGlow(Graphics graphics, RectangleF ellipse, Color centerColor)
    {
        using var path = new GraphicsPath();
        path.AddEllipse(ellipse);
        using var brush = new PathGradientBrush(path)
        {
            CenterColor = centerColor,
            SurroundColors = new[] { Theme.Alpha(centerColor, 0) },
            CenterPoint = new PointF(ellipse.X + ellipse.Width / 2f, ellipse.Y + ellipse.Height / 2f)
        };
        graphics.FillPath(brush, path);
    }
}

/// <summary>Minimal device illustration: phone, tablet and computer linked through a secure sync hub.</summary>
internal sealed class DeviceSyncArt : Control
{
    public DeviceSyncArt()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
        TabStop = false;
        AccessibleRole = AccessibleRole.Graphic;
        AccessibleName = "Illustration: Smartphone, Tablet und Computer sind sicher synchronisiert.";
        Size = new Size(300, 214);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;

        var scale = Math.Min(Width / 300f, Height / 214f);
        graphics.TranslateTransform((Width - 300f * scale) / 2f, (Height - 214f * scale) / 2f);
        graphics.ScaleTransform(scale, scale);

        var lineSoft = Color.FromArgb(34, 205, 240, 226);
        var lineStrong = Color.FromArgb(122, 205, 240, 226);
        var accentLine = Theme.Alpha(Theme.Accent, 150);

        using (var orbit = new Pen(lineSoft, 1.3f))
        {
            graphics.DrawArc(orbit, 20, 14, 260, 190, 188, 72);
            graphics.DrawArc(orbit, 20, 14, 260, 190, 14, 66);
            graphics.DrawArc(orbit, 20, 14, 260, 190, 110, 44);
        }

        using (var accentArc = new Pen(accentLine, 1.9f))
        {
            graphics.DrawArc(accentArc, 8, 4, 284, 208, 210, 54);
            graphics.DrawArc(accentArc, 8, 4, 284, 208, 30, 54);
        }

        // Connection paths (drawn before devices so they disappear behind the glass screens).
        using (var connector = new Pen(accentLine, 1.7f))
        using (var connectorGlow = new Pen(Theme.Alpha(Theme.Accent, 34), 6f))
        {
            using var tabletToPc = new GraphicsPath();
            tabletToPc.AddBezier(112, 82, 122, 62, 132, 58, 148, 60);
            using var pcToPhone = new GraphicsPath();
            pcToPhone.AddBezier(270, 82, 282, 98, 268, 106, 260, 122);
            graphics.DrawPath(connectorGlow, tabletToPc);
            graphics.DrawPath(connectorGlow, pcToPhone);
            graphics.DrawPath(connector, tabletToPc);
            graphics.DrawPath(connector, pcToPhone);
        }

        // Tablet (left)
        var tablet = new RectangleF(30, 64, 84, 114);
        DrawDeviceBody(graphics, tablet, 13f, Color.FromArgb(44, Theme.White), Color.FromArgb(20, Theme.Accent), lineStrong);
        var tabletScreen = new RectangleF(39, 73, 66, 86);
        DrawScreen(graphics, tabletScreen, 6f, Color.FromArgb(28, Theme.Accent), Color.FromArgb(12, Theme.White));
        using (var home = new Pen(Color.FromArgb(95, Theme.White), 2f))
        {
            graphics.DrawLine(home, 64, 167, 80, 167);
            using var dot = new SolidBrush(Color.FromArgb(100, Theme.White));
            graphics.FillEllipse(dot, 69, 91, 6, 6);
        }

        // Computer (top centre)
        var monitor = new RectangleF(146, 22, 126, 84);
        DrawDeviceBody(graphics, monitor, 13f, Color.FromArgb(46, Theme.Accent), Color.FromArgb(22, Theme.White), lineStrong);
        var screen = new RectangleF(154, 30, 110, 68);
        DrawScreen(graphics, screen, 7f, Color.FromArgb(26, Theme.White), Color.FromArgb(20, Theme.Accent));
        IconPainter.Draw(graphics, Glyph.ShieldCheck, new RectangleF(196, 47, 26, 26), Theme.Accent, 1.9f);

        using (var stand = new SolidBrush(Color.FromArgb(44, Theme.White)))
        {
            graphics.FillRectangle(stand, 197, 106, 24, 8);
            using var standPath = Theme.RoundRect(new RectangleF(168, 112, 82, 7), 3.5f);
            graphics.FillPath(stand, standPath);
        }

        // Phone (right)
        var phone = new RectangleF(230, 116, 52, 86);
        DrawDeviceBody(graphics, phone, 12f, Color.FromArgb(42, Theme.White), Color.FromArgb(22, Theme.Accent), lineStrong);
        var phoneScreen = new RectangleF(238, 125, 36, 60);
        DrawScreen(graphics, phoneScreen, 5f, Color.FromArgb(26, Theme.White), Color.FromArgb(16, Theme.Accent));
        using (var speaker = new Pen(Color.FromArgb(110, Theme.White), 2f))
        {
            graphics.DrawLine(speaker, 248, 130, 264, 130);
            using var home = new SolidBrush(Color.FromArgb(120, Theme.White));
            graphics.FillEllipse(home, 254, 189, 4, 4);
        }
        IconPainter.Draw(graphics, Glyph.Sync, new RectangleF(245, 143, 22, 22), Theme.Accent, 1.8f);

        // Small light specks
        using var speck = new SolidBrush(Theme.Alpha(Theme.Accent, 130));
        graphics.FillEllipse(speck, 132, 142, 3.5f, 3.5f);
        graphics.FillEllipse(speck, 142, 34, 3f, 3f);
        using var speckSoft = new SolidBrush(Color.FromArgb(70, Theme.White));
        graphics.FillEllipse(speckSoft, 96, 42, 2.5f, 2.5f);
        graphics.FillEllipse(speckSoft, 270, 54, 2.5f, 2.5f);
    }

    private static void DrawDeviceBody(Graphics graphics, RectangleF rect, float radius, Color top, Color bottom, Color stroke)
    {
        using var path = Theme.RoundRect(rect, radius);
        using var gradient = new LinearGradientBrush(rect, top, bottom, 55f);
        using var border = new Pen(stroke, 1.5f);
        graphics.FillPath(gradient, path);
        graphics.DrawPath(border, path);
    }

    private static void DrawScreen(Graphics graphics, RectangleF rect, float radius, Color top, Color bottom)
    {
        using var path = Theme.RoundRect(rect, radius);
        using var gradient = new LinearGradientBrush(rect, top, bottom, 90f);
        using var border = new Pen(Color.FromArgb(30, Theme.White), 1f);
        graphics.FillPath(gradient, path);
        graphics.DrawPath(border, path);
    }
}

internal sealed class PageHeader : Panel
{
    private readonly Label title;
    private readonly Label description;
    private readonly Control? action;

    public PageHeader(string eyebrowText, string titleText, string descriptionText, Control? actionControl = null)
    {
        BackColor = Theme.Page;
        Height = 108;
        action = actionControl;

        var eyebrow = new Label
        {
            Text = eyebrowText,
            Font = Theme.Section,
            ForeColor = Theme.Accent,
            BackColor = Theme.Page,
            AutoSize = true,
            Location = new Point(2, 0)
        };
        title = new Label
        {
            Text = titleText,
            Font = Theme.Title,
            ForeColor = Theme.Ink,
            BackColor = Theme.Page,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(0, 20),
            Height = 34
        };
        description = new Label
        {
            Text = descriptionText,
            Font = Theme.Body,
            ForeColor = Theme.Muted,
            BackColor = Theme.Page,
            AutoSize = false,
            Location = new Point(0, 58),
            Height = 44
        };

        Controls.Add(eyebrow);
        Controls.Add(title);
        Controls.Add(description);
        if (action is not null)
        {
            action.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            Controls.Add(action);
        }
        Resize += (_, _) => LayoutHeader();
        LayoutHeader();
    }

    private void LayoutHeader()
    {
        var actionWidth = action?.Width ?? 0;
        var width = Math.Max(280, ClientSize.Width - (actionWidth > 0 ? actionWidth + 24 : 0));
        title.Width = width;
        description.Width = width;
        if (action is not null)
            action.Location = new Point(Math.Max(0, ClientSize.Width - action.Width), 26);
    }
}

internal sealed class MetricRow : Panel
{
    private readonly MetricTile[] tiles;

    public MetricRow(params MetricTile[] metricTiles)
    {
        tiles = metricTiles;
        BackColor = Theme.Page;
        Height = 102;
        foreach (var tile in tiles)
            Controls.Add(tile);
        Resize += (_, _) => LayoutTiles();
        LayoutTiles();
    }

    private void LayoutTiles()
    {
        if (tiles.Length == 0)
            return;
        const int gap = 12;
        var width = Math.Max(80, (ClientSize.Width - gap * (tiles.Length - 1)) / tiles.Length);
        for (var index = 0; index < tiles.Length; index++)
        {
            tiles[index].SetBounds(index * (width + gap), 0, width, Height);
        }
    }
}

/// <summary>Vertically stacked, centered, scrollable page. Keeps every page readable from
/// compact 900px windows up to wide maximized monitors.</summary>
internal sealed class ScrollPage : Panel
{
    private readonly List<(Control Control, int Gap)> items = new();
    private bool relayouting;

    public ScrollPage()
    {
        DoubleBuffered = true;
        AutoScroll = true;
        BackColor = Theme.Page;
        Padding = new Padding(0);
        TabStop = false;
    }

    public void AddItem(Control control, int gap = 16)
    {
        items.Add((control, gap));
        Controls.Add(control);
        Relayout();
    }

    public void RemoveItem(Control control)
    {
        items.RemoveAll(item => item.Control == control);
        Controls.Remove(control);
        control.Dispose();
        Relayout();
    }

    public void Relayout()
    {
        if (relayouting || IsDisposed)
            return;
        relayouting = true;
        try
        {
            SuspendLayout();
            var sideMargin = ClientSize.Width >= 660 ? 28 : 20;
            var scrollbar = VerticalScroll.Visible ? SystemInformation.VerticalScrollBarWidth : 0;
            var available = Math.Max(320, ClientSize.Width - sideMargin * 2 - scrollbar);
            var width = Math.Min(Theme.MaxContentWidth, available);
            var x = Math.Max(sideMargin, (ClientSize.Width - width) / 2);

            var y = 22;
            foreach (var (control, gap) in items)
            {
                control.SetBounds(x, y, width, control.Height);
                y += control.Height + gap;
            }

            AutoScrollMinSize = new Size(0, y + 24);
            ResumeLayout(false);
        }
        finally
        {
            relayouting = false;
        }
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        Relayout();
    }

    protected override void OnVisibleChanged(EventArgs e)
    {
        base.OnVisibleChanged(e);
        if (Visible)
            Relayout();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        try
        {
            // Dark native scrollbars on Windows 10 1809+ and Windows 11.
            SetWindowTheme(Handle, "DarkMode_Explorer", null);
        }
        catch
        {
            // Older systems simply keep their native scrollbar.
        }
    }

    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)]
    private static extern int SetWindowTheme(IntPtr hWnd, string? subAppName, string? subIdList);
}

using System.Drawing.Drawing2D;
using System.Reflection;

namespace Ecosys.Windows.UI;

internal enum Glyph
{
    None,
    Dashboard,
    Devices,
    Folder,
    ShieldCheck,
    Settings,
    Search,
    Bluetooth,
    Wlan,
    Lock,
    Check,
    Warning,
    Info,
    Close,
    Minimize,
    Maximize,
    Restore,
    Sync,
    Phone,
    Tablet,
    Computer,
    ArrowRight,
    Key,
    Clipboard,
    Trash,
    Message,
    Activity,
    Sparkle,
    Camera
}

internal static class LogoArt
{
    private static Image? _image;
    private static Icon? _icon;

    public static Image Image => _image ??= LoadImage();

    public static Icon AppIcon => _icon ??= LoadIcon();

    private static Stream? Open(string name) =>
        Assembly.GetExecutingAssembly().GetManifestResourceStream(name);

    private static Image LoadImage()
    {
        using var stream = Open("Ecosys.Windows.Assets.ecosys.png");
        if (stream is null)
            return new Bitmap(1, 1);
        using var source = Image.FromStream(stream);
        return new Bitmap(source);
    }

    private static Icon LoadIcon()
    {
        using var stream = Open("Ecosys.Windows.Assets.ecosys.ico");
        if (stream is null)
            return SystemIcons.Application;
        return new Icon(stream);
    }
}

/// <summary>Vector icons painted on a 24x24 design grid, so they stay sharp at any DPI.</summary>
internal static class IconPainter
{
    public static void Draw(Graphics graphics, Glyph glyph, RectangleF bounds, Color color, float stroke = 1.9f)
    {
        if (glyph == Glyph.None || bounds.Width <= 0 || bounds.Height <= 0)
            return;

        var state = graphics.Save();
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;

        var scale = Math.Min(bounds.Width, bounds.Height) / 24f;
        graphics.TranslateTransform(
            bounds.X + (bounds.Width - 24f * scale) / 2f,
            bounds.Y + (bounds.Height - 24f * scale) / 2f);
        graphics.ScaleTransform(scale, scale);

        using var pen = new Pen(color, stroke)
        {
            StartCap = LineCap.Round,
            EndCap = LineCap.Round,
            LineJoin = LineJoin.Round
        };
        using var brush = new SolidBrush(color);

        switch (glyph)
        {
            case Glyph.Dashboard:
                RoundRect(graphics, pen, 3.5f, 3.5f, 7f, 7f, 2f);
                RoundRect(graphics, pen, 13.5f, 3.5f, 7f, 7f, 2f);
                RoundRect(graphics, pen, 3.5f, 13.5f, 7f, 7f, 2f);
                RoundRect(graphics, pen, 13.5f, 13.5f, 7f, 7f, 2f);
                break;

            case Glyph.Devices:
                RoundRect(graphics, pen, 2.5f, 4f, 13.5f, 9.5f, 2f);
                graphics.DrawLine(pen, 9.2f, 13.5f, 9.2f, 17.2f);
                graphics.DrawLine(pen, 6f, 17.5f, 12.5f, 17.5f);
                RoundRect(graphics, pen, 17f, 8f, 4.5f, 12.2f, 1.6f);
                graphics.DrawLine(pen, 18.6f, 17.8f, 19.9f, 17.8f);
                break;

            case Glyph.Folder:
                using (var path = new GraphicsPath())
                {
                    path.AddLines(new[]
                    {
                        new PointF(3.5f, 8.8f), new PointF(3.5f, 6.6f)
                    });
                    path.AddArc(3.5f, 4.8f, 3.6f, 3.6f, 180, 90);
                    path.AddLine(7.1f, 4.8f, 9f, 4.8f);
                    path.AddLine(9f, 4.8f, 11.2f, 7.4f);
                    path.AddLine(11.2f, 7.4f, 19.2f, 7.4f);
                    path.AddArc(17.4f, 7.4f, 3.6f, 3.6f, 270, 90);
                    path.AddLine(21f, 11f, 21f, 17.6f);
                    path.AddArc(17.4f, 15.8f, 3.6f, 3.6f, 0, 90);
                    path.AddLine(19.2f, 19.4f, 5.3f, 19.4f);
                    path.AddArc(3.5f, 15.8f, 3.6f, 3.6f, 90, 90);
                    path.CloseFigure();
                    graphics.DrawPath(pen, path);
                }
                break;

            case Glyph.ShieldCheck:
                using (var path = new GraphicsPath())
                {
                    path.AddLines(new[]
                    {
                        new PointF(12f, 3.2f), new PointF(19.2f, 6f), new PointF(19.2f, 11.4f)
                    });
                    path.AddBezier(19.2f, 11.4f, 19.2f, 16f, 16.2f, 19.3f, 12f, 20.8f);
                    path.AddBezier(12f, 20.8f, 7.8f, 19.3f, 4.8f, 16f, 4.8f, 11.4f);
                    path.AddLine(4.8f, 11.4f, 4.8f, 6f);
                    path.CloseFigure();
                    graphics.DrawPath(pen, path);
                }
                if (glyph == Glyph.ShieldCheck)
                    graphics.DrawLines(pen, new[]
                    {
                        new PointF(8.3f, 12.1f), new PointF(11f, 14.7f), new PointF(15.8f, 9.7f)
                    });
                else
                    graphics.DrawEllipse(pen, 10.7f, 10.8f, 2.6f, 2.6f);
                break;

            case Glyph.Settings:
                foreach (var (y, knob) in new[] { (6.5f, 8.8f), (12f, 15.2f), (17.5f, 10.4f) })
                {
                    graphics.DrawLine(pen, 3.5f, y, 20.5f, y);
                    graphics.FillEllipse(brush, knob - 2.3f, y - 2.3f, 4.6f, 4.6f);
                }
                break;

            case Glyph.Search:
                graphics.DrawEllipse(pen, 4f, 4f, 12f, 12f);
                graphics.DrawLine(pen, 14.7f, 14.7f, 20.5f, 20.5f);
                break;

            case Glyph.Bluetooth:
                graphics.DrawLine(pen, 12f, 3.2f, 12f, 20.8f);
                graphics.DrawLines(pen, new[]
                {
                    new PointF(12f, 3.2f), new PointF(17.2f, 8f), new PointF(7.2f, 16.3f)
                });
                graphics.DrawLines(pen, new[]
                {
                    new PointF(12f, 20.8f), new PointF(17.2f, 16f), new PointF(7.2f, 7.7f)
                });
                break;

            case Glyph.Wlan:
                graphics.DrawArc(pen, 2.5f, 8.5f, 19f, 19f, 225f, 90f);
                graphics.DrawArc(pen, 6.3f, 12.3f, 11.4f, 11.4f, 225f, 90f);
                graphics.FillEllipse(brush, 10.8f, 16.2f, 2.4f, 2.4f);
                break;

            case Glyph.Lock:
                RoundRect(graphics, pen, 5.2f, 10.3f, 13.6f, 10f, 2.6f);
                using (var shackle = new GraphicsPath())
                {
                    shackle.AddArc(8.2f, 4.2f, 7.6f, 8f, 180, 180);
                    graphics.DrawPath(pen, shackle);
                    graphics.DrawLine(pen, 8.2f, 8.2f, 8.2f, 10.3f);
                    graphics.DrawLine(pen, 15.8f, 8.2f, 15.8f, 10.3f);
                }
                graphics.FillEllipse(brush, 11f, 13.6f, 2f, 2f);
                graphics.DrawLine(pen, 12f, 15.2f, 12f, 17.2f);
                break;

            case Glyph.Check:
                graphics.DrawLines(pen, new[]
                {
                    new PointF(4.5f, 12.5f), new PointF(9.5f, 17.5f), new PointF(19.5f, 6.8f)
                });
                break;

            case Glyph.Warning:
                graphics.DrawPolygon(pen, new[]
                {
                    new PointF(12f, 3.8f), new PointF(21f, 19.4f), new PointF(3f, 19.4f)
                });
                graphics.DrawLine(pen, 12f, 9.4f, 12f, 14f);
                graphics.FillEllipse(brush, 11f, 16.2f, 2f, 2f);
                break;

            case Glyph.Info:
                graphics.DrawEllipse(pen, 3f, 3f, 18f, 18f);
                graphics.DrawLine(pen, 12f, 10.8f, 12f, 17f);
                graphics.FillEllipse(brush, 10.9f, 6.7f, 2.2f, 2.2f);
                break;

            case Glyph.Close:
                graphics.DrawLine(pen, 6f, 6f, 18f, 18f);
                graphics.DrawLine(pen, 18f, 6f, 6f, 18f);
                break;

            case Glyph.Minimize:
                graphics.DrawLine(pen, 5.5f, 12f, 18.5f, 12f);
                break;

            case Glyph.Maximize:
                RoundRect(graphics, pen, 5f, 5f, 14f, 14f, 1.8f);
                break;

            case Glyph.Restore:
                RoundRect(graphics, pen, 4.2f, 8.3f, 11.2f, 11.2f, 1.6f);
                RoundRect(graphics, pen, 8.6f, 4.2f, 11.2f, 11.2f, 1.6f);
                break;

            case Glyph.Sync:
                DrawArcArrow(graphics, pen, 12f, 12f, 7.4f, 196f, 126f);
                DrawArcArrow(graphics, pen, 12f, 12f, 7.4f, 16f, 126f);
                break;

            case Glyph.Phone:
                RoundRect(graphics, pen, 7f, 2.8f, 10f, 18.4f, 2.4f);
                graphics.DrawLine(pen, 10.4f, 5.6f, 13.6f, 5.6f);
                graphics.FillEllipse(brush, 11.2f, 17.9f, 1.6f, 1.6f);
                break;

            case Glyph.Tablet:
                RoundRect(graphics, pen, 4.5f, 3f, 15f, 18f, 2.3f);
                graphics.FillEllipse(brush, 11.2f, 18.1f, 1.6f, 1.6f);
                break;

            case Glyph.Computer:
                RoundRect(graphics, pen, 2.8f, 4f, 18.4f, 11.5f, 2.1f);
                graphics.DrawLine(pen, 12f, 15.5f, 12f, 19.2f);
                graphics.DrawLine(pen, 7.5f, 19.5f, 16.5f, 19.5f);
                break;

            case Glyph.ArrowRight:
                graphics.DrawLine(pen, 4.5f, 12f, 19.5f, 12f);
                graphics.DrawLines(pen, new[]
                {
                    new PointF(14f, 6.5f), new PointF(19.5f, 12f), new PointF(14f, 17.5f)
                });
                break;

            case Glyph.Key:
                graphics.DrawEllipse(pen, 4f, 12.5f, 7f, 7f);
                graphics.DrawLine(pen, 9.6f, 12.4f, 19.8f, 3.2f);
                graphics.DrawLines(pen, new[]
                {
                    new PointF(15.6f, 7.4f), new PointF(18.2f, 10f)
                });
                graphics.DrawLines(pen, new[]
                {
                    new PointF(12.7f, 9.8f), new PointF(15.1f, 12.2f)
                });
                break;

            case Glyph.Clipboard:
                RoundRect(graphics, pen, 5f, 5.2f, 14f, 15.8f, 2.3f);
                RoundRect(graphics, pen, 8.4f, 3f, 7.2f, 4.2f, 1.6f);
                graphics.DrawLine(pen, 8.5f, 11.2f, 15.5f, 11.2f);
                graphics.DrawLine(pen, 8.5f, 14.8f, 13.4f, 14.8f);
                break;

            case Glyph.Trash:
                graphics.DrawLine(pen, 4.5f, 7f, 19.5f, 7f);
                using (var lid = new GraphicsPath())
                {
                    lid.AddLine(9f, 7f, 9f, 5.4f);
                    lid.AddArc(9f, 4.2f, 1.8f, 1.8f, 180, 90);
                    lid.AddLine(10.8f, 4.2f, 13.2f, 4.2f);
                    lid.AddArc(13.2f, 4.2f, 1.8f, 1.8f, 270, 90);
                    lid.AddLine(15f, 5.4f, 15f, 7f);
                    graphics.DrawPath(pen, lid);
                }
                using (var bin = new GraphicsPath())
                {
                    bin.AddLine(6.5f, 7f, 7.4f, 18.8f);
                    bin.AddArc(8.2f, 17.6f, 2f, 2f, 90, 90);
                    bin.AddLine(9.2f, 19.6f, 14.8f, 19.6f);
                    bin.AddArc(13.8f, 17.6f, 2f, 2f, 0, 90);
                    bin.CloseFigure();
                    graphics.DrawPath(pen, bin);
                }
                graphics.DrawLine(pen, 10.1f, 10.4f, 10.4f, 16.3f);
                graphics.DrawLine(pen, 13.9f, 10.4f, 13.6f, 16.3f);
                break;

            case Glyph.Message:
                using (var bubble = new GraphicsPath())
                {
                    bubble.AddArc(4f, 4f, 3.2f, 3.2f, 180, 90);
                    bubble.AddLine(5.6f, 4f, 18.8f, 4f);
                    bubble.AddArc(16.8f, 4f, 3.2f, 3.2f, 270, 90);
                    bubble.AddLine(20f, 5.6f, 20f, 14.6f);
                    bubble.AddArc(16.8f, 13f, 3.2f, 3.2f, 0, 90);
                    bubble.AddLine(18.8f, 16.2f, 11.2f, 16.2f);
                    bubble.AddLine(11.2f, 16.2f, 7f, 20f);
                    bubble.AddLine(7f, 20f, 7f, 16.2f);
                    bubble.AddLine(7f, 16.2f, 5.6f, 16.2f);
                    bubble.AddArc(4f, 13f, 3.2f, 3.2f, 90, 90);
                    bubble.CloseFigure();
                    graphics.DrawPath(pen, bubble);
                }
                graphics.DrawLine(pen, 8.2f, 8.5f, 15.8f, 8.5f);
                graphics.DrawLine(pen, 8.2f, 11.8f, 13.8f, 11.8f);
                break;

            case Glyph.Activity:
                graphics.DrawLines(pen, new[]
                {
                    new PointF(3f, 12.5f), new PointF(7.2f, 12.5f), new PointF(9.7f, 7.4f),
                    new PointF(13f, 17f), new PointF(15.4f, 12.5f), new PointF(21f, 12.5f)
                });
                break;

            case Glyph.Camera:
                RoundRect(graphics, pen, 2.6f, 6.6f, 18.8f, 12.8f, 3f);
                graphics.DrawLines(pen, new[]
                {
                    new PointF(7.6f, 6.6f), new PointF(9.2f, 4.2f), new PointF(14.8f, 4.2f), new PointF(16.4f, 6.6f)
                });
                graphics.DrawEllipse(pen, 8.6f, 9.6f, 6.8f, 6.8f);
                graphics.FillEllipse(brush, 11.2f, 12.2f, 1.6f, 1.6f);
                break;

            case Glyph.Sparkle:
                graphics.DrawLine(pen, 11f, 3.5f, 11f, 9.5f);
                graphics.DrawLine(pen, 8f, 6.5f, 14f, 6.5f);
                using (var star = new GraphicsPath())
                using (var starPen = new Pen(color, stroke * 0.85f))
                {
                    star.AddLine(17.5f, 11f, 17.5f, 20f);
                    star.AddLine(13f, 15.5f, 22f, 15.5f);
                    graphics.DrawPath(starPen, star);
                }
                break;
        }

        graphics.Restore(state);
    }

    private static void RoundRect(Graphics graphics, Pen pen, float x, float y, float width, float height, float radius)
    {
        using var path = Theme.RoundRect(new RectangleF(x, y, width, height), radius);
        graphics.DrawPath(pen, path);
    }

    private static void DrawArcArrow(Graphics graphics, Pen pen, float centerX, float centerY, float radius, float startAngle, float sweepAngle)
    {
        var rect = new RectangleF(centerX - radius, centerY - radius, radius * 2f, radius * 2f);
        graphics.DrawArc(pen, rect, startAngle, sweepAngle);

        var endAngle = (startAngle + sweepAngle) * MathF.PI / 180f;
        var ex = centerX + radius * MathF.Cos(endAngle);
        var ey = centerY + radius * MathF.Sin(endAngle);
        var direction = Math.Sign(sweepAngle);
        var tangent = endAngle + direction * MathF.PI / 2f;
        const float head = 3.2f;
        var left = tangent + 2.55f;
        var right = tangent - 2.55f;
        graphics.DrawLine(pen, ex, ey, ex + head * MathF.Cos(left), ey + head * MathF.Sin(left));
        graphics.DrawLine(pen, ex, ey, ex + head * MathF.Cos(right), ey + head * MathF.Sin(right));
    }
}

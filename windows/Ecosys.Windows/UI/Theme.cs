using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;

namespace Ecosys.Windows.UI;

internal enum StatusTone
{
    Neutral,
    Success,
    Warning,
    Error
}

/// <summary>
/// Shared Ecosys design tokens. App and installer artwork use the same dark
/// emerald, anthracite and lime accent palette; every foreground pair used for
/// normal text meets WCAG AA contrast (checked by the Windows self-test).
/// </summary>
internal static class Theme
{
    // Surfaces and background
    public static readonly Color Page = Color.FromArgb(6, 23, 18);
    public static readonly Color PageDeep = Color.FromArgb(4, 15, 12);
    public static readonly Color Sidebar = Color.FromArgb(7, 27, 21);
    public static readonly Color SidebarDeep = Color.FromArgb(5, 19, 15);
    public static readonly Color Card = Color.FromArgb(14, 41, 33);
    public static readonly Color CardDeep = Color.FromArgb(10, 32, 25);
    public static readonly Color Surface = Color.FromArgb(18, 50, 40);
    public static readonly Color SurfaceRaised = Color.FromArgb(22, 61, 49);
    public static readonly Color SurfaceHover = Color.FromArgb(27, 73, 59);
    public static readonly Color Input = Color.FromArgb(8, 29, 23);
    public static readonly Color Line = Color.FromArgb(37, 76, 63);
    public static readonly Color LineStrong = Color.FromArgb(78, 135, 115);

    // Text
    public static readonly Color Ink = Color.FromArgb(241, 250, 246);
    public static readonly Color Muted = Color.FromArgb(177, 203, 192);
    public static readonly Color Faint = Color.FromArgb(139, 169, 157);

    // Brand accents
    public static readonly Color Accent = Color.FromArgb(182, 255, 122);
    public static readonly Color AccentHover = Color.FromArgb(204, 255, 162);
    public static readonly Color AccentPressed = Color.FromArgb(150, 228, 92);
    public static readonly Color AccentText = Color.FromArgb(5, 33, 21);
    public static readonly Color AccentSoft = Color.FromArgb(27, 72, 54);
    public static readonly Color AccentSoftHover = Color.FromArgb(34, 89, 68);
    public static readonly Color AccentSoftLine = Color.FromArgb(67, 127, 101);
    public static readonly Color MintTint = Color.FromArgb(14, 46, 37);
    public static readonly Color MintLine = Color.FromArgb(45, 96, 79);
    public static readonly Color Teal = Color.FromArgb(70, 236, 200);
    public static readonly Color Emerald = Color.FromArgb(47, 143, 90);
    public static readonly Color EmeraldDeep = Color.FromArgb(11, 77, 51);

    // Semantic tones
    public static readonly Color Warning = Color.FromArgb(250, 207, 124);
    public static readonly Color WarningSurface = Color.FromArgb(54, 43, 23);
    public static readonly Color WarningLine = Color.FromArgb(109, 86, 43);
    public static readonly Color Danger = Color.FromArgb(255, 158, 158);
    public static readonly Color DangerSolid = Color.FromArgb(224, 74, 80);
    public static readonly Color DangerSurface = Color.FromArgb(63, 28, 31);
    public static readonly Color DangerLine = Color.FromArgb(122, 56, 61);
    public static readonly Color Info = Color.FromArgb(157, 214, 255);
    public static readonly Color InfoSurface = Color.FromArgb(21, 46, 60);
    public static readonly Color White = Color.FromArgb(255, 255, 255);

    // Typography
    public const string FontFamily = "Segoe UI";
    public const string MonoFamily = "Consolas";

    public static readonly Font Display = new(FontFamily, 23f, FontStyle.Bold);
    public static readonly Font Title = new(FontFamily, 17f, FontStyle.Bold);
    public static readonly Font Heading = new(FontFamily, 13f, FontStyle.Bold);
    public static readonly Font CardTitle = new(FontFamily, 11.5f, FontStyle.Bold);
    public static readonly Font Body = new(FontFamily, 10f);
    public static readonly Font BodyStrong = new(FontFamily, 10f, FontStyle.Bold);
    public static readonly Font BodySmall = new(FontFamily, 9f);
    public static readonly Font Value = new(FontFamily, 9f, FontStyle.Bold);
    public static readonly Font Semibold = new(FontFamily, 9.5f, FontStyle.Bold);
    public static readonly Font Section = new(FontFamily, 8f, FontStyle.Bold);
    public static readonly Font Tiny = new(FontFamily, 8f);
    public static readonly Font Mono = new(MonoFamily, 9.5f);
    public static readonly Font MonoSmall = new(MonoFamily, 8.5f);
    public static readonly Font MonoLarge = new(MonoFamily, 26f, FontStyle.Bold);

    // Layout
    public const int SidebarWidth = 232;
    public const int SidebarCompactWidth = 76;
    public const int SidebarCollapseBelow = 1040;
    public const int TitleBarHeight = 48;
    public const int DeviceBarHeight = 64;
    public const int StatusBarHeight = 40;
    public const int MaxContentWidth = 920;

    // Shape
    public const int RadiusCard = 18;
    public const int RadiusInner = 14;
    public const int RadiusControl = 11;
    public const int RadiusSmall = 8;

    public static GraphicsPath RoundRect(RectangleF bounds, float radius)
    {
        var path = new GraphicsPath();
        if (bounds.Width <= 0 || bounds.Height <= 0)
            return path;
        var d = Math.Max(1f, Math.Min(radius * 2f, Math.Min(bounds.Width, bounds.Height)));
        path.AddArc(bounds.X, bounds.Y, d, d, 180, 90);
        path.AddArc(bounds.Right - d, bounds.Y, d, d, 270, 90);
        path.AddArc(bounds.Right - d, bounds.Bottom - d, d, d, 0, 90);
        path.AddArc(bounds.X, bounds.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    public static Color Alpha(Color color, int alpha) =>
        Color.FromArgb(Math.Clamp(alpha, 0, 255), color.R, color.G, color.B);

    public static Color Blend(Color from, Color to, double amount)
    {
        var t = Math.Clamp(amount, 0d, 1d);
        return Color.FromArgb(
            (int)Math.Round(from.R + (to.R - from.R) * t),
            (int)Math.Round(from.G + (to.G - from.G) * t),
            (int)Math.Round(from.B + (to.B - from.B) * t));
    }

    public static double RelativeLuminance(Color color)
    {
        static double Channel(byte value)
        {
            var s = value / 255d;
            return s <= 0.04045 ? s / 12.92 : Math.Pow((s + 0.055) / 1.055, 2.4);
        }

        return 0.2126 * Channel(color.R) + 0.7152 * Channel(color.G) + 0.0722 * Channel(color.B);
    }

    /// <summary>WCAG 2.1 contrast ratio for two opaque colours.</summary>
    public static double ContrastRatio(Color foreground, Color background)
    {
        var a = RelativeLuminance(foreground);
        var b = RelativeLuminance(background);
        if (a < b)
            (a, b) = (b, a);
        return (a + 0.05) / (b + 0.05);
    }

    public static bool IsLight(Color color) => RelativeLuminance(color) > 0.45;

    public static Color ToneText(StatusTone tone) => tone switch
    {
        StatusTone.Success => Accent,
        StatusTone.Warning => Warning,
        StatusTone.Error => Danger,
        _ => Muted
    };

    public static Color ToneSurface(StatusTone tone) => tone switch
    {
        StatusTone.Success => AccentSoft,
        StatusTone.Warning => WarningSurface,
        StatusTone.Error => DangerSurface,
        _ => Surface
    };

    public static Color ToneBorder(StatusTone tone) => tone switch
    {
        StatusTone.Success => AccentSoftLine,
        StatusTone.Warning => WarningLine,
        StatusTone.Error => DangerLine,
        _ => Line
    };

    private const uint SpiGetClientAreaAnimation = 0x1042;

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SystemParametersInfo(uint action, uint parameter, out bool value, uint update);

    /// <summary>False when Windows asks apps to reduce motion (or in a remote session).</summary>
    public static bool AnimationsEnabled
    {
        get
        {
            try
            {
                if (SystemInformation.TerminalServerSession)
                    return false;
                return !SystemParametersInfo(SpiGetClientAreaAnimation, 0, out var enabled, 0) || enabled;
            }
            catch
            {
                return true;
            }
        }
    }
}

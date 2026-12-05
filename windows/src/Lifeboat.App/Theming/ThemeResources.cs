using System.Windows;
using System.Windows.Media;
using Lifeboat.App.Platform;

namespace Lifeboat.App.Theming;

/// <summary>
/// The brushes every Lifeboat view draws with, kept in the application's resources under "Lb.*"
/// keys and replaced whenever the active Space, light or dark, or high contrast changes. Views
/// refer to them with DynamicResource, so a change repaints everything at once.
/// </summary>
internal static class ThemeResources
{
    public const string Accent = "Lb.Accent";
    public const string OnAccent = "Lb.OnAccent";
    public const string Surface = "Lb.Surface";
    public const string SurfaceRaised = "Lb.SurfaceRaised";
    public const string Tint = "Lb.Tint";
    public const string Text = "Lb.Text";
    public const string SubtleText = "Lb.SubtleText";
    public const string Divider = "Lb.Divider";
    public const string Hover = "Lb.Hover";
    public const string Selected = "Lb.Selected";
    public const string Danger = "Lb.Danger";

    public static ThemePalette Current { get; private set; } = ThemePalette.Create(null, isDark: false, isHighContrast: false);

    /// <summary>Raised after the brushes have been replaced.</summary>
    public static event Action? Changed;

    public static void Apply(ThemePalette palette)
    {
        if (Application.Current is not { } app) return;
        Current = palette;
        var resources = app.Resources;
        if (palette.UseSystemColors)
        {
            // High contrast: Windows' own colours and nothing of ours, so that the user's theme is honoured exactly.
            resources[Accent] = Frozen(SystemColors.HighlightColor);
            resources[OnAccent] = Frozen(SystemColors.HighlightTextColor);
            resources[Surface] = Frozen(SystemColors.WindowColor);
            resources[SurfaceRaised] = Frozen(SystemColors.WindowColor);
            resources[Tint] = Frozen(SystemColors.WindowColor);
            resources[Text] = Frozen(SystemColors.WindowTextColor);
            resources[SubtleText] = Frozen(SystemColors.WindowTextColor);
            resources[Divider] = Frozen(SystemColors.WindowTextColor);
            resources[Hover] = Frozen(SystemColors.ControlColor);
            resources[Selected] = Frozen(SystemColors.ControlColor);
            resources[Danger] = Frozen(SystemColors.WindowTextColor);
        }
        else
        {
            resources[Accent] = Frozen(Parse(palette.Accent));
            resources[OnAccent] = Frozen(Parse(palette.OnAccent));
            resources[Surface] = Frozen(Parse(palette.Surface));
            resources[SurfaceRaised] = Frozen(Parse(palette.SurfaceRaised));
            resources[Tint] = Frozen(Parse(palette.Tint));
            resources[Text] = Frozen(Parse(palette.Text));
            resources[SubtleText] = Frozen(Parse(palette.SubtleText));
            resources[Divider] = Frozen(Parse(palette.Divider));
            resources[Hover] = Frozen(Parse(palette.Hover));
            resources[Selected] = Frozen(Parse(palette.Selected));
            resources[Danger] = Frozen(palette.IsDark ? Color.FromRgb(0xFF, 0x99, 0xA4) : Color.FromRgb(0xC4, 0x2B, 0x1C));
        }
        Changed?.Invoke();
    }

    /// <summary>
    /// What a borderless window of Lifeboat's fills itself with: the Space's tint, partly see-through
    /// when Windows draws a material behind the window, and solid otherwise.
    /// </summary>
    public static Brush WindowFill(bool materialBehind)
    {
        var palette = Current;
        if (palette.UseSystemColors) return Frozen(SystemColors.WindowColor);
        var tint = Parse(palette.Tint);
        if (materialBehind) tint.A = palette.IsDark ? (byte)0xB4 : (byte)0xC8;
        return Frozen(tint);
    }

    public static Color Parse(string hex) =>
        Rgb.TryParse(hex, out var rgb) ? Color.FromRgb(rgb.R, rgb.G, rgb.B) : Color.FromRgb(0x3B, 0x82, 0xF6);

    private static SolidColorBrush Frozen(Color color)
    {
        var brush = new SolidColorBrush(color);
        brush.Freeze();
        return brush;
    }
}

using System.Globalization;
using System.Windows;
using System.Windows.Data;
using System.Windows.Media;
using Lifeboat.App.Platform;

namespace Lifeboat.App.Theming;

/// <summary>True shows, false collapses; or the other way round with <see cref="Invert"/>.</summary>
public sealed class BoolToVisibilityConverter : IValueConverter
{
    public bool Invert { get; set; }

    public object Convert(object? value, Type targetType, object? parameter, CultureInfo culture) =>
        (value is true) != Invert ? Visibility.Visible : Visibility.Collapsed;

    public object ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) => Binding.DoNothing;
}

/// <summary>"#RRGGBB" as a brush: a Space's colour.</summary>
public sealed class HexBrushConverter : IValueConverter
{
    public object Convert(object? value, Type targetType, object? parameter, CultureInfo culture)
    {
        var brush = new SolidColorBrush(ThemeResources.Parse(value as string ?? ""));
        brush.Freeze();
        return brush;
    }

    public object ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) => Binding.DoNothing;
}

/// <summary>Black or white, whichever reads better on the "#RRGGBB" colour given: the text on a Space's colour.</summary>
public sealed class OnColorBrushConverter : IValueConverter
{
    public object Convert(object? value, Type targetType, object? parameter, CultureInfo culture)
    {
        if (!Rgb.TryParse(value as string, out var color)) return Brushes.White;
        return Rgb.Contrast(new Rgb(0xFF, 0xFF, 0xFF), color) >= Rgb.Contrast(new Rgb(0x10, 0x10, 0x12), color) ? Brushes.White : Brushes.Black;
    }

    public object ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) => Binding.DoNothing;
}

/// <summary>A left indent in device-independent pixels as a margin: how deep a row sits in its folders.</summary>
public sealed class IndentConverter : IValueConverter
{
    public object Convert(object? value, Type targetType, object? parameter, CultureInfo culture) =>
        new Thickness(value is double indent ? indent : 0, 0, 0, 0);

    public object ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) => Binding.DoNothing;
}

/// <summary>True draws at reduced opacity: a pinned item whose tab is closed.</summary>
public sealed class DimConverter : IValueConverter
{
    public object Convert(object? value, Type targetType, object? parameter, CultureInfo culture) => value is true ? 0.55 : 1.0;

    public object ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) => Binding.DoNothing;
}

/// <summary>Where on a row something being dragged would land.</summary>
public enum DropMarkPosition
{
    None,
    Before,
    After,
    Into,
}

/// <summary>Marks the row a drag is over, so that its style can draw the line or the highlight.</summary>
public static class DropMark
{
    public static readonly DependencyProperty PositionProperty = DependencyProperty.RegisterAttached(
        "Position", typeof(DropMarkPosition), typeof(DropMark), new FrameworkPropertyMetadata(DropMarkPosition.None));

    public static DropMarkPosition GetPosition(DependencyObject element) => (DropMarkPosition)element.GetValue(PositionProperty);

    public static void SetPosition(DependencyObject element, DropMarkPosition value) => element.SetValue(PositionProperty, value);
}

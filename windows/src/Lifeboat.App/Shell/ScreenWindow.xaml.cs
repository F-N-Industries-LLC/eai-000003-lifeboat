using System.Windows;
using System.Windows.Input;

namespace Lifeboat.App.Shell;

/// <summary>
/// An ordinary window around one screen: setup, settings, the archive, a question. Its frame, its
/// light or dark look and the material behind it are the theme's (the application's ThemeMode).
/// </summary>
public partial class ScreenWindow : Window
{
    internal ScreenWindow(ScreenViewModel screen, ScreenLayout layout, bool showInTaskbar)
    {
        InitializeComponent();
        // The theme styles "Window"; this is a class of its own, so it asks for that style by name.
        SetResourceReference(StyleProperty, typeof(Window));
        DataContext = screen;
        IsDialog = layout.IsDialog;
        Width = layout.Width;
        MinWidth = layout.MinWidth;
        MinHeight = layout.MinHeight;
        if (layout.Height is { } height) Height = height;
        else
        {
            SizeToContent = SizeToContent.Height;
            MaxHeight = 640;
        }
        ResizeMode = layout.CanResize ? ResizeMode.CanResize : ResizeMode.NoResize;
        // A question must not be lost behind the browser it is about.
        Topmost = layout.IsDialog;
        ShowInTaskbar = !layout.IsDialog && showInTaskbar;
        ContentRendered += (_, _) =>
        {
            // The keyboard starts on the first control, unless the view has already put it somewhere.
            if (FocusManager.GetFocusedElement(this) is null or Window) MoveFocus(new TraversalRequest(FocusNavigationDirection.First));
        };
    }

    internal bool IsDialog { get; }
}

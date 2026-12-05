using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Threading;
using Lifeboat.App.Platform;
using Microsoft.Win32;

namespace Lifeboat.App.Interop;

/// <summary>The UI thread of the app.</summary>
internal sealed class WpfDispatcher(Dispatcher dispatcher) : IUiDispatcher
{
    public bool HasAccess => dispatcher.CheckAccess();

    public void Post(Action action)
    {
        if (dispatcher.CheckAccess()) action();
        else if (!dispatcher.HasShutdownStarted) dispatcher.BeginInvoke(action);
    }
}

internal sealed class Win32Clipboard : IClipboard
{
    public void SetText(string text)
    {
        // Another program may hold the clipboard open for a moment. Try a few times before giving up.
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                Clipboard.SetDataObject(text, copy: true);
                return;
            }
            catch (COMException) when (attempt < 4)
            {
                Thread.Sleep(40);
            }
        }
    }
}

/// <summary>Opens a folder, a settings page or an address the way a double-click would.</summary>
internal sealed class Win32ShellOpener : IShellOpener
{
    public bool Open(string target)
    {
        try
        {
            using var started = Process.Start(new ProcessStartInfo(target) { UseShellExecute = true });
            return true;
        }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException or FileNotFoundException)
        {
            return false;
        }
    }
}

internal sealed class Win32FileDialogs : IFileDialogs
{
    public string? PickFileToOpen(string title, string filterName, string pattern)
    {
        var dialog = new OpenFileDialog { Title = title, Filter = $"{filterName}|{pattern}|All files|*.*", CheckFileExists = true };
        return dialog.ShowDialog() == true ? dialog.FileName : null;
    }

    public string? PickFileToSave(string title, string suggestedName, string filterName, string pattern)
    {
        var dialog = new SaveFileDialog { Title = title, FileName = suggestedName, Filter = $"{filterName}|{pattern}|All files|*.*", OverwritePrompt = true };
        return dialog.ShowDialog() == true ? dialog.FileName : null;
    }
}

/// <summary>
/// Light or dark, high contrast and reduced motion, as Windows has them set, with the user's own
/// choice of light or dark from Lifeboat's settings laid over the first.
/// </summary>
internal sealed class Win32Appearance : ISystemAppearance, IDisposable
{
    private const string PersonalizeKey = @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
    private readonly Dispatcher _dispatcher;
    private string _preference = "system";

    public Win32Appearance(Dispatcher dispatcher)
    {
        _dispatcher = dispatcher;
        SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;
        SystemParameters.StaticPropertyChanged += OnSystemParameterChanged;
    }

    /// <summary>"light", "dark" or "system": the appearance chosen in Lifeboat's settings.</summary>
    public string Preference
    {
        get => _preference;
        set
        {
            if (_preference == value) return;
            _preference = value;
            Changed?.Invoke();
        }
    }

    public bool IsDark => _preference switch
    {
        "dark" => true,
        "light" => false,
        _ => SystemIsDark,
    };

    /// <summary>True when Windows is set to show apps dark.</summary>
    public static bool SystemIsDark
    {
        get
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(PersonalizeKey);
                return key?.GetValue("AppsUseLightTheme") is int light && light == 0;
            }
            catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException)
            {
                return false;
            }
        }
    }

    public bool IsHighContrast => SystemParameters.HighContrast;

    /// <summary>Windows' "Animation effects" switch: off means no movement that is not needed.</summary>
    public bool ReduceMotion => !SystemParameters.ClientAreaAnimation;

    public event Action? Changed;

    private void OnUserPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
    {
        if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color or UserPreferenceCategory.Accessibility or UserPreferenceCategory.VisualStyle)
            Raise();
    }

    private void OnSystemParameterChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(SystemParameters.HighContrast) or nameof(SystemParameters.ClientAreaAnimation)) Raise();
    }

    private void Raise()
    {
        if (_dispatcher.HasShutdownStarted) return;
        _dispatcher.BeginInvoke(() => Changed?.Invoke());
    }

    public void Dispose()
    {
        SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged;
        SystemParameters.StaticPropertyChanged -= OnSystemParameterChanged;
    }
}

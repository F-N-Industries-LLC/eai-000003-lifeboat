using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows.Input;

namespace Lifeboat.App;

/// <summary>The base of every view model: property change notification and nothing else.</summary>
public abstract class ObservableObject : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(name);
        return true;
    }

    protected void Raise([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    /// <summary>Tell bindings that every property may have changed.</summary>
    protected void RaiseAll() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(string.Empty));
}

/// <summary>
/// The thread the views live on. The session raises its events on any thread; view models hand the
/// work to this before they touch anything a view is bound to.
/// </summary>
public interface IUiDispatcher
{
    /// <summary>True when the caller is already on the UI thread.</summary>
    bool HasAccess { get; }

    /// <summary>Run on the UI thread, now when already there, else soon.</summary>
    void Post(Action action);
}

/// <summary>Runs everything where it is called. For tests, and for code that is already on the UI thread.</summary>
public sealed class ImmediateDispatcher : IUiDispatcher
{
    public bool HasAccess => true;
    public void Post(Action action) => action();
}

/// <summary>A command that runs at once.</summary>
public sealed class RelayCommand(Action<object?> run, Func<object?, bool>? canRun = null) : ICommand
{
    public RelayCommand(Action run, Func<bool>? canRun = null) : this(_ => run(), canRun is null ? null : _ => canRun()) { }

    public event EventHandler? CanExecuteChanged;
    public bool CanExecute(object? parameter) => canRun?.Invoke(parameter) ?? true;

    public void Execute(object? parameter)
    {
        if (CanExecute(parameter)) run(parameter);
    }

    public void RaiseCanExecuteChanged() => CanExecuteChanged?.Invoke(this, EventArgs.Empty);
}

/// <summary>
/// A command that awaits something: a browser, a file. While it runs it cannot be run again, and a
/// failure goes to the handler given (the notice strip) instead of being lost.
/// </summary>
public sealed class AsyncCommand(Func<object?, Task> run, Func<object?, bool>? canRun = null, Action<Exception>? onError = null) : ICommand
{
    private int _running;

    public AsyncCommand(Func<Task> run, Func<bool>? canRun = null, Action<Exception>? onError = null)
        : this(_ => run(), canRun is null ? null : _ => canRun(), onError) { }

    public event EventHandler? CanExecuteChanged;

    public bool IsRunning => Volatile.Read(ref _running) != 0;

    public bool CanExecute(object? parameter) => !IsRunning && (canRun?.Invoke(parameter) ?? true);

    public async void Execute(object? parameter) => await ExecuteAsync(parameter).ConfigureAwait(false);

    /// <summary>Run and wait. Tests call this; views go through <see cref="Execute"/>.</summary>
    public async Task ExecuteAsync(object? parameter = null)
    {
        if (canRun is not null && !canRun(parameter)) return;
        if (Interlocked.Exchange(ref _running, 1) != 0) return;
        RaiseCanExecuteChanged();
        try
        {
            await run(parameter).ConfigureAwait(true);
        }
        catch (Exception e) when (onError is not null && e is not OutOfMemoryException)
        {
            onError(e);
        }
        finally
        {
            Volatile.Write(ref _running, 0);
            RaiseCanExecuteChanged();
        }
    }

    public void RaiseCanExecuteChanged() => CanExecuteChanged?.Invoke(this, EventArgs.Empty);
}

/// <summary>A window's worth of view model. The window manager shows it and closes it when it asks.</summary>
public abstract class ScreenViewModel : ObservableObject
{
    /// <summary>What the window's title bar and its UI Automation name say.</summary>
    public abstract string Title { get; }

    /// <summary>Raised when the screen is done and its window should close.</summary>
    public event Action? CloseRequested;

    public void RequestClose() => CloseRequested?.Invoke();

    /// <summary>Raised after the screen's window has closed, however that happened.</summary>
    public event Action? Closed;

    /// <summary>Called by the window manager when the screen's window has closed.</summary>
    public void NotifyClosed()
    {
        OnClosed();
        Closed?.Invoke();
    }

    /// <summary>What the screen does when its window has closed: let go of what it holds.</summary>
    public virtual void OnClosed() { }
}

/// <summary>Coalesces many "something changed" signals from other threads into one refresh on the UI thread.</summary>
public sealed class RefreshGate(IUiDispatcher ui, Action refresh)
{
    private int _pending;

    public void Request()
    {
        if (Interlocked.Exchange(ref _pending, 1) != 0) return;
        ui.Post(() =>
        {
            Volatile.Write(ref _pending, 0);
            refresh();
        });
    }
}

using Lifeboat.Core.Model;

namespace Lifeboat.Core.Commands;

[Flags]
public enum ShortcutModifiers
{
    None = 0,
    Ctrl = 1,
    Alt = 2,
    Shift = 4,
    /// <summary>The Mac's Command key. On Windows it is read as Ctrl (see <see cref="Shortcut.ForWindows"/>).</summary>
    Cmd = 8,
}

/// <summary>
/// A keyboard shortcut in the form the data file stores (shared/schema): modifiers in the order
/// Ctrl, Alt, Shift, Cmd and one key, joined by "+", for example "Ctrl+Alt+K". An empty string
/// means unbound.
/// </summary>
/// <param name="Modifiers">The modifiers held.</param>
/// <param name="Key">The key in canonical form: one upper-case character ("K", "1", "]", "+") or a name ("Space", "Return", "Tab", "Escape", "Delete" (Backspace), "ForwardDelete" (Del), "Left", "Right", "Up", "Down", "Home", "End", "PageUp", "PageDown", "F1".."F20").</param>
public readonly record struct Shortcut(ShortcutModifiers Modifiers, string Key)
{
    private static readonly Dictionary<string, string> NamedKeys = BuildNamedKeys();

    private static Dictionary<string, string> BuildNamedKeys()
    {
        var names = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["space"] = "Space", ["return"] = "Return", ["enter"] = "Return", ["tab"] = "Tab", ["escape"] = "Escape", ["esc"] = "Escape",
            ["delete"] = "Delete", ["backspace"] = "Delete", ["forwarddelete"] = "ForwardDelete", ["del"] = "ForwardDelete",
            ["left"] = "Left", ["right"] = "Right", ["up"] = "Up", ["down"] = "Down", ["home"] = "Home", ["end"] = "End",
            ["pageup"] = "PageUp", ["pagedown"] = "PageDown", ["plus"] = "+",
        };
        for (var i = 1; i <= 20; i++) names[$"f{i}"] = $"F{i}";
        return names;
    }

    /// <summary>
    /// Read a stored shortcut. Null for an empty string (unbound) and for text that is not a
    /// shortcut; <see cref="IsReadable"/> tells the two apart. Modifier names are read without case,
    /// and "Control", "Option", "Opt", "Command", "Meta" and "Win" are accepted for the four.
    /// </summary>
    public static Shortcut? Parse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var trimmed = text.Trim();
        // "Ctrl++" and "Cmd++" bind the plus key.
        string keyPart;
        string[] modifierParts;
        if (trimmed.EndsWith("++", StringComparison.Ordinal))
        {
            keyPart = "+";
            modifierParts = trimmed[..^2].Split('+', StringSplitOptions.TrimEntries);
        }
        else if (trimmed == "+")
        {
            keyPart = "+";
            modifierParts = [];
        }
        else
        {
            var parts = trimmed.Split('+', StringSplitOptions.TrimEntries);
            keyPart = parts[^1];
            modifierParts = parts[..^1];
        }

        var modifiers = ShortcutModifiers.None;
        foreach (var part in modifierParts)
        {
            ShortcutModifiers? modifier = part.ToLowerInvariant() switch
            {
                "ctrl" or "control" => ShortcutModifiers.Ctrl,
                "alt" or "option" or "opt" => ShortcutModifiers.Alt,
                "shift" => ShortcutModifiers.Shift,
                "cmd" or "command" or "meta" or "win" => ShortcutModifiers.Cmd,
                _ => null,
            };
            if (modifier is null || modifiers.HasFlag(modifier.Value)) return null;
            modifiers |= modifier.Value;
        }
        var key = CanonicalKey(keyPart);
        return key is null ? null : new Shortcut(modifiers, key);
    }

    /// <summary>False when the text is neither empty nor a shortcut.</summary>
    public static bool IsReadable(string? text) => string.IsNullOrWhiteSpace(text) || Parse(text) is not null;

    private static string? CanonicalKey(string key)
    {
        if (key.Length == 1) return char.IsWhiteSpace(key[0]) ? null : key.ToUpperInvariant();
        return NamedKeys.GetValueOrDefault(key);
    }

    /// <summary>The stored form.</summary>
    public override string ToString()
    {
        var parts = new List<string>(5);
        if (Modifiers.HasFlag(ShortcutModifiers.Ctrl)) parts.Add("Ctrl");
        if (Modifiers.HasFlag(ShortcutModifiers.Alt)) parts.Add("Alt");
        if (Modifiers.HasFlag(ShortcutModifiers.Shift)) parts.Add("Shift");
        if (Modifiers.HasFlag(ShortcutModifiers.Cmd)) parts.Add("Cmd");
        parts.Add(Key);
        return string.Join('+', parts);
    }

    /// <summary>
    /// The shortcut as Windows presses it: Cmd is read as Ctrl, as the schema says. A shortcut made on
    /// a Mac as "Shift+Cmd+C" is Ctrl+Shift+C here.
    /// </summary>
    public Shortcut ForWindows() =>
        Modifiers.HasFlag(ShortcutModifiers.Cmd)
            ? this with { Modifiers = (Modifiers & ~ShortcutModifiers.Cmd) | ShortcutModifiers.Ctrl }
            : this;

    /// <summary>How Windows shows it: "Ctrl + Alt + K". Delete is shown as Backspace and ForwardDelete as Del, the names on a PC keyboard.</summary>
    public string DisplayText
    {
        get
        {
            var windows = ForWindows();
            var parts = new List<string>(4);
            if (windows.Modifiers.HasFlag(ShortcutModifiers.Ctrl)) parts.Add("Ctrl");
            if (windows.Modifiers.HasFlag(ShortcutModifiers.Alt)) parts.Add("Alt");
            if (windows.Modifiers.HasFlag(ShortcutModifiers.Shift)) parts.Add("Shift");
            parts.Add(windows.Key switch
            {
                "Delete" => "Backspace",
                "ForwardDelete" => "Del",
                "Return" => "Enter",
                "Escape" => "Esc",
                var other => other,
            });
            return string.Join(" + ", parts);
        }
    }

    /// <summary>
    /// True when a global hotkey can carry it: at least one of Ctrl, Alt or Cmd, or a function key,
    /// and not a combination Windows keeps for itself.
    /// </summary>
    public bool IsUsableGlobally =>
        ((Modifiers & (ShortcutModifiers.Ctrl | ShortcutModifiers.Alt | ShortcutModifiers.Cmd)) != 0 ||
         (Key.Length > 1 && Key[0] == 'F' && char.IsDigit(Key[1]))) && !IsReservedByWindows;

    /// <summary>
    /// Combinations Windows never hands to an app, or that every user expects to stay as they are:
    /// Ctrl+Alt+Del, Alt+Tab (with Shift or Ctrl), Alt+F4, Alt+Esc, Ctrl+Esc, Ctrl+Shift+Esc and Alt+Space.
    /// </summary>
    public bool IsReservedByWindows => Reserved.Contains(ForWindows().ToString());

    private static readonly HashSet<string> Reserved = new(StringComparer.OrdinalIgnoreCase)
    {
        "Ctrl+Alt+ForwardDelete", "Alt+Tab", "Alt+Shift+Tab", "Ctrl+Alt+Tab", "Alt+F4", "Alt+Escape", "Ctrl+Escape", "Ctrl+Shift+Escape", "Alt+Space",
    };
}

/// <summary>A command with the shortcut in force for it.</summary>
/// <param name="Shortcut">Null when the command is unbound.</param>
/// <param name="IsDefault">True when the binding is the command's default and was never changed on this device.</param>
/// <param name="IsUnreadable">True when the stored text could not be read as a shortcut. The command is then unbound.</param>
/// <param name="IsActive">False while the command's feature is switched off.</param>
public sealed record ShortcutBinding(CommandDescriptor Command, Shortcut? Shortcut, bool IsDefault, bool IsUnreadable, bool IsActive);

/// <summary>Two or more active commands that share one shortcut. The first in catalogue order keeps it until the user resolves it.</summary>
public sealed record ShortcutConflict(Shortcut Shortcut, IReadOnlyList<string> CommandIds);

/// <summary>Every command with its binding, and the conflicts among them.</summary>
public sealed class ShortcutTable
{
    private readonly Dictionary<Shortcut, string> _byShortcut = [];

    public ShortcutTable(IEnumerable<CommandDescriptor> commands, Settings settings)
    {
        var stored = settings.Shortcuts;
        var bindings = new List<ShortcutBinding>();
        foreach (var command in commands)
        {
            var active = command.Module is null || settings.IsModuleEnabled(command.Module);
            if (stored.TryGetValue(command.Id, out var text))
            {
                var parsed = Shortcut.Parse(text)?.ForWindows();
                bindings.Add(new ShortcutBinding(command, parsed, false, !Shortcut.IsReadable(text), active));
            }
            else bindings.Add(new ShortcutBinding(command, Shortcut.Parse(command.DefaultShortcut), true, false, active));
        }
        Bindings = bindings;

        var conflicts = new List<ShortcutConflict>();
        foreach (var group in bindings.Where(b => b is { IsActive: true, Shortcut: not null }).GroupBy(b => b.Shortcut!.Value))
        {
            var ids = group.Select(b => b.Command.Id).ToArray();
            _byShortcut[group.Key] = ids[0];
            if (ids.Length > 1) conflicts.Add(new ShortcutConflict(group.Key, ids));
        }
        Conflicts = conflicts;
    }

    public IReadOnlyList<ShortcutBinding> Bindings { get; }
    public IReadOnlyList<ShortcutConflict> Conflicts { get; }

    public ShortcutBinding? Binding(string commandId) => Bindings.FirstOrDefault(b => b.Command.Id == commandId);

    /// <summary>The shortcut in force for a command, or null when it is unbound or switched off.</summary>
    public Shortcut? For(string commandId) => Binding(commandId) is { IsActive: true } binding ? binding.Shortcut : null;

    /// <summary>The active command a key press runs, or null.</summary>
    public string? CommandFor(Shortcut pressed) => _byShortcut.GetValueOrDefault(pressed.ForWindows());

    /// <summary>The commands that would clash if <paramref name="commandId"/> were given this shortcut.</summary>
    public IReadOnlyList<string> WouldConflictWith(string commandId, Shortcut shortcut) =>
        Bindings.Where(b => b.IsActive && b.Command.Id != commandId && b.Shortcut == shortcut.ForWindows()).Select(b => b.Command.Id).ToArray();

    /// <summary>What the shell registers as system-wide hotkeys: each active, usable shortcut once, with its command.</summary>
    public IReadOnlyList<(Shortcut Shortcut, string CommandId)> GlobalHotkeys() =>
        _byShortcut.Where(p => p.Key.IsUsableGlobally).Select(p => (p.Key, p.Value)).ToArray();
}

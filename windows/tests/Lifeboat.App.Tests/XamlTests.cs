using System.Reflection;
using System.Text.RegularExpressions;
using System.Windows.Input;
using System.Xml;
using System.Xml.Linq;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;

namespace Lifeboat.App.Tests;

/// <summary>
/// The WPF project compiles on any machine but only runs on Windows, and the XAML compiler does not
/// look at what a view binds to. These tests read every .xaml file of Lifeboat.App as text and check
/// what would otherwise fail only at run time: that each binding names a property that exists on
/// the view model it is bound to, with the type the binding needs; that each resource a view asks
/// for is defined, and defined before it is used; that every control has a name for screen readers;
/// and that every screen has a view.
/// </summary>
public sealed partial class XamlTests
{
    private static readonly XNamespace Presentation = "http://schemas.microsoft.com/winfx/2006/xaml/presentation";
    private static readonly XNamespace Xaml = "http://schemas.microsoft.com/winfx/2006/xaml";
    private static readonly XNamespace Design = "http://schemas.microsoft.com/expression/blend/2008";

    private static readonly string AppDirectory = Repository.Windows("src", "Lifeboat.App");

    private sealed record XamlFile(string Name, XDocument Document);

    private static readonly Lazy<IReadOnlyList<XamlFile>> AllFiles = new(() =>
        Directory.EnumerateFiles(AppDirectory, "*.xaml", SearchOption.AllDirectories)
            .Where(path => !path.Contains($"{Path.DirectorySeparatorChar}obj{Path.DirectorySeparatorChar}") && !path.Contains($"{Path.DirectorySeparatorChar}bin{Path.DirectorySeparatorChar}"))
            .OrderBy(path => path, StringComparer.Ordinal)
            .Select(path => new XamlFile(Path.GetRelativePath(AppDirectory, path).Replace('\\', '/'), XDocument.Load(path, LoadOptions.SetLineInfo)))
            .ToArray());

    private static IReadOnlyList<XamlFile> Files => AllFiles.Value;

    private static XamlFile File(string name) => Files.Single(f => f.Name == name);

    private static string At(XamlFile file, XObject node) => $"{file.Name}({((IXmlLineInfo)node).LineNumber})";

    // ---- Markup extensions ----

    /// <summary>A markup extension such as <c>{Binding Title, Converter={StaticResource Lb.Show}}</c>, taken apart.</summary>
    private sealed record Markup(string Name, string? Positional, IReadOnlyDictionary<string, string> Named)
    {
        public static Markup? Parse(string text)
        {
            text = text.Trim();
            if (text.Length < 2 || text[0] != '{' || text[^1] != '}' || text.StartsWith("{}", StringComparison.Ordinal)) return null;
            var body = text[1..^1].Trim();
            var space = body.IndexOf(' ');
            var name = space < 0 ? body : body[..space];
            var rest = space < 0 ? "" : body[(space + 1)..];
            string? positional = null;
            var named = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (var part in SplitTopLevel(rest))
            {
                var equals = TopLevelEquals(part);
                if (equals < 0) positional = part.Trim();
                else named[part[..equals].Trim()] = part[(equals + 1)..].Trim();
            }
            return new Markup(name, positional, named);
        }

        private static IEnumerable<string> SplitTopLevel(string text)
        {
            var depth = 0;
            var quoted = false;
            var start = 0;
            for (var i = 0; i < text.Length; i++)
            {
                var c = text[i];
                if (c == '\'') quoted = !quoted;
                else if (quoted) continue;
                else if (c == '{') depth++;
                else if (c == '}') depth--;
                else if (c == ',' && depth == 0)
                {
                    if (i > start) yield return text[start..i];
                    start = i + 1;
                }
            }
            if (text[start..].Trim().Length > 0) yield return text[start..];
        }

        private static int TopLevelEquals(string text)
        {
            var depth = 0;
            for (var i = 0; i < text.Length; i++)
            {
                if (text[i] == '{') depth++;
                else if (text[i] == '}') depth--;
                else if (text[i] == '\'' ) return -1;
                else if (text[i] == '=' && depth == 0) return i;
            }
            return -1;
        }
    }

    /// <summary>Every markup extension in a file, including those nested in another, with the attribute it sits in.</summary>
    private static IEnumerable<(XAttribute Attribute, Markup Markup)> Markups(XamlFile file)
    {
        foreach (var attribute in file.Document.Descendants().Attributes())
        {
            var pending = new Stack<string>();
            pending.Push(attribute.Value);
            while (pending.Count > 0)
            {
                if (Markup.Parse(pending.Pop()) is not { } markup) continue;
                yield return (attribute, markup);
                foreach (var value in markup.Named.Values) pending.Push(value);
            }
        }
    }

    // ---- What a binding is bound to ----

    private static Type ResolveType(XElement context, string qualifiedName)
    {
        var parts = qualifiedName.Split(':');
        Assert.True(parts.Length == 2, $"“{qualifiedName}” has no namespace prefix.");
        var xmlns = context.GetNamespaceOfPrefix(parts[0])?.NamespaceName ?? throw new InvalidOperationException($"Prefix “{parts[0]}” is not declared.");
        var match = ClrNamespace().Match(xmlns);
        Assert.True(match.Success, $"“{xmlns}” is not a clr-namespace.");
        var assembly = Assembly.Load(match.Groups["assembly"].Value);
        return assembly.GetType(match.Groups["ns"].Value + "." + parts[1], throwOnError: false)
               ?? throw new InvalidOperationException($"Type {match.Groups["ns"].Value}.{parts[1]} does not exist in {assembly.GetName().Name}.");
    }

    [GeneratedRegex(@"^clr-namespace:(?<ns>[\w.]+);assembly=(?<assembly>[\w.]+)$")]
    private static partial Regex ClrNamespace();

    /// <summary>A data context: a known type, or "an item of some list of strings" where only <c>{Binding}</c> itself is allowed.</summary>
    private sealed record Scope(Type? Type, XElement Owner);

    /// <summary>The element that fixes the data context of everything inside it, or null.</summary>
    private static Scope? ScopeAt(XElement element)
    {
        if (element.Attribute(Design + "DataContext") is { } design)
        {
            var markup = Markup.Parse(design.Value) ?? throw new InvalidOperationException("d:DataContext must be a d:DesignInstance.");
            Assert.Equal("d:DesignInstance", markup.Name);
            return new Scope(ResolveType(element, markup.Named["Type"]), element);
        }
        if (element.Name == Presentation + "DataTemplate")
        {
            if (element.Attribute("DataType") is not { } dataType) return new Scope(null, element);
            var markup = Markup.Parse(dataType.Value) ?? throw new InvalidOperationException("DataType must be an x:Type.");
            return new Scope(ResolveType(element, markup.Positional!), element);
        }
        return null;
    }

    /// <summary>The data context an attribute's binding reads from.</summary>
    private static Scope? ScopeOf(XAttribute attribute)
    {
        var element = attribute.Parent!;
        // An element's own DataContext is bound against its parent's data context.
        var from = attribute.Name == "DataContext" ? element.Parent : element;
        return ScopeFrom(from);
    }

    private static Scope? ScopeFrom(XElement? from)
    {
        for (var at = from; at is not null; at = at.Parent)
            if (ScopeAt(at) is { } scope) return scope;
        return null;
    }

    /// <summary>
    /// The data context of the control a template is used by: what <c>DataContext.X</c> reaches through
    /// <c>RelativeSource AncestorType=ListBox</c>. Every list in these views has the data context of the
    /// place its template is written in.
    /// </summary>
    private static Scope? OuterScopeOf(XAttribute attribute)
    {
        for (var at = attribute.Parent; at is not null; at = at.Parent)
            if (at.Name == Presentation + "DataTemplate" || at.Name == Presentation + "Style") return ScopeFrom(at.Parent);
        return null;
    }

    private static PropertyInfo? FindProperty(Type type, string name) =>
        type.GetProperty(name, BindingFlags.Public | BindingFlags.Instance) ??
        type.GetInterfaces().Select(i => i.GetProperty(name)).FirstOrDefault(p => p is not null);

    private sealed record ResolvedBinding(XamlFile File, XAttribute Attribute, Markup Markup, string Path, Type Type, PropertyInfo? Last);

    /// <summary>Every binding to a view model property, resolved. A path that names nothing fails here.</summary>
    private static IReadOnlyList<ResolvedBinding> ResolveBindings()
    {
        var resolved = new List<ResolvedBinding>();
        var failures = new List<string>();
        foreach (var file in Files)
        {
            foreach (var (attribute, markup) in Markups(file))
            {
                if (markup.Name != "Binding") continue;
                // Bindings to another element or to a fixed object are not about the view model.
                if (markup.Named.ContainsKey("ElementName") || markup.Named.ContainsKey("Source")) continue;
                var path = markup.Positional ?? markup.Named.GetValueOrDefault("Path") ?? "";
                Scope? scope;
                if (markup.Named.ContainsKey("RelativeSource"))
                {
                    // IsMouseOver of the row, IsSelected of the item: properties of controls. Only DataContext.X reaches a view model.
                    if (!path.StartsWith("DataContext.", StringComparison.Ordinal)) continue;
                    path = path["DataContext.".Length..];
                    scope = OuterScopeOf(attribute);
                }
                else
                {
                    scope = ScopeOf(attribute);
                }

                var where = At(file, attribute);
                if (scope is null)
                {
                    failures.Add($"{where}: “{attribute.Value}” has no data context to bind to. Declare d:DataContext on the view.");
                    continue;
                }
                if (scope.Type is null)
                {
                    if (path.Length > 0) failures.Add($"{where}: “{path}” is bound inside a template that does not say what its items are. Give the DataTemplate a DataType.");
                    continue;
                }

                var type = scope.Type;
                PropertyInfo? last = null;
                var ok = true;
                foreach (var segment in path.Split('.', StringSplitOptions.RemoveEmptyEntries))
                {
                    last = FindProperty(type, segment);
                    if (last is null || last.GetMethod is not { IsPublic: true })
                    {
                        failures.Add($"{where}: {scope.Type.Name} has no readable property “{path}” (looking for “{segment}” on {type.Name}).");
                        ok = false;
                        break;
                    }
                    type = last.PropertyType;
                }
                if (ok) resolved.Add(new ResolvedBinding(file, attribute, markup, path, type, last));
            }
        }
        Assert.True(failures.Count == 0, string.Join(Environment.NewLine, failures));
        return resolved;
    }

    [Fact]
    public void Every_binding_names_a_property_of_the_view_model_it_is_bound_to()
    {
        var bindings = ResolveBindings();
        // Far more than a handful: if the reader ever stops finding bindings, this test must not pass in silence.
        Assert.True(bindings.Count > 300, $"Only {bindings.Count} bindings were found.");
        Assert.Contains(bindings, b => b.File.Name == "Views/SidebarView.xaml" && b.Path == "ReturnToPinnedCommand");
        Assert.Contains(bindings, b => b.File.Name == "Views/SettingsView.xaml" && b.Path == "MiniWindows.DefaultBrowserText");
        Assert.Contains(bindings, b => b.File.Name == "Shell/CommandBarWindow.xaml" && b.Path == "Query");
    }

    [Fact]
    public void Every_command_binding_is_a_command_and_every_converter_gets_the_type_it_converts()
    {
        var failures = new List<string>();
        foreach (var binding in ResolveBindings())
        {
            var where = At(binding.File, binding.Attribute);
            var type = Nullable.GetUnderlyingType(binding.Type) ?? binding.Type;
            if (binding.Attribute.Name.LocalName == "Command" && !typeof(ICommand).IsAssignableFrom(type))
                failures.Add($"{where}: Command is bound to “{binding.Path}”, which is a {type.Name}, not a command.");
            if (binding.Attribute.Name.LocalName == "ItemsSource" && (type == typeof(string) || !typeof(System.Collections.IEnumerable).IsAssignableFrom(type)))
                failures.Add($"{where}: ItemsSource is bound to “{binding.Path}”, which is a {type.Name}, not a list.");
            if (!binding.Markup.Named.TryGetValue("Converter", out var converter)) continue;
            var key = Markup.Parse(converter)?.Positional;
            var wanted = key switch
            {
                "Lb.Show" or "Lb.Hide" or "Lb.Dim" => typeof(bool),
                "Lb.HexBrush" or "Lb.OnColor" => typeof(string),
                "Lb.Indent" => typeof(double),
                _ => null,
            };
            if (wanted is null) failures.Add($"{where}: converter “{key}” is not one this test knows. Add it here with the type it converts.");
            else if (type != wanted) failures.Add($"{where}: “{binding.Path}” is a {type.Name} but converter {key} converts a {wanted.Name}.");
        }
        Assert.True(failures.Count == 0, string.Join(Environment.NewLine, failures));
    }

    /// <summary>
    /// WPF throws when a binding that writes back is put on a property without a setter. Text of a text
    /// box, the tick of a check box and the selection of a list all write back unless told otherwise.
    /// </summary>
    [Fact]
    public void Every_binding_that_writes_back_has_a_property_it_can_write_to()
    {
        var failures = new List<string>();
        var checkedAny = 0;
        foreach (var binding in ResolveBindings())
        {
            var element = binding.Attribute.Parent!.Name.LocalName;
            var property = binding.Attribute.Name.LocalName;
            var mode = binding.Markup.Named.GetValueOrDefault("Mode");
            var writesByDefault = (property == "Text" && element is "TextBox" or "Run") ||
                                  (property == "IsChecked" && element is "CheckBox" or "RadioButton" or "ToggleButton") ||
                                  property is "SelectedItem" or "SelectedIndex" or "SelectedValue";
            var writes = mode is "TwoWay" or "OneWayToSource" || (writesByDefault && mode is null);
            if (!writes) continue;
            checkedAny++;
            if (binding.Last?.SetMethod is not { IsPublic: true })
                failures.Add($"{At(binding.File, binding.Attribute)}: {element}.{property} writes back to “{binding.Path}”, which has no public setter. Give it one or bind with Mode=OneWay.");
        }
        Assert.True(failures.Count == 0, string.Join(Environment.NewLine, failures));
        Assert.True(checkedAny > 40, $"Only {checkedAny} writing bindings were found.");
    }

    [Fact]
    public void Every_element_a_binding_names_exists_in_the_same_file()
    {
        foreach (var file in Files)
        {
            var names = file.Document.Descendants().Attributes(Xaml + "Name").Select(a => a.Value).ToHashSet(StringComparer.Ordinal);
            foreach (var (attribute, markup) in Markups(file))
                if (markup.Name == "Binding" && markup.Named.TryGetValue("ElementName", out var name))
                    Assert.True(names.Contains(name), $"{At(file, attribute)}: there is no element named “{name}”.");
        }
    }

    // ---- Resources ----

    private static IEnumerable<XAttribute> Keys(XamlFile file) => file.Document.Descendants().Attributes(Xaml + "Key");

    [Fact]
    public void Every_resource_a_view_asks_for_is_defined_before_it_is_used()
    {
        var shared = Keys(File("Theming/Styles.xaml")).Select(k => k.Value).ToHashSet(StringComparer.Ordinal);
        Assert.Contains("Lb.Accent", shared);
        var failures = new List<string>();
        var used = 0;
        foreach (var file in Files)
        {
            var own = Keys(file).ToDictionary(k => k.Value, k => ((IXmlLineInfo)k).LineNumber, StringComparer.Ordinal);
            var isShared = file.Name == "Theming/Styles.xaml";
            foreach (var (attribute, markup) in Markups(file))
            {
                if (markup.Name is not ("StaticResource" or "DynamicResource") || markup.Positional is not { } key) continue;
                used++;
                var where = At(file, attribute);
                if (own.TryGetValue(key, out var definedAt))
                {
                    // A StaticResource is looked up as the file is read: what it names must already have been read.
                    if (markup.Name == "StaticResource" && definedAt >= ((IXmlLineInfo)attribute).LineNumber)
                        failures.Add($"{where}: StaticResource “{key}” is used before line {definedAt}, where it is defined.");
                }
                else if (isShared || !shared.Contains(key))
                {
                    failures.Add($"{where}: resource “{key}” is not defined in this file or in Theming/Styles.xaml.");
                }
            }
        }
        Assert.True(failures.Count == 0, string.Join(Environment.NewLine, failures));
        Assert.True(used > 300, $"Only {used} resource references were found.");
    }

    [Fact]
    public void No_resource_key_is_defined_twice_in_one_file_and_no_view_redefines_a_shared_one()
    {
        var shared = Keys(File("Theming/Styles.xaml")).Select(k => k.Value).ToHashSet(StringComparer.Ordinal);
        foreach (var file in Files)
        {
            var keys = Keys(file).Select(k => k.Value).ToList();
            Assert.True(keys.Count == keys.Distinct(StringComparer.Ordinal).Count(), $"{file.Name} defines a resource key twice.");
            if (file.Name != "Theming/Styles.xaml") Assert.DoesNotContain(keys, shared.Contains);
        }
    }

    [Fact]
    public void The_palette_brushes_in_the_style_sheet_are_exactly_the_ones_theming_replaces()
    {
        var brushes = File("Theming/Styles.xaml").Document.Descendants(Presentation + "SolidColorBrush")
            .Select(b => b.Attribute(Xaml + "Key")!.Value).Order(StringComparer.Ordinal).ToArray();
        var source = System.IO.File.ReadAllText(Path.Combine(AppDirectory, "Theming", "ThemeResources.cs"));
        var replaced = PaletteKey().Matches(source).Select(m => m.Groups[1].Value).Order(StringComparer.Ordinal).ToArray();
        Assert.Equal(replaced, brushes);
        Assert.Equal(11, brushes.Length);
        // Every colour of the palette the view models compute has a brush.
        foreach (var colour in typeof(ThemePalette).GetProperties().Where(p => p.PropertyType == typeof(string)))
            Assert.Contains("Lb." + colour.Name, brushes);
    }

    [GeneratedRegex("""public const string \w+ = "(Lb\.[\w.]+)";""")]
    private static partial Regex PaletteKey();

    [Fact]
    public void The_application_merges_the_style_sheet_and_every_file_it_names_exists()
    {
        var application = File("LifeboatApplication.xaml");
        var merged = application.Document.Descendants(Presentation + "ResourceDictionary").Attributes("Source").Select(a => a.Value).ToArray();
        Assert.Equal(["/Theming/Styles.xaml"], merged);
        foreach (var file in Files)
        foreach (var icon in file.Document.Descendants().Attributes("Icon"))
            Assert.True(System.IO.File.Exists(Path.Combine(AppDirectory, icon.Value.TrimStart('/').Replace('/', Path.DirectorySeparatorChar))), $"{At(file, icon)}: {icon.Value} does not exist.");
    }

    // ---- Screens ----

    [Fact]
    public void Every_screen_has_a_view()
    {
        var application = File("LifeboatApplication.xaml");
        var templated = application.Document.Root!.Descendants(Presentation + "DataTemplate")
            .Select(t => ResolveType(t, Markup.Parse(t.Attribute("DataType")!.Value)!.Positional!)).ToHashSet();
        var screens = typeof(SidebarViewModel).Assembly.GetTypes()
            .Where(t => t is { IsAbstract: false, IsPublic: true } && typeof(ScreenViewModel).IsAssignableFrom(t)).ToList();
        Assert.True(screens.Count >= 11);
        foreach (var screen in screens)
        {
            // The command bar has a window of its own.
            if (screen == typeof(CommandBarViewModel)) continue;
            Assert.True(templated.Contains(screen), $"{screen.Name} has no DataTemplate in LifeboatApplication.xaml, so its window would show nothing but its type name.");
        }
        // And each template shows a view whose own declared data context is that screen.
        foreach (var template in application.Document.Root!.Descendants(Presentation + "DataTemplate"))
        {
            var screen = ResolveType(template, Markup.Parse(template.Attribute("DataType")!.Value)!.Positional!);
            var view = template.Elements().Single().Name.LocalName;
            var root = File($"Views/{view}.xaml").Document.Root!;
            Assert.Equal(screen, ScopeAt(root)!.Type);
            Assert.Equal($"Lifeboat.App.Views.{view}", root.Attribute(Xaml + "Class")!.Value);
        }
        Assert.Equal(typeof(SidebarViewModel), ScopeAt(File("Views/SidebarView.xaml").Document.Root!)!.Type);
        Assert.Equal(typeof(CommandBarViewModel), ScopeAt(File("Shell/CommandBarWindow.xaml").Document.Root!)!.Type);
    }

    [Fact]
    public void The_settings_pages_are_in_the_order_commands_open_them_by()
    {
        var headers = File("Views/SettingsView.xaml").Document.Descendants(Presentation + "TabItem").Select(t => t.Attribute("Header")!.Value).ToArray();
        Assert.Equal(SettingsPages.Count, headers.Length);
        Assert.Equal("General", headers[SettingsPages.General]);
        Assert.Equal("Browsers", headers[SettingsPages.Browsers]);
        Assert.Equal("Features", headers[SettingsPages.Features]);
        Assert.Equal("Shortcuts", headers[SettingsPages.Shortcuts]);
        Assert.Equal("Link routing", headers[SettingsPages.Routing]);
        Assert.Equal("Mini window", headers[SettingsPages.MiniWindow]);
        Assert.Equal("Pairing", headers[SettingsPages.Pairing]);
        Assert.Equal("Data", headers[SettingsPages.Data]);
    }

    // ---- Accessibility (constitution principle 14) ----

    private static readonly HashSet<string> Interactive =
        ["Button", "ToggleButton", "RepeatButton", "CheckBox", "RadioButton", "ComboBox", "TextBox", "ListBox", "TabControl", "MenuItem", "Slider", "PasswordBox"];

    private static bool IsGlyph(string text) => text.Length > 0 && text.All(c => c is >= '' and <= '');

    [Fact]
    public void Every_control_has_a_name_for_screen_readers()
    {
        var failures = new List<string>();
        var controls = 0;
        foreach (var file in Files)
        {
            foreach (var element in file.Document.Descendants().Where(e => e.Name.Namespace == Presentation && Interactive.Contains(e.Name.LocalName)))
            {
                controls++;
                var name = element.Attribute("AutomationProperties.Name")?.Value;
                var labelled = element.Attribute("AutomationProperties.LabeledBy") is not null;
                var content = element.Attribute("Content")?.Value ?? element.Attribute("Header")?.Value;
                var where = At(file, element);
                if (!string.IsNullOrWhiteSpace(name) || labelled) continue;
                // Text a button shows is its name. A glyph of the icon font is not: it reads as nothing.
                if (!string.IsNullOrWhiteSpace(content) && !IsGlyph(content)) continue;
                failures.Add($"{where}: this {element.Name.LocalName} has no AutomationProperties.Name and shows no text of its own.");
            }
        }
        Assert.True(failures.Count == 0, string.Join(Environment.NewLine, failures));
        Assert.True(controls > 120, $"Only {controls} controls were found.");
    }

    [Fact]
    public void Every_row_of_every_list_has_a_name_for_screen_readers()
    {
        var lists = 0;
        foreach (var file in Files)
        {
            var styles = file.Document.Descendants(Presentation + "Style").Where(s => s.Attribute(Xaml + "Key") is not null)
                .ToDictionary(s => s.Attribute(Xaml + "Key")!.Value);
            foreach (var list in file.Document.Descendants(Presentation + "ListBox"))
            {
                lists++;
                var where = At(file, list);
                Assert.True(list.Attribute("ItemContainerStyle") is not null, $"{where}: this list has no ItemContainerStyle to name its rows.");
                var key = Markup.Parse(list.Attribute("ItemContainerStyle")!.Value)!.Positional!;
                Assert.True(styles.TryGetValue(key, out var style), $"{where}: row style “{key}” must be defined in the same file.");
                var setter = style!.Elements(Presentation + "Setter").FirstOrDefault(s => s.Attribute("Property")?.Value == "AutomationProperties.Name");
                Assert.True(setter is not null, $"{where}: row style “{key}” does not set AutomationProperties.Name.");
                Assert.Equal("{Binding AutomationName}", setter!.Attribute("Value")!.Value);
            }
        }
        Assert.True(lists >= 9, $"Only {lists} lists were found.");
    }

    [Fact]
    public void Every_window_and_view_states_its_title_or_heading()
    {
        foreach (var file in Files.Where(f => f.Document.Root!.Name == Presentation + "Window"))
        {
            Assert.Equal("{Binding Title}", file.Document.Root!.Attribute("Title")?.Value);
            Assert.Equal("{Binding Title}", file.Document.Root!.Attribute("AutomationProperties.Name")?.Value);
        }
    }

    /// <summary>Colours come from the palette, so that a Space's colour, dark mode and high contrast reach every view.</summary>
    [Fact]
    public void No_view_paints_with_a_fixed_colour()
    {
        string[] painted = ["Foreground", "Background", "BorderBrush", "Fill", "Stroke", "CaretBrush"];
        foreach (var file in Files.Where(f => f.Name != "Theming/Styles.xaml"))
        foreach (var attribute in file.Document.Descendants().Attributes().Where(a => painted.Contains(a.Name.LocalName)))
        {
            var value = attribute.Value;
            Assert.True(value == "Transparent" || value.StartsWith('{'), $"{At(file, attribute)}: {attribute.Name.LocalName}=\"{value}\" is a fixed colour. Use a Lb.* brush.");
        }
    }

    /// <summary>
    /// An ItemsControl that is not a ListBox (the guide, setup's browsers, the settings cards) gives each
    /// item a container that UI Automation names with the item's ToString. Found on the first run on
    /// Windows: Narrator read "Lifeboat.App.ViewModels.GuideLineViewModel" for every line of the guide.
    /// Every view model with a spoken name gives that name as its text too.
    /// </summary>
    [Fact]
    public void Every_view_model_with_a_spoken_name_answers_ToString_with_it()
    {
        var types = typeof(SidebarViewModel).Assembly.GetTypes()
            .Where(t => t.IsPublic && t.GetProperty("AutomationName", BindingFlags.Public | BindingFlags.Instance)?.PropertyType == typeof(string))
            .ToList();
        Assert.True(types.Count >= 15, $"Only {types.Count} view models with an AutomationName were found.");
        var missing = types.Where(t => t.GetMethod(nameof(ToString), BindingFlags.Public | BindingFlags.Instance, Type.EmptyTypes)?.DeclaringType != t).Select(t => t.Name).ToList();
        Assert.True(missing.Count == 0, "These view models leave ToString to the type name, which UI Automation reads out: " + string.Join(", ", missing));
    }
}

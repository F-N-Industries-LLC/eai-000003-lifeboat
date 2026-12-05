using System.Text.Json;
using System.Text.RegularExpressions;
using Lifeboat.Core.Model;

namespace Lifeboat.Core.Backup;

/// <summary>
/// Validates a JSON value against shared/schema/backup.schema.json, which is embedded in this
/// assembly unchanged. It understands the keywords that schema uses ($ref into $defs, type, const,
/// enum, required, properties, additionalProperties, items, oneOf, minimum, minLength, pattern and
/// the date-time format) and nothing more, and throws on a keyword it does not know, so a change to
/// the schema can never be half-applied without anyone noticing.
/// </summary>
public sealed class JsonSchemaLite
{
    private static readonly HashSet<string> Known =
    [
        "$schema", "$id", "$defs", "$ref", "title", "description", "type", "const", "enum", "required", "properties",
        "additionalProperties", "items", "oneOf", "minimum", "minLength", "pattern", "format",
    ];

    private readonly JsonElement _root;
    private readonly Dictionary<string, Regex> _patterns = [];

    public JsonSchemaLite(string schemaJson)
    {
        using var document = JsonDocument.Parse(schemaJson);
        _root = document.RootElement.Clone();
        CheckKeywords(_root);
    }

    /// <summary>The backup file schema, version 1.</summary>
    public static JsonSchemaLite Backup { get; } = LoadEmbedded();

    private static JsonSchemaLite LoadEmbedded()
    {
        using var stream = typeof(JsonSchemaLite).Assembly.GetManifestResourceStream("Lifeboat.Core.backup.schema.json")
                           ?? throw new InvalidOperationException("The backup schema is not embedded.");
        using var reader = new StreamReader(stream);
        return new JsonSchemaLite(reader.ReadToEnd());
    }

    /// <summary>Null when the value is valid, otherwise where and why it is not, for example "$.spaces[0].color: does not match the pattern".</summary>
    public string? Validate(JsonElement value) => Validate(value, _root, "$");

    private void CheckKeywords(JsonElement schema)
    {
        if (schema.ValueKind != JsonValueKind.Object) return;
        foreach (var property in schema.EnumerateObject())
        {
            if (!Known.Contains(property.Name))
                throw new NotSupportedException($"The schema uses the keyword '{property.Name}', which this validator does not know.");
            switch (property.Name)
            {
                case "$defs" or "properties":
                    foreach (var child in property.Value.EnumerateObject()) CheckKeywords(child.Value);
                    break;
                case "items" or "additionalProperties":
                    CheckKeywords(property.Value);
                    break;
                case "oneOf":
                    foreach (var child in property.Value.EnumerateArray()) CheckKeywords(child);
                    break;
            }
        }
    }

    private string? Validate(JsonElement value, JsonElement schema, string path)
    {
        if (schema.ValueKind == JsonValueKind.True) return null;
        if (schema.ValueKind == JsonValueKind.False) return $"{path}: is not allowed";

        if (schema.TryGetProperty("$ref", out var reference))
        {
            var error = Validate(value, Resolve(reference.GetString()!), path);
            if (error is not null) return error;
        }

        if (schema.TryGetProperty("type", out var type) && !MatchesType(value, type))
            return $"{path}: is not of type {type.GetRawText()}";

        if (schema.TryGetProperty("const", out var constant) && !JsonElement.DeepEquals(value, constant))
            return $"{path}: is not {constant.GetRawText()}";

        if (schema.TryGetProperty("enum", out var options) && !options.EnumerateArray().Any(o => JsonElement.DeepEquals(o, value)))
            return $"{path}: is not one of {options.GetRawText()}";

        if (schema.TryGetProperty("oneOf", out var alternatives) &&
            alternatives.EnumerateArray().Count(a => Validate(value, a, path) is null) != 1)
            return $"{path}: does not match exactly one of the allowed forms";

        switch (value.ValueKind)
        {
            case JsonValueKind.String:
                var text = value.GetString()!;
                if (schema.TryGetProperty("minLength", out var minLength) &&
                    new System.Globalization.StringInfo(text).LengthInTextElements < minLength.GetInt32())
                    return $"{path}: is shorter than {minLength.GetInt32()}";
                // .NET lets "$" match before a final line feed; JSON Schema does not.
                if (schema.TryGetProperty("pattern", out var pattern) &&
                    (!PatternFor(pattern.GetString()!).IsMatch(text) || (pattern.GetString()!.EndsWith('$') && text.EndsWith('\n'))))
                    return $"{path}: does not match the pattern {pattern.GetString()}";
                if (schema.TryGetProperty("format", out var format) && format.GetString() == "date-time" &&
                    !LifeboatJson.TryParseTime(text, out _))
                    return $"{path}: is not a date-time";
                break;

            case JsonValueKind.Number:
                if (schema.TryGetProperty("minimum", out var minimum) && value.GetDouble() < minimum.GetDouble())
                    return $"{path}: is less than {minimum.GetRawText()}";
                break;

            case JsonValueKind.Object:
                if (schema.TryGetProperty("required", out var required))
                    foreach (var name in required.EnumerateArray())
                        if (!value.TryGetProperty(name.GetString()!, out _))
                            return $"{path}: has no '{name.GetString()}'";
                var hasProperties = schema.TryGetProperty("properties", out var properties);
                var hasAdditional = schema.TryGetProperty("additionalProperties", out var additional);
                foreach (var member in value.EnumerateObject())
                {
                    string? error = null;
                    if (hasProperties && properties.TryGetProperty(member.Name, out var memberSchema))
                        error = Validate(member.Value, memberSchema, $"{path}.{member.Name}");
                    else if (hasAdditional)
                        error = Validate(member.Value, additional, $"{path}.{member.Name}");
                    if (error is not null) return error;
                }
                break;

            case JsonValueKind.Array:
                if (schema.TryGetProperty("items", out var items))
                {
                    var index = 0;
                    foreach (var element in value.EnumerateArray())
                    {
                        var error = Validate(element, items, $"{path}[{index++}]");
                        if (error is not null) return error;
                    }
                }
                break;
        }
        return null;
    }

    private JsonElement Resolve(string reference)
    {
        const string prefix = "#/$defs/";
        if (!reference.StartsWith(prefix, StringComparison.Ordinal))
            throw new NotSupportedException($"Unsupported $ref '{reference}'.");
        return _root.GetProperty("$defs").GetProperty(reference[prefix.Length..]);
    }

    private Regex PatternFor(string pattern)
    {
        lock (_patterns)
        {
            if (!_patterns.TryGetValue(pattern, out var regex))
                _patterns[pattern] = regex = new Regex(pattern, RegexOptions.CultureInvariant | RegexOptions.ECMAScript, TimeSpan.FromSeconds(1));
            return regex;
        }
    }

    private static bool MatchesType(JsonElement value, JsonElement type)
    {
        if (type.ValueKind == JsonValueKind.Array) return type.EnumerateArray().Any(t => MatchesType(value, t));
        return type.GetString() switch
        {
            "object" => value.ValueKind == JsonValueKind.Object,
            "array" => value.ValueKind == JsonValueKind.Array,
            "string" => value.ValueKind == JsonValueKind.String,
            "number" => value.ValueKind == JsonValueKind.Number,
            "integer" => IsInteger(value),
            "boolean" => value.ValueKind is JsonValueKind.True or JsonValueKind.False,
            "null" => value.ValueKind == JsonValueKind.Null,
            var other => throw new NotSupportedException($"Unsupported type '{other}'."),
        };
    }

    internal static bool IsInteger(JsonElement value) =>
        value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out var number) && Math.Floor(number) == number &&
        !double.IsInfinity(number);
}

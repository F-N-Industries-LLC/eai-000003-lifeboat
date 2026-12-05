import Foundation

/// Any JSON value. The model keeps properties it does not know in this form, so a file written by a
/// newer product (or another product) survives a round trip unchanged.
public enum JSONValue: Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

public typealias JSONObject = [String: JSONValue]

// MARK: - Accessors

public extension JSONValue {
    var isNull: Bool { if case .null = self { return true } else { return false } }
    var boolValue: Bool? { if case .bool(let v) = self { return v } else { return nil } }
    var stringValue: String? { if case .string(let v) = self { return v } else { return nil } }
    var arrayValue: [JSONValue]? { if case .array(let v) = self { return v } else { return nil } }
    var objectValue: JSONObject? { if case .object(let v) = self { return v } else { return nil } }

    /// Any JSON number, whole or not.
    var numberValue: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        default: return nil
        }
    }

    /// A JSON number with no fractional part.
    var integerValue: Int64? {
        switch self {
        case .int(let v): return v
        case .double(let v):
            guard v.isFinite, v == v.rounded(), abs(v) < 9_007_199_254_740_992 else { return nil }
            return Int64(v)
        default: return nil
        }
    }

    subscript(key: String) -> JSONValue? { objectValue?[key] }

    /// Follows object keys. Nil as soon as a step is missing or is not an object.
    func path(_ keys: String...) -> JSONValue? {
        var current = self
        for key in keys {
            guard let next = current[key] else { return nil }
            current = next
        }
        return current
    }

    /// The same value with every object key that holds null removed. Used to compare documents
    /// where "absent" and "null" mean the same thing.
    var removingNulls: JSONValue {
        switch self {
        case .array(let values): return .array(values.map(\.removingNulls))
        case .object(let object):
            var result: JSONObject = [:]
            for (key, value) in object where !value.isNull { result[key] = value.removingNulls }
            return .object(result)
        default: return self
        }
    }
}

// MARK: - Equality

extension JSONValue: Hashable {
    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case (.bool(let a), .bool(let b)): return a == b
        case (.string(let a), .string(let b)): return a == b
        case (.array(let a), .array(let b)): return a == b
        case (.object(let a), .object(let b)): return a == b
        case (.int(let a), .int(let b)): return a == b
        case (.int, .double), (.double, .int), (.double, .double):
            // 1 and 1.0 are the same JSON number.
            return lhs.numberValue == rhs.numberValue
        default: return false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .null: hasher.combine(0)
        case .bool(let v): hasher.combine(1); hasher.combine(v)
        case .int(let v): hasher.combine(2); hasher.combine(Double(v))
        case .double(let v): hasher.combine(2); hasher.combine(v)
        case .string(let v): hasher.combine(3); hasher.combine(v)
        case .array(let v): hasher.combine(4); hasher.combine(v)
        case .object(let v): hasher.combine(5); hasher.combine(v)
        }
    }
}

// MARK: - Literals

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByNilLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(nilLiteral: ()) { self = .null }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

// MARK: - Codable

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        }
    }
}

// MARK: - Reading and writing text

public struct JSONParseError: Error, Equatable, Sendable {
    public var message: String
}

public extension JSONValue {
    /// Parses JSON bytes. A leading UTF-8 byte-order mark is passed over. The bytes must be UTF-8.
    static func parse(_ data: Data) throws(JSONParseError) -> JSONValue {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard String(data: bytes, encoding: .utf8) != nil else {
            throw JSONParseError(message: "The file is not UTF-8 text.")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed])
        } catch {
            throw JSONParseError(message: error.localizedDescription)
        }
        return JSONValue(foundationObject: object)
    }

    private init(foundationObject object: Any) {
        switch object {
        case let string as String:
            self = .string(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else if let exact = Int64(exactly: number) {
                self = .int(exact)
            } else {
                self = .double(number.doubleValue)
            }
        case let array as [Any]:
            self = .array(array.map { JSONValue(foundationObject: $0) })
        case let dictionary as [String: Any]:
            self = .object(dictionary.mapValues { JSONValue(foundationObject: $0) })
        default:
            self = .null
        }
    }

    /// Serialises to UTF-8 JSON with sorted keys, so the same value always gives the same bytes.
    func serialized(pretty: Bool = true) -> Data {
        var out = String()
        out.reserveCapacity(4096)
        write(to: &out, pretty: pretty, depth: 0)
        if pretty { out.append("\n") }
        return Data(out.utf8)
    }

    private func write(to out: inout String, pretty: Bool, depth: Int) {
        switch self {
        case .null: out.append("null")
        case .bool(let v): out.append(v ? "true" : "false")
        case .int(let v): out.append(String(v))
        case .double(let v):
            if !v.isFinite {
                out.append("null")
            } else if v == v.rounded(), abs(v) < 9_007_199_254_740_992 {
                out.append(String(Int64(v)))
            } else {
                out.append(String(v))
            }
        case .string(let v): JSONValue.writeString(v, to: &out)
        case .array(let values):
            if values.isEmpty { out.append("[]"); return }
            out.append("[")
            for (index, value) in values.enumerated() {
                if index > 0 { out.append(",") }
                if pretty { JSONValue.newline(&out, depth + 1) }
                value.write(to: &out, pretty: pretty, depth: depth + 1)
            }
            if pretty { JSONValue.newline(&out, depth) }
            out.append("]")
        case .object(let object):
            if object.isEmpty { out.append("{}"); return }
            out.append("{")
            for (index, key) in object.keys.sorted().enumerated() {
                if index > 0 { out.append(",") }
                if pretty { JSONValue.newline(&out, depth + 1) }
                JSONValue.writeString(key, to: &out)
                out.append(pretty ? ": " : ":")
                object[key]!.write(to: &out, pretty: pretty, depth: depth + 1)
            }
            if pretty { JSONValue.newline(&out, depth) }
            out.append("}")
        }
    }

    private static func newline(_ out: inout String, _ depth: Int) {
        out.append("\n")
        for _ in 0..<depth { out.append("  ") }
    }

    private static func writeString(_ string: String, to out: inout String) {
        out.append("\"")
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out.append("\\\"")
            case "\\": out.append("\\\\")
            case "\n": out.append("\\n")
            case "\r": out.append("\\r")
            case "\t": out.append("\\t")
            default:
                if scalar.value < 0x20 {
                    out.append(String(format: "\\u%04x", scalar.value))
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out.append("\"")
    }
}

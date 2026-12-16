import Foundation

/// A JSON value: what a pane tree, a command table and a state are made of. The
/// core speaks JSON (as text across JavaScriptCore's bridge, and over HTTP), and a
/// pane carries what its component says it carries, so the model is the data itself
/// rather than a type per pane.
public enum JSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    public subscript(key: String) -> JSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public subscript(index: Int) -> JSON? {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return nil
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var number: Double? { if case .number(let n) = self { return n }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var array: [JSON]? { if case .array(let a) = self { return a }; return nil }
    public var object: [String: JSON]? { if case .object(let o) = self { return o }; return nil }
    public var isNull: Bool { self == .null }

    /// How a value reads as text, where a pane shows a plain value: a whole number
    /// without a decimal point, as the web draws it.
    public var text: String {
        switch self {
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .number(let n):
            if n.rounded() == n, abs(n) < 1e15 { return String(Int64(n)) }
            return String(n)
        case .string(let s): return s
        case .array, .object: return serialized
        }
    }

    /// The value as JSON text, its keys sorted (so equal values serialize alike).
    public var serialized: String {
        MainThreadWatch.encoding {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(self), let s = String(data: data, encoding: .utf8) else { return "null" }
            return s
        }
    }

    public static func parse(_ text: String) throws -> JSON { try parse(Data(text.utf8)) }

    public static func parse(_ data: Data) throws -> JSON {
        try MainThreadWatch.decoding(data.count) { try JSONDecoder().decode(JSON.self, from: data) }
    }
}

extension JSON: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSON].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: JSON].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral,
    ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

public extension JSON {
    /// A tagged plain-value command argument (`{"value": text}`) for `Session.run`.
    static func value(_ text: String) -> JSON { ["value": .string(text)] }

    /// A plain value encoded for a UI state slot (`"=" + text`, matching `co.fwoar.moldable.ui/value-mark`).
    static func slotValue(_ text: String) -> JSON { .string("=" + text) }
}

/// A bound argument crossing the command-loop boundary: either a plain value
/// (`{"value": "…"}`) or an object presentation (`{"object": "…", "type": "…", …}`).
public enum BoundArg: Hashable, Sendable {
    case value(String)
    case object(ref: String, type: String, presentation: JSON)

    public init?(json: JSON?) {
        guard let json, !json.isNull else { return nil }
        if let v = json["value"]?.string {
            self = .value(v)
        } else if json["value"]?.bool == true, let v = json["object"]?.string {
            self = .value(v)
        } else if let ref = json["object"]?.string {
            self = .object(ref: ref, type: json["type"]?.string ?? "entity", presentation: json)
        } else {
            self = .value(json.text)
        }
    }

    public var json: JSON {
        switch self {
        case .value(let text):
            return .value(text)
        case .object(let ref, let type, let presentation):
            return presentation.isPresentation ? presentation : ["object": .string(ref), "type": .string(type)]
        }
    }

    /// Plain value text (for `.value`) or the object's ref (for `.object`), with no `'='` mark.
    public var text: String {
        switch self {
        case .value(let s): return s
        case .object(let ref, _, _): return ref
        }
    }

    /// The object's ref when this is an `.object` presentation, else nil.
    public var objectRef: String? {
        if case .object(let ref, _, _) = self { return ref }
        return nil
    }

    /// The full presentation JSON when this is an `.object`, else nil.
    public var presentation: JSON? {
        if case .object(_, _, let p) = self { return p }
        return nil
    }

    public var title: String? { presentation?["title"]?.string }
    public var href: String? { presentation?["href"]?.string }
}

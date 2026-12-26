import Foundation
import Shared

/// One thing an AI client can do. `tools/list` is made from these.
struct MCPTool: Sendable {
    var name, title, group, description: String
    /// In the order a person reads them; anything else in a call is refused.
    var input: [MCPField]
    var readOnly = false, asksFirst = false
    var run: @Sendable (MCPArguments, MCPCall) async throws -> MCPResult

    /// The tool as `tools/list` shows it.
    var listed: [String: Any] {
        ["name": name, "title": title, "description": description, "inputSchema": MCPField.schema(of: input),
         "annotations": ["readOnlyHint": readOnly, "destructiveHint": asksFirst, "openWorldHint": false]]
    }
}

struct MCPField: Sendable {
    /// `strings` is a list of texts, `map` an object whose values are texts, `list` a list of objects with these fields.
    enum Kind: Sendable { case string, integer, number, bool, oneOf([String]), list(of: [MCPField]), strings, map, any }

    var name: String
    var type: Kind
    var description: String
    var required = false

    static func schema(of fields: [MCPField]) -> [String: Any] {
        ["type": "object", "properties": Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.schema) }),
         "required": fields.filter(\.required).map(\.name), "additionalProperties": false]
    }

    private var schema: [String: Any] {
        var s: [String: Any] = switch type {
        case .string: ["type": "string"]
        case .integer: ["type": "integer"]
        case .number: ["type": "number"]
        case .bool: ["type": "boolean"]
        case .oneOf(let choices): ["type": "string", "enum": choices]
        case .list(let fields): ["type": "array", "items": MCPField.schema(of: fields)]
        case .strings: ["type": "array", "items": ["type": "string"]]
        case .map: ["type": "object", "additionalProperties": ["type": "string"]]
        case .any: [:]
        }
        s["description"] = description
        return s
    }

    fileprivate func check(_ value: JSONValue, at path: String) throws {
        let expected: String
        switch type {
        case .string: if value.text != nil { return }; expected = "a string"
        case .integer: if value.integer != nil { return }; expected = "a whole number"
        case .number: if case .number = value { return }; expected = "a number"
        case .bool: if case .bool = value { return }; expected = "true or false"
        case .oneOf(let choices):
            if let s = value.text, choices.contains(s) { return }
            expected = "one of: " + choices.joined(separator: ", ")
        case .strings: if value.texts != nil { return }; expected = "a list of strings"
        case .map: if value.textByKey != nil { return }; expected = "an object with string values"
        case .any: return
        case .list(let fields):
            guard case .array(let items) = value else { expected = "a list of objects"; break }
            for (i, item) in items.enumerated() {
                guard case .object(let o) = item else { throw MCPToolError(message: "`\(path)[\(i)]` must be an object") }
                _ = try MCPArguments(o, for: fields, at: "\(path)[\(i)].")
            }
            return
        }
        throw MCPToolError(message: "`\(path)` must be \(expected)")
    }
}

/// A call's inputs, already checked against the tool's fields, so for an optional one `try?` only means "not given".
/// Null counts as not given, except where any value is allowed.
struct MCPArguments: Sendable {
    private let values: [String: JSONValue]

    init(_ values: [String: JSONValue], for fields: [MCPField], at path: String = "") throws {
        self.values = values
        if let unknown = values.keys.sorted().first(where: { name in !fields.contains { $0.name == name } }) {
            let known = fields.isEmpty ? "nothing" : fields.map(\.name).joined(separator: ", ")
            throw MCPToolError(message: "`\(path)\(unknown)` is not an input here; known: \(known)")
        }
        for field in fields {
            if case .any = field.type, values[field.name] != nil { continue }
            guard let value = values[field.name], !value.isNull else {
                if field.required { throw MCPToolError(message: "`\(path)\(field.name)` is missing") }
                continue
            }
            try field.check(value, at: path + field.name)
        }
    }

    /// Items of a list, which were checked with it.
    private init(checked values: [String: JSONValue]) { self.values = values }

    func string(_ name: String) throws -> String { try read(name, "a string", \.text) }
    func int(_ name: String) throws -> Int { try read(name, "a whole number", \.integer) }
    func number(_ name: String) throws -> Double { try read(name, "a number") { if case .number(let n) = $0 { n } else { nil } } }
    func bool(_ name: String) throws -> Bool { try read(name, "true or false") { if case .bool(let b) = $0 { b } else { nil } } }
    func strings(_ name: String) throws -> [String] { try read(name, "a list of strings", \.texts) }
    func map(_ name: String) throws -> [String: String] { try read(name, "an object with string values", \.textByKey) }

    func any(_ name: String) throws -> JSONValue {
        guard let value = values[name] else { throw MCPToolError(message: "`\(name)` is missing") }
        return value
    }

    func list(_ name: String) throws -> [MCPArguments] {
        try read(name, "a list of objects") {
            guard case .array(let items) = $0 else { return nil }
            let objects = items.compactMap { if case .object(let o) = $0 { MCPArguments(checked: o) } else { nil } }
            return objects.count == items.count ? objects : nil
        }
    }

    private func read<T>(_ name: String, _ expected: String, _ pick: (JSONValue) -> T?) throws -> T {
        guard let value = values[name], !value.isNull else { throw MCPToolError(message: "`\(name)` is missing") }
        guard let picked = pick(value) else { throw MCPToolError(message: "`\(name)` must be \(expected)") }
        return picked
    }
}

private extension JSONValue {
    var isNull: Bool { if case .null = self { true } else { false } }
    var text: String? { if case .string(let s) = self { s } else { nil } }
    var integer: Int? { if case .number(let n) = self { Int(exactly: n) } else { nil } }
    var texts: [String]? {
        guard case .array(let items) = self else { return nil }
        let texts = items.compactMap(\.text)
        return texts.count == items.count ? texts : nil
    }
    var textByKey: [String: String]? {
        guard case .object(let o) = self else { return nil }
        let texts = o.compactMapValues(\.text)
        return texts.count == o.count ? texts : nil
    }
}

struct MCPResult: Sendable {
    var text: String
    var image: (data: Data, mime: String)?
}

/// A failure the AI can act on: the call's result, marked `isError`.
struct MCPToolError: Error { var message: String }

/// The call a tool is working on.
struct MCPCall: Sendable {
    var report: @Sendable (String) async -> Void = { _ in }

    /// Tells the client how far the call is, if it asked to know.
    func progress(_ message: String) async { await report(message) }
}

import Foundation
import Shared

/// Reads or changes one part of a JSON body, named by a path such as `data.items[0].title`. Works on the text itself, so
/// everything outside that part keeps its bytes: large integers, the order of fields, spaces.
enum JSONPath {
    /// The part as it is written in the body, so a string keeps its quotes. Give it a masked body: what is under a masked
    /// name can't be told from the answer.
    static func get(_ json: String, _ path: String) throws -> String {
        let t = [UInt8](json.utf8)
        guard case .value(let range) = try find(t, path) else { throw MCPToolError(message: "`\(path)` isn't there") }
        return String(decoding: t[range], as: UTF8.self)
    }

    /// Creates the last key when it is missing, nothing else.
    static func set(_ json: String, _ path: String, to value: JSONValue) throws -> String {
        guard !value.isTooLarge else {
            throw MCPToolError(message: "a whole number beyond 9007199254740991 is too large to be written exactly")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let new = String(decoding: try encoder.encode(value), as: UTF8.self)
        guard !new.contains(Masking.mark) else {
            throw MCPToolError(message: "`\(Masking.mark)` stands for a hidden value and can't be written back")
        }
        var t = [UInt8](json.utf8)
        switch try find(t, path, creating: true) {
        case .value(let range): t.replaceSubrange(range, with: new.utf8)
        case .missing(let key, let end, let needsComma):
            let name = String(decoding: try encoder.encode(key), as: UTF8.self)
            t.insert(contentsOf: ((needsComma ? "," : "") + name + ":" + new).utf8, at: end)
        }
        return String(decoding: t, as: UTF8.self)
    }

    private enum Step { case key(String), index(Int) }
    /// `missing`: the last key isn't there; `end` is where its object closes.
    private enum Place { case value(Range<Int>), missing(key: String, end: Int, needsComma: Bool) }

    private static func steps(_ path: String) throws -> [Step] {
        let wrong = MCPToolError(message: "`\(path)` isn't a path; write it like `data.items[0].title`")
        var steps: [Step] = []
        for (n, part) in path.split(separator: ".", omittingEmptySubsequences: false).enumerated() {
            guard let match = part.wholeMatch(of: #/([^\[\]]*)((?:\[[0-9]+\])*)/#), !match.1.isEmpty || (n == 0 && !match.2.isEmpty)
            else { throw wrong }
            if !match.1.isEmpty { steps.append(.key(String(match.1))) }
            for digits in match.2.split(whereSeparator: { "[]".contains($0) }) {
                guard let index = Int(digits) else { throw wrong }
                steps.append(.index(index))
            }
        }
        return steps
    }

    private static func find(_ t: [UInt8], _ path: String, creating: Bool = false) throws -> Place {
        let steps = try steps(path)
        guard (try? JSONSerialization.jsonObject(with: Data(t), options: .fragmentsAllowed)) != nil else {
            throw MCPToolError(message: "the body isn't valid JSON, so a path can't be used")
        }
        var at = t.skipSpace(t.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0), here = "", hidden = false
        for (n, step) in steps.enumerated() {
            let place = here.isEmpty ? "the body" : "`\(here)`"
            let parts = parts(t, at)
            // The names under a masked one, or with a secret in them, stay hidden here too.
            var has: String {
                if hidden { return "its fields are masked" }
                return parts.isEmpty ? "it is empty" : "it has: " + parts.map { oneLine(Masking.body($0.key)) }.joined(separator: ", ")
            }
            switch step {
            case .key(let key):
                switch t[at] {
                case UInt8(ascii: "{"):
                    // Foundation reads the first of two fields with one name.
                    if let part = parts.first(where: { $0.key == key }) { at = part.at; break }
                    guard creating, n == steps.count - 1 else { throw MCPToolError(message: "\(place) has no `\(key)`; \(has)") }
                    let end = t.valueEnd(at) - 1
                    // Foundation also reads {"a":1,}.
                    let endsInComma = t[..<end].last { !$0.isSpace } == UInt8(ascii: ",")
                    return .missing(key: key, end: end, needsComma: !parts.isEmpty && !endsInComma)
                case UInt8(ascii: "["):
                    let use = parts.isEmpty ? "it is empty" : "use [0] to [\(parts.count - 1)]"
                    throw MCPToolError(message: "\(place) is a list, so it has no `\(key)`; \(use)")
                default: throw MCPToolError(message: "\(place) is a single value, so it has no `\(key)`")
                }
                here += (here.isEmpty ? "" : ".") + key
                hidden = hidden || Masking.hides(key)
            case .index(let index):
                guard t[at] == UInt8(ascii: "[") else {
                    throw MCPToolError(message: "\(place) isn't a list" + (t[at] == UInt8(ascii: "{") ? "; \(has)" : ""))
                }
                guard index < parts.count else {
                    throw MCPToolError(message: "\(place) has \(parts.count) item\(parts.count == 1 ? "" : "s"), so there is no [\(index)]")
                }
                at = parts[index].at
                here += "[\(index)]"
            }
        }
        return .value(at..<t.valueEnd(at))
    }

    /// The fields or items of the value at `start`, with where each value starts. An item has no key.
    private static func parts(_ t: [UInt8], _ start: Int) -> [(key: String, at: Int)] {
        let isObject = t[start] == UInt8(ascii: "{")
        guard isObject || t[start] == UInt8(ascii: "[") else { return [] }
        var parts: [(key: String, at: Int)] = []
        var i = t.skipSpace(start + 1)
        while t[i] != UInt8(ascii: "}"), t[i] != UInt8(ascii: "]") {
            var key = ""
            if isObject {
                let end = t.valueEnd(i)
                key = t[(i + 1)..<(end - 1)].unescaped
                i = t.skipSpace(t.skipSpace(end) + 1)
            }
            parts.append((key, i))
            i = t.skipSpace(t.valueEnd(i))
            if t[i] == UInt8(ascii: ",") { i = t.skipSpace(i + 1) }
        }
        return parts
    }
}

private extension JSONValue {
    /// Holds a whole number that a Double can't tell from its neighbours.
    var isTooLarge: Bool {
        switch self {
        case .number(let n): n.magnitude >= 9_007_199_254_740_992 && n.rounded() == n
        case .array(let items): items.contains(where: \.isTooLarge)
        case .object(let fields): fields.values.contains(where: \.isTooLarge)
        default: false
        }
    }
}

/// JSON as bytes. Nothing here needs the text to be whole or valid.
extension [UInt8] {
    func skipSpace(_ start: Int) -> Int {
        var i = start
        while i < count, self[i].isSpace { i += 1 }
        return i
    }

    func find(_ s: [UInt8], from start: Int) -> Int? {
        self[start...].indices.first { self[$0] == s[0] && self[$0...].starts(with: s) }
    }

    /// After the closing quote of the string that opens at `start`, with either kind of quote; nil when it was cut.
    func stringEnd(_ start: Int) -> Int? {
        var i = start + 1
        while i < count {
            if self[i] == self[start] { return i + 1 }
            i += self[i] == UInt8(ascii: "\\") ? 2 : 1
        }
        return nil
    }

    /// After the value that starts at `start`, whatever is in it; the end of the text when it was cut.
    func valueEnd(_ start: Int) -> Int {
        var i = start, depth = 0
        while i < count {
            switch self[i] {
            case UInt8(ascii: "\""):
                i = stringEnd(i) ?? count
                if depth == 0 { return i }
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return i }
                depth -= 1
                if depth == 0 { return i + 1 }
            case UInt8(ascii: ","), 9, 10, 13, 32: if depth == 0 { return i }
            default: break
            }
            i += 1
        }
        return count
    }
}

extension UInt8 {
    var isSpace: Bool { self == 32 || self == 9 || self == 10 || self == 13 }
}

extension ArraySlice<UInt8> {
    /// The text inside a JSON string. An escape that was cut or isn't one stays as it is.
    var unescaped: String {
        guard contains(UInt8(ascii: "\\")) else { return String(decoding: self, as: UTF8.self) }
        let units = Array(String(decoding: self, as: UTF8.self).utf16)
        let short: [Character: Character] = ["n": "\n", "t": "\t", "r": "\r", "b": "\u{8}", "f": "\u{c}", "\"": "\"", "\\": "\\", "/": "/"]
        var out: [UInt16] = []
        var i = 0
        while i < units.count {
            if units[i] == 0x5C, i + 1 < units.count, let next = Unicode.Scalar(units[i + 1]) {
                if let c = short[Character(next)] { out += Array(String(c).utf16); i += 2; continue }
                if next == "u", i + 6 <= units.count,
                   let unit = UInt16(String(decoding: units[(i + 2)..<(i + 6)], as: UTF16.self), radix: 16) {
                    out.append(unit); i += 6; continue
                }
            }
            out.append(units[i])
            i += 1
        }
        return String(decoding: out, as: UTF16.self)
    }
}

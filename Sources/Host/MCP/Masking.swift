import Foundation

/// The rule every MCP answer passes: a value whose name sounds like a secret is shown as `[masked]`. There is no option
/// to turn it off. Text that isn't masked keeps its bytes. In doubt it masks more.
extension Masking {
    static let mark = "[masked]"
    private static let words = ["token", "password", "secret", "session", "auth", "cookie", "otp", "apikey"]

    static func hides(_ name: String) -> Bool {
        var plain = String.UnicodeScalarView()
        plain.append(contentsOf: name.lowercased().unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil })
        let text = String(plain)
        return words.contains { text.contains($0) }
    }

    static func url(_ s: String) -> String { url(s, 0) }

    static func headers(_ h: [String: String]) -> [String: String] {
        h.reduce(into: [:]) { $0[$1.key] = hides($1.key) ? mark : body($1.value) }
    }

    /// JSON, form fields, a URL, or any text with `name: value`, `name=value` or `<name>value</name>` in it.
    static func body(_ s: String) -> String { body(s, 0) }

    static func har(_ d: Data) throws -> Data {
        guard let har = try? JSONSerialization.jsonObject(with: d) as? [String: Any], har["log"] is [String: Any] else {
            throw MCPToolError(message: "SCOUT's answer isn't a HAR file")
        }
        return try JSONSerialization.data(withJSONObject: harPart(har), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func harPart(_ value: Any) -> Any {
        if let text = value as? String { return body(text) }
        if let list = value as? [Any] { return list.map(harPart) }
        guard var part = value as? [String: Any] else { return value }
        if part["encoding"] as? String == "base64", let text = part["text"] as? String,
           let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters), let decoded = String(data: data, encoding: .utf8) {
            part["text"] = Data(body(decoded).utf8).base64EncodedString()
        }
        let hasSecretName = (part["name"] as? String).map(hides) ?? false
        for (key, value) in part {
            switch (key, value) {
            case ("url", let url as String), ("redirectURL", let url as String): part[key] = self.url(url)
            // The list stays, as the format wants one; every value in it goes.
            case ("cookies", let cookies as [[String: Any]]):
                part[key] = cookies.map { $0.merging(["value": mark]) { $1 } }
            case ("value", _) where hasSecretName: part[key] = mark
            default: part[key] = hides(key) ? mark : harPart(value)
            }
        }
        return part
    }

    // MARK: Text inside text

    /// `depth` counts texts inside texts; past any real one, everything is masked.
    fileprivate static func body(_ s: String, _ depth: Int) -> String {
        let t = [UInt8](s.utf8)
        guard t.contains(where: { ":=%{[<".utf8.contains($0) }) else { return s }
        guard depth < 8 else { return mark }
        let first = t[min(t.skipSpace(0), t.count - 1)]
        if !"{[<\"".utf8.contains(first) {
            let isOneWord = !t.contains(where: \.isSpace)
            if isOneWord, isURL(s) { return url(s, depth) }
            if isForm(t) { return fields(s[...], depth) }
            if isOneWord, let decoded = s.unpercented {
                let masked = body(decoded, depth + 1)
                return masked == decoded ? s : masked
            }
        }
        var scan = MaskScan(t, depth: depth)
        return scan.run()
    }

    /// `scheme://…`, or a path with a query.
    private static func isURL(_ s: String) -> Bool {
        if s.prefixMatch(of: #/[A-Za-z][A-Za-z0-9+.\-]*:///#) != nil { return true }
        guard let query = s.firstIndex(of: "?") else { return false }
        return !s[..<query].contains { ":=\"'".contains($0) }
    }

    /// Starts with `name=`.
    private static func isForm(_ t: [UInt8]) -> Bool {
        guard let equals = t.firstIndex(of: UInt8(ascii: "=")), equals > 0 else { return false }
        return t[..<equals].allSatisfy { !$0.isSpace && $0.isInName }
    }

    fileprivate static func url(_ s: String, _ depth: Int) -> String {
        guard depth < 8 else { return mark }
        let parts = s.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let main = parts[0].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var out = path(main[0], depth)
        if main.count > 1 { out += "?" + fields(main[1], depth) }
        // A sign-in can come back with its token after the #, on its own or in a route.
        if parts.count > 1 { out += "#" + (parts[1].contains("?") ? url(String(parts[1]), depth + 1) : fields(parts[1], depth)) }
        return out
    }

    private static func path(_ s: Substring, _ depth: Int) -> String {
        var s = String(s)
        if let scheme = s.range(of: "://") {
            let host = s[scheme.upperBound...].prefix { $0 != "/" }
            if let at = host.lastIndex(of: "@") { s.replaceSubrange(scheme.upperBound..<at, with: mark) }
        }
        var out = "", piece = s.startIndex
        for i in s.indices where s[i] == "/" || s[i] == ";" {
            out += pathPiece(s[piece..<i], depth) + String(s[i])
            piece = s.index(after: i)
        }
        return out + pathPiece(s[piece...], depth)
    }

    private static func pathPiece(_ s: Substring, _ depth: Int) -> String {
        s.contains { $0 == "=" || $0 == "%" } ? field(s, depth) : String(s)
    }

    private static func fields(_ s: Substring, _ depth: Int) -> String {
        s.split(separator: "&", omittingEmptySubsequences: false).map { field($0, depth) }.joined(separator: "&")
    }

    private static func field(_ s: Substring, _ depth: Int) -> String {
        guard let equals = s.firstIndex(of: "=") else { return body(String(s), depth + 1) }
        let name = String(s[..<equals]), value = String(s[s.index(after: equals)...])
        if hides(name.unpercented ?? name) { return name + "=" + mark }
        let decoded = value.replacingOccurrences(of: "+", with: " ")
        let plain = decoded.unpercented ?? decoded
        let masked = body(plain, depth + 1)
        if masked == plain { return String(s) }
        guard value.contains(where: { $0 == "%" || $0 == "+" }) else { return name + "=" + masked }
        return name + "=" + (masked.addingPercentEncoding(withAllowedCharacters: .urlFieldValue) ?? mark)
    }
}

private extension CharacterSet {
    /// Brackets stay, so that the mark can be read.
    static let urlFieldValue = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~[]/?:")
}

private extension String {
    /// With each valid %XX decoded, also when others aren't; nil when there is none.
    var unpercented: String? {
        let t = Array(utf8)
        var out: [UInt8] = []
        var i = 0
        while i < t.count {
            if t[i] == UInt8(ascii: "%"), i + 2 < t.count, let high = Character(Unicode.Scalar(t[i + 1])).hexDigitValue,
               let low = Character(Unicode.Scalar(t[i + 2])).hexDigitValue {
                out.append(UInt8(high * 16 + low))
                i += 3
            } else {
                out.append(t[i])
                i += 1
            }
        }
        return out.count == t.count ? nil : String(decoding: out, as: UTF8.self)
    }
}

private extension UInt8 {
    var isLetter: Bool { (65...90).contains(self) || (97...122).contains(self) }
    var isDigit: Bool { (48...57).contains(self) }
    /// Spaces and tabs count, for "api key: …".
    var isInName: Bool { isLetter || isDigit || self >= 0x80 || "_-. \t%\\[]+$@*".utf8.contains(self) }
    var isQuote: Bool { self == UInt8(ascii: "\"") || self == UInt8(ascii: "'") }
    var isNewline: Bool { self == 10 || self == 13 }
}

/// Goes over a text once. JSON in it is read as JSON for as long as it is valid; the rest is searched for names.
private struct MaskScan {
    private let t: [UInt8]
    private let depth: Int
    private var i = 0
    private var out: [UInt8] = []
    private static let deepest = 16
    /// Where the last masked value ended: a name can't start before it.
    private var floor = 0

    init(_ t: [UInt8], depth: Int) { self.t = t; self.depth = depth }

    mutating func run() -> String {
        copy(to: t.skipSpace(0))
        if at("\"") { _ = json(0) }
        var quote: UInt8?
        while i < t.count {
            let c = t[i]
            switch c {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                _ = json(0)
                continue
            case UInt8(ascii: "<"): if markup() { continue }
            case UInt8(ascii: ":"), UInt8(ascii: "="):
                if c == UInt8(ascii: ":"), address() { continue }
                let name = nameBefore(i)
                copy(to: i + 1)
                if Masking.hides(name.unpercented ?? name) { hideValue(after: c, in: quote) }
                else if c == UInt8(ascii: "="), name.hasSuffix("name") { hideFormPart() }
                continue
            case 10: quote = nil
            default:
                guard c.isQuote, i == 0 || t[i - 1] != UInt8(ascii: "\\") else { break }
                if quote == c { quote = nil }
                // Not the one in "don't".
                else if quote == nil, i == 0 || !(t[i - 1].isLetter || t[i - 1].isDigit) { quote = c }
            }
            copy(to: i + 1)
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func at(_ c: Unicode.Scalar) -> Bool { i < t.count && t[i] == UInt8(ascii: c) }

    private mutating func copy(to end: Int) {
        out += t[i..<end]
        i = end
    }

    private mutating func write(_ s: String) { out += s.utf8 }

    // MARK: JSON

    /// Copies the JSON value here. False when it was cut or isn't valid: `i` is then where the rest starts.
    private mutating func json(_ level: Int, inList: Bool = false) -> Bool {
        // Deeper values are read as JSON of their own, so that no body can use up a thread's stack.
        guard i < t.count, level < Self.deepest else { return false }
        switch t[i] {
        case UInt8(ascii: "{"): return object(level)
        case UInt8(ascii: "["): return list(level, inList: inList)
        case UInt8(ascii: "\""):
            let value = string()
            // Wrong escaping ended it early: what follows can be the rest of the secret.
            let next = t.skipSpace(i)
            if value.isMasked, next < t.count, !",}]".utf8.contains(t[next]) { return hideRest() }
            return value.isWhole
        default:
            let end = t[i...].firstIndex { !($0.isLetter || $0.isDigit || "+-.".utf8.contains($0)) } ?? t.count
            let isWord = ["true", "false", "null"].contains(String(decoding: t[i..<end], as: UTF8.self))
            guard isWord || (end > i && t[i..<end].allSatisfy { $0.isDigit || "+-.eE".utf8.contains($0) }) else { return false }
            copy(to: end)
            return true
        }
    }

    private mutating func string() -> (text: String, isWhole: Bool, isMasked: Bool) {
        let end = t.stringEnd(i)
        let raw = t[(i + 1)..<(end.map { $0 - 1 } ?? t.count)]
        let text = raw.unescaped, masked = Masking.body(text, depth + 1)
        if masked == text { copy(to: end ?? t.count) } else {
            let quoted = (try? JSONSerialization.data(withJSONObject: masked, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
                ?? Data("\"\(Masking.mark)\"".utf8)
            out += end == nil ? quoted.dropLast() : quoted
            i = end ?? t.count
        }
        return (text, end != nil, masked != text)
    }

    private mutating func object(_ level: Int) -> Bool {
        // {"name": "token", "value": …}: the name of a secret can be a value too, before or after it.
        var isSecret: Bool?, values: [(range: Range<Int>, isPlain: Bool)] = [], isWhole = false
        defer {
            // Cut before a name came: a plain value could be a secret. A list or an object is more likely the whole answer.
            let isInDoubt = isSecret == nil && !isWhole && i == t.count
            for value in values.reversed() where isSecret == true || (isInDoubt && value.isPlain) {
                out.replaceSubrange(value.range, with: "\"\(Masking.mark)\"".utf8)
            }
            if isSecret == true, !isWhole, i < t.count { _ = hideRest() }
        }
        copy(to: i + 1)
        while true {
            copy(to: t.skipSpace(i))
            if at("}") { copy(to: i + 1); isWhole = true; return true }
            if at(",") { copy(to: i + 1); continue }
            guard at("\"") else { return false }
            let key = string()
            guard key.isWhole else { return false }
            copy(to: t.skipSpace(i))
            guard at(":") else { return Masking.hides(key.text) ? hideRest() : false }
            copy(to: t.skipSpace(i + 1))
            if Masking.hides(key.text) {
                guard hideJSON() else { return false }
                continue
            }
            let field = key.text.lowercased(), valueStart = out.count
            if field == "name" || field == "key", at("\"") {
                let value = string()
                guard value.isWhole else { return false }
                isSecret = isSecret == true || Masking.hides(value.text)
            } else {
                let isPlain = !at("{") && !at("["), isValid = json(level + 1)
                if field == "value" { values.append((valueStart..<out.count, isPlain)) }
                guard isValid else { return false }
            }
            copy(to: t.skipSpace(i))
            guard at(",") || at("}") else { return false }
        }
    }

    private mutating func list(_ level: Int, inList: Bool) -> Bool {
        // [["Cookie", "…"], …]: headers as pairs.
        var count = 0, isPair = false
        copy(to: i + 1)
        while true {
            copy(to: t.skipSpace(i))
            if at("]") { copy(to: i + 1); return true }
            if at(",") { copy(to: i + 1); continue }
            count += 1
            if isPair, count == 2 {
                guard hideJSON() else { return false }
                continue
            }
            if inList, count == 1, at("\"") {
                let item = string()
                guard item.isWhole else { return false }
                isPair = Masking.hides(item.text)
            } else if !json(level + 1, inList: true) { return false }
            copy(to: t.skipSpace(i))
            guard at(",") || at("]") else { return false }
        }
    }

    /// Masks the value here, and all that follows when it doesn't end like one.
    private mutating func hideJSON() -> Bool {
        let end = t.valueEnd(i), next = t.skipSpace(end)
        guard next < t.count, ",}]".utf8.contains(t[next]) else { return hideRest() }
        write("\"\(Masking.mark)\"")
        i = end
        return true
    }

    private mutating func hideRest() -> Bool {
        write("\"\(Masking.mark)\"")
        i = t.count
        return false
    }

    // MARK: Other text

    /// The name that ends before `end`, with or without quotes.
    private func nameBefore(_ end: Int) -> String {
        var end = end
        while end > floor, t[end - 1] == 32 || t[end - 1] == 9 { end -= 1 }
        while end > floor, t[end - 1].isQuote || t[end - 1] == UInt8(ascii: "\\") { end -= 1 }
        var start = end
        while start > floor, t[start - 1].isInName { start -= 1 }
        return t[start..<end].unescaped
    }

    /// Masks the value here: to its closing quote or bracket, else to the end of the line, the quotes around the pair or, after
    /// `=`, the next pair.
    private mutating func hideValue(after separator: UInt8, in quote: UInt8?) {
        let isColon = separator == UInt8(ascii: ":"), name = i - 1
        var j = i
        while j < t.count, "=:> \t".utf8.contains(t[j]) || (isColon && t[j].isNewline) { j += 1 }
        copy(to: j)
        defer { floor = i }

        var open = j
        while open < t.count, t[open] == UInt8(ascii: "\\") { open += 1 }
        var close = ""
        if open < t.count, t[open].isQuote {
            close = String(decoding: t[j...open], as: UTF8.self)
            write(close)
            j = closing(t[open], from: open + 1, slashes: open - j) ?? t.count
        } else if j < t.count, "{[".utf8.contains(t[j]) {
            j = t.valueEnd(j)
        }
        write(Masking.mark)
        if j > i {
            if j < t.count || t.last?.isQuote == true { write(close) }
            var next = j
            while next < t.count, t[next] == 32 || t[next] == 9 { next += 1 }
            if next == t.count || t[next].isNewline || t[next] == quote || ",}])".utf8.contains(t[next])
                || (!isColon && "&;>/".utf8.contains(t[next])) {
                i = j
                return
            }
        }
        while j < t.count {
            if t[j] == quote, t[j - 1] != UInt8(ascii: "\\") { break }
            if t[j].isNewline {
                guard isColon, let next = deeperLine(after: j, than: name) else { break }
                j = next
                continue
            }
            if !isColon, t[j] == UInt8(ascii: "&") || (t[j] == 32 && isPair(j + 1)) { break }
            j += 1
        }
        i = j
    }

    /// After the closing quote: one with no more backslashes before it than the opening one had.
    private func closing(_ quote: UInt8, from start: Int, slashes: Int) -> Int? {
        var before = 0
        for j in start..<max(start, t.count) {
            if t[j] == quote, before <= slashes { return j + 1 }
            before = t[j] == UInt8(ascii: "\\") ? before + 1 : 0
        }
        return nil
    }

    private func isPair(_ start: Int) -> Bool {
        guard let end = t[start...].firstIndex(where: { !($0.isLetter || $0.isDigit || "_-.".utf8.contains($0)) }) else { return false }
        return end > start && t[end] == UInt8(ascii: "=")
    }

    /// A folded header or a block of text goes on in lines set further in than its name.
    private func deeperLine(after end: Int, than name: Int) -> Int? {
        var line = name
        while line > 0, !t[line - 1].isNewline { line -= 1 }
        var next = end
        while next < t.count, t[next].isNewline { next += 1 }
        func indent(_ start: Int) -> Int { (t[start...].firstIndex { $0 != 32 && $0 != 9 } ?? t.count) - start }
        return next < t.count && indent(next) > indent(line) ? next : nil
    }

    /// A URL whose `:` is here.
    private mutating func address() -> Bool {
        guard t[i...].starts(with: "://".utf8) else { return false }
        var start = i
        while start > floor, t[start - 1].isLetter || t[start - 1].isDigit || "+-.".utf8.contains(t[start - 1]) { start -= 1 }
        guard start < i else { return false }
        let end = t[i...].firstIndex { $0.isSpace || $0.isQuote || "<>`\\".utf8.contains($0) } ?? t.count
        out.removeLast(i - start)
        write(Masking.url(String(decoding: t[start..<end], as: UTF8.self), depth))
        i = end
        floor = end
        return true
    }

    /// A part of a multipart form, after its `name=`: the value comes after an empty line and ends at the next boundary.
    private mutating func hideFormPart() {
        var line = i
        while line > max(0, i - 200), !t[line - 1].isNewline { line -= 1 }
        guard String(decoding: t[line..<i], as: UTF8.self).lowercased().hasPrefix("content-disposition:") else { return }
        var j = i
        while j < t.count, !t[j].isNewline { j += 1 }
        guard Masking.hides(String(decoding: t[i..<j], as: UTF8.self)) else { return }
        var breaks = 0
        while j < t.count, breaks < 2 {
            if t[j] == 10 { breaks += 1 } else if t[j] != 13 { breaks = 0 }
            j += 1
        }
        copy(to: j)
        write(Masking.mark)
        i = find("\r\n--", from: j) ?? find("\n--", from: j) ?? t.count
        floor = i
    }

    // MARK: Markup

    private static let namedBy = #/\s(?:name|key|property)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]*))/#

    /// `<token>…</token>`, `<string name="token">…</string>`, `<input name="token" value="…">` and `<key>token</key><string>…</string>`.
    private mutating func markup() -> Bool {
        guard let name = element(i) else { return false }
        // A new tag ends one that was left open, so that each is read once.
        let tagEnd = t[(i + 1)...].firstIndex { "<>".utf8.contains($0) } ?? t.count
        let tag = String(decoding: t[i..<tagEnd], as: UTF8.self)
        let isEmpty = tag.hasSuffix("/")
        var end: Int { find(">", from: tagEnd).map { $0 + 1 } ?? t.count }

        if Masking.hides(name) {
            write(isEmpty ? "<\(name) \(Masking.mark)/>" : "<\(name)>\(Masking.mark)")
            i = isEmpty ? end : elementEnd(name, from: tagEnd) ?? t.count
        } else if tag.contains("="), let named = tag.firstMatch(of: Self.namedBy),
                  Masking.hides(String(named.1 ?? named.2 ?? named.3 ?? "")) {
            write("<\(name)\(named.0) \(Masking.mark)" + (isEmpty ? "/>" : ">"))
            i = end
            if !isEmpty, !["input", "meta", "param", "link"].contains(name.lowercased()) {
                write(Masking.mark)
                i = elementEnd(name, from: i) ?? t.count
            }
        } else if name == "key" || name == "name" {
            let close = t[min(tagEnd + 1, t.count)...].firstIndex(of: UInt8(ascii: "<")) ?? t.count
            guard Masking.hides(String(decoding: t[tagEnd..<close], as: UTF8.self)) else { return false }
            guard let after = find(">", from: close).map({ t.skipSpace($0 + 1) }) else { copy(to: t.count); return true }
            copy(to: after)
            // A name alone is often a title; next to a value it isn't.
            if let value = element(after), name == "key" || value == "value" {
                guard let open = find(">", from: after) else { write(Masking.mark); i = t.count; return true }
                copy(to: open + 1)
                if t[open - 1] != UInt8(ascii: "/") {
                    write(Masking.mark)
                    i = elementEnd(value, from: open + 1) ?? t.count
                }
            }
        } else {
            return false
        }
        floor = i
        return true
    }

    /// The name of the element that opens at `start`.
    private func element(_ start: Int) -> String? {
        guard start + 1 < t.count, t[start] == UInt8(ascii: "<"), t[start + 1].isLetter else { return nil }
        let end = t[(start + 1)...].firstIndex { !($0.isLetter || $0.isDigit || "_-.:".utf8.contains($0)) } ?? t.count
        return String(decoding: t[(start + 1)..<end], as: UTF8.self)
    }

    /// Where the closing tag of `name` starts, past elements of the same name inside.
    private func elementEnd(_ name: String, from start: Int) -> Int? {
        var depth = 1, j = start
        let open = Array("<\(name)".utf8), close = Array("</\(name)".utf8)
        while let next = t[j...].firstIndex(of: UInt8(ascii: "<")) {
            if t[next...].starts(with: close) {
                depth -= 1
                if depth == 0 { return next }
            } else if t[next...].starts(with: open), element(next) == name,
                      let end = t[(next + 1)...].firstIndex(where: { "<>".utf8.contains($0) }), t[end - 1] != UInt8(ascii: "/") {
                depth += 1
            }
            j = next + 1
        }
        return nil
    }

    private func find(_ s: String, from start: Int) -> Int? {
        let s = Array(s.utf8)
        guard start < t.count else { return nil }
        return t[start...].indices.first { t[$0] == s[0] && t[$0...].starts(with: s) }
    }
}

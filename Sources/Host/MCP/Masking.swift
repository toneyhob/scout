import Foundation

/// The rule every MCP answer passes: a value whose name sounds like a secret is shown as `[masked]`. There is no option
/// to turn it off. Text that isn't masked keeps its bytes. In doubt it masks more.
extension Masking {
    static let mark = "[masked]"
    static let secretWords = ["token", "password", "secret", "session", "auth", "cookie", "api key", "otp"]
    private static let otp = Array("otp".utf8)
    private static let words = secretWords.map { Array($0.replacingOccurrences(of: " ", with: "").utf8) }

    static func hides(_ name: String) -> Bool {
        var plain: [UInt8] = [], startsWord: [Bool] = [], last: Unicode.Scalar?
        for c in name.unicodeScalars {
            let p = c.properties
            if p.isAlphabetic || p.numericType != nil {
                startsWord.append(last == nil || (p.isUppercase && last!.properties.isLowercase))
                plain += p.lowercaseMapping.utf8
                startsWord += Array(repeating: false, count: plain.count - startsWord.count)
                last = c
            } else { last = nil }
        }
        return words.contains { word in
            plain.indices.contains { i in
                guard plain[i...].starts(with: word) else { return false }
                // The p of another word, as in "notPlayable" or "root_path", but not in "ot_p".
                return word != otp || i == 0 || startsWord[i] || startsWord[i + 1] || !startsWord[i + 2]
            }
        }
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

    /// What one text inside another adds to `depth`, which counts nested JSON too.
    fileprivate static let step = 16
    /// Deeper values are masked whole, so that no body can use up a thread's stack.
    fileprivate static let deepest = 128

    fileprivate static func body(_ s: String, _ depth: Int) -> String {
        let t = [UInt8](s.utf8)
        guard t.contains(where: { ":=%{[<".utf8.contains($0) }) else { return s }
        guard depth < deepest else { return mark }
        let first = t[min(t.skipSpace(0), t.count - 1)]
        if !"{[<\"".utf8.contains(first) {
            if let parts = multipart(t, depth) { return parts }
            let isOneWord = !t.contains(where: \.isSpace)
            if isOneWord, isURL(s) { return url(s, depth) }
            if isForm(t) {
                guard hasOpeningApostrophe(t) else { return fields(s[...], depth) }
                // An & can be in single quotes or end a value with an apostrophe in it: masked as both.
                var scan = MaskScan(t, depth: depth)
                return fields(scan.run()[...], depth)
            }
            // With an = in it, decoding could turn a part of a value into an & that ends it.
            if isOneWord, !t.contains(UInt8(ascii: "=")), let decoded = s.unpercented {
                let masked = body(decoded, depth + step)
                return masked == decoded ? s : masked
            }
        }
        var scan = MaskScan(t, depth: depth)
        return scan.run()
    }

    /// A multipart form; its first line is the boundary.
    private static func multipart(_ t: [UInt8], _ depth: Int) -> String? {
        let boundary = [10] + t[t.skipSpace(0)...].prefix { !$0.isNewline }
        guard boundary.starts(with: "\n--".utf8),
              String(decoding: t, as: UTF8.self).range(of: "content-disposition:", options: .caseInsensitive) != nil else { return nil }
        func text(_ part: Range<Int>) -> String { String(decoding: t[part], as: UTF8.self) }
        var out = "", start = 0
        while start < t.count {
            let end = t.find(boundary, from: start) ?? t.count
            let part = Array(t[start..<end])
            let gaps = [part.find(Array("\r\n\r\n".utf8), from: 0).map { $0 + 4 }, part.find([10, 10], from: 0).map { $0 + 2 }]
            let valueStart = start + (gaps.compactMap { $0 }.min() ?? part.count)
            let valueEnd = end > valueStart && end < t.count && t[end - 1] == 13 ? end - 1 : end
            let head = text(start..<valueStart)
            let name = head.firstMatch(of: #/[;\s]name\*?\s*=\s*("[^"]*"|[^;\s]*)/#).map { String($0.1) } ?? ""
            var scan = MaskScan(Array(t[start..<valueStart]), depth: depth)
            out += scan.run()
            if valueStart < valueEnd { out += hides(name.unpercented ?? name) ? mark : body(text(valueStart..<valueEnd), depth + step) }
            out += text(valueEnd..<end)
            start = end
            if end < t.count { out += "\n"; start += 1 }
        }
        return out
    }

    /// `scheme://…`, or a path with a query.
    private static func isURL(_ s: String) -> Bool {
        if s.prefixMatch(of: #/[A-Za-z][A-Za-z0-9+.\-]*:///#) != nil { return true }
        guard let query = s.firstIndex(of: "?") else { return false }
        return !s[..<query].contains { ":=\"'".contains($0) }
    }

    /// `name=value&…`. An & inside double quotes or JSON doesn't end a value, so those are no form.
    private static func isForm(_ t: [UInt8]) -> Bool {
        guard let equals = t.firstIndex(of: UInt8(ascii: "=")), equals > 0 else { return false }
        return t[..<equals].allSatisfy(\.isInName) && !t.contains { $0.isNewline || "\"{<".utf8.contains($0) }
    }

    /// One that could open a quote, unlike the one in "don't".
    private static func hasOpeningApostrophe(_ t: [UInt8]) -> Bool {
        t.indices.contains { t[$0] == UInt8(ascii: "'") && ($0 == 0 || !(t[$0 - 1].isLetter || t[$0 - 1].isDigit)) }
    }

    fileprivate static func url(_ s: String, _ depth: Int) -> String {
        guard depth < deepest else { return mark }
        let parts = s.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let main = parts[0].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var out = path(main[0], depth)
        if main.count > 1 { out += "?" + fields(main[1], depth) }
        // A sign-in can come back with its token after the #, on its own or in a route.
        if parts.count > 1 { out += "#" + (parts[1].contains("?") ? url(String(parts[1]), depth + step) : fields(parts[1], depth)) }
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
        guard let equals = s.firstIndex(of: "=") else { return body(String(s), depth + step) }
        let name = String(s[..<equals]), value = String(s[s.index(after: equals)...])
        return name + "=" + (hides(name.unpercented ?? name) ? mark : encoded(value, depth))
    }

    /// Masks inside a value that can be percent-encoded.
    fileprivate static func encoded(_ value: String, _ depth: Int) -> String {
        let decoded = value.replacingOccurrences(of: "+", with: " ")
        let plain = decoded.unpercented ?? decoded
        let masked = body(plain, depth + step)
        if masked == plain { return value }
        guard value.contains(where: { $0 == "%" || $0 == "+" }) else { return masked }
        return masked.addingPercentEncoding(withAllowedCharacters: .urlFieldValue) ?? mark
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
    var isInName: Bool { isLetter || isDigit || self >= 0x80 || "_-.%\\[]+$@*".utf8.contains(self) }
    var isQuote: Bool { self == UInt8(ascii: "\"") || self == UInt8(ascii: "'") }
    var isNewline: Bool { self == 10 || self == 13 }
}

/// Goes over a text once. JSON in it is read as JSON for as long as it holds together; the rest is searched for names.
private struct MaskScan {
    private let t: [UInt8]
    private let depth: Int
    private var i = 0
    private var out: [UInt8] = []
    /// Where the last masked value ended: a name can't start before it.
    private var floor = 0

    init(_ t: [UInt8], depth: Int) { self.t = t; self.depth = depth }

    mutating func run() -> String {
        copy(to: t.skipSpace(0))
        if at("\"") { _ = json(depth) }
        var quote: UInt8?
        while i < t.count {
            let c = t[i]
            switch c {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                _ = json(depth)
                continue
            case UInt8(ascii: "<"): if element() { continue }
            case UInt8(ascii: "%"): if encoded(in: quote) { continue }
            case UInt8(ascii: ":"), UInt8(ascii: "="):
                if c == UInt8(ascii: ":"), address(in: quote) { continue }
                let name = nameBefore(i)
                copy(to: i + 1)
                if Masking.hides(name.unpercented ?? name) { hideValue(after: c, in: quote) }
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
        guard i < t.count else { return false }
        switch t[i] {
        case UInt8(ascii: "{"): return level < Masking.deepest ? object(level) : hideJSON()
        case UInt8(ascii: "["): return level < Masking.deepest ? list(level, inList: inList) : hideJSON()
        case UInt8(ascii: "\""):
            let value = string(level)
            // Wrong escaping ended it early: what follows can be the rest of the secret.
            let next = t.skipSpace(i)
            if value.isMasked, next < t.count, !",}]".utf8.contains(t[next]) { return hideRest() }
            return value.isWhole
        default:
            // A number or a word, also one that JSON doesn't know, such as NaN.
            let end = t[i...].firstIndex { ",}]{[\"".utf8.contains($0) } ?? t.count
            write(Masking.body(String(decoding: t[i..<end], as: UTF8.self), level + Masking.step))
            i = end
            return end < t.count
        }
    }

    private mutating func string(_ level: Int) -> (text: String, isWhole: Bool, isMasked: Bool) {
        let end = t.stringEnd(i)
        let raw = t[(i + 1)..<(end.map { $0 - 1 } ?? t.count)]
        let text = raw.unescaped, masked = Masking.body(text, level + Masking.step)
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
            let hidden = values.filter { isSecret == true || (isInDoubt && $0.isPlain) }.map(\.range)
            if let first = hidden.first {
                let old = out[first.lowerBound...]
                out.removeSubrange(first.lowerBound...)
                for (n, range) in hidden.enumerated() {
                    write("\"\(Masking.mark)\"")
                    out += old[range.upperBound..<(n + 1 < hidden.count ? hidden[n + 1].lowerBound : old.endIndex)]
                }
            }
            if isSecret == true, !isWhole, i < t.count { _ = hideRest() }
        }
        copy(to: i + 1)
        while true {
            copy(to: t.skipSpace(i))
            if at("}") { copy(to: i + 1); isWhole = true; return true }
            if at(",") { copy(to: i + 1); continue }
            guard at("\"") else { return false }
            let key = string(level)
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
                let value = string(level)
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
            if isPair {
                guard hideJSON() else { return false }
                continue
            }
            if inList, count == 1, at("\"") {
                let item = string(level)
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

    /// The name that ends before `end`: all of it in quotes, else one word or "api key".
    private func nameBefore(_ end: Int) -> String {
        var end = end
        func skipBlanks() { while end > floor, t[end - 1] == 32 || t[end - 1] == 9 { end -= 1 } }
        func word() -> String {
            let start = (t[floor..<end].lastIndex { !$0.isInName } ?? floor - 1) + 1
            return t[start..<end].unescaped
        }
        skipBlanks()
        if end > floor, t[end - 1].isQuote {
            let quote = t[end - 1]
            while end > floor, t[end - 1].isQuote || t[end - 1] == UInt8(ascii: "\\") { end -= 1 }
            return t[((t[floor..<end].lastIndex(of: quote) ?? floor - 1) + 1)..<end].unescaped
        }
        let last = word()
        guard last.lowercased() == "key" else { return last }
        end -= last.utf8.count
        skipBlanks()
        return word().lowercased() == "api" ? "api key" : last
    }

    /// Masks the value here: to its closing quote or bracket, else to the end of the line, the quotes around the pair or, after
    /// `=`, the next pair.
    private mutating func hideValue(after separator: UInt8, in quote: UInt8?) {
        let isColon = separator == UInt8(ascii: ":")
        var j = i
        while j < t.count, "=:> \t".utf8.contains(t[j]) || (isColon && t[j].isNewline) { j += 1 }
        copy(to: j)
        defer { floor = i }

        var close = ""
        if j < t.count, t[j].isQuote {
            close = String(decoding: [t[j]], as: UTF8.self)
            j = t.stringEnd(j) ?? t.count
        } else if j < t.count, "{[".utf8.contains(t[j]) {
            j = t.valueEnd(j)
        }
        write(close + Masking.mark + close)
        if j > i {
            var next = j
            while next < t.count, t[next] == 32 || t[next] == 9 { next += 1 }
            if next == t.count || t[next].isNewline || t[next] == quote || ",}])".utf8.contains(t[next])
                || (!isColon && "&;>/".utf8.contains(t[next])) {
                i = j
                return
            }
        }
        while j < t.count, !t[j].isNewline, t[j] != quote || t[j - 1] == UInt8(ascii: "\\") {
            if !isColon, t[j] == UInt8(ascii: "&") || (t[j] == 32 && isPair(j + 1)) { break }
            j += 1
        }
        i = j
    }

    /// The percent-encoded word around here, such as the value in `GET /a?next=%2Fb%3Ftoken%3D1 HTTP/1.1`.
    private mutating func encoded(in quote: UInt8?) -> Bool {
        guard String(decoding: t[i..<min(i + 3, t.count)], as: UTF8.self).unpercented != nil else { return false }
        let start = (t[floor..<i].lastIndex { !($0.isLetter || $0.isDigit || "_-.".utf8.contains($0)) } ?? floor - 1) + 1
        let end = t[i...].firstIndex { $0.isSpace || $0 == quote || "\"&#=<>{}\\".utf8.contains($0) } ?? t.count
        if let colon = t[i..<end].firstIndex(of: UInt8(ascii: ":")) {
            let raw = String(decoding: t[start..<colon], as: UTF8.self), name = raw.unpercented ?? raw
            // More than a name: the secret can be before the colon.
            if !name.contains(where: { "=:\"".contains($0) }), Masking.hides(name) { copy(to: colon); return true }
        }
        let word = String(decoding: t[start..<end], as: UTF8.self), masked = Masking.encoded(word, depth)
        if masked == word { copy(to: end) } else {
            out.removeLast(i - start)
            write(masked)
            i = end
            floor = end
        }
        return true
    }

    private func isPair(_ start: Int) -> Bool {
        guard let end = t[start...].firstIndex(where: { !($0.isLetter || $0.isDigit || "_-.".utf8.contains($0)) }) else { return false }
        return end > start && t[end] == UInt8(ascii: "=")
    }

    /// A URL whose `:` is here.
    private mutating func address(in quote: UInt8?) -> Bool {
        guard t[i...].starts(with: "://".utf8) else { return false }
        var start = i
        while start > floor, t[start - 1].isLetter || t[start - 1].isDigit || "+-.".utf8.contains(t[start - 1]) { start -= 1 }
        guard start < i else { return false }
        var end = t[i...].firstIndex { $0.isSpace || $0 == quote || "\"<>`\\".utf8.contains($0) } ?? t.count
        out.removeLast(i - start)
        let masked = Masking.url(String(decoding: t[start..<end], as: UTF8.self), depth)
        write(masked)
        // What ended it can be a part of the secret, unless it closes the quotes around it.
        if masked.hasSuffix(Masking.mark), end < t.count, t[end] != quote { end = t[end...].firstIndex(where: \.isSpace) ?? t.count }
        i = end
        floor = end
        return true
    }

    /// `<token>…</token>`: masks to the closing tag, or to the end. `<token/>` hides only its attributes.
    private mutating func element() -> Bool {
        let nameEnd = t[(i + 1)...].firstIndex { !($0.isLetter || $0.isDigit || "_-.:".utf8.contains($0)) } ?? t.count
        let name = String(decoding: t[(i + 1)..<nameEnd], as: UTF8.self)
        guard Masking.hides(name) else { return false }
        // The end of the tag; a > in quotes is part of an attribute.
        var end = nameEnd
        while end < t.count, !"<>".utf8.contains(t[end]) { end = t[end].isQuote ? t.stringEnd(end) ?? t.count : end + 1 }
        if end < t.count, t[end] == UInt8(ascii: ">"), t[end - 1] == UInt8(ascii: "/") {
            write("<\(name)" + (t[nameEnd..<(end - 1)].allSatisfy(\.isSpace) ? "" : " \(Masking.mark)") + "/>")
            i = end + 1
        } else {
            write("<\(name)>\(Masking.mark)")
            i = t.find(Array("</\(name)".utf8), from: nameEnd) ?? t.count
        }
        floor = i
        return true
    }
}

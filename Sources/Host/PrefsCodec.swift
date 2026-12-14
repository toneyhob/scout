import Foundation

enum PrefType: String, Codable, Sendable { case string, integer, real, bool, date, data, array, dict }

struct PrefEntry: Codable, Sendable, Equatable {
    var key: String
    var type: PrefType
    var value: String?
    var json: String?
    var size: Int?
    var editable: Bool
}

struct PrefChange: Codable, Sendable {
    var set: [String: String]
    var delete: [String]
}

enum PrefsError: Error, CustomStringConvertible {
    case notADictionary
    case unknownKey(String)
    case notEditable(String)
    case invalid(key: String, reason: String)

    var description: String {
        switch self {
        case .notADictionary: return "The preferences file isn't a dictionary"
        case .unknownKey(let k): return "\(k) isn't in the preferences file"
        case .notEditable(let k): return "\(k) can't be edited as text"
        case .invalid(let k, let reason): return "\(k) \(reason)"
        }
    }
}

enum PrefsCodec {
    static func entries(fromPlist data: Data) throws -> [PrefEntry] {
        try parse(data).map { entry(key: $0.key, value: $0.value) }.sorted { $0.key < $1.key }
    }

    static func apply(_ c: PrefChange, toPlist data: Data) throws -> Data {
        var dict = try parse(data)
        for key in c.set.keys.sorted() {
            guard let old = dict[key] else { throw PrefsError.unknownKey(key) }
            dict[key] = try newValue(key: key, text: c.set[key]!, old: old)
        }
        for key in c.delete { dict[key] = nil }
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    private static func parse(_ data: Data) throws -> [String: Any] {
        if data.isEmpty { return [:] }
        guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw PrefsError.notADictionary
        }
        return dict
    }

    private static func kind(of value: Any) -> PrefType {
        if value is String { return .string }
        if value is Date { return .date }
        if value is Data { return .data }
        if value is [Any] { return .array }
        if value is [String: Any] { return .dict }
        let cf = value as CFTypeRef
        if CFGetTypeID(cf) == CFBooleanGetTypeID() { return .bool }
        return CFNumberIsFloatType(cf as! CFNumber) ? .real : .integer
    }

    private static func containsBinary(_ value: Any) -> Bool {
        if value is Data || value is Date { return true }
        if let a = value as? [Any] { return a.contains(where: containsBinary) }
        if let d = value as? [String: Any] { return d.values.contains(where: containsBinary) }
        return false
    }

    private static func containsNonFinite(_ value: Any) -> Bool {
        if let a = value as? [Any] { return a.contains(where: containsNonFinite) }
        if let d = value as? [String: Any] { return d.values.contains(where: containsNonFinite) }
        if value is String || value is Date || value is Data { return false }
        return (value as? NSNumber).map { !$0.doubleValue.isFinite } ?? false
    }

    private static func jsonContainer(_ data: Data) -> Any? {
        guard !data.isEmpty, let obj = try? JSONSerialization.jsonObject(with: data),
              obj is [Any] || obj is [String: Any] else { return nil }
        return obj
    }

    private static func prettyJSON(_ obj: Any) -> String? {
        let opts: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
        guard JSONSerialization.isValidJSONObject(obj), let d = try? JSONSerialization.data(withJSONObject: obj, options: opts) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    /// A copy for display only: dates become ISO 8601 text, data "<n bytes>", non-finite reals their description.
    private static func displayCopy(_ value: Any) -> Any {
        if let d = value as? Date { return isoFormatter(fractional: true).string(from: d) }
        if let d = value as? Data { return "<\(d.count) bytes>" }
        if let a = value as? [Any] { return a.map(displayCopy) }
        if let d = value as? [String: Any] { return d.mapValues(displayCopy) }
        if kind(of: value) == .real, let n = value as? NSNumber, !n.doubleValue.isFinite { return "\(n.doubleValue)" }
        return value
    }

    private static func isoFormatter(fractional: Bool) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return f
    }

    private static func entry(key: String, value: Any) -> PrefEntry {
        let type = kind(of: value)
        var e = PrefEntry(key: key, type: type, value: nil, json: nil, size: nil, editable: true)
        switch type {
        case .string: e.value = value as? String
        case .integer, .real: e.value = (value as? NSNumber)?.stringValue
        case .bool: e.value = (value as? Bool) == true ? "true" : "false"
        case .date: e.value = isoFormatter(fractional: true).string(from: value as! Date)
        case .data:
            let d = value as! Data
            e.size = d.count
            if let obj = jsonContainer(d) { e.json = prettyJSON(obj) } else { e.editable = false }
        case .array, .dict:
            if !containsBinary(value), !containsNonFinite(value), let j = prettyJSON(value) {
                e.json = j
            } else {
                e.editable = false
                e.json = prettyJSON(displayCopy(value))
            }
        }
        return e
    }

    private static func newValue(key: String, text: String, old: Any) throws -> Any {
        let type = kind(of: old)
        switch type {
        case .string:
            return text
        case .integer:
            guard text.range(of: #"^-?\d+$"#, options: .regularExpression) != nil else {
                throw PrefsError.invalid(key: key, reason: "isn't a whole number")
            }
            guard let n = Int(text) else { throw PrefsError.invalid(key: key, reason: "is too large") }
            return NSNumber(value: n)
        case .real:
            guard let d = Double(text), d.isFinite else { throw PrefsError.invalid(key: key, reason: "isn't a number") }
            return NSNumber(value: d)
        case .bool:
            guard text == "true" || text == "false" else {
                throw PrefsError.invalid(key: key, reason: "must be true or false")
            }
            return NSNumber(value: text == "true")
        case .date:
            guard let d = isoFormatter(fractional: true).date(from: text) ?? isoFormatter(fractional: false).date(from: text) else {
                throw PrefsError.invalid(key: key, reason: "isn't an ISO 8601 date")
            }
            return d
        case .data:
            guard jsonContainer(old as! Data) != nil else { throw PrefsError.notEditable(key) }
            let obj = try parseJSON(key: key, text: text, like: .array, orObject: true)
            return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
        case .array, .dict:
            if containsBinary(old) || !JSONSerialization.isValidJSONObject(old) { throw PrefsError.notEditable(key) }
            let obj = try parseJSON(key: key, text: text, like: type, orObject: false)
            guard PropertyListSerialization.propertyList(obj, isValidFor: .xml) else {
                throw PrefsError.invalid(key: key, reason: "can't hold null")
            }
            return obj
        }
    }

    /// For `data` any top-level container is accepted; for array/dict the top level must match `like`.
    private static func parseJSON(key: String, text: String, like: PrefType, orObject any: Bool) throws -> Any {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else {
            throw PrefsError.invalid(key: key, reason: "isn't valid JSON")
        }
        let isArray = obj is [Any], isDict = obj is [String: Any]
        let ok = any ? (isArray || isDict) : (like == .array ? isArray : isDict)
        guard ok else {
            let want = any ? "array or object" : (like == .array ? "array" : "object")
            throw PrefsError.invalid(key: key, reason: "must be a JSON \(want)")
        }
        return obj
    }
}

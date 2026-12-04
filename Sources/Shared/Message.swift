import Foundation

/// Wire format shared by Probe and Host: `{v, udid, type, ts, data}`.
public struct ScoutMessage: Codable, Sendable {
    public var v: Int
    public var udid: String
    public var type: String
    public var ts: Double
    public var data: JSONValue

    public init(udid: String, type: String, data: JSONValue, ts: Double = Date().timeIntervalSince1970) {
        self.v = 1
        self.udid = udid
        self.type = type
        self.ts = ts
        self.data = data
    }
}

public enum JSONValue: Codable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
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

    /// Best-effort conversion from Foundation objects (NSDictionary params etc.).
    /// Never fails: unknown types become their description.
    public init(any value: Any?) {
        guard let value else { self = .null; return }
        switch value {
        case let v as JSONValue: self = v
        case is NSNull: self = .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
            else { self = .number(n.doubleValue) }
        case let s as String: self = .string(s)
        case let d as [String: Any]: self = .object(d.mapValues { JSONValue(any: $0) })
        case let d as NSDictionary:
            var o: [String: JSONValue] = [:]
            for (k, v) in d { o["\(k)"] = JSONValue(any: v) }
            self = .object(o)
        case let a as [Any]: self = .array(a.map { JSONValue(any: $0) })
        case let date as Date: self = .number(date.timeIntervalSince1970)
        default: self = .string(String(describing: value))
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var number: Double? { if case .number(let n) = self { return n }; return nil }
}

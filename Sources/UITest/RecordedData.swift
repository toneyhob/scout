import Foundation

/// One API response recorded with a test (`data.json`). `step == nil` means the app's launch.
public struct RecordedEntry: Codable, Sendable, Equatable {
    /// The answer as it was recorded.
    public struct Original: Codable, Sendable, Equatable {
        public var status: Int
        public var body: String

        public init(status: Int, body: String) { self.status = status; self.body = body }
    }

    public var id: String
    public var step: String?
    public var method: String
    public var url: String
    /// GraphQL operation name and variables (canonical JSON, secrets removed); nil for other requests.
    public var op: String?
    public var vars: String?
    public var status: Int
    public var headers: [String: String]
    public var body: String
    public var edited: Bool
    /// Kept by the first edit; nil when not edited, or edited before SCOUT kept it. Only `status` and `body` are served.
    public var original: Original?

    public init(id: String, step: String?, method: String, url: String, op: String?, vars: String?,
                status: Int, headers: [String: String], body: String, edited: Bool) {
        self.id = id; self.step = step; self.method = method; self.url = url; self.op = op; self.vars = vars
        self.status = status; self.headers = headers; self.body = body; self.edited = edited
    }

    /// `DataMatch.key` of the request this answers.
    func matchKey(volatile: [String]) -> String {
        DataMatch.key(method: method, url: url, graphQL: op.map { ($0, vars ?? "{}") }, volatile: volatile)
    }
}

/// A test's recorded responses, in the order their requests started.
public struct RecordedData: Codable, Sendable, Equatable {
    public var schema: Int = 1
    public var entries: [RecordedEntry]

    public init(schema: Int = 1, entries: [RecordedEntry] = []) {
        self.schema = schema; self.entries = entries
    }

    /// The data after a recording: `launch` (or the old launch entries when nil), then the old entries
    /// of the steps kept in front, then the entries of the newly recorded steps.
    public static func merged(old: RecordedData, keptSteps: [String], launch: [RecordedEntry]?,
                              new: [RecordedEntry]) -> RecordedData {
        let kept = Set(keptSteps)
        let launchEntries = launch ?? old.entries.filter { $0.step == nil }
        let keptEntries = old.entries.filter { $0.step.map(kept.contains) ?? false }
        return RecordedData(schema: old.schema, entries: launchEntries + keptEntries + new)
    }

    /// `merged`, but every old entry of an endpoint in `mocked` stays, in its old order, before new entries of that endpoint.
    /// `served`: match key → the new step that first got that answer; an old entry whose step is gone moves there, else to
    /// the launch.
    public static func merged(old: RecordedData, keptSteps: [String], launch: [RecordedEntry]?, new: [RecordedEntry],
                              mocked: Set<String>, served: [String: String], volatile: [String]) -> RecordedData {
        let kept = Set(keptSteps)
        let stay = old.entries.compactMap { e -> RecordedEntry? in
            let inPlace = e.step.map(kept.contains) ?? true
            guard mocked.contains(Endpoint.key(method: e.method, url: e.url, op: e.op)) else {
                return inPlace && (e.step != nil || launch == nil) ? e : nil
            }
            var e = e
            if !inPlace { e.step = served[e.matchKey(volatile: volatile)] }
            return e
        }
        return RecordedData(schema: old.schema, entries: stay + (launch ?? []) + new)
    }
}

public enum DataRules {
    /// Login, token and refresh hosts: never recorded, never answered.
    public static let defaultExcludeHosts = ["iam.", "identity"]
    public static let defaultVolatileParams = ["_", "t", "ts", "timestamp", "nonce", "cb", "cachebuster", "rand", "random"]
    /// Session secrets, matched by exact name.
    public static let secretNames: Set<String> = ["access_token", "refresh_token", "id_token", "password", "otp"]
    static let placeholder = "<removed>"

    /// True when the host starts with an entry of `list` (the defaults when `list` is empty).
    public static func isExcluded(host: String, list: [String]) -> Bool {
        let host = host.lowercased()
        let prefixes = list.isEmpty ? defaultExcludeHosts : list
        return prefixes.contains { !$0.isEmpty && host.hasPrefix($0.lowercased()) }
    }
}

public enum Scrub {
    public static let credentialHeaders: Set<String> = ["authorization", "cookie", "set-cookie", "proxy-authorization"]
    private static let droppedHeaders = credentialHeaders.union(["content-length", "content-encoding", "transfer-encoding"])

    /// Replaces the values of secret query parameters; any other URL comes back unchanged.
    public static func url(_ url: String) -> String {
        guard var c = URLComponents(string: url), let items = c.queryItems,
              items.contains(where: { DataRules.secretNames.contains($0.name) }) else { return url }
        c.queryItems = items.map { DataRules.secretNames.contains($0.name) ? URLQueryItem(name: $0.name, value: DataRules.placeholder) : $0 }
        return c.string ?? url
    }

    /// Replaces secret fields at any depth. Text that is not JSON, or holds no secret, comes back unchanged.
    public static func json(_ text: String) -> String {
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else { return text }
        let (clean, changed) = scrub(value)
        guard changed, let out = try? JSONSerialization.data(withJSONObject: clean, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        else { return text }
        return String(decoding: out, as: UTF8.self)
    }

    /// Response headers to keep: no credentials, no length or encoding of the original transfer.
    public static func headers(_ h: [String: String]) -> [String: String] {
        h.filter { !droppedHeaders.contains($0.key.lowercased()) }
    }

    static func scrub(_ value: Any) -> (Any, Bool) {
        if let dict = value as? [String: Any] {
            var changed = false
            var out: [String: Any] = [:]
            for (k, v) in dict {
                if DataRules.secretNames.contains(k) {
                    out[k] = DataRules.placeholder
                    changed = true
                } else {
                    let (c, ch) = scrub(v)
                    out[k] = c
                    changed = changed || ch
                }
            }
            return (out, changed)
        }
        if let array = value as? [Any] {
            var changed = false
            let out = array.map { v -> Any in
                let (c, ch) = scrub(v)
                changed = changed || ch
                return c
            }
            return (out, changed)
        }
        return (value, false)
    }
}

/// The key a request is matched by, computed the same way by the Host (recorded entries) and the probe (live requests).
public enum DataMatch {
    /// Operation name and canonical variables of a GraphQL request body; nil when the body is not one GraphQL operation.
    public static func graphQL(body: Data?) -> (op: String, vars: String)? {
        guard let body, let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
        let query = obj["query"] as? String
        let name = obj["operationName"] as? String
        guard query != nil || name != nil else { return nil }
        let op = name.flatMap { $0.isEmpty ? nil : $0 } ?? query.flatMap(documentName) ?? ""
        var vars = "{}"
        if let v = obj["variables"] as? [String: Any] {
            let (clean, _) = Scrub.scrub(v)
            if let data = try? JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys, .withoutEscapingSlashes]) {
                vars = String(decoding: data, as: UTF8.self)
            }
        }
        return (op, vars)
    }

    public static func key(method: String, url: String, graphQL: (op: String, vars: String)?, volatile: [String]) -> String {
        let base = method.uppercased() + " " + urlPart(url, volatile: volatile)
        guard let graphQL else { return base }
        return base + " gql:" + graphQL.op + " " + graphQL.vars
    }

    /// Nil for a GraphQL batch (an array body), which is never matched.
    public static func key(method: String, url: String, body: Data?, volatile: [String]) -> String? {
        if let body, (try? JSONSerialization.jsonObject(with: body)) is [Any] { return nil }
        return key(method: method, url: url, graphQL: graphQL(body: body), volatile: volatile)
    }

    private static func urlPart(_ url: String, volatile: [String]) -> String {
        guard let c = URLComponents(string: url) else { return url }
        var s = (c.scheme?.lowercased() ?? "") + "://" + (c.host?.lowercased() ?? "")
        if let port = c.port { s += ":\(port)" }
        s += c.percentEncodedPath
        let skip = Set(volatile).union(DataRules.secretNames)
        let items = (c.percentEncodedQueryItems ?? [])
            .filter { !skip.contains($0.name) }
            .sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
        if !items.isEmpty {
            s += "?" + items.map { item in item.value.map { "\(item.name)=\($0)" } ?? item.name }.joined(separator: "&")
        }
        return s
    }

    private static func documentName(_ query: String) -> String? {
        guard let r = query.range(of: #"(query|mutation|subscription)\s+[A-Za-z_][A-Za-z0-9_]*"#, options: .regularExpression)
        else { return nil }
        return query[r].split(whereSeparator: \.isWhitespace).last.map(String.init)
    }
}

/// One answer the probe can give, keyed by `DataMatch.key`.
public struct ServedEntry: Codable, Sendable {
    public var key: String
    public var status: Int
    public var headers: [String: String]
    public var body: String
}

/// What the probe loads at launch (`served.json`).
public struct ServedData: Codable, Sendable {
    public var entries: [ServedEntry]
    public var excludeHosts: [String]
    public var volatileParams: [String]

    /// Entries on excluded hosts and of endpoints not in `mocked` are left out; empty lists become the defaults.
    public static func make(from data: RecordedData, excludeHosts: [String], volatileParams: [String],
                            mocked: Set<String>) -> ServedData {
        let exclude = excludeHosts.isEmpty ? DataRules.defaultExcludeHosts : excludeHosts
        let volatile = volatileParams.isEmpty ? DataRules.defaultVolatileParams : volatileParams
        let entries = data.entries.compactMap { e -> ServedEntry? in
            let host = URLComponents(string: e.url)?.host ?? ""
            guard !DataRules.isExcluded(host: host, list: exclude),
                  mocked.contains(Endpoint.key(method: e.method, url: e.url, op: e.op)) else { return nil }
            return ServedEntry(key: e.matchKey(volatile: volatile), status: e.status, headers: e.headers, body: e.body)
        }
        return ServedData(entries: entries, excludeHosts: exclude, volatileParams: volatile)
    }
}

/// Answers requests from served data: repeats of one key in recorded order, the last one repeating. Thread-safe.
public final class DataServer: @unchecked Sendable {
    private let lock = NSLock()
    private let byKey: [String: [ServedEntry]]
    private var used: [String: Int] = [:]
    private var isOff = false
    private let excludeHosts: [String]
    private let volatile: [String]

    public init(_ data: ServedData) {
        byKey = Dictionary(grouping: data.entries, by: \.key)
        excludeHosts = data.excludeHosts
        volatile = data.volatileParams
    }

    /// Nil when the file is missing, empty or not served data.
    public static func load(contentsOf url: URL) -> DataServer? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let served = try? JSONDecoder().decode(ServedData.self, from: data) else { return nil }
        return DataServer(served)
    }

    public func answer(method: String, url: String, body: Data?) -> ServedEntry? {
        let host = URLComponents(string: url)?.host ?? ""
        guard !DataRules.isExcluded(host: host, list: excludeHosts),
              let key = DataMatch.key(method: method, url: url, body: body, volatile: volatile) else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard !isOff, let list = byKey[key], !list.isEmpty else { return nil }
        let i = used[key, default: 0]
        used[key] = i + 1
        return list[min(i, list.count - 1)]
    }

    /// Every later request goes to the real network.
    public func off() {
        lock.lock(); isOff = true; lock.unlock()
    }
}

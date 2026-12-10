import Foundation

/// The name of an API endpoint a test can mock: `METHOD host/path` for a REST call, `gql:<operation>` for a GraphQL operation.
/// One trailing `/` is dropped (except from `/`): request rows carry `URL.path`, which has none, and recorded data
/// `URLComponents.path`, which keeps it. The web's `endpointKey` follows the same rule.
public enum Endpoint {
    public static func key(method: String, host: String, path: String, op: String?) -> String {
        if let op { return "gql:" + op }
        let p = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        return method.uppercased() + " " + host.lowercased() + p
    }

    /// Host and path come from `url`; an unparsable url has host `""` and its text before any `?` as the path.
    public static func key(method: String, url: String, op: String?) -> String {
        if let c = URLComponents(string: url), let host = c.host {
            return key(method: method, host: host, path: c.path, op: op)
        }
        let path = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url
        return key(method: method, host: "", path: path, op: op)
    }
}

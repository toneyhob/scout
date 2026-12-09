import Foundation

/// The name of an API endpoint a test can mock: `METHOD host/path` for a REST call, `gql:<operation>` for a GraphQL operation.
public enum Endpoint {
    public static func key(method: String, host: String, path: String, op: String?) -> String {
        if let op { return "gql:" + op }
        return method.uppercased() + " " + host.lowercased() + path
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

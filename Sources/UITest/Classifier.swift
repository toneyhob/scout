import Foundation

public enum Classifier {
    private static let analyticsHosts = [
        "firebaselogging", "app-measurement.com", "app-analytics-services.com", "firebaseinstallations",
        "firebaseremoteconfig", "crashlytics.com", "appsflyersdk.com", "appsflyer.com", "moengage.com",
        "analytics-ingress", "bitmovin.com", "google-analytics.com", "device-provisioning.googleapis.com",
        "fcmtoken.googleapis.com",
    ]
    private static let adsHosts = ["doubleclick.net", "googlesyndication.com", "imasdk.googleapis.com", "googleads"]
    private static let mediaExt = [".m3u8", ".ts", ".aac", ".m4s", ".mp4", ".m4a", ".mpd", ".vtt", ".webvtt"]
    private static let imageExt = [".jpg", ".jpeg", ".png", ".webp", ".gif", ".heic", ".svg"]

    public static func category(host: String, path: String, mime: String?) -> String {
        let host = host.lowercased(), path = path.lowercased(), mime = mime?.lowercased() ?? ""
        if adsHosts.contains(where: host.contains) { return "ads" }
        if analyticsHosts.contains(where: host.contains) { return "analytics" }
        if mime.hasPrefix("video/") || mime.hasPrefix("audio/") || mime.contains("mpegurl")
            || mediaExt.contains(where: path.hasSuffix) { return "media" }
        if mime.hasPrefix("image/") || imageExt.contains(where: path.hasSuffix) { return "image" }
        if mime.contains("json") || mime.contains("graphql") || path.contains("graphql") { return "api" }
        return "other"
    }

    /// `operationName` from an Apollo request body.
    public static func graphQLOperation(_ body: String?) -> String? {
        guard let body, body.contains("operationName") || body.contains("query"),
              let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
        if let name = obj["operationName"] as? String, !name.isEmpty { return name }
        // Clients that omit operationName still name the operation in the document.
        guard let query = obj["query"] as? String,
              let m = query.firstMatch(of: #/^\s*(?:query|mutation|subscription)\s+([_A-Za-z][_0-9A-Za-z]*)/#) else { return nil }
        return String(m.1)
    }
}

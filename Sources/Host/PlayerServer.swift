import Foundation
import Hummingbird
import UITest

/// Answers the streams of an app whose video the test replaces: SCOUT's clip, another stream, or a failure on purpose.
/// The probe sends each HLS stream of the app to `<base>/<n>/master.m3u8?u=<base64url of the app's URL>`.
actor PlayerServer {
    enum Answer: Equatable { case status(Int), redirect(String), file(URL) }

    private struct Launch {
        var udid: String
        var settings: PlayerSettings
        /// Requests for a main playlist so far, whatever `n` was.
        var loads = 0
        /// When a playback session was last refused with a counted 403.
        var refused: [String: Double] = [:]
    }

    /// AVPlayer asks once more, at once, after a 403 (seen on tvOS 18.5 to 27.2).
    private static let repeatWithin = 1.0

    private let clipDir: URL
    private let port: Int
    private let now: @Sendable () -> Double
    /// `other` is the short name of the tester's own video, when that is where the app's stream was sent.
    private let answered: @Sendable (_ udid: String, _ name: String, _ status: Int, _ other: String?) async -> Void
    /// By token; one for each simulator.
    private var launches: [String: Launch] = [:]

    init(clipDir: URL, port: Int, now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
         answered: @escaping @Sendable (_ udid: String, _ name: String, _ status: Int, _ other: String?) async -> Void) {
        self.clipDir = clipDir; self.port = port; self.now = now; self.answered = answered
    }

    /// For a new launch: returns where its streams are answered. The token of the simulator's last launch stops working.
    func begin(udid: String, settings: PlayerSettings) -> String {
        launches = launches.filter { $0.value.udid != udid }
        // The system's generator is made for secrets.
        let token = (0..<4).map { _ in String(format: "%08x", UInt32.random(in: .min ... .max)) }.joined()
        launches[token] = Launch(udid: udid, settings: settings)
        return "http://127.0.0.1:\(port)/player/\(token)"
    }

    /// `original` is the app's URL as the probe wrote it, and `session` AVPlayer's `X-Playback-Session-Id`. `n` only
    /// keeps the app's streams apart in URLs. Only main playlists count as loads and are reported.
    func answer(token: String, n: String, path: String, original: String?, session: String?) async -> Answer {
        guard var launch = launches[token] else { return .status(404) }
        guard path == "master.m3u8" else { return clipFile(path) }
        guard let original = original.flatMap(Self.streamURL) else { return .status(404) }
        if let session, let at = launch.refused.removeValue(forKey: session) {
            launches[token] = launch
            if now() - at <= Self.repeatWithin { return .status(403) }
        }

        launch.loads += 1
        let answer: Answer, status: Int
        var other: String?
        if let fail = launch.settings.fail, launch.loads <= fail.loads ?? .max {
            (answer, status) = (.status(fail.status), fail.status)
            if fail.status == 403, let session { launch.refused[session] = now() }
        } else {
            answer = video(launch.settings, original: original)
            switch answer {
            case .status(let code): status = code
            case .redirect:
                status = 302
                if launch.settings.video == .url { other = launch.settings.url.flatMap(URL.init(string:)).map(PlayerRules.shortURL) }
            case .file: status = 200
            }
        }
        launches[token] = launch
        await answered(launch.udid, PlayerRules.shortURL(original), status, other)
        return answer
    }

    private func video(_ settings: PlayerSettings, original: URL) -> Answer {
        switch settings.video {
        case .scout: return clipFile("master.m3u8")
        case .app: return Self.redirect(to: original)
        case .url: return settings.url.flatMap(URL.init(string:)).map(Self.redirect) ?? .status(404)
        }
    }

    /// The fragment never reaches a server. It tells the probe to leave the URL alone.
    private static func redirect(to url: URL) -> Answer {
        .redirect(url.absoluteString.prefix { $0 != "#" } + "#scout")
    }

    private static func streamURL(_ encoded: String) -> URL? {
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf8),
              let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil
        else { return nil }
        return url
    }

    private func clipFile(_ path: String) -> Answer {
        let file = clipDir.appendingPathComponent(path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(clipDir.resolvingSymlinksInPath().path + "/"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return .status(404) }
        return .file(file)
    }

    // MARK: - Over HTTP

    nonisolated func addRoute<Context: RequestContext>(to router: Router<Context>) {
        router.get("player/:token/:n/**") { req, ctx in
            guard let path = ctx.parameters.getCatchAll().joined(separator: "/").removingPercentEncoding else {
                return Response(status: .notFound)
            }
            let answer = await self.answer(
                token: try ctx.parameters.require("token"), n: try ctx.parameters.require("n"), path: path,
                original: req.uri.queryParameters.get("u"),
                session: req.headers.first { $0.name.canonicalName == "x-playback-session-id" }?.value)
            return Self.response(answer, range: req.headers[.range])
        }
    }

    private static let types = ["m3u8": "application/vnd.apple.mpegurl", "m4s": "video/mp4", "mp4": "video/mp4", "vtt": "text/vtt"]

    private static func response(_ answer: Answer, range: String?) -> Response {
        // A cached answer would be a load SCOUT doesn't hear of.
        var headers: HTTPFields = [.cacheControl: "no-store"]
        switch answer {
        case .status(let code):
            return Response(status: .init(code: code), headers: headers)
        case .redirect(let url):
            headers[.location] = url
            return Response(status: .found, headers: headers)
        case .file(let url):
            guard let data = try? Data(contentsOf: url) else { return Response(status: .notFound, headers: headers) }
            headers[.contentType] = types[url.pathExtension]
            headers[.acceptRanges] = "bytes"
            guard let bytes = range.flatMap({ Self.bytes($0, of: data.count) }) else {
                return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: data)))
            }
            guard !bytes.isEmpty else {
                headers[.contentRange] = "bytes */\(data.count)"
                return Response(status: .rangeNotSatisfiable, headers: headers)
            }
            headers[.contentRange] = "bytes \(bytes.lowerBound)-\(bytes.upperBound - 1)/\(data.count)"
            return Response(status: .partialContent, headers: headers, body: .init(byteBuffer: ByteBuffer(data: data[bytes])))
        }
    }

    /// The bytes a `Range` header asks for: empty when the file has none of them, nil for a header to ignore.
    private static func bytes(_ header: String, of size: Int) -> Range<Int>? {
        guard let match = header.wholeMatch(of: #/bytes=(\d*)-(\d*)/#) else { return nil }
        switch (Int(match.1), Int(match.2)) {
        case (let first?, let last?): return first > last ? nil : min(first, size)..<(last < size ? last + 1 : size)
        case (let first?, nil): return match.2.isEmpty ? min(first, size)..<size : nil
        case (nil, let count?): return match.1.isEmpty ? max(0, size - count)..<size : nil
        default: return nil
        }
    }
}

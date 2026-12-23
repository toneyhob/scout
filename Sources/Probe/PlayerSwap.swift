import Foundation
#if canImport(UIKit)
import AVFoundation
import ObjectiveC
import UITest

/// Sends the app's HLS streams to SCOUT, which answers with the video the test asks for, or with a failure.
/// Installed only in launches with `SCOUT_PLAYER_SWAP`, whose value is where SCOUT answers.
///
/// Some player SDKs give their assets a scheme of their own and load the playlists themselves with `URLSession`. Another
/// video simply takes the place of such an asset. The app's own video needs the SDK, so there the SDK's request for the
/// main playlist goes to SCOUT first (`ScoutURLProtocol`), which fails it or lets it through.
enum PlayerSwap {
    private static var base: URL?
    /// The test plays the app's own video, after the failures it asks for (`SCOUT_PLAYER_OWN`).
    private static var playsOwn = false
    private static let lock = NSLock()
    private static var numbers: [String: Int] = [:]
    /// Of the app's streams, by number from 1: host and last path component only.
    private static var names: [String] = []
    /// Host and path of the main playlists that the app loads itself.
    private static var loadedByApp: Set<String> = []

    /// Before the app makes its first asset. Every way to make an `AVURLAsset`, subclasses included, ends here.
    static func install(base: URL, playsOwn: Bool) -> [String: String] {
        self.base = base
        self.playsOwn = playsOwn
        return ["AVURLAsset.initWithURL:options:": swizzle(
            className: "AVURLAsset", selector: "initWithURL:options:", classMethod: false, argCount: 4
        ) { orig in
            // Plain pointers: `init` takes over one reference and returns another, which ARC must not touch.
            typealias F = @convention(c) (UnsafeRawPointer, Selector, UnsafeRawPointer?, UnsafeRawPointer?) -> UnsafeRawPointer?
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("initWithURL:options:")
            let block: @convention(block) (UnsafeRawPointer, UnsafeRawPointer?, UnsafeRawPointer?) -> UnsafeRawPointer? = {
                me, url, options in
                let asked = url.flatMap { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() as? NSURL }
                guard let new = asked.flatMap({ assetURL(for: $0 as URL) }) else { return original(me, sel, url, options) }
                return withExtendedLifetime(new as NSURL) { original(me, sel, Unmanaged.passUnretained($0).toOpaque(), options) }
            }
            return imp_implementationWithBlock(block)
        }]
    }

    /// The URL an asset gets instead of `url`; nil to leave it.
    private static func assetURL(for url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), !["http", "https", "file"].contains(scheme) else {
            return replacement(for: url)
        }
        guard url.path.lowercased().hasSuffix(".m3u8"), let key = key(url),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        if playsOwn {
            lock.lock(); defer { lock.unlock() }
            loadedByApp.insert(key)
            return nil
        }
        // SCOUT only takes its name from it.
        parts.scheme = "https"
        return parts.url.flatMap(replacement)
    }

    /// Where the app's own request for a main playlist goes first; nil for any other request. Any thread.
    static func requestURL(for url: URL) -> URL? {
        guard playsOwn, let key = key(url) else { return nil }
        lock.lock()
        let known = loadedByApp.contains(key)
        lock.unlock()
        return known ? replacement(for: url) : nil
    }

    private static func key(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return host + url.path
    }

    /// Where to load `url` from instead; nil when it is not an HLS stream of the app. Any thread.
    private static func replacement(for url: URL) -> URL? {
        guard let base, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.path.lowercased().hasSuffix(".m3u8"), url.fragment != "scout" else { return nil }
        if isScouts(url) { return nil }
        let original = url.absoluteString
        let encoded = Data(original.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: "\(base.absoluteString)/\(number(of: url))/master.m3u8?u=\(encoded)")
    }

    /// The short name of the app's stream that `url` stands for; nil when `url` is not a replacement. Any thread.
    static func name(for url: URL) -> String? {
        guard isScouts(url), let n = url.pathComponents.dropLast().last.flatMap(Int.init) else { return nil }
        lock.lock(); defer { lock.unlock() }
        return names.indices.contains(n - 1) ? names[n - 1] : nil
    }

    private static func isScouts(_ url: URL) -> Bool {
        guard let base else { return false }
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        return ["127.0.0.1", "localhost"].contains(url.host?.lowercased()) && port == base.port
    }

    /// The same for the same URL, so a retry asks for the same stream again.
    private static func number(of url: URL) -> Int {
        lock.lock(); defer { lock.unlock() }
        if let known = numbers[url.absoluteString] { return known }
        names.append(PlayerRules.shortURL(url))
        numbers[url.absoluteString] = names.count
        return names.count
    }
}
#else
enum PlayerSwap {
    static func requestURL(for url: URL) -> URL? { nil }
    static func install(base: URL, playsOwn: Bool) -> [String: String] { ["AVURLAsset": "skipped: no UIKit"] }
}
#endif

import Foundation
#if canImport(UIKit)
import AVFoundation
import ObjectiveC
import UITest

/// Sends the app's HLS streams to SCOUT, which answers with the video the test asks for, or with a failure.
/// Installed only in launches with `SCOUT_PLAYER_SWAP`, whose value is where SCOUT answers.
enum PlayerSwap {
    private static var base: URL?
    private static let lock = NSLock()
    private static var numbers: [String: Int] = [:]
    /// Of the app's streams, by number from 1: host and last path component only.
    private static var names: [String] = []

    /// Before the app makes its first asset. Every way to make an `AVURLAsset`, subclasses included, ends here.
    static func install(base: URL) -> [String: String] {
        self.base = base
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
                guard let new = asked.flatMap({ replacement(for: $0 as URL) }) else { return original(me, sel, url, options) }
                return withExtendedLifetime(new as NSURL) { original(me, sel, Unmanaged.passUnretained($0).toOpaque(), options) }
            }
            return imp_implementationWithBlock(block)
        }]
    }

    /// Where to load `url` from instead; nil when it is not an HLS stream of the app. Any thread.
    static func replacement(for url: URL) -> URL? {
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
    static func install(base: URL) -> [String: String] { ["AVURLAsset": "skipped: no UIKit"] }
}
#endif

import Foundation
#if canImport(UIKit)
import AVFoundation
import ObjectiveC

/// Finds the app's players, in every launch, by numbering them without keeping them alive. Nothing is observed or
/// read here: that is `PlayerReader`, and only once it has started.
enum PlayerHook {
    static let players = WeakTable<AVPlayer>()
    static let layers = WeakTable<AVPlayerLayer>()

    private static let lock = NSLock()
    private static var seen: ((_ id: Int, _ initialized: Bool) -> Void)?

    /// Calls back on the calling thread each time a hook meets a player; `initialized` is false inside its `init`.
    static func onSeen(_ callback: @escaping (_ id: Int, _ initialized: Bool) -> Void) {
        lock.lock(); defer { lock.unlock() }
        seen = callback
    }

    private static func met(_ player: AVPlayer, initialized: Bool = true) {
        let id = players.add(player)
        lock.lock()
        let callback = seen
        lock.unlock()
        callback?(id, initialized)
    }

    static func install() -> [String: String] {
        var status: [String: String] = [:]

        status["AVPlayerLayer.setPlayer:"] = swizzle(
            className: "AVPlayerLayer", selector: "setPlayer:", classMethod: false, argCount: 3
        ) { orig in
            typealias F = @convention(c) (AVPlayerLayer, Selector, AVPlayer?) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("setPlayer:")
            let block: @convention(block) (AVPlayerLayer, AVPlayer?) -> Void = { layer, player in
                if let player {
                    _ = layers.add(layer)
                    met(player)
                }
                original(layer, sel, player)
            }
            return imp_implementationWithBlock(block)
        }

        // Plain pointers: `init` takes over one reference and returns another, which ARC must not touch.
        status["AVPlayer.initWithPlayerItem:"] = swizzle(
            className: "AVPlayer", selector: "initWithPlayerItem:", classMethod: false, argCount: 3
        ) { orig in
            typealias F = @convention(c) (UnsafeRawPointer, Selector, UnsafeRawPointer?) -> UnsafeRawPointer?
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("initWithPlayerItem:")
            let block: @convention(block) (UnsafeRawPointer, UnsafeRawPointer?) -> UnsafeRawPointer? = { me, item in
                let result = original(me, sel, item)
                if let result { met(Unmanaged<AVPlayer>.fromOpaque(result).takeUnretainedValue(), initialized: false) }
                return result
            }
            return imp_implementationWithBlock(block)
        }

        status["AVPlayer.replaceCurrentItemWithPlayerItem:"] = swizzle(
            className: "AVPlayer", selector: "replaceCurrentItemWithPlayerItem:", classMethod: false, argCount: 3
        ) { orig in
            typealias F = @convention(c) (AVPlayer, Selector, AVPlayerItem?) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("replaceCurrentItemWithPlayerItem:")
            let block: @convention(block) (AVPlayer, AVPlayerItem?) -> Void = { player, item in
                // An app may take the item away in `deinit`, when a weak reference to the player can no longer be made.
                if item != nil { met(player) }
                original(player, sel, item)
            }
            return imp_implementationWithBlock(block)
        }

        status["AVPlayer.play"] = swizzle(
            className: "AVPlayer", selector: "play", classMethod: false, argCount: 2
        ) { orig in
            typealias F = @convention(c) (AVPlayer, Selector) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("play")
            let block: @convention(block) (AVPlayer) -> Void = { player in
                met(player)
                original(player, sel)
            }
            return imp_implementationWithBlock(block)
        }
        return status
    }
}

/// Numbers objects without keeping them alive. Any thread. Numbers are never used twice.
/// The object's last reference may be the one `live` or `subscript` hands out, and its `deinit` may call back into a
/// hook, so weak references are only read outside the lock.
final class WeakTable<T: NSObject> {
    private final class Entry {
        weak var object: T?
        init(_ object: T) { self.object = object }
    }

    /// Kept by the object, so its row goes when the object does.
    private final class Mark {
        let id: Int
        let table: WeakTable
        init(id: Int, table: WeakTable) { self.id = id; self.table = table }
        deinit { table.remove(id) }
    }

    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]
    private var nextId = 1
    private var key: UnsafeRawPointer { UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()) }

    func add(_ object: T) -> Int {
        lock.lock(); defer { lock.unlock() }
        if let mark = objc_getAssociatedObject(object, key) as? Mark { return mark.id }
        let id = nextId
        nextId += 1
        entries[id] = Entry(object)
        objc_setAssociatedObject(object, key, Mark(id: id, table: self), .OBJC_ASSOCIATION_RETAIN)
        return id
    }

    subscript(id: Int) -> T? {
        lock.lock()
        let entry = entries[id]
        lock.unlock()
        return entry?.object
    }

    var live: [(id: Int, object: T)] {
        lock.lock()
        let entries = entries
        lock.unlock()
        return entries.sorted { $0.key < $1.key }.compactMap { id, entry in entry.object.map { (id, $0) } }
    }

    private func remove(_ id: Int) {
        lock.lock(); defer { lock.unlock() }
        entries[id] = nil
    }
}
#else
enum PlayerHook {
    static func install() -> [String: String] { ["AVPlayer": "skipped: no UIKit"] }
}
#endif

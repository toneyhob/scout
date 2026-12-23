import Foundation
import Shared
import UITest
#if canImport(UIKit)
import AVFoundation
import ObjectiveC
import UIKit

/// Says what the app's players do: events as they happen (`player.event`), and samples of the main player when asked
/// (`cmd.player.state`). Only reads. Everything is on the main thread unless noted.
final class PlayerReader {
    static let shared = PlayerReader()

    private static let interval = DispatchTimeInterval.milliseconds(250)
    private static let sampleCap = 2400  // 10 minutes

    private var timer: DispatchSourceTimer?
    private var watches: [Int: PlayerWatch] = [:]
    /// Of the main player at each time. Kept after a reply: the Host asks again when a reply comes too late.
    private var samples: [PlayerSample] = []

    /// From the start of the process (`SCOUT_PLAYER`), or later when the Host asks.
    func start() {
        guard timer == nil else { return }
        observeItems()
        PlayerHook.onSeen { [self] id, initialized in
            if initialized, Thread.isMainThread { watch(id) } else { DispatchQueue.main.async { self.watch(id) } }
        }
        for (id, _) in PlayerHook.players.live { watch(id) }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(20))
        timer.setEventHandler { [self] in sample() }
        timer.resume()
        self.timer = timer
    }

    /// Answers `cmd.player.state` with the samples after `after`, or with all of them.
    func report(reqId: String, after: Double?) {
        let found = samples.filter { $0.ts > after ?? -.infinity }
        DispatchQueue.global(qos: .userInitiated).async {
            Probe.shared.emit("player.state", ["reqId": reqId, "samples": InputHook.json(found)])
        }
    }

    // MARK: Events

    private func watch(_ id: Int) {
        guard watches[id] == nil, let player = PlayerHook.players[id] else { return }
        let watch = PlayerWatch(id: id)
        watches[id] = watch
        // Any thread. Observed rather than hooked: a subclass or a queue changes items without calling a hook.
        watch.token = player.observe(\.currentItem, options: .initial) { [weak self, weak watch] player, _ in
            guard let self, let watch, let item = player.currentItem else { return }
            let itemWatch = ItemWatch.watch(item, of: watch)
            onMain {
                watch.lastItem = itemWatch.id
                self.loaded(itemWatch)
            }
        }
    }

    /// The one place that reports a load; everything else about an item comes after it.
    private func loaded(_ watch: ItemWatch) {
        guard !watch.loaded else { return }
        watch.loaded = true
        emit(PlayerEvent(ts: watch.loadedAt, player: watch.player.id, main: false, kind: .load, name: watch.name),
             of: watch.player)
        watch.token = watch.item?.observe(\.status, options: .initial) { [weak self, weak watch] item, _ in
            guard let self, let watch, item.status == .failed else { return }
            failed(watch, item: item, error: item.error)
        }
    }

    /// Any thread.
    private func observeItems() {
        func observe(_ name: Notification.Name, _ body: @escaping (ItemWatch, AVPlayerItem, Notification) -> Void) {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                guard let item = note.object as? AVPlayerItem, let watch = ItemWatch.existing(for: item) else { return }
                body(watch, item, note)
            }
        }
        observe(.AVPlayerItemPlaybackStalled) { [self] watch, _, _ in
            let ts = now()
            onMain { self.happened(.stall, to: watch, at: ts) }
        }
        observe(.AVPlayerItemDidPlayToEndTime) { [self] watch, item, _ in
            let ts = now(), end = seconds(item.currentTime()), duration = seconds(item.duration)
            onMain {
                watch.player.end = end.map { PlayerWatch.End(item: watch.id, position: $0, duration: duration) }
                self.happened(.ended, to: watch, at: ts)
            }
        }
        observe(.AVPlayerItemFailedToPlayToEndTime) { [self] watch, item, note in
            failed(watch, item: item, error: note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
        }
    }

    private func happened(_ kind: PlayerEvent.Kind, to watch: ItemWatch, at ts: Double) {
        loaded(watch)
        emit(PlayerEvent(ts: ts, player: watch.player.id, main: false, kind: kind), of: watch.player)
    }

    /// Any thread. An item fails once, however many ways it is told.
    private func failed(_ watch: ItemWatch, item: AVPlayerItem, error: Error?) {
        let error = error as NSError?
        let http = item.errorLog()?.events.reversed().lazy
            .compactMap { $0.errorComment.flatMap(PlayerRules.httpStatus(in:)) }.first
        // A message must not carry a stream URL, which may hold a token.
        let message = error?.localizedDescription
            .replacingOccurrences(of: #"\S+://\S+"#, with: "…", options: .regularExpression)
        let event = PlayerEvent(ts: now(), player: watch.player.id, main: false, kind: .error, name: watch.name,
                                domain: error?.domain, code: error?.code, http: http, message: message)
        onMain { [self] in
            guard !watch.failed else { return }
            watch.failed = true
            loaded(watch)
            emit(event, of: watch.player)
        }
    }

    private func emit(_ event: PlayerEvent, of watch: PlayerWatch) {
        findMain()
        send(event, main: watch.isMain)
    }

    private func send(_ event: PlayerEvent, main: Bool) {
        var event = event
        event.main = main
        // Kept by the transport until the Host has said hello, and sent once.
        guard case .object(let data)? = InputHook.json(event) else { return }
        Probe.shared.emit("player.event", data)
    }

    // MARK: Samples

    private func sample() {
        let live = PlayerHook.players.live
        let ids = Set(live.map(\.id))
        watches = watches.filter { ids.contains($0.key) }
        let rects = videoRects()
        var new: [(PlayerWatch, PlayerSample)] = []
        for (id, player) in live {
            watch(id)
            guard let watch = watches[id] else { continue }
            updateItem(of: watch, player: player)
            let ts = now()
            if player.timeControlStatus == .playing { watch.lastPlayed = ts }
            new.append((watch, PlayerSample(ts: ts, player: id, item: watch.item?.id ?? watch.endWithoutItem?.item,
                                            state: state(of: player, watch, rect: rects[id], players: live.count))))
        }
        findMain()
        for (watch, sample) in new {
            // The tracks of a new item become known after a while. That is not a change of audio or subtitles.
            let known = watch.knewTracks && watch.last?.item == sample.item
            for event in PlayerRules.changes(from: watch.last, to: sample)
            where known || (event.kind != .audio && event.kind != .subtitle) {
                send(event, main: watch.isMain)
            }
            watch.last = sample
            watch.knewTracks = watch.item?.tracks != nil
            if watch.isMain { samples.append(sample) }
        }
        if samples.count > Self.sampleCap { samples.removeFirst(samples.count - Self.sampleCap) }
    }

    private func updateItem(of watch: PlayerWatch, player: AVPlayer) {
        let current = player.currentItem.map { ItemWatch.watch($0, of: watch) }
        if watch.item !== current {
            watch.item?.detach()
            watch.item = current
        }
        guard let current else { return }
        loaded(current)
        current.attach()
    }

    private func state(of player: AVPlayer, _ watch: PlayerWatch, rect: PlayerRect?, players: Int) -> PlayerState {
        let rate = Double(player.rate)
        var state = PlayerState(status: PlayerStatus.none, position: 0, rate: rate.isFinite ? rate : 0,
                                muted: player.isMuted, players: players, tracksKnown: false)
        guard let current = watch.item, let item = current.item else {
            guard let end = watch.endWithoutItem else { return state }
            // As it was last seen, tracks included.
            if let last = watch.last, last.item == end.item { state = last.state }
            state.status = .ended
            state.position = end.position
            state.duration = end.duration
            state.rate = 0
            state.muted = player.isMuted
            state.subtitleText = nil
            state.videoRect = rect
            state.players = players
            return state
        }
        // Without a time of its own, the player is still where it was. Not asked while the item loads: `currentTime`
        // then blocks the app's main thread, for 0.2 s in a trial.
        state.position = (item.status == .readyToPlay ? seconds(player.currentTime()) : nil)
            ?? (watch.last?.item == current.id ? watch.last?.state.position : nil) ?? 0
        state.status = current.status(of: player, item: item, position: state.position)
        state.duration = seconds(item.duration)
        if let tracks = current.tracks {
            state.tracksKnown = true
            state.audio = tracks.audio?.selected(in: item)
            state.audioOptions = tracks.audio?.options ?? []
            state.subtitle = tracks.subtitles?.selected(in: item)
            state.subtitleOptions = tracks.subtitles?.options ?? []
            state.maxHeight = tracks.maxHeight
            if state.subtitle == nil { current.text = nil }
        }
        state.subtitleText = current.text
        state.videoHeight = lines(item.presentationSize.height)
        current.readAccessLog()
        state.stalls = current.stalls
        state.droppedFrames = current.droppedFrames
        state.bitrate = current.bitrate
        state.videoRect = state.status == .failed ? nil : rect
        return state
    }

    // MARK: Main player

    /// Marks the players that live; one that is gone stays what it was.
    private func findMain() {
        var areas: [Int: Double] = [:]
        for (_, layer) in PlayerHook.layers.live {
            guard let player = layer.player, let rect = visible(layer.bounds, in: layer) else { continue }
            areas[PlayerHook.players.add(player), default: 0] += rect.width * rect.height
        }
        let main = PlayerRules.main(PlayerHook.players.live.map { id, player in
            PlayerCandidate(id: id, visibleArea: areas[id] ?? 0, lastPlayed: watches[id]?.lastPlayed,
                            hasItem: player.currentItem != nil)
        })
        for (id, watch) in watches where PlayerHook.players[id] != nil { watch.isMain = id == main }
    }

    /// Where each player's picture is, in screen points: its largest one, when it has several layers.
    private func videoRects() -> [Int: PlayerRect] {
        var rects: [Int: PlayerRect] = [:]
        for (_, layer) in PlayerHook.layers.live where layer.isReadyForDisplay {
            guard let player = layer.player, let rect = visible(layer.videoRect, in: layer) else { continue }
            let id = PlayerHook.players.add(player)
            if let other = rects[id], other.width * other.height >= rect.width * rect.height { continue }
            rects[id] = PlayerRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        }
        return rects
    }

    /// The part of `rect` that is on screen, in screen points. Views on top are not taken into account.
    private func visible(_ rect: CGRect, in layer: CALayer) -> CGRect? {
        var rect = rect, layer = layer
        while !layer.isHidden, layer.opacity > 0.01 {
            if layer.masksToBounds { rect = rect.intersection(layer.bounds) }
            guard !rect.isEmpty, [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { return nil }
            if let window = layer.delegate as? UIWindow {
                guard let screen = window.windowScene?.screen else { return nil }
                rect = window.convert(rect, to: screen.coordinateSpace).intersection(screen.bounds)
                return rect.isEmpty ? nil : rect
            }
            guard let parent = layer.superlayer else { return nil }
            rect = layer.convert(rect, to: parent)
            layer = parent
        }
        return nil
    }
}

/// What is known of one player. It does not refer to the player, so it can outlive it.
private final class PlayerWatch {
    let id: Int
    var token: NSKeyValueObservation?
    weak var item: ItemWatch?
    var isMain = false
    var lastPlayed: Double?
    var last: PlayerSample?
    /// The item that last played to its end, and where that was.
    var end: End?
    /// The item that was its current one last. It may have been that before.
    var lastItem: Int?
    /// The item's tracks were known at `last`.
    var knewTracks = false

    init(id: Int) { self.id = id }

    struct End {
        var item: Int
        var position: Double
        var duration: Double?
    }

    /// A queue drops its last item when that ends. The player has still ended, until a new item comes.
    var endWithoutItem: End? { item == nil && end?.item == lastItem ? end : nil }
}

/// What is known of one item in one player. The item owns it, so the observers go with the item.
private final class ItemWatch: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    struct Tracks {
        var audio: Group?
        var subtitles: Group?
        var maxHeight: Int?
    }

    struct Group {
        let group: AVMediaSelectionGroup
        let options: [PlayerOption]

        init(_ group: AVMediaSelectionGroup) {
            self.group = group
            options = group.options.map(Self.option)
        }

        func selected(in item: AVPlayerItem) -> PlayerOption? {
            item.currentMediaSelection.selectedMediaOption(in: group).map(Self.option)
        }

        private static func option(_ option: AVMediaSelectionOption) -> PlayerOption {
            PlayerOption(name: option.displayName, language: option.extendedLanguageTag)
        }
    }

    let id: Int
    let player: PlayerWatch
    let name: String?
    let loadedAt = now()
    private(set) weak var item: AVPlayerItem?
    var token: NSKeyValueObservation?
    var loaded = false
    var failed = false
    var text: String?
    private(set) var tracks: Tracks?
    private(set) var stalls = 0
    private(set) var droppedFrames = 0
    private(set) var bitrate: Double?
    private var needsTracks = true
    private var askedForTracks = -Double.infinity
    private var hasPlayed = false
    private var output: AVPlayerItemLegibleOutput?
    private var readings = 0

    private static let lock = NSLock()
    private static var key: UInt8 = 0
    private static var nextId = 1

    private init(id: Int, item: AVPlayerItem, player: PlayerWatch, name: String?) {
        self.id = id
        self.item = item
        self.player = player
        self.name = name
    }

    /// Any thread. A new one when the item is new to the player.
    static func watch(_ item: AVPlayerItem, of player: PlayerWatch) -> ItemWatch {
        if let known = existing(for: item), known.player === player { return known }
        // Before the lock: AVFoundation may take locks of its own.
        let name = (item.asset as? AVURLAsset).map { PlayerSwap.name(for: $0.url) ?? PlayerRules.shortURL($0.url) }
        lock.lock(); defer { lock.unlock() }
        let old = existing(for: item)
        if let old, old.player === player { return old }
        let new = ItemWatch(id: nextId, item: item, player: player, name: name)
        nextId += 1
        objc_setAssociatedObject(item, &key, new, .OBJC_ASSOCIATION_RETAIN)
        // Also keeps the old one until the lock is free.
        if let old { DispatchQueue.main.async { old.detach() } }
        return new
    }

    static func existing(for item: AVPlayerItem) -> ItemWatch? {
        objc_getAssociatedObject(item, &key) as? ItemWatch
    }

    // MARK: While it is the player's current item

    func attach() {
        guard let item else { return }
        if output == nil {
            let output = AVPlayerItemLegibleOutput()
            output.suppressesPlayerRendering = false
            output.setDelegate(self, queue: .main)
            item.add(output)
            self.output = output
        }
        // Asked for only once the item is ready, when they are known already and nothing more is downloaded.
        if item.status == .readyToPlay, needsTracks, now() - askedForTracks >= 1 {
            needsTracks = false
            askedForTracks = now()
            let asset = item.asset
            Task { [weak self] in
                do {
                    let audio = try await asset.loadMediaSelectionGroup(for: .audible)
                    let subtitles = try await asset.loadMediaSelectionGroup(for: .legible)
                    let variants = try await (asset as? AVURLAsset)?.load(.variants) ?? []
                    let tallest = variants.compactMap { $0.videoAttributes?.presentationSize.height }.max()
                    let tracks = Tracks(audio: audio.map(Group.init), subtitles: subtitles.map(Group.init),
                                        maxHeight: tallest.flatMap(lines))
                    await MainActor.run { [weak self] in self?.tracks = tracks }
                } catch {
                    // Still unknown, which is not the same as none: asked again a second after this try began.
                    await MainActor.run { [weak self] in self?.needsTracks = true }
                }
            }
        }
    }

    func detach() {
        if let output { item?.remove(output) }
        output = nil
        text = nil
    }

    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let shown = strings.map(\.string).filter { !$0.isEmpty }.joined(separator: "\n")
        text = shown.isEmpty ? nil : shown
    }

    func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) { text = nil }

    func status(of player: AVPlayer, item: AVPlayerItem, position: Double) -> PlayerStatus {
        if item.status == .failed || player.status == .failed { return .failed }
        if item.status != .readyToPlay { return .loading }
        if let end = self.player.end, end.item == id {
            if abs(position - end.position) < 0.5 { return .ended }
            self.player.end = nil
        }
        switch player.timeControlStatus {
        case .playing:
            hasPlayed = true
            return .playing
        case .waitingToPlayAtSpecifiedRate:
            return hasPlayed ? .buffering : .loading
        default:
            return .paused
        }
    }

    /// Once a second, since each reading copies the whole log, and not while the item loads, when it blocks.
    func readAccessLog() {
        guard let item, item.status == .readyToPlay else { return }
        defer { readings += 1 }
        guard readings % 4 == 0, let events = item.accessLog()?.events, let last = events.last else { return }
        // Negative means unknown.
        stalls = events.reduce(0) { $0 + max($1.numberOfStalls, 0) }
        droppedFrames = events.reduce(0) { $0 + max($1.numberOfDroppedVideoFrames, 0) }
        bitrate = last.indicatedBitrate.isFinite && last.indicatedBitrate > 0 ? last.indicatedBitrate : nil
    }
}

/// The clock of every probe message.
private func now() -> Double { Date().timeIntervalSince1970 }

private func onMain(_ body: @escaping () -> Void) {
    if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
}

/// Nil for a time that is unknown or endless.
private func seconds(_ time: CMTime) -> Double? {
    let value = CMTimeGetSeconds(time)
    return value.isFinite ? value : nil
}

private func lines(_ height: CGFloat) -> Int? {
    height.isFinite && height >= 1 && height < 100_000 ? Int(height.rounded()) : nil
}
#else
final class PlayerReader {
    static let shared = PlayerReader()
    func start() {}
    func report(reqId: String, after: Double?) {}
}
#endif

import Foundation
import UITest

/// What the app still has pending, as the probe counts it (`idle.report`).
struct IdleReport: Sendable, Equatable {
    var timers: Int
    var animations: Int
    var loads: Int
    /// False when the probe did not reply in time; that counts as busy.
    var answered: Bool = true

    var isIdle: Bool { answered && timers == 0 && animations == 0 && loads == 0 }

    static let noAnswer = IdleReport(timers: 0, animations: 0, loads: 0, answered: false)
}

/// What the Settler reads from the Hub.
protocol SettleSignals: PlayerSource {
    func inFlight(udid: String, ignoring: [String]) async -> Int
    func lastFocusChange(udid: String) async -> Double?
    /// Loads whose URL contains an `ignoring` substring do not count (the test's `waitIgnore`).
    func idleReport(udid: String, bundleId: String, horizon: Double, ignoring: [String]) async -> IdleReport?
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot?
}

extension Hub: SettleSignals {
    func idleReport(udid: String, bundleId: String, horizon: Double, ignoring: [String]) async -> IdleReport? {
        await idleReport(udid: udid, bundleId: bundleId, horizon: horizon, ignoring: ignoring, timeout: .milliseconds(500))
    }
}

struct SettleResult: Sendable, Equatable {
    var settled: Bool
    var reason: SettleReason?
    /// Unix seconds when two frames, or the elements around a playing video, matched; nil when the step did not settle.
    var settledAt: Double?
    /// `url` holds the last captured frame.
    var image: Bool
    /// A stop ended the wait before the screen settled.
    var stopped = false
    /// Where the video was on the kept frame, playing or not; nil without a frame.
    var videoRect: PlayerRect?
    /// The screen settled while a video played on it.
    var overVideo = false
}

/// Waits until the app is idle, then until two frames taken at least `stableFor` apart match. While a video plays on
/// screen its frames never do; then two readings of the screen's elements, as far apart, are enough.
struct Settler: Sendable {
    let signals: SettleSignals
    let shots: Screenshotter
    let now: @Sendable () -> Double
    let match: @Sendable (URL, URL) -> Bool
    let sleep: @Sendable (Duration) async throws -> Void

    init(signals: SettleSignals, shots: Screenshotter,
         now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
         match: @escaping @Sendable (URL, URL) -> Bool = Snapshot.framesMatch,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.signals = signals
        self.shots = shots
        self.now = now
        self.match = match
        self.sleep = sleep
    }

    /// Where the frames of a running settle are kept. Set once at start.
    nonisolated(unsafe) static var scratchRoot = FileManager.default.temporaryDirectory

    private static let poll = Duration.milliseconds(50)
    /// How often a recording takes a frame while the app is busy.
    static let busyFrameEvery = 0.5
    /// The oldest player sample that still says what is on screen; the probe takes one every 0.25 s.
    private static let playerAge = 0.5

    /// A captured frame and what was read right after it.
    private struct Frame {
        var slot: Int
        var at: Double
        var videoRect: PlayerRect?
        /// Read only while a video plays on screen.
        var elements: AXSnapshot?
        /// When the elements had been read.
        var elementsAt = 0.0
    }

    /// Settles the screen of `bundleId` on `udid`. The last frame is left at `url` (when given), also
    /// when the step did not settle by `deadline` or the task was cancelled. A step that did not settle also
    /// leaves the frame taken before it at `prev` (when given); a settled one leaves nothing there.
    /// `isStopped` ends the wait early, as a step that did not settle; at most one frame is taken after it.
    func settledFrame(udid: String, bundleId: String, to url: URL?, prev: URL? = nil, after: Double, deadline: Double,
                      settings: TestSettings, busyFrames: Bool = false,
                      isStopped: @Sendable () async -> Bool = { false }) async -> SettleResult {
        let fm = FileManager.default
        let scratch = Self.scratchRoot.appendingPathComponent("scout-settle-\(UUID().uuidString)")
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        let slots = [scratch.appendingPathComponent("a.png"), scratch.appendingPathComponent("b.png")]

        var last: Frame?
        // The slot holding the frame taken before `last`, while that frame still exists.
        var older: Int?
        var cleared = false
        var settledAt: Double?
        var playing = false
        // The previous frame is kept across a busy spell, but the next one is taken `stableFor` after the gate clears again.
        var wasBusy = false
        var gateClearedAt = 0.0

        var stopped = false

        // A probe that does not answer costs a whole timeout, so neither is asked again in this settle.
        var playerAnswers = true
        var elementsAnswer = true
        /// The main player as it is now; nil when there is none or it cannot be read.
        func readPlayer() async -> PlayerState? {
            guard playerAnswers else { return nil }
            let t = now()
            guard case .window(let w) = await signals.playerReading(udid: udid, bundleId: bundleId,
                                                                    from: t - Self.playerAge, to: t) else {
                playerAnswers = false
                return nil
            }
            // The window can fall back on an older sample, of a player that has gone since.
            return w.samples.last { $0.ts >= t - Self.playerAge }?.state
        }
        func readElements() async -> AXSnapshot? {
            guard elementsAnswer, !Task.isCancelled, now() < deadline, !(await isStopped()) else { return nil }
            let elements = await signals.axSnapshot(udid: udid, bundleId: bundleId)
            elementsAnswer = elements != nil
            return elements
        }

        while !Task.isCancelled, now() < deadline {
            stopped = await isStopped()
            if stopped { break }
            guard await gateClear(udid: udid, bundleId: bundleId, after: after, settings: settings) else {
                wasBusy = true
                // Recording: a press can end the wait at any moment, so keep a recent frame while the app is busy.
                if busyFrames, url != nil, now() - (last?.at ?? -.infinity) >= Self.busyFrameEvery {
                    let slot = last.map { 1 - $0.slot } ?? 0
                    let at = now()
                    if await capture(udid: udid, to: slots[slot]) {
                        older = last?.slot
                        last = Frame(slot: slot, at: at, videoRect: await readPlayer()?.videoRect)
                    }
                    continue
                }
                try? await sleep(Self.poll)
                continue
            }
            if wasBusy { gateClearedAt = now(); wasBusy = false }
            cleared = true
            if let last {
                let next = min(max(last.at, last.elementsAt, gateClearedAt) + settings.stableFor, deadline)
                while !Task.isCancelled, !stopped, now() < next {
                    // In parts, so a stop does not wait for the whole of a long `stableFor`.
                    try? await sleep(.seconds(min(next - now(), 0.3)))
                    stopped = await isStopped()
                }
                if stopped || Task.isCancelled || now() >= deadline { break }
                guard await gateClear(udid: udid, bundleId: bundleId, after: after, settings: settings) else {
                    wasBusy = true
                    try? await sleep(Self.poll)
                    continue
                }
            }
            let slot = last.map { 1 - $0.slot } ?? 0
            let at = now()
            guard await capture(udid: udid, to: slots[slot]) else {
                older = nil
                try? await sleep(Self.poll)
                continue
            }
            older = last?.slot
            var frame = Frame(slot: slot, at: at)
            if let last, match(slots[last.slot], slots[slot]) { settledAt = now() }
            // After the comparison, so an app without a player settles at the same time as ever.
            let player = await readPlayer()
            frame.videoRect = player?.videoRect
            playing = player.map { $0.status == .playing && $0.videoRect != nil } ?? false
            if settledAt == nil, playing, let elements = await readElements() {
                frame.elements = elements
                frame.elementsAt = now()
                if let last, let before = last.elements, last.videoRect == frame.videoRect,
                   ElementSettle.same(before, elements) { settledAt = now() }
            }
            last = frame
            if settledAt != nil { break }
        }

        // Only a caller that keeps the frame needs one taken now.
        if url != nil, last == nil, await capture(udid: udid, to: slots[0]) {
            last = Frame(slot: 0, at: now(), videoRect: await readPlayer()?.videoRect)
        }
        // One frame is no comparison; take a second at once, without the `stableFor` wait. Not after a cancel:
        // recording cancels when QA presses the next button, and a frame taken now would show the next screen.
        if prev != nil, url != nil, settledAt == nil, older == nil, !Task.isCancelled, !stopped, let only = last {
            let slot = 1 - only.slot
            if await capture(udid: udid, to: slots[slot]) {
                older = only.slot
                last = Frame(slot: slot, at: now(), videoRect: await readPlayer()?.videoRect)
            }
        }
        if let prev {
            try? fm.removeItem(at: prev)
            if settledAt == nil, let older { try? fm.moveItem(at: slots[older], to: prev) }
        }
        var image = false
        if let url, let last {
            try? fm.removeItem(at: url)
            image = (try? fm.moveItem(at: slots[last.slot], to: url)) != nil
        }
        let videoRect = image ? last?.videoRect : nil
        if let settledAt {
            return SettleResult(settled: true, reason: nil, settledAt: settledAt, image: image, videoRect: videoRect,
                                overVideo: playing)
        }
        return SettleResult(settled: false, reason: cleared ? .screenMoving : .appBusy, settledAt: nil, image: image,
                            stopped: stopped, videoRect: videoRect)
    }

    /// Whether the app looks idle now, `quiet` after its last focus change and `after`.
    func gateClear(udid: String, bundleId: String, after: Double, settings: TestSettings) async -> Bool {
        guard await signals.inFlight(udid: udid, ignoring: settings.waitIgnore) == 0 else { return false }
        let focus = await signals.lastFocusChange(udid: udid) ?? 0
        guard now() - max(focus, after) >= settings.quiet else { return false }
        guard let report = await signals.idleReport(udid: udid, bundleId: bundleId, horizon: settings.idleHorizon,
                                                       ignoring: settings.waitIgnore) else {
            return true
        }
        return report.isIdle
    }

    private func capture(udid: String, to url: URL) async -> Bool {
        try? FileManager.default.removeItem(at: url)
        do { try await shots.capture(udid: udid, to: url) } catch { return false }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return size > 0
    }
}

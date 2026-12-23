import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
import UITest
@testable import Host

/// Writes `frames[i]` as a one-byte file on the i-th call (the last one repeats); throws on the 1-based calls in `failOn`.
final class FrameShots: Screenshotter, @unchecked Sendable {
    private let lock = NSLock()
    private let frames: [UInt8]
    private let failOn: Set<Int>
    private var _times: [Double] = []
    /// Runs in each capture. Set before settling.
    var onCapture: (@Sendable () async -> Void)?
    init(frames: [UInt8], failOn: Set<Int> = []) {
        self.frames = frames
        self.failOn = failOn
    }
    var calls: Int { lock.withLock { _times.count } }
    var times: [Double] { lock.withLock { _times } }
    func capture(udid: String, to url: URL) async throws {
        let n = lock.withLock { () -> Int in
            _times.append(Date().timeIntervalSince1970)
            return _times.count
        }
        await onCapture?()
        if failOn.contains(n) { throw NSError(domain: "test", code: 1) }
        try Data([frames[min(n - 1, frames.count - 1)]]).write(to: url)
    }
}

/// Scripted settle signals: `idle` answers in order (the last repeats) unless `idleFn` is set.
final class FakeSettleSignals: SettleSignals, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [IdleReport?]
    private var asked = 0
    private var _inFlight = 0
    private var _focusTime: Double?
    private var _idleFn: (@Sendable () -> IdleReport?)?
    private var _ignored: [[String]] = []
    /// The ignore list of every idle question.
    var ignored: [[String]] { lock.withLock { _ignored } }
    var idleFn: (@Sendable () -> IdleReport?)? {
        get { lock.withLock { _idleFn } }
        set { lock.withLock { _idleFn = newValue } }
    }

    init(idle: [IdleReport?] = [IdleReport(timers: 0, animations: 0, loads: 0)]) { script = idle }

    func set(inFlight: Int) { lock.withLock { _inFlight = inFlight } }
    func set(focusTime: Double?) { lock.withLock { _focusTime = focusTime } }

    /// What each reading of the players and of the elements gives, with its 1-based number. Set before settling.
    var player: @Sendable (Int, _ to: Double) async -> PlayerReading = { _, _ in .outOfDate }
    var elements: @Sendable (Int) async -> AXSnapshot? = { _ in nil }
    private var _playerReads = 0, _elementReads = 0
    var playerReads: Int { lock.withLock { _playerReads } }
    var elementReads: Int { lock.withLock { _elementReads } }
    /// Names every question except those about the player, in order. Set before settling.
    var log: (@Sendable (String) -> Void)?

    func playerReading(udid: String, bundleId: String, from: Double, to: Double) async -> PlayerReading {
        await player(lock.withLock { _playerReads += 1; return _playerReads }, to)
    }
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot? {
        log?("elements")
        return await elements(lock.withLock { _elementReads += 1; return _elementReads })
    }
    func inFlight(udid: String, ignoring: [String]) async -> Int {
        log?("network")
        return lock.withLock { _inFlight }
    }
    func lastFocusChange(udid: String) async -> Double? {
        log?("focus")
        return lock.withLock { _focusTime }
    }
    func idleReport(udid: String, bundleId: String, horizon: Double, ignoring: [String]) async -> IdleReport? {
        log?("idle")
        lock.withLock { _ignored.append(ignoring) }
        if let idleFn { return idleFn() }
        return lock.withLock {
            defer { asked += 1 }
            return script[min(asked, script.count - 1)]
        }
    }
}

final class SettleTests: XCTestCase {
    private var url: URL!
    private var shots: FrameShots!
    private var signals: FakeSettleSignals!
    private let s = TestSettings(stepTimeout: 1, quiet: 0.02, stableFor: 0.1, idleHorizon: 1.5)

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("settle-\(UUID().uuidString).png")
        signals = FakeSettleSignals()
    }

    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    private func clock() -> Double { Date().timeIntervalSince1970 }

    private func settle(frames: [UInt8], failOn: Set<Int> = [], idle: [IdleReport?]? = nil,
                        deadline: Double = 1, prev: URL? = nil, busyFrames: Bool = false) async -> SettleResult {
        shots = FrameShots(frames: frames, failOn: failOn)
        if let idle { signals = FakeSettleSignals(idle: idle) }
        let settler = Settler(signals: signals, shots: shots,
                              match: { (try? Data(contentsOf: $0)) == (try? Data(contentsOf: $1)) })
        return await settler.settledFrame(udid: "U", bundleId: "b", to: url, prev: prev, after: clock(),
                                          deadline: clock() + deadline, settings: s, busyFrames: busyFrames)
    }

    func testSettlesWhenIdleAndTwoFramesMatch() async throws {
        let r = await settle(frames: [1, 1], idle: [IdleReport(timers: 0, animations: 0, loads: 0)])
        XCTAssertTrue(r.settled); XCTAssertNil(r.reason); XCTAssertNotNil(r.settledAt)
        XCTAssertEqual(shots.calls, 2)
        XCTAssertEqual(try Data(contentsOf: url), Data([1]))
    }

    /// `--test-root` moves them there: a Host that is ended while it settles leaves them behind.
    func testFramesInComparisonStayInTheScratchFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scratch-\(UUID().uuidString)")
        let before = Settler.scratchRoot
        Settler.scratchRoot = root
        defer { Settler.scratchRoot = before; try? FileManager.default.removeItem(at: root) }
        shots = FrameShots(frames: [1])
        shots.onCapture = { XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: root.path).count, 1) }
        let settler = Settler(signals: signals, shots: shots, match: { _, _ in true })
        let result = await settler.settledFrame(udid: "U", bundleId: "b", to: url, after: clock(), deadline: clock() + 1, settings: s)
        XCTAssertTrue(result.settled)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testPendingDebounceDelaysFirstFrame() async {
        let busyUntil = clock() + 0.3
        signals.idleFn = { Date().timeIntervalSince1970 < busyUntil
            ? IdleReport(timers: 1, animations: 0, loads: 0) : IdleReport(timers: 0, animations: 0, loads: 0) }
        let r = await settle(frames: [2, 2])
        XCTAssertTrue(r.settled)
        XCTAssertGreaterThanOrEqual(shots.times[0], busyUntil)
    }

    func testFramesAreAtLeastStableForApart() async {
        _ = await settle(frames: [1, 2, 2])
        XCTAssertGreaterThanOrEqual(shots.times[1] - shots.times[0], 0.1)
        XCTAssertGreaterThanOrEqual(shots.times[2] - shots.times[1], 0.1)
    }

    func testChangedFrameBecomesTheReference() async throws {
        let r = await settle(frames: [1, 2, 2])
        XCTAssertTrue(r.settled); XCTAssertEqual(shots.calls, 3)
        XCTAssertEqual(try Data(contentsOf: url), Data([2]))
    }

    func testScreenMovingAtDeadline() async {
        let r = await settle(frames: [1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2], deadline: 0.5)
        XCTAssertFalse(r.settled); XCTAssertEqual(r.reason, .screenMoving)
        XCTAssertTrue(r.image); XCTAssertNil(r.settledAt)
    }

    func testAppBusyAtDeadlineStillKeepsAFrame() async {
        signals.set(inFlight: 1)
        let r = await settle(frames: [1], deadline: 0.3)
        XCTAssertEqual(r.reason, .appBusy); XCTAssertEqual(shots.calls, 1); XCTAssertTrue(r.image)
    }

    /// Busy, and between two frames.
    func testStopEndsTheSettle() async {
        for busy in [true, false] {
            let time = FakeTime(), start = time.now
            signals.set(inFlight: busy ? 1 : 0)
            shots = FrameShots(frames: [1])
            let settler = Settler(signals: signals, shots: shots, now: { time.now }, match: { _, _ in true },
                                  sleep: { await time.sleep($0) })
            var settings = s
            settings.stableFor = 2
            let r = await settler.settledFrame(udid: "U", bundleId: "b", to: url, after: start, deadline: start + 30,
                                               settings: settings, isStopped: { time.now >= start + 0.5 })
            XCTAssertFalse(r.settled)
            XCTAssertTrue(r.image)
            XCTAssertEqual(shots.calls, 1)
            XCTAssertLessThan(time.now - start, 0.9)
        }
    }

    func testIdleQuestionCarriesWaitIgnore() async {
        let settler = Settler(signals: signals, shots: FrameShots(frames: [1]), match: { _, _ in true })
        var settings = s
        settings.waitIgnore = ["/poll"]
        _ = await settler.settledFrame(udid: "U", bundleId: "b", to: url, after: 0, deadline: clock() + 1, settings: settings)
        XCTAssertEqual(signals.ignored.first, ["/poll"])
    }

    func testOldProbeFallsBackToNetworkAndFocus() async {
        let r = await settle(frames: [1, 1], idle: [nil])
        XCTAssertTrue(r.settled)
    }

    func testUnansweredIdleCountsAsBusy() async {
        let r = await settle(frames: [1, 1], idle: [.noAnswer], deadline: 0.3)
        XCTAssertEqual(r.reason, .appBusy)
    }

    func testRecentFocusChangeHoldsTheGate() async {
        signals.set(focusTime: clock() + 10)
        let r = await settle(frames: [1, 1], deadline: 0.3)
        XCTAssertEqual(r.reason, .appBusy)
    }

    func testRequestStartingDuringTheStableForWaitPreventsTheCapture() async {
        let signals = self.signals!
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            signals.set(inFlight: 1)
        }
        let r = await settle(frames: [1, 1], deadline: 0.4)
        XCTAssertFalse(r.settled)
        XCTAssertEqual(shots.calls, 1)
    }

    func testComparisonFrameWaitsStableForAfterTheGateClears() async {
        let t0 = clock()
        let busyFrom = t0 + 0.12, busyUntil = t0 + 0.4
        signals.idleFn = {
            let t = Date().timeIntervalSince1970
            return t >= busyFrom && t < busyUntil
                ? IdleReport(timers: 0, animations: 0, loads: 1) : IdleReport(timers: 0, animations: 0, loads: 0)
        }
        let r = await settle(frames: [1, 1])
        XCTAssertTrue(r.settled)
        XCTAssertEqual(shots.calls, 2)
        XCTAssertGreaterThanOrEqual(shots.times[1], busyUntil + 0.1)
    }

    func testFailedCaptureIsNotAMatch() async {
        let r = await settle(frames: [1, 1, 1], failOn: [2])
        XCTAssertTrue(r.settled); XCTAssertEqual(shots.calls, 3)
    }

    func testNilURLLeavesNoFiles() async {
        let dir = FileManager.default.temporaryDirectory
        func scratch() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("scout-settle-") }
        }
        let before = scratch()
        shots = FrameShots(frames: [1, 1])
        let settler = Settler(signals: signals, shots: shots,
                              match: { (try? Data(contentsOf: $0)) == (try? Data(contentsOf: $1)) })
        let r = await settler.settledFrame(udid: "U", bundleId: "b", to: nil, after: clock(),
                                           deadline: clock() + 1, settings: s)
        XCTAssertTrue(r.settled); XCTAssertFalse(r.image)
        XCTAssertEqual(scratch(), before)
    }

    func testPastDeadlineCapturesOneFrame() async {
        let r = await settle(frames: [1], deadline: -1)
        XCTAssertFalse(r.settled); XCTAssertEqual(shots.calls, 1); XCTAssertTrue(r.image)
    }

    func testCancelledSettleKeepsTheFrameTakenBeforeThePress() async throws {
        // Recording cancels the settle when QA presses the next button: a frame taken now would show the next
        // screen (often a fade to black), so the frame from before the press is kept and no extra one is taken.
        let prev = url.deletingLastPathComponent().appendingPathComponent("prev-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: prev) }
        let task = Task { await settle(frames: [1, 2, 3], deadline: 30, prev: prev) }
        try? await Task.sleep(for: .milliseconds(60))
        task.cancel()
        let r = await task.value
        XCTAssertFalse(r.settled)
        XCTAssertEqual(shots.calls, 1)
        XCTAssertEqual(try Data(contentsOf: url), Data([1]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: prev.path))
    }

    func testBusyFramesKeepTheNewestScreenForACancel() async throws {
        // Recording: the app turns busy after the first frame and stays busy until QA presses. The frame kept is
        // a recent one, not the one from before the busy spell (the splash screen, say).
        let busyFrom = clock() + 0.05
        signals.idleFn = { Date().timeIntervalSince1970 < busyFrom
            ? IdleReport(timers: 0, animations: 0, loads: 0) : IdleReport(timers: 0, animations: 1, loads: 0) }
        let task = Task { await settle(frames: [1, 2, 3, 4, 5, 6, 7, 8], deadline: 30, busyFrames: true) }
        try? await Task.sleep(for: .milliseconds(1300))
        task.cancel()
        let r = await task.value
        XCTAssertFalse(r.settled)
        XCTAssertGreaterThanOrEqual(shots.calls, 3)
        XCTAssertEqual(try Data(contentsOf: url), Data([UInt8(shots.calls)]))
    }

    func testWithoutBusyFramesABusySpellTakesNoFrames() async throws {
        let busyFrom = clock() + 0.05
        signals.idleFn = { Date().timeIntervalSince1970 < busyFrom
            ? IdleReport(timers: 0, animations: 0, loads: 0) : IdleReport(timers: 0, animations: 1, loads: 0) }
        let r = await settle(frames: [1, 2, 3], deadline: 0.8)
        XCTAssertFalse(r.settled)
        XCTAssertEqual(shots.calls, 1)
    }

    func testCancelledTaskStopsAtOnceWithAFrame() async {
        signals.set(inFlight: 1)
        let task = Task { await settle(frames: [1], deadline: 30) }
        try? await Task.sleep(for: .milliseconds(100))
        let cancelledAt = Date()
        task.cancel()
        let r = await task.value
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 1)
        XCTAssertEqual(r.reason, .appBusy); XCTAssertTrue(r.image)
    }

    func testUnsettledKeepsPreviousFrame() async throws {
        let prev = url.deletingLastPathComponent().appendingPathComponent("prev-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: prev) }
        let r = await settle(frames: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10], deadline: 0.5, prev: prev)
        XCTAssertFalse(r.settled)
        let kept = try Data(contentsOf: url), before = try Data(contentsOf: prev)
        XCTAssertNotEqual(kept, before)
    }

    func testSettledRemovesStalePreviousFrame() async throws {
        let prev = url.deletingLastPathComponent().appendingPathComponent("prev-\(UUID().uuidString).png")
        try Data([9]).write(to: prev)
        defer { try? FileManager.default.removeItem(at: prev) }
        let r = await settle(frames: [1, 1], prev: prev)
        XCTAssertTrue(r.settled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: prev.path))
    }

    func testBusyTimeoutTakesSecondFrame() async throws {
        let prev = url.deletingLastPathComponent().appendingPathComponent("prev-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: prev) }
        signals.set(inFlight: 1)
        let r = await settle(frames: [1, 2], deadline: 0.3, prev: prev)
        XCTAssertEqual(r.reason, .appBusy)
        XCTAssertEqual(shots.calls, 2)
        XCTAssertEqual(try Data(contentsOf: prev), Data([1]))
        XCTAssertEqual(try Data(contentsOf: url), Data([2]))
    }

    func testNoPrevArgumentBehavesAsBefore() async {
        signals.set(inFlight: 1)
        let r = await settle(frames: [1, 2], deadline: 0.3)
        XCTAssertEqual(r.reason, .appBusy)
        XCTAssertEqual(shots.calls, 1)
    }

    private func png(_ size: Int, box: CGRect?) -> URL {
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        if let box {
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(box)
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("frame-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        addTeardownBlock { try? FileManager.default.removeItem(at: out) }
        return out
    }

    func testFramesMatchToleratesOnePixelButNotABox() {
        XCTAssertTrue(Snapshot.framesMatch(png(400, box: nil), png(400, box: CGRect(x: 0, y: 0, width: 1, height: 1))))
        XCTAssertFalse(Snapshot.framesMatch(png(400, box: nil), png(400, box: CGRect(x: 10, y: 10, width: 40, height: 40))))
        XCTAssertFalse(Snapshot.framesMatch(png(400, box: nil), png(300, box: nil)))
    }
    /// Nothing keeps the frame, so a settle that ends before its first frame takes none.
    func testNoFrameTakenAtTheEndWithoutAnOutput() async {
        shots = FrameShots(frames: [1])
        let settler = Settler(signals: signals, shots: shots, match: { _, _ in true })
        let r = await settler.settledFrame(udid: "U", bundleId: "b", to: nil, after: clock(), deadline: clock(), settings: s)
        XCTAssertFalse(r.settled)
        XCTAssertEqual(shots.calls, 0)
    }
}

/// Screens with a player. Time moves only when somebody sleeps or a fake answers late.
final class SettleVideoTests: XCTestCase {
    private var url: URL!
    private var time: FakeTime!
    private var signals: FakeSettleSignals!
    private var shots: FrameShots!
    private let settings = TestSettings(stepTimeout: 10, quiet: 0.3, stableFor: 0.4, idleHorizon: 1.5)
    private let rect = PlayerRect(x: 0, y: 0, width: 1920, height: 1080)
    /// When the screen settles with instant answers: the quiet time, then two frames `stableFor` apart.
    private let soonest = 0.3 + 0.4

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("settle-\(UUID().uuidString).png")
        time = FakeTime()
        signals = FakeSettleSignals()
        shots = FrameShots(frames: Array(0...255))
        let screen = Self.screen("Pause")
        signals.elements = { _ in screen }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    private static func screen(_ labels: String...) -> AXSnapshot {
        AXSnapshot(nodes: labels.map {
            AXNode(label: $0, value: nil, identifier: nil, traits: 0, frame: Rect(x: 0, y: 0, w: 10, h: 10))
        }, focus: nil)
    }

    private static func reading(_ status: PlayerStatus, _ rect: PlayerRect?, at ts: Double) -> PlayerReading {
        let state = PlayerState(status: status, position: 1, rate: status == .playing ? 1 : 0, muted: false,
                                videoRect: rect, players: 1)
        return .window(PlayerWindow(from: ts, to: ts, samples: [PlayerSample(ts: ts, player: 1, item: 1, state: state)]))
    }

    private func show(_ status: PlayerStatus, _ rect: PlayerRect?) {
        signals.player = { _, to in Self.reading(status, rect, at: to) }
    }

    /// The result, and the seconds until it settled and until it returned.
    private func settle(isStopped: @escaping @Sendable () async -> Bool = { false }) async -> (r: SettleResult, settled: Double?, took: Double) {
        let time = time!, start = time.now
        let settler = Settler(signals: signals, shots: shots, now: { time.now },
                              match: { (try? Data(contentsOf: $0)) == (try? Data(contentsOf: $1)) }, sleep: { await time.sleep($0) })
        let r = await settler.settledFrame(udid: "U", bundleId: "b", to: url, after: start,
                                           deadline: start + settings.stepTimeout, settings: settings, isStopped: isStopped)
        return (r, r.settledAt.map { $0 - start }, time.now - start)
    }

    private func keptFrame() throws -> Int { Int(try Data(contentsOf: url)[0]) }

    // MARK: - By elements

    func testPlayingVideoSettlesOnElements() async throws {
        show(.playing, rect)
        let (r, settled, _) = await settle()
        XCTAssertTrue(r.settled)
        XCTAssertNil(r.reason)
        XCTAssertEqual(try XCTUnwrap(settled), soonest, accuracy: 0.06)
        XCTAssertEqual(shots.calls, 2)
        XCTAssertEqual(try keptFrame(), 1)
        XCTAssertEqual(r.videoRect, rect)
        XCTAssertEqual(signals.playerReads, 2)
        XCTAssertEqual(signals.elementReads, 2)
    }

    func testElementsStillChanging() async throws {
        show(.playing, rect)
        signals.elements = { n in Self.screen("Pause", n < 5 ? "Loading item \(n)" : "Next episode") }
        let (r, settled, _) = await settle()
        XCTAssertTrue(r.settled)
        XCTAssertEqual(signals.elementReads, 6)
        XCTAssertEqual(try XCTUnwrap(settled), 0.3 + 5 * 0.4, accuracy: 0.06)
        XCTAssertEqual(try keptFrame(), 5)
    }

    func testElementsThatNeverStopTimeOut() async {
        show(.playing, rect)
        signals.elements = { Self.screen("Item \($0)") }
        let (r, _, took) = await settle()
        XCTAssertFalse(r.settled)
        XCTAssertEqual(r.reason, .screenMoving)
        XCTAssertEqual(r.videoRect, rect)
        XCTAssertEqual(took, 10, accuracy: 0.06)
    }

    /// The readings are `stableFor` apart, however long the first one took to answer.
    func testReadingsAreStableForApart() async throws {
        show(.playing, rect)
        let time = time!, reads = EventTimes()
        let screen = Self.screen("Pause")
        signals.elements = { n in
            reads.add(time.now)
            if n == 1 { await time.sleep(.milliseconds(300)) }
            return screen
        }
        let (r, _, _) = await settle()
        XCTAssertTrue(r.settled)
        XCTAssertEqual(reads.all.count, 2)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(reads.all.last) - XCTUnwrap(reads.all.first), 0.3 + 0.4 - 0.001)
    }

    func testGatesStillHold() async throws {
        show(.playing, rect)
        let signals = signals!, time = time!, start = time.now
        // A request from the first frame on, for 3 s.
        shots.onCapture = { if signals.playerReads == 0 { signals.set(inFlight: 1) } }
        let (r, settled, _) = await settle(isStopped: {
            if time.now >= start + 3 { signals.set(inFlight: 0) }
            return false
        })
        XCTAssertTrue(r.settled)
        XCTAssertEqual(try XCTUnwrap(settled), 3 + 0.4, accuracy: 0.11)
        XCTAssertEqual(shots.calls, 2)
    }

    func testStopEndsASettleOnElements() async {
        show(.playing, rect)
        signals.elements = { Self.screen("Item \($0)") }
        let time = time!, start = time.now
        let (r, _, took) = await settle(isStopped: { time.now >= start + 2 })
        XCTAssertFalse(r.settled)
        XCTAssertTrue(r.stopped)
        XCTAssertEqual(r.videoRect, rect)
        XCTAssertEqual(took, 2, accuracy: 0.31)
    }

    /// Elements that take seconds to read are not asked for once the settle is over.
    func testNoElementsAreReadAfterTheEnd() async {
        show(.playing, rect)
        let time = time!, start = time.now
        for stop in [2.0, 100] {
            shots = FrameShots(frames: [1])
            shots.onCapture = { await time.sleep(.seconds(stop == 2 ? 2 : 11)) }
            let before = signals.elementReads
            let (r, _, _) = await settle(isStopped: { time.now >= start + stop })
            XCTAssertFalse(r.settled)
            XCTAssertEqual(signals.elementReads, before)
        }
    }

    // MARK: - By frames

    func testUnreadableElementsUseFrames() async throws {
        show(.playing, rect)
        let time = time!
        signals.elements = { _ in
            await time.sleep(.seconds(2))
            return nil
        }
        shots = FrameShots(frames: [1, 2, 3, 3])
        let (r, settled, _) = await settle()
        XCTAssertTrue(r.settled)
        XCTAssertEqual(shots.calls, 4)
        XCTAssertEqual(r.videoRect, rect)
        // Asked once: each time would cost its whole timeout.
        XCTAssertEqual(signals.elementReads, 1)
        XCTAssertLessThan(try XCTUnwrap(settled), 0.3 + 2 + 3 * 0.4 + 0.06)
    }

    func testUnreadablePlayerUsesFrames() async throws {
        let time = time!, rect = rect
        let known = PlayerWindow(from: 0, to: 0, samples: [PlayerSample(ts: time.now, player: 1, state: PlayerState(
            status: .playing, position: 1, rate: 1, muted: false, videoRect: rect))])
        for answer in [PlayerReading.outOfDate, .unreadable(known: nil), .unreadable(known: known)] {
            signals = FakeSettleSignals()
            signals.player = { _, _ in
                if case .unreadable = answer { await time.sleep(.seconds(1)) }
                return answer
            }
            shots = FrameShots(frames: [1, 2, 3, 3])
            let (r, _, _) = await settle()
            XCTAssertTrue(r.settled)
            XCTAssertEqual(shots.calls, 4)
            XCTAssertNil(r.videoRect)
            XCTAssertEqual(signals.playerReads, 1)
            XCTAssertEqual(signals.elementReads, 0)
        }
    }

    func testPausedOrFailedPlayerUsesFrames() async {
        for (status, where_) in [(PlayerStatus.paused, rect as PlayerRect?), (.buffering, rect), (.ended, rect), (.loading, nil),
                                 (.none, nil), (.failed, nil), (.playing, nil)] {
            signals = FakeSettleSignals()
            show(status, where_)
            shots = FrameShots(frames: [1, 2, 3, 3])
            let (r, _, _) = await settle()
            XCTAssertTrue(r.settled, "\(status)")
            XCTAssertEqual(shots.calls, 4, "\(status)")
            XCTAssertEqual(r.videoRect, where_, "\(status)")
            XCTAssertEqual(signals.elementReads, 0, "\(status)")
        }
    }

    /// The picture stands still although the player says it plays: nothing on show changes, whatever lies behind it does.
    func testEqualFramesSettleAPlayingVideoToo() async throws {
        show(.playing, rect)
        signals.elements = { Self.screen("Behind \($0)") }
        shots = FrameShots(frames: [1, 1])
        let (r, settled, _) = await settle()
        XCTAssertTrue(r.settled)
        XCTAssertEqual(try XCTUnwrap(settled), soonest, accuracy: 0.06)
        XCTAssertEqual(r.videoRect, rect)
    }

    // MARK: - Changes on the way

    /// Playing from the third frame on: the elements are compared from there.
    func testVideoThatStartsPlaying() async {
        let rect = rect
        signals.player = { n, to in Self.reading(n < 3 ? .loading : .playing, n < 3 ? nil : rect, at: to) }
        let (r, _, _) = await settle()
        XCTAssertTrue(r.settled)
        XCTAssertEqual(shots.calls, 4)
        XCTAssertEqual(signals.elementReads, 2)
        XCTAssertEqual(r.videoRect, rect)
    }

    /// Paused from the second frame on: the frames are compared from there.
    func testVideoThatStopsPlaying() async {
        let rect = rect
        signals.player = { n, to in Self.reading(n < 2 ? .playing : .paused, rect, at: to) }
        shots = FrameShots(frames: [1, 2, 2])
        let (r, _, _) = await settle()
        XCTAssertTrue(r.settled)
        XCTAssertEqual(shots.calls, 3)
        XCTAssertEqual(signals.elementReads, 1)
    }

    /// The same elements, but the picture is still growing to its place.
    func testVideoThatStillMoves() async {
        let rect = rect
        signals.player = { n, to in
            Self.reading(.playing, PlayerRect(x: 0, y: 0, width: n < 3 ? Double(n) * 100 : rect.width, height: rect.height), at: to)
        }
        let (r, _, _) = await settle()
        XCTAssertTrue(r.settled)
        XCTAssertEqual(shots.calls, 4)
        XCTAssertEqual(r.videoRect, rect)
    }

    /// The page after the player closed: the newest sample is still of the closed player.
    func testAPlayerThatHasGoneDoesNotCount() async {
        let rect = rect
        signals.player = { _, to in Self.reading(.playing, rect, at: to - 0.8) }
        shots = FrameShots(frames: [1, 2, 2])
        let (r, _, _) = await settle()
        XCTAssertEqual(shots.calls, 3)
        XCTAssertNil(r.videoRect)
        XCTAssertEqual(signals.elementReads, 0)
    }

    // MARK: - No player

    /// The expected calls were written down from the Settler before it knew about players.
    func testNoPlayerSettlesAsBefore() async throws {
        let gate = ["network", "focus", "idle"]
        for answer in [PlayerReading.outOfDate, .unreadable(known: nil), .window(PlayerWindow(from: 0, to: 0))] {
            try? FileManager.default.removeItem(at: url)
            time = FakeTime()
            signals = FakeSettleSignals(idle: [IdleReport(timers: 1, animations: 0, loads: 0), IdleReport(timers: 0, animations: 0, loads: 0)])
            signals.player = { _, _ in answer }
            shots = FrameShots(frames: [1, 2, 2])
            let time = time!, start = time.now, log = EventLog()
            let add: @Sendable (String) -> Void = { log.add("\($0) \(Int(((time.now - start) * 1000).rounded()))") }
            signals.log = add
            shots.onCapture = {
                add("shot")
                await time.sleep(.milliseconds(100))
            }
            let (r, settled, took) = await settle()

            var expected: [String] = []
            for ms in stride(from: 0, through: 300, by: 50) { expected += gate.prefix(2).map { "\($0) \(ms)" } }
            // Quiet: busy once, then clear. Before each further frame the gate is asked at the start of the round and
            // again right before the frame.
            for (asked, shot) in [([350, 400], 400), ([500, 800], 800), ([900, 1200], 1200)] {
                expected += asked.flatMap { ms in gate.map { "\($0) \(ms)" } } + ["shot \(shot)"]
            }
            XCTAssertEqual(log.all, expected)
            XCTAssertEqual(try XCTUnwrap(settled), 1.3, accuracy: 0.001)
            XCTAssertEqual(took, 1.3, accuracy: 0.001)
            XCTAssertEqual(r, SettleResult(settled: true, reason: nil, settledAt: r.settledAt, image: true))
            XCTAssertEqual(try keptFrame(), 2)
        }
    }
}

private final class EventTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [Double] = []
    var all: [Double] { lock.withLock { _all } }
    func add(_ t: Double) { lock.withLock { _all.append(t) } }
}

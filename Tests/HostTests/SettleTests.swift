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

    func playerReading(udid: String, bundleId: String, from: Double, to: Double) async -> PlayerReading { .outOfDate }
    func inFlight(udid: String, ignoring: [String]) async -> Int { lock.withLock { _inFlight } }
    func lastFocusChange(udid: String) async -> Double? { lock.withLock { _focusTime } }
    func idleReport(udid: String, bundleId: String, horizon: Double, ignoring: [String]) async -> IdleReport? {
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

import XCTest
import UITest
@testable import Host

final class FakeLink: ProbeLink, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [String] = []
    var sent: [String] { lock.withLock { _sent } }
    func send(udid: String, bundleId: String, type: String) async -> Bool {
        lock.withLock { _sent.append(type) }
        return true
    }
}

/// Orders events of the fakes: FakeShots appends "shot", FakeScreens appends "ax".
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [String] = []
    var all: [String] { lock.withLock { _all } }
    func add(_ e: String) { lock.withLock { _all.append(e) } }
}

final class FakeShots: Screenshotter, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var log: EventLog?
    /// What is on screen.
    var frame: UInt8 { get { lock.withLock { _frame } } set { lock.withLock { _frame = newValue } } }
    private var _frame: UInt8 = 1
    var calls: Int { lock.withLock { _calls } }
    func capture(udid: String, to url: URL) async throws {
        lock.withLock { _calls += 1 }
        log?.add("shot")
        try Data([frame]).write(to: url)
    }
}

final class SlowShots: Screenshotter {
    let delay: Duration
    init(delay: Duration) { self.delay = delay }
    func capture(udid: String, to url: URL) async throws {
        // A cancelled capture still delivers its frame, like the real screenshot call.
        try? await Task.sleep(for: delay)
        try Data([1]).write(to: url)
    }
}

final class EmptyShots: Screenshotter {
    func capture(udid: String, to url: URL) async throws {}
}

final class FakeScreens: ScreenSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _windows: [(from: Double, to: Double)] = []
    var windows: [(from: Double, to: Double)] { lock.withLock { _windows } }
    var snapshot: AXSnapshot? = AXSnapshot(nodes: [], focus: nil)
    var requests = [RunRequest(method: "GET", path: "/home", status: 200)]
    var snapshotDelay: Duration = .zero
    var log: EventLog?
    private var _inFlight = 0
    var inFlight: Int {
        get { lock.withLock { _inFlight } }
        set { lock.withLock { _inFlight = newValue } }
    }
    var lastFocusChange: Double?
    var idleReport: IdleReport?
    /// Where a paused video is on screen; nil: a probe that can't read players.
    var videoRect: PlayerRect? { get { lock.withLock { _videoRect } } set { lock.withLock { _videoRect = newValue } } }
    private var _videoRect: PlayerRect?
    /// What the app's players did, windowed as the Hub does it.
    var players: PlayerLog? { get { lock.withLock { _players } } set { lock.withLock { _players = newValue } } }
    private var _players: PlayerLog?
    /// The app has gone: what was heard of it is all there is.
    var appGone = false
    var playerDelay: Duration = .zero
    private var _asked: [Double] = [], _answered: [Double] = []
    /// The `from` of each reading asked for, and of each one answered from `players`.
    var asked: [Double] { lock.withLock { _asked } }
    var answered: [Double] { lock.withLock { _answered } }
    func playerReading(udid: String, bundleId: String, from: Double, to: Double) async -> PlayerReading {
        lock.withLock { _asked.append(from) }
        if playerDelay > .zero { try? await Task.sleep(for: playerDelay) }
        if let players {
            let window = players.window(from: from, to: to)
            lock.withLock { _answered.append(from) }
            return appGone ? .unreadable(known: window) : .window(window)
        }
        guard let videoRect else { return .outOfDate }
        let state = PlayerState(status: .paused, position: 1, rate: 0, muted: false, videoRect: videoRect, players: 1)
        return .window(PlayerWindow(from: from, to: to, samples: [PlayerSample(ts: to, player: 1, item: 1, state: state)]))
    }
    func inFlight(udid: String, ignoring: [String]) async -> Int { inFlight }
    func lastFocusChange(udid: String) async -> Double? { lastFocusChange }
    func idleReport(udid: String, bundleId: String, horizon: Double, ignoring: [String]) async -> IdleReport? { idleReport }
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot? {
        log?.add("ax")
        if snapshotDelay > .zero { try? await Task.sleep(for: snapshotDelay) }
        return snapshot
    }
    func stepActivity(udid: String, from: Double, to: Double) async -> (requests: [RunRequest], events: [RunEvent]) {
        lock.withLock { _windows.append((from, to)) }
        return (requests, [])
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Double
    init(_ v: Double = 0) { _value = v }
    var value: Double { get { lock.withLock { _value } } set { lock.withLock { _value = newValue } } }
}

final class Changes: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [RecordingState?] = []
    var all: [RecordingState?] { lock.withLock { _all } }
    func add(_ s: RecordingState?) { lock.withLock { _all.append(s) } }
}

final class RecorderTests: XCTestCase {
    var root: URL!
    var store: TestStore!
    var link: FakeLink!
    var shots: FakeShots!
    var screens: FakeScreens!
    var changes: Changes!
    var recorder: Recorder!
    var test: UITestCase!
    let bundle = "com.example.app"
    let udid = "SIM-1"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
        link = FakeLink(); shots = FakeShots(); screens = FakeScreens(); changes = Changes()
        let c = changes!
        recorder = Recorder(store: store, link: link, shots: shots, screens: screens,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch,
                            onChange: { c.add($0) })
        test = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        // No launch settle (it would add frames to every shot count); the launch tests set their own.
        test.settings = TestSettings(stepTimeout: 0.5, quiet: 0.02, launchTimeout: 0, stableFor: 0.02, idleHorizon: 0.5)
        try store.save(test)
    }

    static let bytesMatch: @Sendable (URL, URL) -> Bool = { (try? Data(contentsOf: $0)) == (try? Data(contentsOf: $1)) }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func poll(times: Int = 100, _ cond: @escaping () async -> Bool) async -> Bool {
        for _ in 0..<times {
            if await cond() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// Starts a session and delivers the hello.
    private func startRecording(keepMocks: Bool = false) async throws {
        let r = recorder!, b = bundle, u = udid, t = test.id
        let starting = Task { try await r.start(udid: u, bundleId: b, testId: t, keepMocks: keepMocks, launch: { _ in }) }
        let ok = await poll { await r.state != nil }
        XCTAssertTrue(ok)
        await r.probeHello(udid: u, bundleId: b, supportsCommands: true)
        try await starting.value
    }

    private func imageExists(_ stepId: String) throws -> Bool {
        let url = try store.stepImageURL(bundleId: bundle, testId: test.id, stepId: stepId)
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// The video is chosen at launch, so the launch gets the test's saved choice.
    func testStartLaunchesWithTheTestsVideo() async throws {
        struct Boom: Error {}
        let saved = PlayerSettings(video: .scout, fail: .init(status: 404, loads: 2))
        test.settings?.player = saved
        try store.save(test)
        let launched = expectation(description: "launched")
        do {
            try await recorder.start(udid: udid, bundleId: bundle, testId: test.id) { player in
                XCTAssertEqual(player, saved)
                launched.fulfill()
                throw Boom()
            }
            XCTFail("expected throw")
        } catch is Boom {}
        await fulfillment(of: [launched], timeout: 1)
    }

    func testStartSendsCommandsAfterHello() async throws {
        try await startRecording()
        XCTAssertEqual(link.sent, ["cmd.ax.enable", "cmd.record.start", "cmd.watch.start"])
        let s = await recorder.state
        XCTAssertEqual(s?.connected, true)
        // Focus changes are still told after the recording: a live session reads the screen by them.
        _ = try await recorder.stop()
        XCTAssertEqual(link.sent.last, "cmd.record.stop")
        XCTAssertFalse(link.sent.contains("cmd.watch.stop"))
    }

    func testStartTimesOutWithoutHello() async throws {
        let t0 = Date()
        do {
            try await recorder.start(udid: udid, bundleId: bundle, testId: test.id, launch: { _ in })
            XCTFail("expected timeout")
        } catch RecorderError.appDidNotConnect {}
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1)
        let s = await recorder.state
        XCTAssertNil(s)
        XCTAssertNil(changes.all.last!)
    }

    func testStartClearsStateWhenLaunchFails() async throws {
        struct Boom: Error {}
        do {
            try await recorder.start(udid: udid, bundleId: bundle, testId: test.id, launch: { _ in throw Boom() })
            XCTFail("expected throw")
        } catch is Boom {}
        let s = await recorder.state
        XCTAssertNil(s)
    }

    func testPressBecomesStepWithScreenshotAfterSettle() async throws {
        try await startRecording()
        let target = StepTarget(label: "Watch Now", frame: Rect(x: 0, y: 0, w: 10, h: 10))
        await recorder.press(udid: udid, key: .select, target: target, ts: 1)
        let s = await recorder.state
        XCTAssertEqual(s?.steps.count, 1)
        XCTAssertEqual(s?.steps[0].screenshot, false)
        XCTAssertEqual(s?.steps[0].target, target)
        let r = recorder!
        let ok = await poll { await r.state?.steps.first?.screenshot == true }
        XCTAssertTrue(ok)
        let id = await recorder.state!.steps[0].id
        XCTAssertTrue(try imageExists(id))
        XCTAssertEqual(changes.all.last??.steps.first?.screenshot, true)
        XCTAssertTrue(id.range(of: "^s-[0-9a-f]{8}$", options: .regularExpression) != nil)
    }

    func testFocusChangeRestartsSettle() async throws {
        // Longer settle than the default fixture so sleep jitter cannot blur the 100 ms steps.
        let slow = Recorder(store: store, link: link, shots: shots, screens: screens,
                            settle: .milliseconds(150), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        recorder = slow
        try await startRecording()
        await slow.press(udid: udid, key: .right, target: nil, ts: 1)
        try await Task.sleep(for: .milliseconds(100))
        await slow.focusChanged(udid: udid)
        try await Task.sleep(for: .milliseconds(100))
        // 200 ms after the press but only 100 ms after the focus change.
        XCTAssertEqual(shots.calls, 0)
        let ok = await poll { await slow.state?.steps.first?.screenshot == true }
        XCTAssertTrue(ok)
        // One settled capture: two matching frames.
        XCTAssertEqual(shots.calls, 2)
    }

    func testFastPressesGiveEveryStepAScreenshot() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        try await Task.sleep(for: .milliseconds(10))
        await recorder.press(udid: udid, key: .right, target: nil, ts: 2)
        let r = recorder!
        let ok = await poll { await r.state?.steps.allSatisfy(\.screenshot) == true }
        XCTAssertTrue(ok)
        let s = await recorder.state!
        XCTAssertEqual(s.steps.map(\.action), [.press(.right), .press(.right)])
        // Step 1 is cut short by the second press (one frame, and one more for its previous frame); step 2 settles (two frames).
        XCTAssertEqual(shots.calls, 4)
        XCTAssertTrue(try imageExists(s.steps[0].id))
        XCTAssertTrue(try imageExists(s.steps[1].id))
    }

    func testCaptureFinishingAfterNextPressIsKept() async throws {
        let slow = Recorder(store: store, link: link, shots: SlowShots(delay: .milliseconds(150)), screens: screens,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        recorder = slow
        try await startRecording()
        await slow.press(udid: udid, key: .down, target: nil, ts: 1)
        try await Task.sleep(for: .milliseconds(80))   // settled, capture of step 1 in flight
        await slow.press(udid: udid, key: .down, target: nil, ts: 2)
        let ok = await poll { await slow.state?.steps.allSatisfy(\.screenshot) == true }
        XCTAssertTrue(ok)
        let s = await slow.state!
        XCTAssertTrue(try imageExists(s.steps[0].id))
    }

    func testStopCapturesLastStepWithoutScreenshot() async throws {
        let slow = Recorder(store: store, link: link, shots: shots, screens: screens,
                            settle: .seconds(5), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        recorder = slow
        try await startRecording()
        await slow.press(udid: udid, key: .select, target: nil, ts: 1)
        let saved = try await slow.stop()
        XCTAssertEqual(saved.steps.map(\.screenshot), [true])
        XCTAssertTrue(try imageExists(saved.steps[0].id))
    }

    func testStopWaitsForCaptureInFlight() async throws {
        let slow = Recorder(store: store, link: link, shots: SlowShots(delay: .milliseconds(150)), screens: screens,
                            settle: .milliseconds(10), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        recorder = slow
        try await startRecording()
        await slow.press(udid: udid, key: .select, target: nil, ts: 1)
        try await Task.sleep(for: .milliseconds(50))   // capture in flight
        let saved = try await slow.stop()
        XCTAssertEqual(saved.steps.map(\.screenshot), [true])
        XCTAssertTrue(try imageExists(saved.steps[0].id))
    }

    func testResendsCommandsOnReconnect() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        await recorder.probeHello(udid: udid, bundleId: bundle, supportsCommands: true)
        XCTAssertEqual(link.sent, ["cmd.ax.enable", "cmd.record.start", "cmd.watch.start",
                                   "cmd.ax.enable", "cmd.record.start", "cmd.watch.start"])
        let s = await recorder.state
        XCTAssertEqual(s?.steps.count, 1)
    }

    func testSecondStartIsRejected() async throws {
        try await startRecording()
        do {
            try await recorder.start(udid: udid, bundleId: bundle, testId: test.id, launch: { _ in })
            XCTFail("expected rejection")
        } catch RecorderError.alreadyRecording {}
        let s = await recorder.state
        XCTAssertEqual(s?.testId, test.id)
        XCTAssertEqual(s?.connected, true)
    }

    func testStopSavesSteps() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 2)
        let r = recorder!
        let ok = await poll { await r.state?.steps.last?.screenshot == true }
        XCTAssertTrue(ok)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.count, 2)
        let loaded = try store.load(bundleId: bundle, id: test.id)
        XCTAssertEqual(loaded, saved)
        XCTAssertTrue(try imageExists(saved.steps[1].id))
        XCTAssertEqual(link.sent.last, "cmd.record.stop")
        let s = await recorder.state
        XCTAssertNil(s)
        XCTAssertNil(changes.all.last!)
    }

    func testConcurrentStopsSaveOnce() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 2)
        let r = recorder!
        async let a: UITestCase? = try? await r.stop()
        async let b: UITestCase? = try? await r.stop()
        let results = await [a, b].compactMap { $0 }
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.steps.count, 2)
        let loaded = try store.load(bundleId: bundle, id: test.id)
        XCTAssertEqual(loaded.steps.count, 2)
        XCTAssertEqual(link.sent.filter { $0 == "cmd.record.stop" }.count, 1)
    }

    /// SCOUT ends: the recorded steps are saved without waiting for a screen that never settles.
    func testFinishSavesAtOnce() async throws {
        test.settings?.stepTimeout = 60
        try store.save(test)
        screens.inFlight = 1
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 2)
        let start = ContinuousClock.now
        await recorder.finish()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        let saved = try store.load(bundleId: bundle, id: test.id)
        XCTAssertEqual(saved.steps.map(\.screenshot), [true, true])
        XCTAssertEqual(saved.steps.map(\.screen), [true, true])
        XCTAssertEqual(try settled(saved), [false, false])
        let s = await recorder.state
        XCTAssertNil(s)
        await recorder.finish()
    }

    private func settled(_ t: UITestCase) throws -> [Bool?] {
        try t.steps.map { try store.stepScreen(bundleId: bundle, testId: t.id, stepId: $0.id).settled }
    }

    /// The last step's screen is settled already: a retake cut short must not take its place.
    func testFinishKeepsASettledScreen() async throws {
        try await finishAfterSettling(stopping: false)
    }

    /// The stop was retaking it.
    func testFinishDuringAStopKeepsASettledScreen() async throws {
        try await finishAfterSettling(stopping: true)
    }

    private func finishAfterSettling(stopping: Bool) async throws {
        test.settings?.stepTimeout = 60
        try store.save(test)
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        let isSettled = await recorder.waitForStep(after: 0, timeout: .seconds(5))
        XCTAssertEqual(isSettled, true)
        screens.inFlight = 1
        let r = recorder!, stop = stopping ? Task { try await r.stop() } : nil
        if stopping { try await Task.sleep(for: .milliseconds(100)) }
        await recorder.finish()
        _ = try await stop?.value
        XCTAssertEqual(try settled(try store.load(bundleId: bundle, id: test.id)), [true])
    }

    /// The one who stopped it gets the test, and it is saved before SCOUT ends.
    func testFinishWaitsForAStop() async throws {
        test.settings?.stepTimeout = 60
        try store.save(test)
        screens.inFlight = 1
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        let r = recorder!
        let stop = Task { try await r.stop() }
        try await Task.sleep(for: .milliseconds(100))
        await recorder.finish()
        XCTAssertEqual(try store.load(bundleId: bundle, id: test.id).steps.count, 1)
        let stopped = try await stop.value
        XCTAssertEqual(stopped.steps.count, 1)
    }

    func testStopWhenNotRecordingThrows() async throws {
        do {
            _ = try await recorder.stop()
            XCTFail("expected throw")
        } catch RecorderError.notRecording {}
    }

    func testIgnoresOtherSimulators() async throws {
        try await startRecording()
        await recorder.press(udid: "other", key: .select, target: nil, ts: 1)
        let s = await recorder.state
        XCTAssertEqual(s?.steps.count, 0)
    }

    func testStopSaveFailureStillEndsSession() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        try store.delete(bundleId: bundle, id: test.id)
        do {
            _ = try await recorder.stop()
            XCTFail("expected throw")
        } catch {}
        let s = await recorder.state
        XCTAssertNil(s)
        XCTAssertNil(changes.all.last!)
        // stopping was reset, so a new session starts and stops normally.
        test = try store.create(name: "Again", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        try await startRecording()
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.id, test.id)
    }

    func testStopAnnouncesEndAfterSave() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        _ = try await recorder.stop()
        XCTAssertNil(changes.all.last!)
        XCTAssertEqual(try store.load(bundleId: bundle, id: test.id).steps.count, 1)
    }

    func testOldProbeFailsStart() async throws {
        let r = recorder!, b = bundle, u = udid, t = test.id
        let starting = Task { try await r.start(udid: u, bundleId: b, testId: t, launch: { _ in }) }
        let ok = await poll { await r.state != nil }
        XCTAssertTrue(ok)
        await r.probeHello(udid: u, bundleId: b, supportsCommands: false)
        do {
            try await starting.value
            XCTFail("expected probeTooOld")
        } catch RecorderError.probeTooOld {}
        let s = await recorder.state
        XCTAssertNil(s)
        XCTAssertTrue(link.sent.isEmpty)
    }

    func testScreenshotNotMarkedWhenCaptureWritesNothing() async throws {
        let empty = Recorder(store: store, link: link, shots: EmptyShots(), screens: screens,
                             settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        recorder = empty
        try await startRecording()
        await empty.press(udid: udid, key: .select, target: nil, ts: 1)
        try await Task.sleep(for: .milliseconds(200))
        let s = await empty.state
        XCTAssertEqual(s?.steps.first?.screenshot, false)
        XCTAssertFalse(try imageExists(s!.steps[0].id))
    }

    private func saveSteps(_ n: Int) throws {
        var t = try store.load(bundleId: bundle, id: test.id)
        t.steps = (0..<n).map { Step(id: "old\($0)", action: .press(.right), target: nil, screenshot: false, ts: Double($0)) }
        try store.save(t)
    }

    private func takeOver(keep: Int, keepMocks: Bool = false) async throws {
        try await recorder.takeOver(udid: udid, bundleId: bundle, testId: test.id, keep: keep, keepMocks: keepMocks)
    }

    private func screenFile(_ stepId: String) -> URL {
        store.root.appendingPathComponent("tests/\(bundle)/\(test.id)/steps/\(stepId).json")
    }

    func testScreenWindowEndsAtNextPress() async throws {
        screens.snapshot = AXSnapshot(
            nodes: [AXNode(label: "Play", value: nil, identifier: nil, traits: 0, frame: Rect(x: 0, y: 0, w: 10, h: 10))],
            focus: Rect(x: 0, y: 0, w: 10, h: 10))
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        let r = recorder!
        let ok = await poll { await r.state?.steps.first?.screenshot == true }
        XCTAssertTrue(ok)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 5)
        let a = await recorder.state!.steps[0].id
        let wrote = await poll { await r.state?.steps.first?.screen == true }
        XCTAssertTrue(wrote)
        XCTAssertEqual(screens.windows.count, 1)
        XCTAssertEqual(screens.windows[0].from, 1)
        XCTAssertEqual(screens.windows[0].to, 5)
        let screen = try store.stepScreen(bundleId: bundle, testId: test.id, stepId: a)
        XCTAssertEqual(screen.snapshot?.nodes.count, 1)
        XCTAssertEqual(screen.focused?.label, "Play")
        XCTAssertEqual(screen.requests, screens.requests)
        let s = await recorder.state
        XCTAssertEqual(s?.steps[1].screen, false)
    }

    private var playNode: AXSnapshot {
        AXSnapshot(nodes: [AXNode(label: "Play", value: nil, identifier: nil, traits: 0, frame: Rect(x: 0, y: 0, w: 10, h: 10))],
                   focus: Rect(x: 0, y: 0, w: 10, h: 10))
    }

    private func screenOf(_ stepId: String) throws -> StepScreen {
        try store.stepScreen(bundleId: bundle, testId: test.id, stepId: stepId)
    }

    func testNextPressDuringSnapshotDiscardsSnapshotAndUsesNextTarget() async throws {
        screens.snapshot = playNode
        screens.snapshotDelay = .milliseconds(150)
        try await startRecording()
        let next = StepTarget(label: "Next", frame: Rect(x: 50, y: 50, w: 10, h: 10))
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        try await Task.sleep(for: .milliseconds(80))   // settled, snapshot in flight
        await recorder.press(udid: udid, key: .right, target: next, ts: 2)
        let saved = try await recorder.stop()
        let a = try screenOf(saved.steps[0].id)
        XCTAssertNil(a.snapshot)
        XCTAssertEqual(a.focused, next)
    }

    func testNextPressBeforeSettleSkipsSnapshot() async throws {
        screens.snapshot = playNode
        try await startRecording()
        let next = StepTarget(label: "Next", frame: Rect(x: 50, y: 50, w: 10, h: 10))
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await recorder.press(udid: udid, key: .right, target: next, ts: 2)
        let saved = try await recorder.stop()
        let a = try screenOf(saved.steps[0].id)
        XCTAssertNil(a.snapshot)
        XCTAssertEqual(a.focused, next)
        // The last step is still the last one: it keeps its snapshot.
        let b = try screenOf(saved.steps[1].id)
        XCTAssertEqual(b.snapshot?.nodes.count, 1)
        XCTAssertEqual(b.focused?.label, "Play")
    }

    func testCutShortStepKeepsFallbackSnapshot() async throws {
        let slow = Recorder(store: store, link: link, shots: SlowShots(delay: .milliseconds(150)), screens: screens,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        recorder = slow
        screens.snapshot = playNode
        try await startRecording()
        let next = StepTarget(label: "Next", frame: Rect(x: 50, y: 50, w: 10, h: 10))
        await slow.press(udid: udid, key: .right, target: nil, ts: 1)
        try await Task.sleep(for: .milliseconds(80))   // first frame in flight
        await slow.press(udid: udid, key: .right, target: next, ts: 2)
        let saved = try await slow.stop()
        let a = try screenOf(saved.steps[0].id)
        // The post-frame read is skipped (a newer press came); the fallback read at the debounce stays.
        XCTAssertEqual(a.snapshot?.nodes.count, 1)
        XCTAssertEqual(a.focused, next)
    }

    private var twoNodes: AXSnapshot {
        AXSnapshot(nodes: [AXNode(label: "Play", value: nil, identifier: nil, traits: 0, frame: Rect(x: 0, y: 0, w: 10, h: 10)),
                           AXNode(label: "More", value: nil, identifier: nil, traits: 0, frame: Rect(x: 0, y: 20, w: 10, h: 10))],
                   focus: Rect(x: 0, y: 20, w: 10, h: 10))
    }

    func testFocusChangeAfterScreenshotRetakesScreen() async throws {
        // A page that finishes appearing after the first capture moves focus on its own.
        screens.snapshot = playNode
        let log = EventLog()
        screens.log = log
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let r = recorder!
        let first = await poll { await r.state?.steps.first?.screenshot == true }
        XCTAssertTrue(first)
        screens.snapshot = twoNodes
        await recorder.focusChanged(udid: udid)
        // The snapshot is read after the retake's frames.
        let again = await poll { log.all.filter { $0 == "ax" }.count >= 3 }
        XCTAssertTrue(again)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 5)
        let wrote = await poll { await r.state?.steps.first?.screen == true }
        XCTAssertTrue(wrote)
        let id = await recorder.state!.steps[0].id
        let a = try screenOf(id)
        XCTAssertEqual(a.snapshot?.nodes.count, 2)
        XCTAssertTrue(try imageExists(id))
    }

    func testStopRetakesLastStepScreen() async throws {
        screens.snapshot = playNode
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let r = recorder!
        let first = await poll { await r.state?.steps.first?.screenshot == true }
        XCTAssertTrue(first)
        screens.snapshot = twoNodes
        let saved = try await recorder.stop()
        XCTAssertEqual(shots.calls, 4)
        let a = try screenOf(saved.steps[0].id)
        XCTAssertEqual(a.snapshot?.nodes.count, 2)
        XCTAssertEqual(a.focused?.label, "More")
        XCTAssertTrue(saved.steps[0].screenshot)
        XCTAssertTrue(try imageExists(saved.steps[0].id))
    }

    func testRetakeWithoutSnapshotKeepsFirstScreen() async throws {
        screens.snapshot = playNode
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let r = recorder!
        let first = await poll { await r.state?.steps.first?.screenshot == true }
        XCTAssertTrue(first)
        screens.snapshot = nil
        let saved = try await recorder.stop()
        let a = try screenOf(saved.steps[0].id)
        XCTAssertEqual(a.snapshot?.nodes.count, 1)
        XCTAssertTrue(try imageExists(saved.steps[0].id))
    }

    func testNextPressDuringRetakeKeepsFirstScreen() async throws {
        screens.snapshot = playNode
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let r = recorder!
        let first = await poll { await r.state?.steps.first?.screenshot == true }
        XCTAssertTrue(first)
        screens.snapshot = twoNodes
        screens.snapshotDelay = .milliseconds(150)
        await recorder.focusChanged(udid: udid)
        try await Task.sleep(for: .milliseconds(80))   // settled, retake's snapshot in flight
        let next = StepTarget(label: "Next", frame: Rect(x: 50, y: 50, w: 10, h: 10))
        await recorder.press(udid: udid, key: .down, target: next, ts: 2)
        let saved = try await recorder.stop()
        let a = try screenOf(saved.steps[0].id)
        XCTAssertEqual(a.snapshot?.nodes.count, 1)
        XCTAssertEqual(a.focused, next)
        XCTAssertTrue(try imageExists(saved.steps[0].id))
    }

    func testLastScreenWindowEndsAtStop() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        let before = Date().timeIntervalSince1970
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.count, 1)
        XCTAssertTrue(saved.steps[0].screen)
        XCTAssertTrue(FileManager.default.fileExists(atPath: screenFile(saved.steps[0].id).path))
        // The launch window (before the first press) is read too; this is the step's own.
        let windows = screens.windows.filter { $0.from == 1 }
        XCTAssertEqual(windows.count, 1)
        XCTAssertGreaterThanOrEqual(windows[0].to, before)
    }

    func testScreenWithoutSnapshot() async throws {
        screens.snapshot = nil
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        let saved = try await recorder.stop()
        let screen = try store.stepScreen(bundleId: bundle, testId: test.id, stepId: saved.steps[0].id)
        XCTAssertNil(screen.snapshot)
        XCTAssertNil(screen.focused)
        XCTAssertEqual(screen.requests, screens.requests)
        XCTAssertTrue(saved.steps[0].screen)
    }

    func testAbortWritesNoScreen() async throws {
        struct Boom: Error {}
        let r = recorder!, u = udid
        do {
            // A press that arrives while the launch is failing: the session is dropped with its screen data.
            try await r.start(udid: u, bundleId: bundle, testId: test.id, launch: { _ in
                await r.press(udid: u, key: .right, target: nil, ts: 1)
                await r.press(udid: u, key: .select, target: nil, ts: 2)
                throw Boom()
            })
            XCTFail("expected throw")
        } catch is Boom {}
        try await Task.sleep(for: .milliseconds(100))
        let dir = store.root.appendingPathComponent("tests/\(bundle)/\(test.id)/steps")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(files.filter { $0.hasSuffix(".json") }.isEmpty)
        let calls = screens.windows.count
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(screens.windows.count, calls)
    }

    private func clocked(_ clock: Clock) -> Recorder {
        Recorder(store: store, link: link, shots: shots, screens: screens,
                 settle: .milliseconds(30), helloTimeout: .milliseconds(200), now: { clock.value },
                 match: Self.bytesMatch, onChange: { _ in })
    }

    private func firstStepId() async -> String { await recorder.state?.steps.first?.id ?? "" }

    func testSnapshotIsReadAfterStableFrame() async throws {
        let log = EventLog()
        shots.log = log; screens.log = log
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        let shot = await poll { (try? self.imageExists(await self.firstStepId())) == true }
        XCTAssertTrue(shot)
        _ = try await recorder.stop()
        // The fallback read comes first; the preferred read follows the stable frame.
        XCTAssertEqual(Array(log.all.prefix(4)), ["ax", "shot", "shot", "ax"])
    }

    func testSettledAtIsKeptOnTheStepScreen() async throws {
        try await startRecording()
        let pressTs = Date().timeIntervalSince1970
        await recorder.press(udid: udid, key: .down, target: nil, ts: pressTs)
        let shot = await poll { (try? self.imageExists(await self.firstStepId())) == true }
        XCTAssertTrue(shot)
        let saved = try await recorder.stop()
        let screen = try store.stepScreen(bundleId: bundle, testId: test.id, stepId: saved.steps[0].id)
        let at = try XCTUnwrap(screen.settledAt)
        XCTAssertGreaterThanOrEqual(at, pressTs)
    }

    func testRetakeDoesNotMoveSettledAt() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let shot = await poll { (try? self.imageExists(await self.firstStepId())) == true }
        XCTAssertTrue(shot)
        let firstShots = shots.calls
        let beforeRetake = Date().timeIntervalSince1970
        await recorder.focusChanged(udid: udid)
        let retook = await poll { self.shots.calls > firstShots }
        XCTAssertTrue(retook)
        let saved = try await recorder.stop()
        let screen = try store.stepScreen(bundleId: bundle, testId: test.id, stepId: saved.steps[0].id)
        let at = try XCTUnwrap(screen.settledAt)
        XCTAssertLessThanOrEqual(at, beforeRetake)  // settled by the first capture, not the retake
    }

    func testNextPressCutsSettleShort() async throws {
        screens.inFlight = 1
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        try await Task.sleep(for: .milliseconds(50))
        let t0 = Date()
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let shot = await poll { (try? self.imageExists(await self.firstStepId())) == true }
        XCTAssertTrue(shot)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.4)
        let ids = await recorder.state?.steps.map(\.id) ?? []
        // Let the window close and the screen file be written.
        let ok = await poll { (try? self.store.stepScreen(bundleId: self.bundle, testId: self.test.id, stepId: ids[0])) != nil }
        XCTAssertTrue(ok)
        let screen = try store.stepScreen(bundleId: bundle, testId: test.id, stepId: ids[0])
        // The attempt ended at the next press: the recording is cut there, like replay cuts at its deadline.
        let at = try XCTUnwrap(screen.settledAt)
        let steps = await recorder.state?.steps ?? []
        XCTAssertGreaterThanOrEqual(at, steps[0].ts)
        XCTAssertLessThanOrEqual(at, steps[1].ts)
        screens.inFlight = 0
        _ = try await recorder.stop()
    }

    func testUnsettledStepKeepsWhenTheAttemptEnded() async throws {
        screens.inFlight = 1
        try await startRecording()
        let pressTs = Date().timeIntervalSince1970
        await recorder.press(udid: udid, key: .down, target: nil, ts: pressTs)
        let shot = await poll { (try? self.imageExists(await self.firstStepId())) == true }
        XCTAssertTrue(shot)
        let saved = try await recorder.stop()
        let screen = try store.stepScreen(bundleId: bundle, testId: test.id, stepId: saved.steps[0].id)
        let at = try XCTUnwrap(screen.settledAt)
        // Busy until stepTimeout (0.5 s): the step is cut where the attempt gave up.
        XCTAssertGreaterThanOrEqual(at, pressTs + 0.4)
    }

    private func allowLaunchSettle() throws {
        test.settings?.launchTimeout = 5
        try store.save(test)
    }

    func testLaunchScreenKeepsSettledAt() async throws {
        try allowLaunchSettle()
        let before = Date().timeIntervalSince1970
        try await startRecording()
        try await Task.sleep(for: .milliseconds(150))
        let pressTs = Date().timeIntervalSince1970
        await recorder.press(udid: udid, key: .down, target: nil, ts: pressTs)
        _ = try await recorder.stop()
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        let at = try XCTUnwrap(launch.settledAt)
        XCTAssertGreaterThanOrEqual(at, before)
        XCTAssertLessThanOrEqual(at, pressTs)
        XCTAssertEqual(ApiCompare.baseline(launch: launch, steps: [], overrides: [:]).launch?.cut, true)
    }

    func testBaselineIndexWriteErrorDoesNotFailSave() async throws {
        try allowLaunchSettle()
        // A launch baseline whose index cannot be rewritten: its folder is read-only.
        let key = store.baselineKey(device: "Apple TV", osVersion: "18.0")
        try store.saveBaselineIndex([LaunchScreen.id: BaselineInfo(source: "r-00000001", at: 1)],
                                    bundleId: bundle, testId: test.id, key: key)
        let dir = try store.baselineURL(bundleId: bundle, testId: test.id, key: key, stepId: LaunchScreen.id)
            .deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }

        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.count, 1)
        XCTAssertNotNil(store.launchScreen(bundleId: bundle, testId: test.id))
    }

    func testFirstPressCutsLaunchSettleShort() async throws {
        try allowLaunchSettle()
        screens.inFlight = 1
        try await startRecording()
        let pressTs = Date().timeIntervalSince1970
        await recorder.press(udid: udid, key: .down, target: nil, ts: pressTs)
        screens.inFlight = 0
        _ = try await recorder.stop()
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertEqual(launch.settledAt, pressTs)
    }

    private var launchImage: URL {
        get throws { try store.stepImageURL(bundleId: bundle, testId: test.id, stepId: LaunchScreen.id) }
    }

    func testOpeningScreenIsCapturedWithSnapshot() async throws {
        try allowLaunchSettle()
        screens.snapshot = playNode
        try await startRecording()
        let url = try launchImage
        let shot = await poll { FileManager.default.fileExists(atPath: url.path) }
        XCTAssertTrue(shot)
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let saved = try await recorder.stop()
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertNotNil(launch.snapshot)
        XCTAssertEqual(launch.focused?.label, "Play")
        XCTAssertTrue(saved.launchScreenshot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testFirstPressDuringLaunchSettleKeepsFallbackSnapshot() async throws {
        try allowLaunchSettle()
        screens.snapshot = playNode
        screens.inFlight = 1
        try await startRecording()
        try await Task.sleep(for: .milliseconds(50))
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let saved = try await recorder.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: try launchImage.path))
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertNotNil(launch.snapshot)
        XCTAssertTrue(saved.launchScreenshot)
        XCTAssertEqual(saved.steps.map(\.screenshot), [true])
        XCTAssertTrue(try imageExists(saved.steps[0].id))
    }

    func testPressDuringBusyLaunchKeepsElementsOfTheScreenOnShow() async throws {
        // The app connects before it draws anything: the first read finds no elements. The picker then appears
        // while the app is still busy, and QA presses before it is idle.
        try allowLaunchSettle()
        screens.snapshot = AXSnapshot(nodes: [], focus: nil)
        screens.inFlight = 1
        try await startRecording()
        try await Task.sleep(for: .milliseconds(100))
        screens.snapshot = playNode
        try await Task.sleep(for: .milliseconds(800))
        await recorder.press(udid: udid, key: .select, target: nil, ts: Date().timeIntervalSince1970)
        _ = try await recorder.stop()
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertEqual(launch.snapshot?.nodes.count, 1)
    }

    func testPressDuringBusyStepKeepsElementsOfTheScreenOnShow() async throws {
        // The press shows a page that fills in before the screen settles; QA presses again before it does.
        let slow = Recorder(store: store, link: link, shots: SlowShots(delay: .milliseconds(1500)), screens: screens,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        recorder = slow
        screens.snapshot = AXSnapshot(nodes: [], focus: nil)
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: Date().timeIntervalSince1970)
        try await Task.sleep(for: .milliseconds(100))
        screens.snapshot = playNode
        try await Task.sleep(for: .milliseconds(800))
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let saved = try await recorder.stop()
        XCTAssertEqual(try screenOf(saved.steps[0].id).snapshot?.nodes.count, 1)
    }

    func testFocusChangeBeforeFirstPressRetakesOpeningScreen() async throws {
        try allowLaunchSettle()
        // The first settle sees frame 1 twice; the retake after the focus change sees frame 2.
        let frames = FrameShots(frames: [1, 1, 2])
        recorder = Recorder(store: store, link: link, shots: frames, screens: screens,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        screens.snapshot = playNode
        try await startRecording()
        let url = try launchImage
        let first = await poll { (try? Data(contentsOf: url)) == Data([1]) }
        XCTAssertTrue(first)
        let beforeRetake = Date().timeIntervalSince1970
        await recorder.focusChanged(udid: udid)
        let retook = await poll { (try? Data(contentsOf: url)) == Data([2]) }
        XCTAssertTrue(retook)
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let saved = try await recorder.stop()
        XCTAssertEqual(try Data(contentsOf: url), Data([2]))
        XCTAssertTrue(saved.launchScreenshot)
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        let at = try XCTUnwrap(launch.settledAt)
        XCTAssertLessThanOrEqual(at, beforeRetake)  // settled by the first capture, not the retake
    }

    func testStopBeforeFirstPressWritesNoOpeningScreen() async throws {
        try allowLaunchSettle()
        screens.inFlight = 1   // the launch capture is still running at stop
        try await startRecording()
        try await Task.sleep(for: .milliseconds(50))
        let saved = try await recorder.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: try launchImage.path))
        XCTAssertFalse(saved.launchScreenshot)
    }

    func testStopBeforeFirstPressKeepsEarlierOpeningScreen() async throws {
        try allowLaunchSettle()
        let url = try launchImage
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([7]).write(to: url)
        screens.inFlight = 1
        try await startRecording()
        try await Task.sleep(for: .milliseconds(50))
        _ = try await recorder.stop()
        XCTAssertEqual(try Data(contentsOf: url), Data([7]))
    }

    func testFirstPressDuringLaunchRetakeKeepsFirstCapture() async throws {
        try allowLaunchSettle()
        let frames = FrameShots(frames: [1, 1, 2])
        recorder = Recorder(store: store, link: link, shots: frames, screens: screens,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        screens.snapshot = playNode
        try await startRecording()
        let url = try launchImage
        let first = await poll { (try? Data(contentsOf: url)) == Data([1]) }
        XCTAssertTrue(first)
        screens.snapshot = twoNodes
        screens.snapshotDelay = .milliseconds(150)
        await recorder.focusChanged(udid: udid)
        try await Task.sleep(for: .milliseconds(100))   // retake settled, its snapshot in flight
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        _ = try await recorder.stop()
        XCTAssertEqual(try Data(contentsOf: url), Data([1]))
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertEqual(launch.snapshot?.nodes.count, 1)
    }

    func testOpeningScreenFocusIsFirstStepTarget() async throws {
        try allowLaunchSettle()
        screens.snapshot = playNode
        try await startRecording()
        let url = try launchImage
        let shot = await poll { FileManager.default.fileExists(atPath: url.path) }
        XCTAssertTrue(shot)
        let target = StepTarget(label: "Next", frame: Rect(x: 50, y: 50, w: 10, h: 10))
        await recorder.press(udid: udid, key: .down, target: target, ts: Date().timeIntervalSince1970)
        _ = try await recorder.stop()
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertEqual(launch.focused, target)
    }

    private var logged: [TestChange] { store.loadChanges(bundleId: bundle, testId: test.id) }

    private func addChange() throws -> TestChange {
        let c = TestChange(at: 1, by: .page, kind: .mockOn, subject: "GET api.example.com/a", weakens: false)
        try store.addChanges([c], bundleId: bundle, testId: test.id)
        return c
    }

    private var changesFile: URL { store.root.appendingPathComponent("tests/\(bundle)/\(test.id)/changes.json") }

    private func change(_ kind: TestChange.Kind, step: Int? = nil, subject: String? = nil) -> TestChange {
        TestChange(at: 1, by: .page, kind: kind, step: step, subject: subject, weakens: true)
    }

    /// Changes of what a full recording replaces.
    private var undone: [TestChange] {
        [change(.checkAdded, step: 1), change(.checkChanged, step: 2), change(.checkRemoved, step: 1), change(.stepDeleted, step: 2),
         change(.rerecorded, step: 2), change(.screenAccepted, step: 0), change(.screenAccepted, step: 1)]
    }

    func testFullRecordingClears() async throws {
        let old = undone + [change(.answerEdited), change(.answerRemoved)]
        try store.addChanges(old, bundleId: bundle, testId: test.id)
        try await startRecording()
        _ = try await recorder.stop()
        XCTAssertEqual(logged, old)   // recorded nothing

        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        _ = try await recorder.stop()
        XCTAssertEqual(logged, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: changesFile.path))
    }

    /// The settings and the opening screen's checks survive a full recording, so their changes stay in force.
    func testFullRecordingKeepsWhatIsStillInForce() async throws {
        let inForce = [change(.settingChanged, subject: "screenMaxDiffPercent"), change(.videoChanged), change(.mockOn), change(.mockOff),
                       change(.ignoreAdded), change(.ignoreRemoved), change(.checkAdded, step: 0), change(.checkChanged, step: 0),
                       change(.checkRemoved, step: 0)]
        try store.addChanges(zip(inForce, undone).flatMap { [$0, $1] } + inForce.dropFirst(undone.count),
                             bundleId: bundle, testId: test.id)
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        _ = try await recorder.stop()
        XCTAssertEqual(logged, inForce)
    }

    /// A re-record from step 1 keeps the opening screen's recorded answers, and so their edits.
    func testRerecordFromStepOneKeepsAnswerChanges() async throws {
        try saveSteps(1)
        let edited = RecordedEntry(id: "d-0000000a", step: nil, method: "GET", url: "https://api.example.com/a", op: nil, vars: nil,
                                   status: 500, headers: [:], body: "{}", edited: true)
        try store.saveData(RecordedData(entries: [edited]), bundleId: bundle, testId: test.id)
        let answers = [change(.answerEdited), change(.answerRemoved)]
        try store.addChanges(answers + undone, bundleId: bundle, testId: test.id)
        try await takeOver(keep: 0)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        _ = try await recorder.stop()
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id).entries, [edited])
        XCTAssertEqual(logged, answers)
    }

    func testAListThatCannotBeWrittenKeepsTheRecording() async throws {
        let fm = FileManager.default
        for keep in [0, 2] {
            try saveSteps(3)
            try store.addChanges([change(.mockOn), change(.stepDeleted)], bundleId: bundle, testId: test.id)
            try fm.setAttributes([.immutable: true], ofItemAtPath: changesFile.path)
            defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: changesFile.path) }
            let before = logged
            try await takeOver(keep: keep)
            await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
            let saved = try await recorder.stop()
            XCTAssertEqual(saved.steps.count, keep + 1)
            XCTAssertEqual(try store.load(bundleId: bundle, id: test.id).steps, saved.steps)
            XCTAssertEqual(logged, before)   // the write did fail
        }
    }

    func testRerecordLogs() async throws {
        let check = Check(id: "c-00000001", kind: .noApiErrors)
        // Checks on: a replaced step, then only a kept one.
        for (checked, weakens) in [(3, true), (1, false)] {
            try? FileManager.default.removeItem(at: changesFile)
            try saveSteps(4)
            var t = try store.load(bundleId: bundle, id: test.id)
            t.steps[checked].checks = [check]
            try store.save(t)
            let old = try addChange()
            try await takeOver(keep: 2)
            await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
            _ = try await recorder.stop(by: .ai)
            XCTAssertEqual(logged.count, 2)
            XCTAssertEqual(logged.first, old)
            XCTAssertEqual(logged.last?.kind, .rerecorded)
            XCTAssertEqual(logged.last?.step, 3)
            XCTAssertEqual(logged.last?.by, .ai)
            XCTAssertEqual(logged.last?.weakens, weakens, "check on step \(checked + 1)")
        }
    }

    func testRerecordOfNothingLogsNothing() async throws {
        try saveSteps(3)
        try await takeOver(keep: 2)
        _ = try await recorder.stop()
        XCTAssertEqual(logged, [])
    }

    /// The page's copy of the test, and a code given for it, stay good.
    func testRecordingNothingSavesNothing() async throws {
        try saveSteps(3)
        let file = store.root.appendingPathComponent("tests/\(bundle)/\(test.id)/test.json")
        let before = try Data(contentsOf: file), saved = try store.load(bundleId: bundle, id: test.id)
        try await takeOver(keep: 2)
        let retaken = try await recorder.stop()
        XCTAssertEqual(retaken, saved)
        XCTAssertEqual(try Data(contentsOf: file), before)
        try await startRecording()
        let again = try await recorder.stop()
        XCTAssertEqual(again, saved)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testTakeOverKeepsOpeningScreen() async throws {
        try allowLaunchSettle()
        try saveSteps(1)
        var t = try store.load(bundleId: bundle, id: test.id)
        t.launchChecks = [Check(id: "c-00000001", kind: .noApiErrors)]
        t.launchScreenshot = true
        try store.save(t)
        let url = try launchImage
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([7]).write(to: url)
        try store.saveLaunchScreen(StepScreen(snapshot: playNode, settledAt: 1), bundleId: bundle, testId: test.id)
        let json = store.root.appendingPathComponent("tests/\(bundle)/\(test.id)/launch.json")
        let jsonBefore = try Data(contentsOf: json)
        try await takeOver(keep: 0)
        await recorder.focusChanged(udid: udid)
        try await Task.sleep(for: .milliseconds(100))
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        let saved = try await recorder.stop()
        XCTAssertEqual(try Data(contentsOf: url), Data([7]))
        XCTAssertEqual(try Data(contentsOf: json), jsonBefore)
        XCTAssertEqual(saved.launchChecks, [Check(id: "c-00000001", kind: .noApiErrors)])
        XCTAssertTrue(saved.launchScreenshot)
    }

    /// A re-record from step 1 has just relaunched the app: it captures the opening screen afresh, keeping its checks.
    func testTakeOverFromStepOneCapturesOpeningScreen() async throws {
        try allowLaunchSettle()
        try saveSteps(1)
        var t = try store.load(bundleId: bundle, id: test.id)
        t.launchChecks = [Check(id: "c-00000001", kind: .noApiErrors)]
        t.launchScreenshot = false
        try store.save(t)
        let url = try launchImage
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([7]).write(to: url)
        try store.saveLaunchScreen(StepScreen(snapshot: nil, settledAt: 1), bundleId: bundle, testId: test.id)
        screens.snapshot = playNode
        try await recorder.takeOver(udid: udid, bundleId: bundle, testId: test.id, keep: 0,
                                    openingScreen: true, launchStart: Date().timeIntervalSince1970)
        let shot = await poll { (try? Data(contentsOf: url)) != Data([7]) }
        XCTAssertTrue(shot)
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let saved = try await recorder.stop()
        XCTAssertNotEqual(try Data(contentsOf: url), Data([7]))
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertNotNil(launch.snapshot)
        XCTAssertEqual(launch.focused?.label, "Play")
        XCTAssertTrue(saved.launchScreenshot)
        XCTAssertEqual(saved.launchChecks, [Check(id: "c-00000001", kind: .noApiErrors)])
    }

    /// The opening screen settled during the lead-in: its cut is the lead's settle, not when the take-over captured it.
    func testTakeOverFromStepOneKeepsLeadSettleTime() async throws {
        try allowLaunchSettle()
        try saveSteps(1)
        let start = Date().timeIntervalSince1970 - 1
        let leadSettled = start + 0.5
        try await recorder.takeOver(udid: udid, bundleId: bundle, testId: test.id, keep: 0,
                                    openingScreen: true, launchStart: start, launchSettledAt: leadSettled)
        let url = try launchImage
        let shot = await poll { FileManager.default.fileExists(atPath: url.path) }
        XCTAssertTrue(shot)
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        _ = try await recorder.stop()
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertEqual(launch.settledAt, leadSettled)
    }

    func testStopWritesLaunchScreenBeforeFirstPress() async throws {
        let clock = Clock(0.5)
        recorder = clocked(clock)
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        _ = try await recorder.stop()
        XCTAssertNotNil(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertTrue(screens.windows.contains { $0.from == 0.5 && $0.to == 1 })
    }

    func testTakeOverWritesNoLaunchScreen() async throws {
        try saveSteps(1)
        try await takeOver(keep: 0)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        _ = try await recorder.stop()
        XCTAssertNil(store.launchScreen(bundleId: bundle, testId: test.id))
    }

    func testTakeOverKeepsPrefix() async throws {
        try saveSteps(3)
        try await takeOver(keep: 1)
        XCTAssertEqual(link.sent, ["cmd.data.off", "cmd.player.start", "cmd.ax.enable", "cmd.record.start"])
        let s = await recorder.state
        XCTAssertEqual(s?.connected, true)
        XCTAssertEqual(s?.keep, 1)
        XCTAssertEqual(changes.all.last??.connected, true)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 11)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.count, 3)
        XCTAssertEqual(saved.steps[0].id, "old0")
        XCTAssertEqual(saved.steps.dropFirst().map(\.action), [.press(.down), .press(.select)])
    }

    func testTakeOverKeepsNoStepsFromFirst() async throws {
        try saveSteps(3)
        try await takeOver(keep: 0)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.map(\.action), [.press(.down)])
    }

    func testReRecordWithoutStepsKeepsSavedSteps() async throws {
        try saveSteps(3)
        try await takeOver(keep: 1)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.map(\.id), ["old0", "old1", "old2"])
    }

    func testTakeOverWhileRecordingThrows() async throws {
        try await startRecording()
        do { try await takeOver(keep: 0); XCTFail("expected throw") } catch RecorderError.alreadyRecording {}
    }

    func testStartStillAppends() async throws {
        try saveSteps(2)
        try await startRecording()
        let s = await recorder.state
        XCTAssertEqual(s?.keep, 2)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 5)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.count, 3)
        XCTAssertEqual(saved.steps.prefix(2).map(\.id), ["old0", "old1"])
    }
}

// MARK: Recorded data

extension RecorderTests {
    private func capture(_ path: String, ts: Double, body: String = "{}", status: Int? = 200, host: String = "a.com",
                         mime: String? = "application/json", query: String = "", headers: [String: String] = [:],
                         served: Bool = false) async {
        await recorder.response(udid: udid, CapturedResponse(
            ts: ts, method: "GET", url: "https://\(host)\(path)\(query)", host: host, path: path, mime: mime, status: status,
            reqBody: nil, respHeaders: headers, respBody: body, served: served))
    }

    private func dataPaths() throws -> [String] {
        try store.loadData(bundleId: bundle, testId: test.id).entries.map { URLComponents(string: $0.url)!.path }
    }

    func testStopSavesDataPerStepAndLaunch() async throws {
        try await startRecording()
        await capture("/boot", ts: 0.5)
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await capture("/home", ts: 1.5)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 2)
        await capture("/detail", ts: 2.5)
        let saved = try await recorder.stop()
        let entries = try store.loadData(bundleId: bundle, testId: test.id).entries
        XCTAssertEqual(try dataPaths(), ["/boot", "/home", "/detail"])
        XCTAssertEqual(entries.map(\.step), [nil, saved.steps[0].id, saved.steps[1].id])
    }

    func testStopSkipsNonApiFailedAndExcluded() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await capture("/a.png", ts: 1.1, mime: "image/png")
        await capture("/failed", ts: 1.2, status: nil)
        await capture("/token", ts: 1.3, host: "iam.example.com")
        await capture("/api", ts: 1.4)
        _ = try await recorder.stop()
        XCTAssertEqual(try dataPaths(), ["/api"])
    }

    func testStopScrubsSecrets() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await capture("/me", ts: 1.1, body: #"{"access_token":"x","title":"t"}"#, query: "?otp=1",
                      headers: ["Authorization": "a", "Content-Type": "application/json"])
        _ = try await recorder.stop()
        let e = try XCTUnwrap(try store.loadData(bundleId: bundle, testId: test.id).entries.first)
        XCTAssertTrue(e.body.contains("<removed>"))
        XCTAssertFalse(e.body.contains(#""x""#))
        XCTAssertFalse(e.url.contains("otp=1"))
        XCTAssertEqual(e.headers, ["Content-Type": "application/json"])
    }

    func testCapturesLargeBodyWhole() async throws {
        let big = "{\"a\":\"" + String(repeating: "x", count: 3_000_000) + "\"}"
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await capture("/big", ts: 1.1, body: big)
        _ = try await recorder.stop()
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id).entries.first?.body.count, big.count)
    }

    private func oldEntry(_ id: String, step: String?, path: String) -> RecordedEntry {
        RecordedEntry(id: id, step: step, method: "GET", url: "https://a.com\(path)", op: nil, vars: nil, status: 200,
                      headers: [:], body: "{}", edited: false)
    }

    func testTakeOverKeepsOldLaunchAndKeptSteps() async throws {
        try saveSteps(2)
        try store.saveData(RecordedData(entries: [oldEntry("d-00000001", step: nil, path: "/launch"),
                                                   oldEntry("d-00000002", step: "old0", path: "/old0"),
                                                   oldEntry("d-00000003", step: "old1", path: "/old1")]), bundleId: bundle, testId: test.id)
        try await takeOver(keep: 1)
        await capture("/before-press", ts: 9)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        await capture("/new", ts: 10.5)
        let saved = try await recorder.stop()
        XCTAssertEqual(try dataPaths(), ["/launch", "/old0", "/new"])
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id).entries.last?.step, saved.steps[1].id)
    }

    /// The launch's responses came during the lead-in, before the take-over's session: its launch data stays.
    func testTakeOverFromStepOneKeepsOldLaunchData() async throws {
        try saveSteps(1)
        try store.saveData(RecordedData(entries: [oldEntry("d-00000001", step: nil, path: "/launch"),
                                                   oldEntry("d-00000002", step: "old0", path: "/old0")]), bundleId: bundle, testId: test.id)
        try await recorder.takeOver(udid: udid, bundleId: bundle, testId: test.id, keep: 0, openingScreen: true, launchStart: 1)
        await capture("/late", ts: 9)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        await capture("/new", ts: 10.5)
        _ = try await recorder.stop()
        XCTAssertEqual(try dataPaths(), ["/launch", "/new"])
    }

    func testPlainRecordOnTestWithStepsKeepsFirstLaunch() async throws {
        try saveSteps(1)
        try store.saveData(RecordedData(entries: [oldEntry("d-00000001", step: nil, path: "/first")]), bundleId: bundle, testId: test.id)
        try await startRecording()
        await capture("/second-launch", ts: 0.5)
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await capture("/s", ts: 1.5)
        _ = try await recorder.stop()
        XCTAssertEqual(try dataPaths(), ["/first", "/s"])
    }

    func testNoStepsLeavesDataUntouched() async throws {
        let old = RecordedData(entries: [oldEntry("d-00000001", step: nil, path: "/first")])
        try store.saveData(old, bundleId: bundle, testId: test.id)
        try await startRecording()
        await capture("/x", ts: 0.5)
        _ = try await recorder.stop()
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id), old)
    }

    // MARK: Recording with mocks on

    private func mock(_ endpoints: String...) throws {
        var t = try store.load(bundleId: bundle, id: test.id)
        t.settings?.mockEndpoints = endpoints
        try store.save(t)
    }

    private func editedEntry(_ id: String, step: String?, path: String) -> RecordedEntry {
        var e = oldEntry(id, step: step, path: path)
        e.status = 500
        e.edited = true
        return e
    }

    func testKeepMocksLeavesDataOn() async throws {
        try await takeOver(keep: 0, keepMocks: true)
        XCTAssertEqual(link.sent, ["cmd.player.start", "cmd.ax.enable", "cmd.record.start"])
        _ = try await recorder.stop()
        try await takeOver(keep: 0)
        XCTAssertTrue(link.sent.contains("cmd.data.off"))
    }

    /// The answer of a replaced step moves to the step it was served in. A mocked endpoint's request that had no
    /// answer reached the real API: it is recorded, after the old ones.
    func testServedAnswersAreNotRecordedAgain() async throws {
        try saveSteps(2)
        try mock("GET a.com/page")
        let mocked = editedEntry("d-00000002", step: "old1", path: "/page")
        try store.saveData(RecordedData(entries: [oldEntry("d-00000001", step: "old0", path: "/old0"), mocked,
                                                   oldEntry("d-00000003", step: "old1", path: "/old1")]), bundleId: bundle, testId: test.id)
        try await takeOver(keep: 1, keepMocks: true)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        await capture("/new", ts: 10.5)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 11)
        await capture("/page", ts: 11.1, status: 500, served: true)
        await capture("/page", ts: 11.2, query: "?id=2")
        await recorder.press(udid: udid, key: .down, target: nil, ts: 12)
        await capture("/page", ts: 12.1, status: 500, served: true)
        let saved = try await recorder.stop()
        let entries = try store.loadData(bundleId: bundle, testId: test.id).entries
        XCTAssertEqual(try dataPaths(), ["/old0", "/page", "/new", "/page"])
        var moved = mocked
        moved.step = saved.steps[2].id
        XCTAssertEqual(entries[1], moved)
        XCTAssertEqual(entries[3].url, "https://a.com/page?id=2")
        XCTAssertFalse(entries[3].edited)
    }

    func testReplacedStepsLoseTheirMockedAnswersWithoutKeepMocks() async throws {
        try saveSteps(1)
        try mock("GET a.com/page")
        try store.saveData(RecordedData(entries: [editedEntry("d-00000001", step: "old0", path: "/page")]), bundleId: bundle, testId: test.id)
        try await takeOver(keep: 0)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        _ = try await recorder.stop()
        XCTAssertEqual(try dataPaths(), [])
    }

    /// A plain recording forgets edits of answers, unless it keeps the answers.
    func testKeepMocksKeepsAnswerChanges() async throws {
        try mock("GET a.com/page")
        let old = editedEntry("d-00000001", step: nil, path: "/page")
        try store.saveData(RecordedData(entries: [old]), bundleId: bundle, testId: test.id)
        let answer = change(.answerEdited, subject: "GET a.com/page")
        try store.addChanges([answer] + undone, bundleId: bundle, testId: test.id)
        try await startRecording(keepMocks: true)
        await capture("/page", ts: 0.5, status: 500, served: true)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        _ = try await recorder.stop()
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id).entries, [old])
        XCTAssertEqual(logged, [answer])
    }

    /// A re-record of the only step, whose answer QA edited, that is ready to stop.
    private func reRecordMockedStep() async throws -> RecordedData {
        try saveSteps(1)
        try mock("GET a.com/page")
        let old = RecordedData(entries: [editedEntry("d-00000001", step: "old0", path: "/page")])
        try store.saveData(old, bundleId: bundle, testId: test.id)
        try await takeOver(keep: 0, keepMocks: true)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        await capture("/page", ts: 10.5, status: 500, served: true)
        return old
    }

    private func testFile(_ name: String) -> URL { root.appendingPathComponent("tests/\(bundle)/\(test.id)/\(name)") }

    /// Stops with a file of the test that can't be replaced.
    private func stopFails(locked name: String, line: UInt = #line) async throws {
        let path = testFile(name).path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
        do { _ = try await recorder.stop(); XCTFail("expected an error", line: line) } catch {}
    }

    func testKeepMocksSurvivesDataThatCannotBeWritten() async throws {
        let old = try await reRecordMockedStep()
        try await stopFails(locked: "data.json")
        XCTAssertEqual(try store.load(bundleId: bundle, id: test.id).steps.map(\.id), ["old0"])
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id), old)
    }

    func testKeepMocksPutsAnswersBackWhenTheTestCannotBeWritten() async throws {
        let old = try await reRecordMockedStep()
        try await stopFails(locked: "test.json")
        XCTAssertEqual(try store.load(bundleId: bundle, id: test.id).steps.map(\.id), ["old0"])
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id), old)
    }

    /// The test is written before the cleanup that fails: its answers have to fit the new steps.
    func testKeepMocksKeepsMovedAnswersWhenOnlyTheCleanupFails() async throws {
        let old = try await reRecordMockedStep()
        try store.saveBaselineIndex(["old0": BaselineInfo(source: "recording", at: 1)], bundleId: bundle, testId: test.id, key: "k")
        try await stopFails(locked: "baselines/k/baselines.json")
        let saved = try store.load(bundleId: bundle, id: test.id)
        XCTAssertEqual(saved.steps.count, 1)
        XCTAssertNotEqual(saved.steps[0].id, "old0")
        try store.save(saved)
        var moved = old.entries[0]
        moved.step = saved.steps[0].id
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id).entries, [moved])
    }

    /// The steps are saved all the same.
    func testRecordingLeavesDataItCannotRead() async throws {
        try saveSteps(1)
        let old = RecordedData(entries: [oldEntry("d-00000001", step: nil, path: "/first")])
        try store.saveData(old, bundleId: bundle, testId: test.id)
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await capture("/s", ts: 1.5)
        let path = testFile("data.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        do { _ = try await recorder.stop(); XCTFail("expected an error") } catch TestStoreError.dataUnreadable {}
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        XCTAssertNotEqual(try store.load(bundleId: bundle, id: test.id).steps.map(\.id), ["old0"])
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id), old)
    }

    /// The first recording of a test keeps nothing of its data.
    func testFirstRecordingReplacesDataItCannotRead() async throws {
        try Data("{".utf8).write(to: testFile("data.json"))
        try await startRecording()
        await capture("/launch", ts: 0.5)
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await capture("/s", ts: 1.5)
        _ = try await recorder.stop()
        XCTAssertEqual(try dataPaths(), ["/launch", "/s"])
    }

    /// A re-record from step 1 keeps the launch's answers, so it needs the old data.
    func testReRecordFromStepOneLeavesDataItCannotRead() async throws {
        try saveSteps(1)
        let broken = Data("{".utf8)
        try broken.write(to: testFile("data.json"))
        try await takeOver(keep: 0)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        do { _ = try await recorder.stop(); XCTFail("expected an error") } catch TestStoreError.dataUnreadable {}
        XCTAssertEqual(try Data(contentsOf: testFile("data.json")), broken)
    }

    func testKeepMocksLeavesUnreadableAnswersAlone() async throws {
        _ = try await reRecordMockedStep()
        let broken = Data("{".utf8)
        try broken.write(to: testFile("data.json"))
        do { _ = try await recorder.stop(); XCTFail("expected an error") } catch TestStoreError.dataUnreadable {}
        XCTAssertEqual(try store.load(bundleId: bundle, id: test.id).steps.map(\.id), ["old0"])
        XCTAssertEqual(try Data(contentsOf: testFile("data.json")), broken)
    }

    /// The Hub passes on that an answer came from the test's data.
    func testHubTellsServedAnswers() async throws {
        let hub = Hub(logPath: nil)
        await hub.attach(recorder)
        let (conn, _) = await hub.probeConnected()
        try await takeOver(keep: 0, keepMocks: true)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 10)
        for (path, served) in [("/page", #","served":true"#), ("/real", "")] {
            let data = #"{"method":"GET","url":"https://a.com\#(path)","host":"a.com","path":"\#(path)","mime":"application/json","status":200,"startTs":11\#(served)}"#
            await hub.probeMessage(conn, text: #"{"v":1,"udid":"\#(udid)","type":"net.response","ts":11,"data":\#(data)}"#)
        }
        _ = try await recorder.stop()
        XCTAssertEqual(try dataPaths(), ["/real"])
    }

    // MARK: Settled flag and previous frame of the kept recording frame

    private func prevURL(_ stepId: String) throws -> URL {
        try store.stepPrevURL(bundleId: bundle, testId: test.id, stepId: stepId)
    }

    private func withFrames(_ frames: [UInt8]) {
        recorder = Recorder(store: store, link: link, shots: FrameShots(frames: frames), screens: screens,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
    }

    func testSettledStepRecordsSettledTrue() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let shot = await poll { (try? self.imageExists(await self.firstStepId())) == true }
        XCTAssertTrue(shot)
        let saved = try await recorder.stop()
        let id = saved.steps[0].id
        XCTAssertEqual(try store.stepScreen(bundleId: bundle, testId: test.id, stepId: id).settled, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try prevURL(id).path))
    }

    func testPressDuringSettleRecordsSettledFalse() async throws {
        recorder = Recorder(store: store, link: link, shots: SlowShots(delay: .milliseconds(150)), screens: screens,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        try await Task.sleep(for: .milliseconds(80))   // capture of step 1 in flight, not settled yet
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let saved = try await recorder.stop()
        let id = saved.steps[0].id
        XCTAssertEqual(try store.stepScreen(bundleId: bundle, testId: test.id, stepId: id).settled, false)
        // Only one frame was taken before the press; none is taken after it, so there is no previous frame.
        XCTAssertFalse(FileManager.default.fileExists(atPath: try prevURL(id).path))
    }

    func testRetakeSettledReplacesFlag() async throws {
        // Busy until the deadline: the first capture keeps frame 2 over frame 1. The retake sees frame 3 twice.
        withFrames([1, 2, 3])
        screens.inFlight = 1
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let id = await firstStepId()
        let url = try store.stepImageURL(bundleId: bundle, testId: test.id, stepId: id)
        let first = await poll { (try? Data(contentsOf: url)) == Data([2]) }
        XCTAssertTrue(first)
        XCTAssertEqual(try Data(contentsOf: prevURL(id)), Data([1]))
        screens.inFlight = 0
        await recorder.focusChanged(udid: udid)
        let retook = await poll { (try? Data(contentsOf: url)) == Data([3]) }
        XCTAssertTrue(retook)
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        _ = try await recorder.stop()
        XCTAssertEqual(try store.stepScreen(bundleId: bundle, testId: test.id, stepId: id).settled, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try prevURL(id).path))
    }

    func testScreensKeepTheVideoRectOfTheirFrame() async throws {
        func rect(_ x: Double) -> PlayerRect { PlayerRect(x: x, y: 0, width: 100, height: 100) }
        try allowLaunchSettle()
        screens.videoRect = rect(1)
        try await startRecording()
        try await Task.sleep(for: .milliseconds(150))
        screens.videoRect = rect(2)
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let first = await firstStepId()
        let shot = await poll { (try? self.imageExists(first)) == true }
        XCTAssertTrue(shot)
        try await Task.sleep(for: .milliseconds(50))
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let second = await poll { await self.recorder.state?.steps.last?.screenshot == true }
        XCTAssertTrue(second)
        // The last screen is taken again at stop.
        screens.videoRect = rect(3)
        let saved = try await recorder.stop()
        XCTAssertEqual(store.launchScreen(bundleId: bundle, testId: test.id)?.videoRect, rect(1))
        XCTAssertEqual(try saved.steps.map { try store.stepScreen(bundleId: bundle, testId: test.id, stepId: $0.id).videoRect },
                       [rect(2), rect(3)])
    }

    func testUnsettledRetakeKeepsPrev() async throws {
        // Busy throughout: each capture takes two frames at its deadline, the first one becoming its previous frame.
        withFrames(Array(1...20))
        screens.inFlight = 1
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        let id = await firstStepId()
        let url = try store.stepImageURL(bundleId: bundle, testId: test.id, stepId: id)
        let first = await poll { (try? Data(contentsOf: url)) == Data([2]) }
        XCTAssertTrue(first)
        await recorder.focusChanged(udid: udid)
        let retook = await poll { (try? Data(contentsOf: url)) == Data([4]) }
        XCTAssertTrue(retook)
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        _ = try await recorder.stop()
        XCTAssertEqual(try store.stepScreen(bundleId: bundle, testId: test.id, stepId: id).settled, false)
        XCTAssertEqual(try Data(contentsOf: prevURL(id)), Data([3]))
        let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertTrue(files.filter { $0.contains("retake") || $0.contains(".new.") }.isEmpty)
    }

    func testReRecordFromStepOneDropsLaunchBaselines() async throws {
        try allowLaunchSettle()
        try saveSteps(1)
        let dir = store.root.appendingPathComponent("tests/\(bundle)/\(test.id)/baselines/k")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let baseline = dir.appendingPathComponent("launch.png")
        try Data([9]).write(to: baseline)
        try await recorder.takeOver(udid: udid, bundleId: bundle, testId: test.id, keep: 0,
                                    openingScreen: true, launchStart: Date().timeIntervalSince1970)
        let url = try launchImage
        let shot = await poll { FileManager.default.fileExists(atPath: url.path) }
        XCTAssertTrue(shot)
        await recorder.press(udid: udid, key: .down, target: nil, ts: Date().timeIntervalSince1970)
        _ = try await recorder.stop()
        XCTAssertNotNil(store.launchScreen(bundleId: bundle, testId: test.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: baseline.path))
    }

    // MARK: Player

    private func sample(_ ts: Double, _ position: Double) -> PlayerSample {
        PlayerSample(ts: ts, player: 1, item: 1,
                     state: PlayerState(status: .playing, position: position, rate: 1, muted: false, players: 1))
    }

    private func event(_ ts: Double, _ kind: PlayerEvent.Kind) -> PlayerEvent {
        PlayerEvent(ts: ts, player: 1, main: true, kind: kind)
    }

    private func playerLog(samples: [PlayerSample], events: [PlayerEvent]) -> PlayerLog {
        var log = PlayerLog()
        log.add(samples: samples)
        events.forEach { log.add(event: $0) }
        return log
    }

    private func launchScreenOf() throws -> StepScreen {
        try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: test.id))
    }

    /// The last window ends at Stop, which is on the wall clock, so these presses are too.
    func testStepsHoldTheirPlayerWindow() async throws {
        let t = Date().timeIntervalSince1970 - 100
        screens.players = playerLog(samples: [sample(t + 2, 1), sample(t + 4, 3), sample(t + 7, 30)],
                                    events: [event(t + 2, .load), event(t + 5, .jump), event(t + 8, .stall),
                                             event(t + 1000, .ended)])
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: t + 1)
        await recorder.press(udid: udid, key: .right, target: nil, ts: t + 5)
        let saved = try await recorder.stop()
        let first = try screenOf(saved.steps[0].id), last = try screenOf(saved.steps[1].id)
        XCTAssertEqual(first.playerEvents?.map(\.kind), [.load])
        XCTAssertEqual(first.player?.position, 3)
        // An event at the press belongs to the new step; one after Stop to none.
        XCTAssertEqual(last.playerEvents?.map(\.kind), [.jump, .stall])
        XCTAssertEqual(last.player?.position, 30)
    }

    func testOpeningScreenHoldsEarlyLoads() async throws {
        screens.players = playerLog(samples: [sample(101, 0), sample(103, 2), sample(106, 5)],
                                    events: [event(99, .stall), event(101, .load), event(105, .jump)])
        let clock = Clock(100)
        recorder = clocked(clock)
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 105)
        _ = try await recorder.stop()
        let launch = try launchScreenOf()
        XCTAssertEqual(launch.playerEvents?.map(\.kind), [.load])
        XCTAssertEqual(launch.player?.position, 2)
        XCTAssertEqual(launch.launchedAt, 100)
    }

    /// The probe keeps only so much, so the opening screen is read at the first press, not at Stop.
    func testOpeningScreenIsReadAtFirstPress() async throws {
        screens.players = playerLog(samples: [sample(101, 1)], events: [event(101, .load)])
        recorder = clocked(Clock(100))
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 105)
        let fake = screens!
        let read = await poll { fake.answered.contains(100) }
        XCTAssertTrue(read)
        screens.players = PlayerLog()
        _ = try await recorder.stop()
        XCTAssertEqual(try launchScreenOf().playerEvents?.map(\.kind), [.load])
    }

    func testNoPlayerLeavesFieldsOut() async throws {
        screens.players = PlayerLog()
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let saved = try await recorder.stop()
        let launchFile = screenFile(saved.steps[0].id).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("launch.json")
        for file in [launchFile, screenFile(saved.steps[0].id)] {
            let json = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(json.contains("\"player\""), json)
            XCTAssertFalse(json.contains("\"playerEvents\""), json)
        }
    }

    func testOldProbeStillRecords() async throws {
        // `FakeScreens` without players answers `.outOfDate`.
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.map(\.screen), [true])
        let screen = try screenOf(saved.steps[0].id)
        XCTAssertNil(screen.player)
        XCTAssertNil(screen.playerEvents)
        XCTAssertNil(try launchScreenOf().player)
    }

    func testAppGoneKeepsWhatWasKnown() async throws {
        screens.players = playerLog(samples: [sample(2, 1)], events: [event(2, .error)])
        screens.appGone = true
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let saved = try await recorder.stop()
        let screen = try screenOf(saved.steps[0].id)
        XCTAssertEqual(screen.playerEvents?.map(\.kind), [.error])
        XCTAssertEqual(screen.player?.position, 1)
    }

    func testRecordingAfterALeadInStartsFresh() async throws {
        let t = Date().timeIntervalSince1970 - 100
        screens.players = playerLog(samples: [sample(t + 1, 1), sample(t + 11, 9)],
                                    events: [event(t + 1, .load), event(t + 11, .jump)])
        try saveSteps(2)
        try await takeOver(keep: 2)
        await recorder.press(udid: udid, key: .select, target: nil, ts: t + 10)
        let saved = try await recorder.stop()
        let screen = try screenOf(saved.steps[2].id)
        XCTAssertEqual(screen.playerEvents?.map(\.kind), [.jump])
        XCTAssertNil(store.launchScreen(bundleId: bundle, testId: test.id))
    }

    /// A probe that hangs makes a reading slow. No press waits for it, and each step still gets its own window.
    func testSlowPlayerReadingDoesNotHoldUpPresses() async throws {
        screens.players = playerLog(samples: [], events: [event(1.5, .load), event(2.5, .jump), event(3.5, .stall)])
        screens.playerDelay = .milliseconds(400)
        recorder = clocked(Clock(0))
        try await startRecording()
        let started = Date()
        for ts in [1.0, 2, 3] { await recorder.press(udid: udid, key: .right, target: nil, ts: ts) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps.count, 3)
        XCTAssertEqual(try saved.steps.map { try screenOf($0.id).playerEvents?.map(\.kind) },
                       [[.load], [.jump], [.stall]])
    }


    /// A hung probe makes the last reading slow: what is pressed meanwhile is after the recording.
    func testPressesWhileStopReadsTheLastWindowAreIgnored() async throws {
        screens.players = PlayerLog()
        screens.playerDelay = .seconds(1)
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let r = recorder!, fake = screens!
        let stopping = Task { try await r.stop() }
        // The last step's window is being read, so it has closed.
        let closed = await poll(times: 1000) { fake.asked.contains(1) }
        XCTAssertTrue(closed)
        await recorder.press(udid: udid, key: .right, target: nil, ts: 2)
        await recorder.press(udid: udid, key: .right, target: nil, ts: 3)
        let saved = try await stopping.value
        XCTAssertEqual(saved.steps.map(\.action), [.press(.select)])

        // The next recording takes presses again.
        screens.playerDelay = .zero
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: 4)
        let again = await recorder.state?.steps.count
        XCTAssertEqual(again, 1)
    }

    /// What a hung probe gives: a slow answer with only what was already heard.
    func testQuickPressesWithAHungProbeKeepWhatWasKnown() async throws {
        screens.players = playerLog(samples: [], events: [event(1.5, .load), event(2.5, .jump), event(3.5, .stall)])
        screens.appGone = true
        screens.playerDelay = .milliseconds(400)
        recorder = clocked(Clock(0))
        try await startRecording()
        let started = Date()
        for ts in [1.0, 2, 3] { await recorder.press(udid: udid, key: .right, target: nil, ts: ts) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2)
        let saved = try await recorder.stop()
        XCTAssertEqual(try saved.steps.map { try screenOf($0.id).playerEvents?.map(\.kind) },
                       [[.load], [.jump], [.stall]])
    }

    func testTakeOverFromStepOneReadsTheOpeningScreenFromTheLeadInsLaunch() async throws {
        screens.players = playerLog(samples: [sample(101, 1)],
                                    events: [event(99, .stall), event(101, .load), event(106, .jump)])
        try saveSteps(2)
        try await recorder.takeOver(udid: udid, bundleId: bundle, testId: test.id, keep: 0,
                                    openingScreen: true, launchStart: 100)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 105)
        let saved = try await recorder.stop()
        XCTAssertEqual(try launchScreenOf().playerEvents?.map(\.kind), [.load])
        XCTAssertEqual(try launchScreenOf().player?.position, 1)
        XCTAssertEqual(try screenOf(saved.steps[0].id).playerEvents?.map(\.kind), [.jump])
        XCTAssertEqual(try launchScreenOf().launchedAt, 100)
        XCTAssertNil(try screenOf(saved.steps[0].id).launchedAt)
    }


    /// The press is ignored, but it still moves the app: the screen after it is not the last step's.
    func testNothingIsCapturedAfterStopClosedTheLastStep() async throws {
        screens.players = PlayerLog()
        try await startRecording()
        await recorder.press(udid: udid, key: .select, target: nil, ts: 1)
        let r = recorder!, fake = screens!
        let shown = await poll { await r.state?.steps.first?.screenshot == true }
        XCTAssertTrue(shown)
        screens.playerDelay = .seconds(1)
        let stopping = Task { try await r.stop() }
        let closed = await poll(times: 1000) { fake.asked.contains(1) }
        XCTAssertTrue(closed)
        // Only the window's reading stays slow, so a capture started now would end before Stop does.
        screens.playerDelay = .zero
        let taken = shots.calls
        shots.frame = 2
        await recorder.press(udid: udid, key: .right, target: nil, ts: 2)
        await recorder.focusChanged(udid: udid)
        let saved = try await stopping.value
        XCTAssertEqual(shots.calls, taken)
        let image = try store.stepImageURL(bundleId: bundle, testId: test.id, stepId: saved.steps[0].id)
        XCTAssertEqual(try Data(contentsOf: image), Data([1]))
    }

    // MARK: Waiting for a step

    func testWaitForStepUntilScreenshot() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        var done = await recorder.waitForStep(after: 0, timeout: .seconds(5))
        XCTAssertEqual(done, true)
        var state = await recorder.state
        XCTAssertEqual(state?.steps.map(\.screenshot), [true])

        // A focus change takes the screenshot again: that one is the final one.
        let taken = shots.calls
        await recorder.focusChanged(udid: udid)
        done = await recorder.waitForStep(after: 0, timeout: .seconds(5))
        XCTAssertEqual(done, true)
        XCTAssertGreaterThan(shots.calls, taken)

        // Only a newer step counts.
        let r = recorder!, u = udid
        let waiting = Task { await r.waitForStep(after: 1, timeout: .seconds(5)) }
        try await Task.sleep(for: .milliseconds(30))
        await r.press(udid: u, key: .down, target: nil, ts: 2)
        done = await waiting.value
        XCTAssertEqual(done, true)
        state = await recorder.state
        XCTAssertEqual(state?.steps.map(\.screenshot), [true, true])
    }

    func testWaitForStepTimesOut() async throws {
        recorder = Recorder(store: store, link: link, shots: EmptyShots(), screens: screens, settle: .milliseconds(10),
                            helloTimeout: .milliseconds(200), match: Self.bytesMatch, onChange: { _ in })
        try await startRecording()
        var done = await recorder.waitForStep(after: 0, timeout: .milliseconds(40))
        XCTAssertNil(done)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        done = await recorder.waitForStep(after: 0, timeout: .milliseconds(40))
        XCTAssertNil(done)
    }

    func testWaitForStepEndsWithTheRecording() async throws {
        try await startRecording()
        let r = recorder!, began = expectation(description: "began")
        let waiting = Task {
            began.fulfill()
            return await r.waitForStep(after: 0, timeout: .seconds(60))
        }
        await fulfillment(of: [began], timeout: 5)
        try await Task.sleep(for: .milliseconds(30))
        let stopped = Date()
        _ = try await r.stop()
        let done = await waiting.value
        XCTAssertNil(done)
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 5)
    }

    func testUnsettledStepSaysSo() async throws {
        try await startRecording()
        screens.inFlight = 1
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        let done = await recorder.waitForStep(after: 0, timeout: .seconds(5))
        XCTAssertEqual(done, false)
    }

    func testRecordedStepsOnlyForItsApp() async throws {
        var steps = await recorder.recordedSteps(udid: udid, bundleId: bundle)
        XCTAssertNil(steps)
        try await startRecording()
        steps = await recorder.recordedSteps(udid: udid, bundleId: bundle)
        XCTAssertEqual(steps, 0)
        await recorder.press(udid: udid, key: .down, target: nil, ts: 1)
        steps = await recorder.recordedSteps(udid: udid, bundleId: bundle)
        XCTAssertEqual(steps, 1)
        steps = await recorder.recordedSteps(udid: "SIM-2", bundleId: bundle)
        XCTAssertNil(steps)
        steps = await recorder.recordedSteps(udid: udid, bundleId: "com.example.other")
        XCTAssertNil(steps)
    }
}

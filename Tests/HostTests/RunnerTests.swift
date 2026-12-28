import XCTest
import UITest
@testable import Host

let testClock: @Sendable () -> Double = { Date().timeIntervalSince1970 }

final class FakeDriver: ReplayDriver, @unchecked Sendable {
    struct Boom: Error {}
    private let lock = NSLock()
    private var _keys: [RemoteKey] = []
    private var _times: [Double] = []
    /// 1-based press number that throws.
    let throwOn: Int?
    /// Runs inside every press, before it returns. Set before playing.
    var onPress: (@Sendable (RemoteKey) -> Void)?
    init(throwOn: Int? = nil) { self.throwOn = throwOn }
    var keys: [RemoteKey] { lock.withLock { _keys } }
    var times: [Double] { lock.withLock { _times } }
    func press(_ key: RemoteKey) async throws -> Int {
        let n = lock.withLock { () -> Int in
            _keys.append(key); _times.append(testClock())
            return _keys.count
        }
        onPress?(key)
        if n == throwOn { throw Boom() }
        return 1
    }
}

final class FakeSignals: ReplaySignals, @unchecked Sendable {
    private let lock = NSLock()
    private var _inFlight = 0
    private var _focusTime: Double?
    /// Returned in order; the last one repeats.
    private var _snapshots: [AXSnapshot?] = []
    private var _activity: (requests: [RunRequest], events: [RunEvent]) = ([], [])
    private var _snapshotCalls = 0
    private var _activityFrom: [Double] = []
    private var _timed: [RunRequest] = []
    private var _windows: [(from: Double, to: Double)] = []
    /// Runs on each `axSnapshot`. Set before playing.
    var onSnapshot: (@Sendable () -> Void)?

    func set(inFlight: Int) { lock.withLock { _inFlight = inFlight } }
    func set(focusTime: Double?) { lock.withLock { _focusTime = focusTime } }
    func set(snapshots: [AXSnapshot?]) { lock.withLock { _snapshots = snapshots } }
    func set(activity: (requests: [RunRequest], events: [RunEvent])) { lock.withLock { _activity = activity } }
    /// Requests with a start time; once any exist, `stepActivity` returns those inside `[from, to)`.
    func set(timed: [RunRequest]) { lock.withLock { _timed = timed } }
    func addTimed(_ r: RunRequest) { lock.withLock { _timed.append(r) } }
    /// Every `stepActivity` window while timed requests exist, in order.
    var windows: [(from: Double, to: Double)] { lock.withLock { _windows } }
    var snapshotCalls: Int { lock.withLock { _snapshotCalls } }
    /// The `from` of every `stepActivity` call.
    var activityFrom: [Double] { lock.withLock { _activityFrom } }

    /// The launched app's version; nil when it did not say.
    var version: String? { get { lock.withLock { _version } } set { lock.withLock { _version = newValue } } }
    private var _version: String?
    func appVersion(udid: String, bundleId: String) async -> String? { version }
    /// The probe's idle answer; nil like an old probe.
    var idle: IdleReport? { get { lock.withLock { _idle } } set { lock.withLock { _idle = newValue } } }
    private var _idle: IdleReport?
    func idleReport(udid: String, bundleId: String, horizon: Double, ignoring: [String]) async -> IdleReport? { lock.withLock { _idle } }
    /// What the players did and will do; a reading sees the part up to its end. Nil: `noWindow` answers instead.
    var player: PlayerLog? { get { lock.withLock { _player } } set { lock.withLock { _player = newValue } } }
    private var _player: PlayerLog? = PlayerLog()
    var noWindow: PlayerReading { get { lock.withLock { _noWindow } } set { lock.withLock { _noWindow = newValue } } }
    private var _noWindow = PlayerReading.outOfDate
    /// Can answer a reading in place of the window it is given. Set before playing.
    var onReading: (@Sendable (PlayerWindow) -> PlayerReading?)?
    /// Every `playerReading` window, in order.
    var playerWindows: [(from: Double, to: Double)] { lock.withLock { _playerWindows } }
    private var _playerWindows: [(from: Double, to: Double)] = []
    func playerReading(udid: String, bundleId: String, from: Double, to: Double) async -> PlayerReading {
        let window = lock.withLock {
            _playerWindows.append((from, to))
            return _player?.window(from: from, to: to)
        }
        guard let window else { return noWindow }
        return onReading?(window) ?? .window(window)
    }
    func inFlight(udid: String, ignoring: [String]) async -> Int { lock.withLock { _inFlight } }
    func lastFocusChange(udid: String) async -> Double? { lock.withLock { _focusTime } }
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot? {
        onSnapshot?()
        return lock.withLock {
            _snapshotCalls += 1
            guard !_snapshots.isEmpty else { return nil }
            return _snapshots.count > 1 ? _snapshots.removeFirst() : _snapshots[0]
        }
    }
    func stepActivity(udid: String, from: Double, to: Double) async -> (requests: [RunRequest], events: [RunEvent]) {
        lock.withLock {
            _activityFrom.append(from)
            guard !_timed.isEmpty else { return _activity }
            _windows.append((from, to))
            return (_timed.filter { r in r.ts.map { from <= $0 && $0 < to } ?? false }, [])
        }
    }
}

extension FakeSignals: ScreenSource {}

final class FakeLauncher: AppRelauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var _launches: [(dataFile: URL?, recordBodies: Bool, player: PlayerSettings?, readPlayer: Bool)] = []
    private var _onRelaunch: (@Sendable () async -> Void)?
    let error: Error?
    init(error: Error? = nil) { self.error = error }
    var calls: Int { lock.withLock { _launches.count } }
    /// The data file and whole-bodies flag of every relaunch, in order.
    var launches: [(dataFile: URL?, recordBodies: Bool, player: PlayerSettings?, readPlayer: Bool)] { lock.withLock { _launches } }
    func set(onRelaunch: @escaping @Sendable () async -> Void) { lock.withLock { _onRelaunch = onRelaunch } }
    func relaunch(udid: String, bundleId: String, firebaseDebug: Bool, dataFile: URL?, recordBodies: Bool,
                  player: PlayerSettings?, readPlayer: Bool) async throws {
        lock.withLock { _launches.append((dataFile, recordBodies, player, readPlayer)) }
        if let hook = lock.withLock({ _onRelaunch }) { await hook() }
        if let error { throw error }
    }
}

final class Updates: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [TestRun] = []
    var all: [TestRun] { lock.withLock { _all } }
    func add(_ r: TestRun) { lock.withLock { _all.append(r) } }
}

/// A driver for queue tests: counts stops and can run a hook inside a press.
final class FakeQueueDriver: ReplayDriver, DriverStopping, @unchecked Sendable {
    let inner = FakeDriver()
    private let lock = NSLock()
    private var _stops = 0
    private var _alive = true
    private var _onPress: (@Sendable () async throws -> Void)?
    private var _onAlive: (@Sendable () async -> Void)?
    private var _onStop: (@Sendable () async -> Void)?
    var isAlive: Bool {
        get async {
            if let hook = lock.withLock({ _onAlive }) { await hook() }
            return lock.withLock { _alive }
        }
    }
    func set(onAlive: @escaping @Sendable () async -> Void) { lock.withLock { _onAlive = onAlive } }
    func set(onStop: @escaping @Sendable () async -> Void) { lock.withLock { _onStop = onStop } }
    func die() { lock.withLock { _alive = false } }
    var stops: Int { lock.withLock { _stops } }
    var keys: [RemoteKey] { inner.keys }
    func set(onPress: @escaping @Sendable () async throws -> Void) { lock.withLock { _onPress = onPress } }
    func press(_ key: RemoteKey) async throws -> Int {
        let n = try await inner.press(key)
        if let hook = lock.withLock({ _onPress }) { try await hook() }
        return n
    }
    func stop() async {
        lock.withLock { _stops += 1 }
        if let hook = lock.withLock({ _onStop }) { await hook() }
    }
}

final class FakeDriverFactory: DriverFactory, @unchecked Sendable {
    let driver = FakeQueueDriver()
    let error: Error?
    let delay: Duration
    private let lock = NSLock()
    private var _starts = 0
    init(error: Error? = nil, delay: Duration = .zero) { self.error = error; self.delay = delay }
    var starts: Int { lock.withLock { _starts } }
    func start(udid: String, bundleId: String) async throws -> ReplayDriver & DriverStopping {
        lock.withLock { _starts += 1 }
        try? await Task.sleep(for: delay)
        if let error { throw error }
        return driver
    }
}

final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [String] = []
    var all: [String] { lock.withLock { _all } }
    func add(_ s: String) { lock.withLock { _all.append(s) } }
}

final class RunProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [RunProgress?] = []
    var all: [RunProgress?] { lock.withLock { _all } }
    func add(_ p: RunProgress?) { lock.withLock { _all.append(p) } }
    /// True once the queue reported its end (a nil after at least one value).
    var ended: Bool { lock.withLock { _all.count > 1 && _all.last! == nil } }
}

final class RunnerTests: XCTestCase {
    var root: URL!
    var store: TestStore!
    var signals: FakeSignals!
    var shots: FakeShots!
    var updates: Updates!
    let bundle = "com.example.app"
    let udid = "SIM-1"
    let small = TestSettings(stepTimeout: 0.3, quiet: 0.02, selectGap: 0.05, launchTimeout: 0.3, focusRecheck: 0.1, stableFor: 0.02, idleHorizon: 0.5)
    let focus = Rect(x: 100, y: 200, w: 300, h: 150)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
        signals = FakeSignals(); shots = FakeShots(); updates = Updates()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    static let sameBytes: @Sendable (URL, URL) -> Bool = { (try? Data(contentsOf: $0)) == (try? Data(contentsOf: $1)) }

    private func makeTest(_ steps: [Step], platform: String = "tvOS", settings: TestSettings? = nil) throws -> UITestCase {
        var t = try store.create(name: "Home", bundleId: bundle, platform: platform, device: "AppleTV14,1", osVersion: "27.0")
        t.steps = steps
        t.settings = settings ?? small
        return t
    }

    private func step(_ id: String, _ key: RemoteKey, label: String? = nil) -> Step {
        Step(id: id, action: .press(key), target: label.map { StepTarget(label: $0, frame: focus) })
    }

    private func snapshot(_ label: String) -> AXSnapshot {
        AXSnapshot(nodes: [AXNode(label: label, value: nil, identifier: nil, traits: 0, frame: focus)], focus: focus)
    }

    private func play(_ test: UITestCase, driver: ReplayDriver, launcher: FakeLauncher = FakeLauncher(),
                      isStopped: @escaping @Sendable () async -> Bool = { false }) async -> TestRun {
        let runner = Runner(store: store, signals: signals, launcher: launcher, shots: shots, now: testClock, match: Self.sameBytes)
        let u = updates!
        return await runner.play(test: test, udid: udid, device: "Apple TV", osVersion: "27.0", firebaseDebug: false,
                                 driver: driver, isStopped: isStopped, onUpdate: { u.add($0) })
    }

    func testAllStepsPassInOrderAndRunIsSaved() async throws {
        let test = try makeTest([step("a", .right, label: "Home"), step("b", .right, label: "Movies"),
                                 step("c", .select, label: "Play")])
        signals.set(snapshots: [snapshot("Launch"), snapshot("Home"), snapshot("Movies"), snapshot("Play")])
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(driver.keys, [.right, .right, .select])
        XCTAssertEqual(run.status, .passed)
        XCTAssertNotNil(run.finishedAt)
        XCTAssertEqual(run.steps.map(\.status), [.passed, .passed, .passed])
        XCTAssertEqual(run.steps.map(\.screenshot), [true, true, true])
        XCTAssertEqual(run.steps.map(\.settled), [true, true, true])
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: test.id).count, 1)
        XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: test.id, runId: run.id), run)
        let img = try store.runImageURL(bundleId: bundle, testId: test.id, runId: run.id, stepId: "c")
        XCTAssertTrue(FileManager.default.fileExists(atPath: img.path))
        XCTAssertEqual(updates.all.first?.status, .running)
        XCTAssertEqual(updates.all.last, run)
    }

    /// Recordings made before the naming rule was fixed hold the name of a text behind the focused element.
    func testOldRecordingWithANameFromBehindTheElementStillPlays() async throws {
        func menu(_ banner: String) -> AXSnapshot {
            AXSnapshot(nodes: [
                AXNode(label: "Home", value: nil, identifier: nil, traits: 1,
                       frame: Rect(x: focus.x - 2, y: focus.y, w: focus.w + 2, h: focus.h)),
                AXNode(label: banner, value: nil, identifier: nil, traits: 64,
                       frame: Rect(x: focus.x + 2, y: focus.y - 1, w: focus.w - 4, h: focus.h / 2))], focus: focus)
        }
        for first in [false, true] {
            let steps = first ? [step("b", .down, label: "Romance")] : [step("a", .left), step("b", .down, label: "Romance")]
            let test = try makeTest(steps)
            let recorded = StepScreen(snapshot: menu("Romance"))
            if first { try store.saveLaunchScreen(recorded, bundleId: bundle, testId: test.id) } else {
                try store.saveStepScreen(recorded, bundleId: bundle, testId: test.id, stepId: "a")
            }
            signals.set(snapshots: Array(repeating: menu("Reality"), count: 3))
            let run = await play(test, driver: FakeDriver())
            XCTAssertEqual(run.status, .passed, run.steps.last?.actual ?? "")
        }
    }

    func testFocusMismatchFailsStepAndSkipsRest() async throws {
        let test = try makeTest([step("a", .right, label: "Home"), step("b", .select, label: "Watch Now"),
                                 step("c", .select)])
        signals.set(snapshots: [snapshot("Launch"), snapshot("Home"), snapshot("Play")])
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed, .skipped])
        XCTAssertEqual(run.steps[1].error, "Focus isn't on the recorded element")
        XCTAssertEqual(run.steps[1].expected, "\"Watch Now\"")
        XCTAssertEqual(run.steps[1].actual, "\"Play\"")
        XCTAssertTrue(run.steps[1].screenshot)
        XCTAssertEqual(driver.keys, [.right])
        XCTAssertEqual(run.status, .failed)
    }

    func testFocusRecheckWaitsForLateFocus() async throws {
        var s = small
        s.focusRecheck = 1
        let test = try makeTest([step("a", .select, label: "Watch Now")], settings: s)
        signals.set(snapshots: [snapshot("Launch"), snapshot("Play"), snapshot("Watch Now")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps[0].status, .passed)
        // The launch screen's read, two focus polls, then the read after the step's frame.
        XCTAssertEqual(signals.snapshotCalls, 4)
    }

    /// A slow screen is not a failure: by default the step waits well past the recorded pace for its focus.
    func testDefaultFocusWaitOutlastsSlowScreen() async throws {
        var s = small
        s.focusRecheck = TestSettings().focusRecheck
        let test = try makeTest([step("a", .select, label: "Watch Now")], settings: s)
        // Ten polls 300 ms apart: the recorded element is focused only after about 2.7 s.
        signals.set(snapshots: [snapshot("Launch")] + Array(repeating: snapshot("Play"), count: 9) + [snapshot("Watch Now")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps[0].status, .passed)
        // Ten focus polls between the launch screen's read and the read after the step's frame.
        XCTAssertEqual(signals.snapshotCalls, 12)
    }

    func testUnreadableScreenFailsStep() async throws {
        let test = try makeTest([step("a", .select, label: "Watch Now")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps[0].status, .failed)
        XCTAssertEqual(run.steps[0].error, "Couldn't read the screen")
    }

    func testUnsettledStepPassesAsNotSettled() async throws {
        let test = try makeTest([step("a", .down)])
        signals.set(inFlight: 1)
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps[0].status, .passed)
        XCTAssertFalse(run.steps[0].settled)
        XCTAssertEqual(run.steps[0].settleReason, .appBusy)
        XCTAssertNotNil(run.steps[0].settledAt)
        XCTAssertNotNil(run.launch?.settledAt)
        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(run.summary.unsettled, 1)
    }

    /// Plays `test` with `frames` as the screen; the frame at index n is the n-th capture, the last one repeats.
    private func playFrames(_ test: UITestCase, _ frames: [UInt8]) async -> (run: TestRun, shots: FrameShots) {
        let framed = FrameShots(frames: frames)
        let runner = Runner(store: store, signals: signals, launcher: FakeLauncher(), shots: framed, now: testClock,
                            match: Self.sameBytes)
        let u = updates!
        let run = await runner.play(test: test, udid: udid, device: "Apple TV", osVersion: "27.0", firebaseDebug: false,
                                    driver: FakeDriver(), isStopped: { false }, onUpdate: { u.add($0) })
        return (run, framed)
    }

    private func stepImage(_ run: TestRun, _ test: UITestCase, _ id: String) throws -> Data {
        try Data(contentsOf: store.runImageURL(bundleId: bundle, testId: test.id, runId: run.id, stepId: id))
    }

    func testMovingScreenPassesWithScreenMoving() async throws {
        let test = try makeTest([step("a", .down)])
        let (run, _) = await playFrames(test, (0..<400).map { UInt8($0 % 2) })

        XCTAssertEqual(run.steps[0].status, .passed)
        XCTAssertFalse(run.steps[0].settled)
        XCTAssertEqual(run.steps[0].settleReason, .screenMoving)
        XCTAssertTrue(run.steps[0].screenshot)
    }

    func testStepScreenshotIsTheStableFrame() async throws {
        let test = try makeTest([step("a", .down)])
        // Launch takes two frames; the step sees 1, 2, 2.
        let (run, _) = await playFrames(test, [1, 1, 1, 2, 2])

        XCTAssertEqual(try stepImage(run, test, "a"), Data([2]))
        XCTAssertNil(run.steps[0].settleReason)
        XCTAssertTrue(run.steps[0].settled)
    }

    func testPassingChecksTakeNoExtraCapture() async throws {
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [textCheck("Watch Now")])])
        signals.set(snapshots: [snapshot("Watch Now")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true])
        XCTAssertEqual(shots.calls, 2 + 2)
    }

    func testChecksThatWaitTakeAnotherStableFrame() async throws {
        var s = small
        s.focusRecheck = 1
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [textCheck("Watch Now")])], settings: s)
        signals.set(snapshots: [snapshot("Launch"), snapshot("Play"), snapshot("Watch Now")])
        let (run, _) = await playFrames(test, [1, 1, 1, 1, 3, 3])

        XCTAssertEqual(run.steps[0].status, .passed)
        XCTAssertEqual(try stepImage(run, test, "a"), Data([3]))
        XCTAssertTrue(run.steps[0].settled)
    }

    /// The frame taken after waited checks decides whether the step settled.
    func testSettleAfterWaitedChecksClearsNotSettled() async throws {
        var s = small
        s.focusRecheck = 1
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [textCheck("Watch Now")])], settings: s)
        signals.set(snapshots: [snapshot("Launch"), snapshot("Play"), snapshot("Watch Now")])
        let sig = signals!
        let driver = FakeDriver()
        // Busy past the step's settle deadline (0.3 s), quiet before the checks end.
        driver.onPress = { _ in
            sig.set(inFlight: 1)
            Task { try? await Task.sleep(for: .milliseconds(400)); sig.set(inFlight: 0) }
        }
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps[0].status, .passed)
        XCTAssertTrue(run.steps[0].settled)
        XCTAssertNil(run.steps[0].settleReason)
    }

    func testDeferredScreenshotUsesStableFrame() async throws {
        let test = try makeTest([step("a", .down), step("b", .select, label: "Watch Now")])
        signals.set(snapshots: [snapshot("Watch Now")])
        // launch 1,1; step a settles on 1,1; the screen changes before step b's focus check: 2,2.
        let (run, _) = await playFrames(test, [1, 1, 1, 1, 2, 2])

        XCTAssertEqual(run.steps.map(\.screenshot), [true, true])
        XCTAssertEqual(try stepImage(run, test, "a"), Data([2]))
    }

    func testOldProbeWithoutIdleStillSettles() async throws {
        let test = try makeTest([step("a", .down)])
        signals.idle = nil
        let run = await play(test, driver: FakeDriver())

        XCTAssertTrue(run.steps[0].settled)
        XCTAssertNil(run.steps[0].settleReason)
    }

    func testPressErrorFailsStep() async throws {
        let test = try makeTest([step("a", .down), step("b", .down)])
        let run = await play(test, driver: FakeDriver(throwOn: 1))

        XCTAssertEqual(run.steps.map(\.status), [.failed, .skipped])
        XCTAssertTrue(run.steps[0].error?.hasPrefix("Couldn't press the button") ?? false)
        XCTAssertEqual(run.status, .failed)
    }

    func testLaunchFailureIsRunError() async throws {
        let test = try makeTest([step("a", .down), step("b", .down)])
        let driver = FakeDriver()
        let run = await play(test, driver: driver, launcher: FakeLauncher(error: RunnerError.appDidNotConnect))

        XCTAssertEqual(run.status, .error)
        XCTAssertEqual(run.error, "The app didn't connect in time")
        XCTAssertEqual(run.steps.map(\.status), [.pending, .pending])
        XCTAssertEqual(driver.keys, [])
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: test.id).count, 1)
    }

    func testLaunchCommandFailureGetsThaiPrefix() async throws {
        let test = try makeTest([step("a", .down)])
        let launcher = FakeLauncher(error: CommandError(description: "simctl launch failed: crashed"))
        let run = await play(test, driver: FakeDriver(), launcher: launcher)

        XCTAssertEqual(run.status, .error)
        XCTAssertEqual(run.error, "Couldn't open the app: simctl launch failed: crashed")
    }

    func testOldProbeIsRunError() async throws {
        let test = try makeTest([step("a", .down)])
        let run = await play(test, driver: FakeDriver(), launcher: FakeLauncher(error: RunnerError.probeTooOld))

        XCTAssertEqual(run.status, .error)
        XCTAssertEqual(run.error, "The probe in the app is out of date — run scripts/build-probe.sh and try again")
    }

    func testStopSkipsRemainingSteps() async throws {
        let test = try makeTest([step("a", .down), step("b", .down), step("c", .down)])
        let driver = FakeDriver()
        let run = await play(test, driver: driver, isStopped: { !driver.keys.isEmpty })

        XCTAssertEqual(run.steps.map(\.status), [.passed, .skipped, .skipped])
        XCTAssertEqual(run.status, .stopped)
        XCTAssertEqual(driver.keys, [.down])
    }

    func testSelectWaitsForGap() async throws {
        var s = small
        s.selectGap = 0.4
        let test = try makeTest([step("a", .select)], settings: s)
        let focusTime = testClock()
        signals.set(focusTime: focusTime)
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps[0].status, .passed)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(driver.times.first) - focusTime, s.selectGap)
    }

    func testIOSTestIsRejected() async throws {
        let test = try makeTest([step("a", .select)], platform: "iOS")
        let launcher = FakeLauncher()
        let run = await play(test, driver: FakeDriver(), launcher: launcher)

        XCTAssertEqual(run.status, .error)
        XCTAssertEqual(run.error, "Replay supports tvOS first — iOS comes later")
        XCTAssertEqual(launcher.calls, 0)
        XCTAssertEqual(run.steps.map(\.status), [.pending])
    }

    func testStepActivityIsStored() async throws {
        let test = try makeTest([step("a", .select)])
        let req = RunRequest(method: "GET", host: "api.example.com", path: "/home", status: 200, durationMs: 120)
        signals.set(activity: ([req], [RunEvent(name: "screen_view")]))
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps[0].requests, [req])
        XCTAssertEqual(run.steps[0].events, ["screen_view"])
        XCTAssertNotNil(run.steps[0].durationMs)
        XCTAssertNotNil(run.steps[0].startedAt)
    }

    // MARK: Checks and screenshots

    private func textCheck(_ text: String) -> Check {
        Check(id: "c-00000001", kind: .textIs, element: StepTarget(label: "x", frame: focus), text: text)
    }

    func testFailedCheckFailsStepAndSkipsRest() async throws {
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [textCheck("Watch Now")]), step("b", .down)])
        signals.set(snapshots: [snapshot("Play")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps.map(\.status), [.failed, .skipped])
        XCTAssertEqual(run.steps[0].checks.map(\.passed), [false])
        XCTAssertEqual(run.steps[0].checks[0].actual, "\"Play\"")
        XCTAssertEqual(run.steps[0].error, "A check failed")
        XCTAssertEqual(run.status, .failed)
    }

    func testCheckWaitsForSlowScreen() async throws {
        var s = small
        s.focusRecheck = 1
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [textCheck("Watch Now")])], settings: s)
        signals.set(snapshots: [snapshot("Play"), snapshot("Play"), snapshot("Watch Now")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps[0].status, .passed)
        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true])
        XCTAssertEqual(signals.snapshotCalls, 3)
    }

    func testNoApiErrorsUsesFinalWindow() async throws {
        let check = Check(id: "c-00000002", kind: .noApiErrors)
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [check])])
        signals.set(activity: ([RunRequest(method: "POST", host: "api.x.com", path: "/graphql", status: 500)], []))
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps[0].status, .failed)
        XCTAssertEqual(run.steps[0].checks.map(\.passed), [false])
        XCTAssertEqual(run.steps[0].checks.first?.checkId, "c-00000002")
    }

    func testCheckWindowStartsAtPress() async throws {
        var s = small
        s.focusRecheck = 1
        let target = StepTarget(label: "Home", frame: focus)
        let test = try makeTest([Step(id: "a", action: .press(.down), target: target,
                                      checks: [Check(id: "c-00000003", kind: .noApiErrors)])], settings: s)
        // The focus check needs a second look (300 ms later) before the press.
        signals.set(snapshots: [snapshot("Launch"), snapshot("Other"), snapshot("Home")])
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps[0].status, .passed)
        let pressed = try XCTUnwrap(driver.times.first)
        XCTAssertGreaterThan(pressed - (run.steps[0].startedAt ?? 0), 0.2)
        // The first window read is the launch's, closed at the press.
        let stepFroms = signals.activityFrom.dropFirst()
        XCTAssertFalse(stepFroms.isEmpty)
        for from in stepFroms { XCTAssertEqual(from, pressed, accuracy: 0.05) }
    }

    private final class LoggingDriver: ReplayDriver {
        let log: StepLog
        init(_ log: StepLog) { self.log = log }
        func press(_ key: RemoteKey) async throws -> Int { log.add("press \(key.rawValue)"); return 1 }
    }

    private final class LoggingShots: Screenshotter, @unchecked Sendable {
        let log: StepLog
        init(_ log: StepLog) { self.log = log }
        func capture(udid: String, to url: URL) async throws {
            log.add("shot")
            try Data([1]).write(to: url)
        }
    }

    func testScreenshotWaitsForNextFocus() async throws {
        let log = StepLog()
        shots = nil
        let runner = Runner(store: store, signals: signals, launcher: FakeLauncher(), shots: LoggingShots(log), now: testClock, match: Self.sameBytes)
        var s = small
        s.focusRecheck = 1
        let test = try makeTest([step("a", .down), step("b", .select, label: "Watch Now")], settings: s)
        signals.set(snapshots: [snapshot("Launch"), snapshot("Play"), snapshot("Play"), snapshot("Watch Now")])
        signals.onSnapshot = { log.add("ax") }
        let run = await runner.play(test: test, udid: udid, device: "Apple TV", osVersion: "27.0", firebaseDebug: false,
                                    driver: LoggingDriver(log), isStopped: { false }, onUpdate: { _ in })

        // Launch settles (2 frames), step a settles, the deferred refresh waits for b's focus, then b settles.
        XCTAssertEqual(log.all.filter { $0 != "ax" }, ["shot", "shot", "press down", "shot", "shot", "shot", "shot", "press select", "shot", "shot"])
        // The refresh waits for the focus check that matched (the fourth snapshot, after the launch screen's), then b's press follows.
        let at = log.all
        let matched = at.indices.filter { at[$0] == "ax" }[3]
        XCTAssertEqual(Array(at[(matched + 1)...].prefix(3)), ["shot", "shot", "press select"])
        XCTAssertEqual(run.steps.map(\.screenshot), [true, true])
    }

    /// Slow on its fifth capture: launch takes two, step a two, so this is the deferred refresh.
    private final class SlowFirstShots: Screenshotter, @unchecked Sendable {
        private let count = NSLock()
        private var n = 0
        func capture(udid: String, to url: URL) async throws {
            let k = count.withLock { () -> Int in n += 1; return n }
            if k == 5 { try await Task.sleep(for: .milliseconds(200)) }
            try Data([1]).write(to: url)
        }
    }

    func testDeferredScreenshotIsNotCountedInNextStepDuration() async throws {
        let runner = Runner(store: store, signals: signals, launcher: FakeLauncher(), shots: SlowFirstShots(), now: testClock, match: Self.sameBytes)
        let test = try makeTest([step("a", .down), step("b", .select, label: "Watch Now")])
        signals.set(snapshots: [snapshot("Watch Now")])
        let run = await runner.play(test: test, udid: udid, device: "Apple TV", osVersion: "27.0", firebaseDebug: false,
                                    driver: FakeDriver(), isStopped: { false }, onUpdate: { _ in })

        XCTAssertEqual(run.steps.map(\.screenshot), [true, true])
        XCTAssertLessThan(try XCTUnwrap(run.steps[0].durationMs), 150)
        XCTAssertLessThan(try XCTUnwrap(run.steps[1].durationMs), 150)
    }

    func testFocusFailureCopiesScreenshotToBothSteps() async throws {
        let test = try makeTest([step("a", .down), step("b", .select, label: "Watch Now")])
        signals.set(snapshots: [snapshot("Play")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed])
        XCTAssertEqual(run.steps.map(\.screenshot), [true, true])
        for id in ["a", "b"] {
            let img = try store.runImageURL(bundleId: bundle, testId: test.id, runId: run.id, stepId: id)
            XCTAssertTrue(FileManager.default.fileExists(atPath: img.path))
        }
    }

    // MARK: Queue

    private func makeRunner(launcher: FakeLauncher = FakeLauncher(),
                            screens: (@Sendable ([TestRun]) async -> Void)? = nil) -> Runner {
        Runner(store: store, signals: signals, launcher: launcher, shots: shots, now: testClock, match: Self.sameBytes,
               screens: screens)
    }

    private func startQueue(_ runner: Runner, _ tests: [UITestCase], factory: DriverFactory,
                            log: RunProgressLog) async throws {
        try await runner.start(udid: udid, bundleId: bundle, tests: tests, device: "Apple TV", osVersion: "27.0",
                               firebaseDebug: false, drivers: factory, onProgress: { log.add($0) })
    }

    private func waitForEnd(_ log: RunProgressLog, timeout: Double = 5) async throws {
        let deadline = testClock() + timeout
        while !log.ended {
            if testClock() >= deadline { XCTFail("queue did not end"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testQueuePlaysEveryTestWithOneDriver() async throws {
        let t1 = try makeTest([step("a", .down)]), t2 = try makeTest([step("b", .up)])
        let factory = FakeDriverFactory(), log = RunProgressLog()
        let runner = makeRunner()
        try await startQueue(runner, [t1, t2], factory: factory, log: log)
        try await waitForEnd(log)

        XCTAssertEqual(factory.starts, 1)
        XCTAssertEqual(factory.driver.stops, 1)
        XCTAssertEqual(factory.driver.keys, [.down, .up])
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t1.id).map(\.status), [.passed])
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t2.id).map(\.status), [.passed])
        XCTAssertNil(log.all.last!)
        let progress = await runner.progress
        XCTAssertNil(progress)
    }

    func testFailedTestDoesNotStopQueue() async throws {
        let t1 = try makeTest([step("a", .select, label: "Watch Now")]), t2 = try makeTest([step("b", .down)])
        signals.set(snapshots: [snapshot("Play")])
        let factory = FakeDriverFactory(), log = RunProgressLog()
        try await startQueue(makeRunner(), [t1, t2], factory: factory, log: log)
        try await waitForEnd(log)

        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t1.id).map(\.status), [.failed])
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t2.id).map(\.status), [.passed])
        XCTAssertEqual(factory.driver.keys, [.down])
    }

    func testDriverFailureMarksEveryQueuedTestError() async throws {
        let t1 = try makeTest([step("a", .down), step("b", .down)]), t2 = try makeTest([step("c", .up)])
        let factory = FakeDriverFactory(error: DriverError.didNotConnect("log")), log = RunProgressLog()
        let launcher = FakeLauncher()
        try await startQueue(makeRunner(launcher: launcher), [t1, t2], factory: factory, log: log)
        try await waitForEnd(log)

        for t in [t1, t2] {
            let summaries = try store.listRuns(bundleId: bundle, testId: t.id)
            XCTAssertEqual(summaries.map(\.status), [.error])
            let run = try store.loadRun(bundleId: bundle, testId: t.id, runId: summaries[0].id)
            XCTAssertTrue(run.error?.contains("log") ?? false)
            XCTAssertEqual(run.steps.map(\.status), t.steps.map { _ in .pending })
            XCTAssertNotNil(run.finishedAt)
        }
        XCTAssertEqual(launcher.calls, 0)
        XCTAssertNil(log.all.last!)
    }

    func testOtherDriverStartFailuresGetThaiErrors() async throws {
        let cases: [(Error, String)] = [
            (RunnerError.appNotInstalled, "Couldn't find this app in the Simulator — install the app first"),
            (CommandError(description: "boom"), "Couldn't start the driver: boom"),
        ]
        let runner = makeRunner()
        for (error, expected) in cases {
            let t = try makeTest([step("a", .down)])
            let log = RunProgressLog()
            try await startQueue(runner, [t], factory: FakeDriverFactory(error: error), log: log)
            try await waitForEnd(log)

            let summaries = try store.listRuns(bundleId: bundle, testId: t.id)
            XCTAssertEqual(summaries.map(\.status), [.error])
            XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: t.id, runId: summaries[0].id).error, expected)
        }
    }

    /// A real `SimulatorDriverFactory` whose simulator steps are fakes; its driver is never started.
    private func simulatorFactory(boot: @escaping @Sendable (String) async throws -> Void,
                                  appContainer: @escaping @Sendable (String, String) async throws -> String) -> SimulatorDriverFactory {
        let driver = Driver(builder: DriverBuilder(sourceDir: root.appendingPathComponent("driver"),
                                                   cacheRoot: root.appendingPathComponent("cache"),
                                                   developerDir: "/Developer", runner: SystemCommandRunner()),
                            spawner: XcodebuildSpawner(), port: 7420)
        return SimulatorDriverFactory(driver: driver, boot: boot, appContainer: appContainer)
    }

    private func driverStartError(_ factory: DriverFactory) async throws -> String? {
        let t = try makeTest([step("a", .down)])
        let log = RunProgressLog()
        try await startQueue(makeRunner(), [t], factory: factory, log: log)
        try await waitForEnd(log)
        let summaries = try store.listRuns(bundleId: bundle, testId: t.id)
        XCTAssertEqual(summaries.map(\.status), [.error])
        return try store.loadRun(bundleId: bundle, testId: t.id, runId: summaries[0].id).error
    }

    func testSimulatorBootFailureGetsThaiError() async throws {
        let factory = simulatorFactory(boot: { _ in throw CommandError(description: "simctl bootstatus failed: x") },
                                       appContainer: { _, _ in XCTFail("container looked up"); return "" })
        let error = try await driverStartError(factory)
        XCTAssertEqual(error, "Couldn't boot the Simulator: simctl bootstatus failed: x")
    }

    func testMissingAppAfterBootIsNotInstalled() async throws {
        let order = StepLog()
        let factory = simulatorFactory(boot: { order.add("boot:\($0)") },
                                       appContainer: { udid, bundleId in
                                           order.add("container:\(udid):\(bundleId)")
                                           throw CommandError(description: "simctl get_app_container failed: x")
                                       })
        let error = try await driverStartError(factory)
        XCTAssertEqual(error, "Couldn't find this app in the Simulator — install the app first")
        XCTAssertEqual(order.all, ["boot:\(udid)", "container:\(udid):\(bundle)"])
    }

    func testSecondStartWhileBusyThrows() async throws {
        let t1 = try makeTest([step("a", .down)])
        let factory = FakeDriverFactory(delay: .milliseconds(300)), log = RunProgressLog()
        let runner = makeRunner()
        try await startQueue(runner, [t1], factory: factory, log: log)
        do {
            try await startQueue(runner, [t1], factory: factory, log: RunProgressLog())
            XCTFail("expected busy")
        } catch RunnerError.busy {}
        try await waitForEnd(log)
        XCTAssertEqual(factory.starts, 1)
    }

    func testStopEndsQueueAndStopsDriver() async throws {
        let t1 = try makeTest([step("a", .down), step("b", .down), step("c", .down)])
        let t2 = try makeTest([step("d", .up)])
        let factory = FakeDriverFactory(), log = RunProgressLog()
        let runner = makeRunner()
        factory.driver.set(onPress: { try? await runner.stop() })
        try await startQueue(runner, [t1, t2], factory: factory, log: log)
        try await waitForEnd(log)

        let summaries = try store.listRuns(bundleId: bundle, testId: t1.id)
        XCTAssertEqual(summaries.map(\.status), [.stopped])
        let run = try store.loadRun(bundleId: bundle, testId: t1.id, runId: summaries[0].id)
        XCTAssertEqual(run.steps.map(\.status), [.passed, .skipped, .skipped])
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t2.id).count, 0)
        XCTAssertEqual(factory.driver.keys, [.down])
        XCTAssertEqual(factory.driver.stops, 1)
        do {
            try await runner.stop()
            XCTFail("expected notRunning")
        } catch RunnerError.notRunning {}
    }

    func testProgressReportsPhasesAndFinished() async throws {
        let t1 = try makeTest([step("a", .down)]), t2 = try makeTest([step("b", .up)])
        let factory = FakeDriverFactory(), log = RunProgressLog()
        try await startQueue(makeRunner(), [t1, t2], factory: factory, log: log)
        try await waitForEnd(log)

        let all = log.all.compactMap { $0 }
        XCTAssertEqual(all.first?.queue, [t1.id, t2.id])
        var phases: [RunPhase] = []
        for p in all where p.index == 0 && phases.last != p.phase { phases.append(p.phase) }
        XCTAssertEqual(phases, [.preparing, .launching, .playing])
        XCTAssertTrue(all.contains { $0.index == 0 && $0.current?.steps.first?.status == .passed })
        XCTAssertEqual(all.last?.finished[t1.id]?.status, .passed)
        XCTAssertEqual(all.last?.finished[t2.id]?.status, .passed)
    }

    private func runLead(_ runner: Runner, _ test: UITestCase, steps: Int, factory: DriverFactory) async throws -> TestRun {
        try await runner.lead(test: test, steps: steps, udid: udid, device: "Apple TV", osVersion: "27.0",
                              firebaseDebug: false, drivers: factory, onProgress: { _ in })
    }

    func testLeadPlaysOnlyFirstSteps() async throws {
        let test = try makeTest([step("a", .right, label: "Home"), step("b", .right, label: "Movies"),
                                 step("c", .select, label: "Play")])
        signals.set(snapshots: [snapshot("Home"), snapshot("Movies"), snapshot("Play")])
        let factory = FakeDriverFactory()
        let runner = makeRunner()
        let run = try await runLead(runner, test, steps: 2, factory: factory)

        XCTAssertEqual(factory.driver.keys, [.right, .right])
        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(run.steps.map(\.status), [.passed, .passed])
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: test.id).count, 0)
        XCTAssertEqual(run.steps.map(\.screenshot), [false, false])
        let imageDir = try store.runImageURL(bundleId: bundle, testId: test.id, runId: run.id, stepId: "a").deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: imageDir.path))
        XCTAssertEqual(factory.driver.stops, 1)
        let progress = await runner.progress
        XCTAssertNil(progress)
    }

    func testLeadStopsAtFailure() async throws {
        let test = try makeTest([step("a", .right, label: "Home"), step("b", .right, label: "Movies")])
        signals.set(snapshots: [snapshot("Other")])
        let factory = FakeDriverFactory()
        let run = try await runLead(makeRunner(), test, steps: 2, factory: factory)

        XCTAssertEqual(run.status, .failed)
        XCTAssertEqual(factory.driver.keys, [])
        XCTAssertEqual(run.steps.map(\.status), [.failed, .skipped])
        XCTAssertEqual(factory.driver.stops, 1)
    }

    func testLeadStoppedDoesNotHandOver() async throws {
        let test = try makeTest([step("a", .down), step("b", .down)])
        let factory = FakeDriverFactory()
        let runner = makeRunner()
        factory.driver.set(onPress: { try? await runner.stop() })
        let run = try await runLead(runner, test, steps: 2, factory: factory)

        XCTAssertEqual(run.status, .stopped)
        XCTAssertEqual(factory.driver.keys, [.down])
    }

    func testLeadZeroStepsOnlyRelaunches() async throws {
        let test = try makeTest([step("a", .down)])
        let factory = FakeDriverFactory(), launcher = FakeLauncher()
        let run = try await runLead(makeRunner(launcher: launcher), test, steps: 0, factory: factory)

        XCTAssertEqual(launcher.calls, 1)
        XCTAssertEqual(factory.starts, 0)
        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(run.steps, [])
    }

    func testLeadStoppedDuringRelaunchOfZeroStepsIsStopped() async throws {
        let test = try makeTest([step("a", .down)])
        let launcher = FakeLauncher()
        let runner = makeRunner(launcher: launcher)
        launcher.set(onRelaunch: { try? await runner.stop() })
        let run = try await runLead(runner, test, steps: 0, factory: FakeDriverFactory())

        XCTAssertEqual(run.status, .stopped)
    }

    func testLeadStoppedDuringLastStepIsStopped() async throws {
        let test = try makeTest([step("a", .down), step("b", .down)])
        let factory = FakeDriverFactory()
        let runner = makeRunner()
        factory.driver.set(onPress: { try? await runner.stop() })
        let run = try await runLead(runner, test, steps: 1, factory: factory)

        XCTAssertEqual(factory.driver.keys, [.down])
        XCTAssertEqual(run.status, .stopped)
        let progress = await runner.progress
        XCTAssertNil(progress)
    }

    func testHandOverKeepsEveryStepOfPassedLead() async throws {
        let test = try makeTest([step("a", .down), step("b", .down), step("c", .down)])
        let run = try await runLead(makeRunner(), test, steps: 3, factory: FakeDriverFactory())

        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(Runner.keep(after: run), 3)
    }

    func testHandOverAfterFocusFailureDropsUnsentStep() async throws {
        let test = try makeTest([step("a", .down, label: "Home"), step("b", .down, label: "Movies"),
                                 step("c", .down, label: "Play")])
        signals.set(snapshots: [snapshot("Home"), snapshot("Other")])
        let factory = FakeDriverFactory()
        let run = try await runLead(makeRunner(), test, steps: 3, factory: factory)

        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed, .skipped])
        XCTAssertEqual(factory.driver.keys, [.down])
        XCTAssertEqual(Runner.keep(after: run), 1)
    }

    func testHandOverAfterCheckFailureKeepsSentStep() async throws {
        let test = try makeTest([step("a", .down), Step(id: "b", action: .press(.down), checks: [textCheck("Watch Now")]),
                                 step("c", .down)])
        signals.set(snapshots: [snapshot("Play")])
        let factory = FakeDriverFactory()
        let run = try await runLead(makeRunner(), test, steps: 3, factory: factory)

        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed, .skipped])
        XCTAssertEqual(factory.driver.keys, [.down, .down])
        XCTAssertEqual(Runner.keep(after: run), 2)
    }

    func testHandOverAfterPressErrorDropsUnsentStep() async throws {
        let test = try makeTest([step("a", .down), step("b", .down), step("c", .down)])
        let run = await play(test, driver: FakeDriver(throwOn: 2))

        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed, .skipped])
        XCTAssertEqual(Runner.keep(after: run), 1)
    }

    func testLeadBusy() async throws {
        let t1 = try makeTest([step("a", .down)])
        let slow = FakeDriverFactory(delay: .milliseconds(300)), log = RunProgressLog()
        let runner = makeRunner()
        try await startQueue(runner, [t1], factory: slow, log: log)
        do {
            _ = try await runLead(runner, t1, steps: 1, factory: FakeDriverFactory())
            XCTFail("expected busy")
        } catch RunnerError.busy {}
        try await waitForEnd(log)
    }

    // MARK: Recorded data

    private func recordedTest(_ steps: [Step]) throws -> UITestCase {
        var s = small
        s.mockEndpoints = ["GET a.com/x"]
        let t = try makeTest(steps, settings: s)
        try store.save(t)
        try store.saveData(RecordedData(entries: [RecordedEntry(id: "d-00000001", step: nil, method: "GET", url: "https://a.com/x",
                                                                op: nil, vars: nil, status: 200, headers: [:], body: "{}",
                                                                edited: false)]),
                           bundleId: bundle, testId: t.id)
        return t
    }

    func testRecordedTestPassesServedFile() async throws {
        let test = try recordedTest([step("a", .down)])
        let launcher = FakeLauncher()
        let run = await play(test, driver: FakeDriver(), launcher: launcher)

        XCTAssertEqual(run.status, .passed)
        let file = try XCTUnwrap(launcher.launches.first?.dataFile)
        let served = try JSONDecoder().decode(ServedData.self, from: Data(contentsOf: file))
        XCTAssertEqual(served.entries.map(\.key), ["GET https://a.com/x"])
    }

    func testRealTestAfterRecordedGetsNoDataFile() async throws {
        let recorded = try recordedTest([step("a", .down)])
        let real = try makeTest([step("b", .up)])
        let launcher = FakeLauncher(), log = RunProgressLog()
        try await startQueue(makeRunner(launcher: launcher), [recorded, real], factory: FakeDriverFactory(), log: log)
        try await waitForEnd(log)

        XCTAssertEqual(launcher.launches.count, 2)
        XCTAssertNotNil(launcher.launches[0].dataFile)
        XCTAssertNil(launcher.launches[1].dataFile)
    }

    func testEveryPlayReadsThePlayerAndPassesItsSettings() async throws {
        var test = try makeTest([step("a", .down)])
        let saved = PlayerSettings(video: .scout)
        test.settings?.player = saved
        let launcher = FakeLauncher()
        _ = await play(test, driver: FakeDriver(), launcher: launcher)
        _ = await play(try makeTest([step("b", .down)]), driver: FakeDriver(), launcher: launcher)
        _ = try await runLead(makeRunner(launcher: launcher), test, steps: 0, factory: FakeDriverFactory())
        XCTAssertEqual(launcher.launches.map(\.player), [saved, nil, saved])
        XCTAssertEqual(launcher.launches.map(\.readPlayer), [true, true, true])
    }

    func testLeadInAsksForWholeBodies() async throws {
        let test = try makeTest([step("a", .down), step("b", .down)])
        let launcher = FakeLauncher()
        _ = try await runLead(makeRunner(launcher: launcher), test, steps: 1, factory: FakeDriverFactory())
        _ = await play(test, driver: FakeDriver(), launcher: launcher)

        XCTAssertEqual(launcher.launches.map(\.recordBodies), [true, false])
    }

    func testDataMissesListUnservedFailedRequests() async throws {
        let requests = [
            RunRequest(method: "GET", host: "a.com", path: "/served", status: 500, served: true),
            RunRequest(method: "GET", host: "a.com", path: "/x", status: 404),
            RunRequest(method: "POST", host: "iam.example.com", path: "/token", status: 401),
            RunRequest(method: "GET", host: "a.com", path: "/ok", status: 200),
        ]
        signals.set(activity: (requests, []))
        let recorded = await play(try recordedTest([step("a", .down)]), driver: FakeDriver())
        XCTAssertEqual(recorded.steps[0].dataMisses.map(\.path), ["/x"])

        let real = await play(try makeTest([step("a", .down)]), driver: FakeDriver())
        XCTAssertEqual(real.steps[0].dataMisses, [])
    }

    func testMockedEndpointWithoutDataIsRunError() async throws {
        var s = small
        s.mockEndpoints = ["GET a.com/x"]
        let test = try makeTest([step("a", .down)], settings: s)
        let launcher = FakeLauncher()
        let run = await play(test, driver: FakeDriver(), launcher: launcher)

        XCTAssertEqual(run.status, .error)
        XCTAssertEqual(run.error, "No recorded data for the mocked endpoints — record the test again or set them to Real")
        XCTAssertEqual(launcher.calls, 0)

        try Data("{".utf8).write(to: store.testDir(test.bundleId, test.id).appendingPathComponent("data.json"))
        let unreadable = await play(test, driver: FakeDriver(), launcher: launcher)
        XCTAssertEqual(unreadable.status, .error)
        XCTAssertEqual(unreadable.error, "Couldn't read the recorded data (data.json)")
        XCTAssertEqual(launcher.calls, 0)
    }

    func testDataMissesOnlyForMockedEndpoints() async throws {
        signals.set(activity: ([
            RunRequest(method: "GET", host: "a.com", path: "/x", status: 500),
            RunRequest(method: "GET", host: "a.com", path: "/y", status: 500),
        ], []))
        let run = await play(try recordedTest([step("a", .down)]), driver: FakeDriver())
        XCTAssertEqual(run.steps[0].dataMisses.map(\.path), ["/x"])
    }

    // MARK: Per-step windows and API diff

    private func req(_ path: String, ts: Double = testClock()) -> RunRequest {
        RunRequest(method: "GET", host: "api.example.com", path: path, status: 200, ts: ts)
    }

    func testLaunchBucketHoldsRequestsBeforeFirstPress() async throws {
        let test = try makeTest([step("a", .down)])
        let launcher = FakeLauncher()
        let sig = signals!
        launcher.set(onRelaunch: { sig.addTimed(self.req("/config")) })
        let run = await play(test, driver: FakeDriver(), launcher: launcher)

        XCTAssertEqual(run.launch?.requests.map(\.path), ["/config"])
        XCTAssertNotNil(run.launch?.settledAt)
        XCTAssertFalse(run.steps[0].requests.contains { $0.path == "/config" })
    }

    func testLateRequestBeforeNextPressBelongsToPreviousStep() async throws {
        let test = try makeTest([step("a", .select), step("b", .right, label: "Home")])
        signals.set(snapshots: [snapshot("Home")])
        let sig = signals!
        let driver = FakeDriver()
        driver.onPress = { key in sig.addTimed(self.req(key == .select ? "/a" : "/b")) }
        // During b's focus check: the launch screen's read comes first.
        signals.onSnapshot = { if sig.snapshotCalls == 1 { sig.addTimed(self.req("/late")) } }
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(run.steps[0].requests.map(\.path), ["/a", "/late"])
        XCTAssertEqual(run.steps[1].requests.map(\.path), ["/b"])
        XCTAssertGreaterThan(try XCTUnwrap(run.steps[0].requests[1].ts), try XCTUnwrap(run.steps[0].settledAt))
    }

    func testWindowsChainWithoutGapOrOverlap() async throws {
        let test = try makeTest([step("a", .down), step("b", .down), step("c", .down)])
        signals.set(timed: [req("/seed", ts: 0)])
        let launcher = FakeLauncher()
        let relaunched = StepLog()
        launcher.set(onRelaunch: { relaunched.add(String(testClock())) })
        let run = await play(test, driver: FakeDriver(), launcher: launcher)

        XCTAssertEqual(run.status, .passed)
        // A window is read again until it closes; the close is the last read of each `from`.
        var closes: [(from: Double, to: Double)] = []
        for w in signals.windows {
            if let last = closes.last, last.from == w.from { closes[closes.count - 1] = w } else { closes.append(w) }
        }
        XCTAssertEqual(closes.count, 4)
        for k in 0..<(closes.count - 1) { XCTAssertEqual(closes[k].to, closes[k + 1].from) }
        XCTAssertLessThanOrEqual(closes[0].from, try XCTUnwrap(relaunched.all.first.flatMap(Double.init)))
        XCTAssertLessThan(closes[0].from, try XCTUnwrap(run.steps[0].startedAt))
    }

    func testNextStepFocusFailureClosesPreviousWindow() async throws {
        let test = try makeTest([step("a", .down), step("b", .select, label: "Watch Now")])
        signals.set(snapshots: [snapshot("Play")])
        let sig = signals!
        signals.onSnapshot = { sig.addTimed(self.req("/late")) }
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.status, .failed)
        XCTAssertTrue(run.steps[0].requests.contains { $0.path == "/late" })
        XCTAssertEqual(run.steps[1].requests, [])
    }

    private func saveRecording(_ test: UITestCase) throws {
        try store.saveStepScreen(StepScreen(requests: [req("/home", ts: 1), req("/gone", ts: 1)], settledAt: 2),
                                 bundleId: bundle, testId: test.id, stepId: "a")
    }

    func testStepDiffAgainstRecording() async throws {
        let test = try makeTest([step("a", .down)])
        try saveRecording(test)
        let sig = signals!
        let driver = FakeDriver()
        driver.onPress = { _ in sig.addTimed(self.req("/home")); sig.addTimed(self.req("/new")) }
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps[0].api, ApiDiff(extra: ["GET api.example.com/new"], missing: ["GET api.example.com/gone"],
                                                 background: [], cut: true))
    }

    func testNoRecordingMeansNoDiff() async throws {
        let test = try makeTest([step("a", .down)])
        let sig = signals!
        let driver = FakeDriver()
        driver.onPress = { _ in sig.addTimed(self.req("/home")) }
        let run = await play(test, driver: driver)

        XCTAssertNil(run.steps[0].api)
        XCTAssertNotNil(run.launch)
        XCTAssertNil(run.launch?.api)
    }

    func testApiMatchesRecordingCheckFailsStep() async throws {
        let check = Check(id: "c-00000004", kind: .apiMatchesRecording)
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [check])])
        try saveRecording(test)
        let sig = signals!

        let driver = FakeDriver()
        driver.onPress = { _ in sig.addTimed(self.req("/home")) }
        let failed = await play(test, driver: driver)
        XCTAssertEqual(failed.steps[0].status, .failed)
        XCTAssertTrue(try XCTUnwrap(failed.steps[0].checks.first?.actual).contains("Missing: GET api.example.com/gone"))

        signals = FakeSignals()
        let sig2 = signals!
        let driver2 = FakeDriver()
        driver2.onPress = { _ in sig2.addTimed(self.req("/home")); sig2.addTimed(self.req("/gone")) }
        let passed = await play(test, driver: driver2)
        XCTAssertEqual(passed.steps[0].status, .passed)
    }

    /// Once the strict check has passed, a late call while another check still polls does not undo it.
    func testStrictCheckStaysPassedWhileOtherChecksPoll() async throws {
        var s = small
        s.focusRecheck = 1
        let strict = Check(id: "c-00000004", kind: .apiMatchesRecording)
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [textCheck("Watch Now"), strict])], settings: s)
        try store.saveStepScreen(StepScreen(requests: [req("/home", ts: 1)], settledAt: 2), bundleId: bundle, testId: test.id, stepId: "a")
        let sig = signals!
        let driver = FakeDriver()
        driver.onPress = { _ in sig.addTimed(self.req("/home")) }
        signals.set(snapshots: [snapshot("Launch"), snapshot("Play"), snapshot("Watch Now")])
        // /late starts during the second poll, after the strict check passed on the first (the launch screen's read is first).
        signals.onSnapshot = { if sig.snapshotCalls == 2 { sig.addTimed(self.req("/late")) } }
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true, true])
        XCTAssertEqual(run.steps[0].status, .passed)
    }

    /// A call that starts after the step settled but before its checks ended is inside both the strict check's window
    /// and the step's diff.
    func testStrictCheckAndDiffShareTheChecksWindow() async throws {
        let check = Check(id: "c-00000004", kind: .apiMatchesRecording)
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [check])])
        try saveRecording(test)
        let sig = signals!
        let driver = FakeDriver()
        driver.onPress = { _ in sig.addTimed(self.req("/home")) }
        // The check's first poll reads the screen, then the activity: /gone starts in between.
        signals.onSnapshot = { sig.addTimed(self.req("/gone")) }
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true])
        XCTAssertEqual(run.steps[0].api?.missing, [])
        XCTAssertEqual(run.steps[0].api?.extra, [])
    }

    func testStrictCheckAndDiffAgreeWhenChecksWaited() async throws {
        var s = small
        s.focusRecheck = 1
        let strict = Check(id: "c-00000004", kind: .apiMatchesRecording)
        let test = try makeTest([Step(id: "a", action: .press(.down), checks: [textCheck("Watch Now"), strict])], settings: s)
        try saveRecording(test)
        let sig = signals!
        let driver = FakeDriver()
        driver.onPress = { _ in sig.addTimed(self.req("/home")) }
        signals.set(snapshots: [snapshot("Play"), snapshot("Watch Now")])
        // /gone starts during the second poll.
        signals.onSnapshot = { if sig.snapshotCalls == 1 { sig.addTimed(self.req("/gone")) } }
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true, true])
        XCTAssertEqual(run.steps[0].api?.missing, [])
    }

    /// Without checks the diff window ends at the settle: a call after it is not in the diff.
    func testNoChecksDiffCutsAtSettle() async throws {
        let test = try makeTest([step("a", .down)])
        try saveRecording(test)
        let sig = signals!
        let driver = FakeDriver()
        driver.onPress = { _ in sig.addTimed(self.req("/home")); sig.addTimed(self.req("/gone")); sig.addTimed(self.req("/late", ts: testClock() + 100)) }
        let run = await play(test, driver: driver)

        XCTAssertLessThan(try XCTUnwrap(run.steps[0].settledAt), testClock() + 50)
        XCTAssertEqual(run.steps[0].api?.extra, [])
    }
    /// Recorded then replayed: the launch and a step cut short by the next press both keep a cut, so calls QA's app
    /// made while QA sat on a settled screen are not expected again.
    func testRecordingCutsLaunchAndCutShortStepForReplay() async throws {
        var test = try makeTest([])
        try store.save(test)
        let rec = FakeSignals()
        rec.set(timed: [req("/seed", ts: 0)])
        rec.set(inFlight: 1)
        let recorder = Recorder(store: store, link: FakeLink(), shots: shots, screens: rec, settle: .milliseconds(30),
                                helloTimeout: .milliseconds(200), match: Self.sameBytes, onChange: { _ in })
        let u = udid, b = bundle, id = test.id
        let starting = Task { try await recorder.start(udid: u, bundleId: b, testId: id, launch: { _ in }) }
        for _ in 0..<100 where await recorder.state == nil { try await Task.sleep(for: .milliseconds(10)) }
        await recorder.probeHello(udid: u, bundleId: b, supportsCommands: true)
        try await starting.value
        rec.addTimed(req("/config"))
        rec.set(inFlight: 0)
        try await Task.sleep(for: .milliseconds(200))
        // QA looks at the settled home screen; the app makes a lazy call meanwhile.
        rec.addTimed(req("/lazy"))
        rec.set(inFlight: 1)
        let pressA = testClock()
        await recorder.press(udid: u, key: .down, target: nil, ts: pressA)
        rec.addTimed(req("/a"))
        try await Task.sleep(for: .milliseconds(50))
        // QA presses again before step a settled.
        let pressB = testClock()
        await recorder.press(udid: u, key: .right, target: nil, ts: pressB)
        rec.set(inFlight: 0)
        rec.addTimed(req("/b"))
        try await Task.sleep(for: .milliseconds(150))
        test = try await recorder.stop()
        XCTAssertEqual(test.steps.count, 2)

        let sig = signals!
        sig.set(timed: [req("/seed", ts: 0)])
        let launcher = FakeLauncher()
        launcher.set(onRelaunch: { sig.addTimed(self.req("/config")) })
        let driver = FakeDriver()
        driver.onPress = { key in sig.addTimed(self.req(key == .down ? "/a" : "/b")) }
        let run = await play(test, driver: driver, launcher: launcher)

        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(run.launch?.api?.cut, true)
        XCTAssertEqual(run.launch?.api?.missing, [])
        XCTAssertEqual(run.steps[0].api?.cut, true)
        XCTAssertEqual(run.steps[0].api?.missing, [])
        XCTAssertEqual(run.steps[1].api?.missing, [])
    }

    // MARK: Opening screen

    func testLaunchChecksPassAndScreenshotIsSaved() async throws {
        var test = try makeTest([step("a", .right, label: "Home")])
        test.launchChecks = [textCheck("Home")]
        signals.set(snapshots: [snapshot("Home")])
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.launch?.checks.count, 1)
        XCTAssertEqual(run.launch?.checks.map(\.passed), [true])
        XCTAssertEqual(run.launch?.screenshot, true)
        let img = try store.runImageURL(bundleId: bundle, testId: test.id, runId: run.id, stepId: LaunchScreen.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: img.path))
        XCTAssertEqual(driver.keys, [.right])
        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(run.steps.map(\.status), [.passed])
        XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: test.id, runId: run.id), run)
    }

    private func renameCheck(_ from: String, to: String) -> Check {
        Check(id: "c-00000002", kind: .textIs, element: StepTarget(label: from, frame: focus), text: to)
    }

    func testFocusFollowsOpeningScreenTextCheck() async throws {
        // Recorded data renamed the profile: the opening screen's check expects the new name, and step 1's focus
        // check follows it.
        var test = try makeTest([step("a", .select, label: "Profile1")])
        test.launchChecks = [renameCheck("Profile1", to: "Profile2")]
        signals.set(snapshots: [snapshot("Profile2")])
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps.map(\.status), [.passed])
        XCTAssertEqual(driver.keys, [.select])
    }

    func testFocusFollowsPreviousStepTextCheck() async throws {
        let test = try makeTest([Step(id: "a", action: .press(.down), target: StepTarget(label: "Home", frame: focus),
                                      checks: [renameCheck("Watch Now", to: "Play now")]),
                                 step("b", .select, label: "Watch Now")])
        signals.set(snapshots: [snapshot("Launch"), snapshot("Home"), snapshot("Play now")])
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.steps.map(\.status), [.passed, .passed])
        XCTAssertEqual(driver.keys, [.down, .select])
    }

    func testFailedLaunchCheckStopsBeforeStepOne() async throws {
        var test = try makeTest([step("a", .down), step("b", .down)])
        test.launchChecks = [textCheck("Watch Now")]
        signals.set(snapshots: [snapshot("Play")])
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.status, .failed)
        XCTAssertEqual(driver.keys, [])
        XCTAssertEqual(run.launch?.checks.map(\.passed), [false])
        XCTAssertEqual(run.steps.map(\.stepId), ["a", "b"])
        XCTAssertEqual(run.steps.map(\.status), [.skipped, .skipped])
        XCTAssertEqual(run.steps.map(\.screenshot), [false, false])
        for id in ["a", "b"] {
            let img = try store.runImageURL(bundleId: bundle, testId: test.id, runId: run.id, stepId: id)
            XCTAssertFalse(FileManager.default.fileExists(atPath: img.path))
        }
        XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: test.id, runId: run.id), run)
    }

    /// A call that starts after the launch settled but before its checks ended is inside both the strict check's window
    /// and the launch's diff.
    func testLaunchCheckCutIsChecksEnd() async throws {
        var test = try makeTest([step("a", .down)])
        test.launchChecks = [Check(id: "c-00000004", kind: .apiMatchesRecording)]
        try store.saveStepScreen(StepScreen(requests: [req("/config", ts: 1), req("/gone", ts: 1)], settledAt: 2),
                                 bundleId: bundle, testId: test.id, stepId: LaunchScreen.id)
        let sig = signals!
        let launcher = FakeLauncher()
        launcher.set(onRelaunch: { sig.addTimed(self.req("/config")) })
        // The check's first poll reads the screen, then the activity: /gone starts in between.
        signals.onSnapshot = { sig.addTimed(self.req("/gone")) }
        let run = await play(test, driver: FakeDriver(), launcher: launcher)

        XCTAssertEqual(run.launch?.checks.map(\.passed), [true])
        XCTAssertEqual(run.launch?.api?.missing, [])
        XCTAssertEqual(run.launch?.api?.extra, [])
        XCTAssertEqual(run.status, .passed)
    }

    func testWaitedLaunchChecksSettleAgain() async throws {
        var s = small
        s.focusRecheck = 1
        var test = try makeTest([], settings: s)
        test.launchChecks = [textCheck("Watch Now")]
        signals.set(snapshots: [snapshot("Play"), snapshot("Watch Now")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.launch?.checks.map(\.passed), [true])
        // Two frames for the launch settle, two for the settle after the checks.
        XCTAssertEqual(shots.calls, 4)
        XCTAssertEqual(run.launch?.screenshot, true)
        XCTAssertEqual(run.launch?.settled, true)
        XCTAssertEqual(run.status, .passed)
    }

    func testLeadRunsLaunchChecks() async throws {
        var test = try makeTest([step("a", .down), step("b", .down)])
        test.launchChecks = [textCheck("Watch Now")]
        signals.set(snapshots: [snapshot("Play")])
        let factory = FakeDriverFactory()
        let run = try await runLead(makeRunner(), test, steps: 1, factory: factory)

        XCTAssertEqual(run.status, .failed)
        XCTAssertEqual(factory.driver.keys, [])
        XCTAssertEqual(run.launch?.screenshot, false)
        // Nothing was replayed, so a re-record keeps no step.
        XCTAssertEqual(Runner.keep(after: run), 0)
    }

    func testNoLaunchChecksKeepsTodaysLaunch() async throws {
        let test = try makeTest([step("a", .down)])
        let driver = FakeDriver()
        let run = await play(test, driver: driver)

        XCTAssertEqual(run.launch?.checks, [])
        XCTAssertEqual(run.launch?.settled, true)
        XCTAssertEqual(run.launch?.screenshot, true)
        XCTAssertLessThanOrEqual(try XCTUnwrap(run.launch?.settledAt), try XCTUnwrap(driver.times.first))
        // No check reads: one read for the launch screen and one for the step's, after their frames.
        XCTAssertEqual(signals.snapshotCalls, 2)
        XCTAssertEqual(run.status, .passed)
    }

    func testStopDuringFailingLaunchChecksIsStopped() async throws {
        var test = try makeTest([step("a", .down), step("b", .down)])
        test.launchChecks = [textCheck("Watch Now")]
        signals.set(snapshots: [snapshot("Play")])
        let driver = FakeDriver()
        let run = await play(test, driver: driver, isStopped: { true })

        XCTAssertEqual(run.status, .stopped)
        XCTAssertEqual(driver.keys, [])
        XCTAssertEqual(run.steps.map(\.status), [.skipped, .skipped])
    }

    func testLeadZeroStepsSkipsLaunchChecks() async throws {
        var test = try makeTest([step("a", .down)])
        test.launchChecks = [textCheck("Watch Now")]
        signals.set(snapshots: [snapshot("Play")])
        let launcher = FakeLauncher()
        let run = try await runLead(makeRunner(launcher: launcher), test, steps: 0, factory: FakeDriverFactory())

        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(launcher.calls, 1)
        XCTAssertEqual(signals.snapshotCalls, 0)
        XCTAssertEqual(run.launch?.checks, [])
    }

    func testLaunchChecksRunWhilePlaying() async throws {
        var test = try makeTest([])
        test.launchChecks = [textCheck("Home")]
        let runner = makeRunner()
        let phases = PhaseLog()
        let sig = signals!
        signals.set(snapshots: [snapshot("Home")])
        signals.onSnapshot = { phases.mark() }
        let log = RunProgressLog()
        phases.source = log
        try await startQueue(runner, [test], factory: FakeDriverFactory(), log: log)
        try await waitForEnd(log)

        XCTAssertEqual(phases.seen, [.playing])
        XCTAssertEqual(sig.snapshotCalls, 1)
    }

    // MARK: Screen facts

    func testDeferredStepKeepsItsRetakeSettled() async throws {
        let test = try makeTest([step("a", .down), step("b", .select, label: "Watch Now")])
        signals.set(snapshots: [snapshot("Watch Now")])
        // launch 1,1; step a settles on 1,1; from the retake on the screen never stops moving.
        let (run, _) = await playFrames(test, [1, 1, 1, 1] + (0..<400).map { UInt8(2 + $0 % 2) })

        XCTAssertTrue(run.steps[0].settled)
        XCTAssertEqual(run.steps[0].frameSettled, false)
        XCTAssertFalse(run.steps[0].frameCopied)
        let prev = try store.runPrevURL(bundleId: bundle, testId: test.id, runId: run.id, stepId: "a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: prev.path))
    }

    func testCopiedImageIsMarked() async throws {
        let test = try makeTest([step("a", .down), step("b", .select, label: "Watch Now")])
        signals.set(snapshots: [snapshot("Play")])
        let run = await play(test, driver: FakeDriver())

        // b's focus check failed before b pressed: the screen it failed on is a's own screen, not b's.
        XCTAssertEqual(run.steps.map(\.frameCopied), [false, true])
        XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: test.id, runId: run.id).steps.map(\.frameCopied), [false, true])
        XCTAssertEqual(run.steps[0].frameSettled, true)

        // a is compared and can become a baseline; b never is.
        try store.save(test)
        let out = await ScreenPass(store: store, onRun: { _ in }).compare(run)
        XCTAssertEqual(out.steps[0].screen?.status, .newBaseline)
        XCTAssertEqual(out.steps[1].screen?.skip, .notPlayed)
        let key = store.baselineKey(device: run.device, osVersion: run.osVersion)
        let a = try store.baselineURL(bundleId: bundle, testId: test.id, key: key, stepId: "a")
        let b = try store.baselineURL(bundleId: bundle, testId: test.id, key: key, stepId: "b")
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.path))
    }

    private func savedSnapshot(_ run: TestRun, _ test: UITestCase, _ id: String) throws -> AXSnapshot? {
        let url = try store.runSnapshotURL(bundleId: bundle, testId: test.id, runId: run.id, stepId: id)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try JSONDecoder().decode(AXSnapshot.self, from: data)
    }

    func testRunSavesSnapshotPerStep() async throws {
        let test = try makeTest([step("a", .down), step("b", .select, label: "Watch Now")])
        signals.set(snapshots: [snapshot("Watch Now")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.status, .passed)
        for id in [LaunchScreen.id, "a", "b"] {
            XCTAssertEqual(try savedSnapshot(run, test, id), snapshot("Watch Now"), id)
        }
    }

    func testCheckSnapshotIsReused() async throws {
        var test = try makeTest([Step(id: "a", action: .press(.down), checks: [textCheck("Watch Now")])])
        test.launchChecks = [textCheck("Watch Now")]
        signals.set(snapshots: [snapshot("Watch Now")])
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.status, .passed)
        // One poll for the launch checks, one for the step's: the snapshots they read are the ones saved.
        XCTAssertEqual(signals.snapshotCalls, 2)
        XCTAssertNotNil(try savedSnapshot(run, test, LaunchScreen.id))
        XCTAssertNotNil(try savedSnapshot(run, test, "a"))
    }

    func testScreenInputsRecordEditedEndpoints() async throws {
        var s = small
        s.screenMaxDiffPercent = 0.5
        s.screenMinSpotPercent = 0.01
        let test = try makeTest([step("a", .down)], settings: s)
        let edited = RecordedEntry(id: "e1", step: "a", method: "get", url: "https://api.example.com/home/", op: nil, vars: nil,
                                   status: 200, headers: [:], body: "{}", edited: true)
        var plain = edited
        plain.id = "e2"; plain.url = "https://api.example.com/menu"; plain.edited = false
        try store.saveData(RecordedData(entries: [edited, plain]), bundleId: bundle, testId: test.id)
        let run = await play(test, driver: FakeDriver())

        XCTAssertEqual(run.screenInputs, ScreenInputs(editedEndpoints: ["GET api.example.com/home"],
                                                      maxDiffPercent: 0.5, minSpotPercent: 0.01))
    }

    func testScreenPassRunsOnlyAfterQueueEnds() async throws {
        let t1 = try makeTest([step("a", .down)]), t2 = try makeTest([step("b", .up)])
        let log = RunProgressLog(), calls = PassLog()
        let s = store!
        let runner = makeRunner(screens: { runs in
            let pending = runs.map { (try? s.loadRun(bundleId: $0.bundleId, testId: $0.testId, runId: $0.id))?.screensPending }
            calls.add(runs: runs, at: testClock(), ended: log.ended, pending: pending)
        })
        try await startQueue(runner, [t1, t2], factory: FakeDriverFactory(), log: log)
        try await waitForEnd(log)
        let deadline = testClock() + 5
        while calls.all.isEmpty, testClock() < deadline { try await Task.sleep(for: .milliseconds(10)) }

        let all = calls.all
        XCTAssertEqual(all.count, 1)
        let call = try XCTUnwrap(all.first)
        XCTAssertEqual(call.runs.map(\.testId), [t1.id, t2.id])
        XCTAssertTrue(call.ended)
        XCTAssertEqual(call.pending, [true, true])
        for r in call.runs { XCTAssertLessThanOrEqual(try XCTUnwrap(r.finishedAt), call.at) }
    }

    func testLeadDoesNotRunScreenPass() async throws {
        let test = try makeTest([step("a", .down)])
        let calls = PassLog()
        let runner = makeRunner(screens: { calls.add(runs: $0, at: testClock(), ended: true, pending: []) })
        let run = try await runLead(runner, test, steps: 1, factory: FakeDriverFactory())

        XCTAssertEqual(run.status, .passed)
        XCTAssertFalse(run.screensPending)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(calls.all.isEmpty)
    }
}

/// Every call of a queue's screen pass.
final class PassLog: @unchecked Sendable {
    struct Call { var runs: [TestRun]; var at: Double; var ended: Bool; var pending: [Bool?] }
    private let lock = NSLock()
    private var _all: [Call] = []
    var all: [Call] { lock.withLock { _all } }
    func add(runs: [TestRun], at: Double, ended: Bool, pending: [Bool?]) {
        lock.withLock { _all.append(Call(runs: runs, at: at, ended: ended, pending: pending)) }
    }
}

/// The run phase reported last whenever a snapshot was read.
final class PhaseLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _seen: [RunPhase] = []
    var source: RunProgressLog?
    var seen: [RunPhase] { lock.withLock { _seen } }
    func mark() {
        guard let p = source?.all.last??.phase else { return }
        lock.withLock { _seen.append(p) }
    }
}

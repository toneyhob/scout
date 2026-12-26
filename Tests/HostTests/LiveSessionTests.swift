import CoreGraphics
import ImageIO
import UITest
import UniformTypeIdentifiers
import XCTest
@testable import Host

/// Makes a new driver per start, and can hold a start as a slow build does.
private final class FakeRemotes: DriverFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var _drivers: [FakeQueueDriver] = []
    private var _starts = 0
    private var _overlapped = false
    private var _held = false
    let error: Error?
    init(error: Error? = nil) { self.error = error }
    var drivers: [FakeQueueDriver] { lock.withLock { _drivers } }
    var starts: Int { lock.withLock { _starts } }
    /// A start began while an earlier driver was being built or not stopped yet. All starts share one real driver.
    var overlapped: Bool { lock.withLock { _overlapped } }
    var held: Bool { get { lock.withLock { _held } } set { lock.withLock { _held = newValue } } }

    func start(udid: String, bundleId: String) async throws -> ReplayDriver & DriverStopping {
        lock.withLock {
            if _drivers.count < _starts || _drivers.contains(where: { $0.stops == 0 }) { _overlapped = true }
            _starts += 1
        }
        while held { try await Task.sleep(for: .milliseconds(1)) }
        if let error { throw error }
        let d = FakeQueueDriver()
        lock.withLock { _drivers.append(d) }
        return d
    }
}

private final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [LiveState] = []
    var all: [LiveState] { lock.withLock { _all } }
    func add(_ s: LiveState) { lock.withLock { _all.append(s) } }
}

/// What `isBusy` answers, and how often it was asked.
private final class Busy: @unchecked Sendable {
    private let lock = NSLock()
    private var _asked = 0
    private var _value: Bool
    init(_ value: Bool) { _value = value }
    var asked: Int { lock.withLock { _asked } }
    func set(_ v: Bool) { lock.withLock { _value = v } }
    func ask() -> Bool { lock.withLock { _asked += 1; return _value } }
}

/// A recording as a press sees it: the step comes with the wait numbered `stepOn`, its screenshot with `doneOn`.
private final class FakeRecorder: PressRecorder, @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [Int] = []
    let steps: Int?
    let stepOn, doneOn: Int
    /// The recording ends in this wait.
    let endOn: Int
    let settled: Bool
    /// Each wait takes its whole timeout, unless it is cancelled.
    let slow: Bool
    /// Runs in every `recordedSteps`, with the number of calls so far.
    var onSteps: (@Sendable (Int) async -> Void)?
    private var _asked = 0
    init(steps: Int?, stepOn: Int = 1, doneOn: Int = 1, endOn: Int = .max, settled: Bool = true, slow: Bool = false) {
        self.steps = steps; self.stepOn = stepOn; self.doneOn = doneOn; self.endOn = endOn
        self.settled = settled; self.slow = slow
    }
    /// The `count` of every wait.
    var waits: [Int] { lock.withLock { _waits } }
    func recordedSteps(udid: String, bundleId: String) async -> Int? {
        await onSteps?(lock.withLock { _asked += 1; return _asked })
        return waits.count >= endOn ? nil : steps.map { $0 + (waits.count >= stepOn ? 1 : 0) }
    }
    func waitForStep(after count: Int, timeout: Duration) async -> Bool? {
        let n = lock.withLock { _waits.append(count); return _waits.count }
        if slow { try? await Task.sleep(for: timeout) }
        return n >= doneOn ? settled : nil
    }
}

private final class PNGShots: Screenshotter {
    func capture(udid: String, to url: URL) async throws {
        let ctx = CGContext(data: nil, width: 3840, height: 2160, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
    }
}

final class LiveSessionTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private var remotes: FakeRemotes!
    private var launcher: FakeLauncher!
    private var log: StateLog!
    private var signals: FakeSignals!
    private var shots: FakeShots!
    private let udid = "SIM-1", bundle = "com.example.app"
    private let otherApp = "Another app was played or recorded"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
        remotes = FakeRemotes(); launcher = FakeLauncher(); log = StateLog()
        signals = FakeSignals(); shots = FakeShots()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeLive(idleAfter: Duration = .seconds(600), busy: Busy = Busy(false), recorder: PressRecorder? = nil,
                          shots: Screenshotter? = nil, pressLimit: Double = 10, clock: Clock = Clock()) -> LiveSession {
        let log = log!
        return LiveSession(drivers: remotes, launcher: launcher, store: store, signals: signals, shots: shots ?? self.shots,
                           idleAfter: idleAfter, recorder: recorder, pressLimit: pressLimit, now: { clock.value },
                           match: RunnerTests.sameBytes,
                           isBusy: { busy.ask() }, onChange: { log.add($0) })
    }

    private func wait(_ what: String, line: UInt = #line, until done: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await done()) {
            guard ContinuousClock.now < deadline else { return XCTFail("never: \(what)", line: line) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func wait(_ live: LiveSession, _ status: LiveState.Status, line: UInt = #line) async throws {
        try await wait("\(status)", line: line) { await live.state.status == status }
    }

    private func open(_ live: LiveSession, bundleId: String? = nil, test: UITestCase? = nil, line: UInt = #line) async throws {
        // Read from the log: a short idle time can end the session between two looks at its state.
        let log = log!
        let before = log.all.filter { $0.status == .ready }.count
        try await live.open(udid: udid, bundleId: bundleId ?? bundle, test: test, firebaseDebug: false)
        try await wait("ready", line: line) { log.all.filter { $0.status == .ready }.count > before }
    }

    private func makeTest(settings: TestSettings? = nil) throws -> UITestCase {
        var t = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        t.steps = [Step(id: "a", action: .press(.down), target: nil)]
        t.settings = settings ?? TestSettings(stepTimeout: 0.3, quiet: 0.02, selectGap: 0.05, launchTimeout: 0.3,
                                              focusRecheck: 0.1, stableFor: 0.02, idleHorizon: 0.5)
        return t
    }

    private func makeRunner() -> Runner {
        Runner(store: store, signals: FakeSignals(), launcher: launcher, shots: FakeShots(), match: RunnerTests.sameBytes)
    }

    /// Plays a real queue of one test with the driver of `live`.
    private func replay(_ live: LiveSession, line: UInt = #line) async throws {
        let progress = RunProgressLog()
        try await makeRunner().start(udid: udid, bundleId: bundle, tests: [makeTest()], device: "Apple TV", osVersion: "27.0",
                                     firebaseDebug: false, drivers: live, onProgress: { progress.add($0) })
        try await wait("queue ended", line: line) { progress.ended }
    }

    // MARK: Open

    func testOpenStartsDriverThenApp() async throws {
        let remotes = remotes!
        launcher.set(onRelaunch: { XCTAssertEqual(remotes.drivers.count, 1) })
        let live = makeLive()
        try await open(live)
        XCTAssertEqual(log.all.map(\.status), [.starting, .ready])
        XCTAssertEqual(log.all.last, LiveState(status: .ready, udid: udid, bundleId: bundle))
        XCTAssertEqual(remotes.starts, 1)
        XCTAssertEqual(launcher.calls, 1)
        XCTAssertEqual(launcher.launches.first?.recordBodies, false)
        XCTAssertEqual(launcher.launches.first?.readPlayer, true)
        XCTAssertNil(launcher.launches.first?.dataFile)
    }

    func testOpenAgainKeepsDriver() async throws {
        let live = makeLive()
        try await open(live)
        let handle = try await live.start(udid: udid, bundleId: bundle)
        await handle.stop()
        var state = await live.state
        XCTAssertTrue(state.needsOpen)
        try await open(live)
        state = await live.state
        XCTAssertFalse(state.needsOpen)
        XCTAssertEqual(remotes.starts, 1)
        XCTAssertEqual(remotes.drivers[0].stops, 0)
        XCTAssertEqual(launcher.calls, 2)
    }

    func testOpenAgainReplacesDeadDriver() async throws {
        let live = makeLive()
        try await open(live)
        remotes.drivers[0].die()
        try await open(live)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 0])
        XCTAssertFalse(remotes.overlapped)
    }

    func testOpenAnotherAppStopsFirst() async throws {
        let live = makeLive()
        try await open(live)
        try await open(live, bundleId: "com.example.other")
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 0])
        XCTAssertFalse(remotes.overlapped)
    }

    func testOpenWithMocks() async throws {
        let player = PlayerSettings(video: .scout)
        var settings = TestSettings()
        settings.mockEndpoints = ["GET example.com/x"]
        settings.player = player
        let test = try makeTest(settings: settings)
        try store.save(test)
        let live = makeLive()
        do {
            try await live.open(udid: udid, bundleId: bundle, test: test, firebaseDebug: false)
            XCTFail("expected noMockData")
        } catch LiveError.noMockData {}
        XCTAssertEqual(log.all, [])
        XCTAssertEqual(remotes.starts, 0)

        try store.saveData(RecordedData(entries: [RecordedEntry(id: "d-00000001", step: nil, method: "GET", url: "https://example.com/x",
                                                                op: nil, vars: nil, status: 200, headers: [:], body: "{}",
                                                                edited: false)]),
                           bundleId: bundle, testId: test.id)
        try await open(live, test: test)
        XCTAssertNotNil(launcher.launches.first?.dataFile)
        XCTAssertEqual(launcher.launches.first?.player, player)
        let state = await live.state
        XCTAssertEqual(state.testId, test.id)
    }

    func testFailureSaysWhy() async throws {
        remotes = FakeRemotes(error: RunnerError.appNotInstalled)
        let noApp = makeLive()
        try await noApp.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        try await wait(noApp, .failed)
        var state = await noApp.state
        XCTAssertEqual(state.reason, "Couldn't find this app in the Simulator — install the app first")

        remotes = FakeRemotes(); launcher = FakeLauncher(error: RunnerError.appDidNotConnect)
        let noProbe = makeLive()
        try await noProbe.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        try await wait(noProbe, .failed)
        state = await noProbe.state
        XCTAssertEqual(state.reason, "The app didn't connect in time")
        let remotes = remotes!
        try await wait("driver stopped") { remotes.drivers[0].stops == 1 }

        // A failed start leaves nothing in the way of the next one.
        try await noProbe.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        try await wait("second driver stopped") { remotes.drivers.map(\.stops) == [1, 1] }
        XCTAssertFalse(remotes.overlapped)
    }

    // MARK: Replays

    func testReplayBorrowsDriver() async throws {
        let live = makeLive()
        try await open(live)
        try await replay(live)
        XCTAssertEqual(remotes.starts, 1)
        XCTAssertEqual(remotes.drivers[0].stops, 0)
        XCTAssertEqual(remotes.drivers[0].keys, [.down])
        var state = await live.state
        XCTAssertEqual(state.status, .ready)
        XCTAssertTrue(state.needsOpen)

        await live.close()?.value
        state = await live.state
        XCTAssertEqual(state, LiveState(status: .idle))
        XCTAssertEqual(remotes.drivers[0].stops, 1)
    }

    func testReplayWithoutSessionStartsAndStops() async throws {
        let live = makeLive()
        try await replay(live)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1])
        XCTAssertEqual(remotes.drivers[0].keys, [.down])
        XCTAssertEqual(log.all, [])
        try await replay(live)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 1])
        XCTAssertFalse(remotes.overlapped)
    }

    func testReplayOfAnotherAppEndsSession() async throws {
        let live = makeLive()
        try await open(live, bundleId: "com.example.other")
        try await replay(live)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 1])
        XCTAssertFalse(remotes.overlapped)
        XCTAssertEqual(log.all.last, LiveState(status: .idle, reason: otherApp))
    }

    func testCloseDuringReplay() async throws {
        let live = makeLive()
        try await open(live)
        let driver = remotes.drivers[0]
        driver.set(onPress: {
            await live.close()
            let state = await live.state
            XCTAssertEqual(state, LiveState(status: .idle))
            XCTAssertEqual(driver.stops, 0)
        })
        try await replay(live)
        XCTAssertEqual(driver.keys, [.down])
        XCTAssertEqual(driver.stops, 1)
        XCTAssertEqual(log.all.last, LiveState(status: .idle))
    }

    func testOpenWaitsForReplayWithItsOwnDriver() async throws {
        let live = makeLive()
        let handle = try await live.start(udid: udid, bundleId: bundle)
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        await handle.stop()
        try await wait(live, .ready)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 0])
        XCTAssertFalse(remotes.overlapped)
    }

    func testDeadDriverIsReplaced() async throws {
        let live = makeLive()
        try await open(live)
        remotes.drivers[0].die()
        try await replay(live)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 1])
        XCTAssertEqual(remotes.drivers.map(\.keys), [[], [.down]])
        XCTAssertFalse(remotes.overlapped)
        let state = await live.state
        XCTAssertEqual(state.status, .idle)
        XCTAssertNotNil(state.reason)
    }

    // MARK: While starting

    func testCloseWhileStarting() async throws {
        remotes.held = true
        let live = makeLive(), remotes = remotes!
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        try await wait("start began") { remotes.starts == 1 }
        await live.close()
        remotes.held = false
        try await wait("late driver stopped") { remotes.drivers.first?.stops == 1 }
        XCTAssertEqual(launcher.calls, 0)
        XCTAssertEqual(log.all.map(\.status), [.starting, .idle])
    }

    func testCloseWhileAppOpens() async throws {
        let live = makeLive(), remotes = remotes!
        launcher.set(onRelaunch: { await live.close() })
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        try await wait("driver stopped") { remotes.drivers.first?.stops == 1 }
        XCTAssertEqual(log.all.map(\.status), [.starting, .idle])
    }

    func testStartWhileStartingIsRefused() async throws {
        remotes.held = true
        let live = makeLive(), remotes = remotes!
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        do {
            try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
            XCTFail("expected starting")
        } catch LiveError.starting {}
        do {
            _ = try await live.start(udid: udid, bundleId: bundle)
            XCTFail("expected starting")
        } catch LiveError.starting {}
        remotes.held = false
        try await wait(live, .ready)
        XCTAssertEqual(remotes.drivers.map(\.stops), [0])
    }

    /// The late driver of the first start is stopped before the second one starts, and never becomes the session's.
    func testOpenAfterCloseWhileStarting() async throws {
        remotes.held = true
        let live = makeLive(), remotes = remotes!
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        try await wait("start began") { remotes.starts == 1 }
        await live.close()
        try await live.open(udid: udid, bundleId: "com.example.other", test: nil, firebaseDebug: false)
        remotes.held = false
        try await wait(live, .ready)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 0])
        XCTAssertFalse(remotes.overlapped)
        XCTAssertEqual(launcher.calls, 1)
        XCTAssertEqual(log.all.map(\.status), [.starting, .idle, .starting, .ready])
        XCTAssertEqual(log.all.last?.bundleId, "com.example.other")
    }

    /// The replay must not wait for the driver that the reopened session keeps.
    func testOpenWhileReplayEndsSession() async throws {
        let live = makeLive(), remotes = remotes!, udid = udid
        try await open(live, bundleId: "com.example.other")
        remotes.held = true
        remotes.drivers[0].set(onStop: {
            try? await live.open(udid: udid, bundleId: "com.example.other", test: nil, firebaseDebug: false)
        })
        let refused = Busy(false)
        let start = Task {
            do { _ = try await live.start(udid: udid, bundleId: "com.example.app") } catch LiveError.starting { refused.set(true) }
        }
        try await wait("refused") { refused.ask() }
        start.cancel()
        remotes.held = false
        try await wait(live, .ready)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 0])
    }

    func testCloseWhileReplayTakesDriver() async throws {
        let live = makeLive()
        try await open(live)
        let driver = remotes.drivers[0]
        driver.set(onAlive: { await live.close() })
        let handle = try await live.start(udid: udid, bundleId: bundle)
        XCTAssertEqual(driver.stops, 0)
        await handle.stop()
        XCTAssertEqual(driver.stops, 1)
        XCTAssertEqual(log.all.last, LiveState(status: .idle))
    }

    func testCloseWhileReplayFindsDriverDead() async throws {
        let live = makeLive()
        try await open(live)
        remotes.drivers[0].die()
        remotes.drivers[0].set(onAlive: { await live.close() })
        await (try await live.start(udid: udid, bundleId: bundle)).stop()
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 1])
        XCTAssertFalse(remotes.overlapped)
        XCTAssertEqual(log.all.last, LiveState(status: .idle))
    }

    // MARK: Recording and launches

    /// SCOUT doesn't observe the app that a launch from the page opens.
    func testRecordingClearsNeedsOpenAndALaunchSetsIt() async throws {
        let live = makeLive()
        try await open(live)
        await (try await live.start(udid: udid, bundleId: bundle)).stop()
        var launch = try await live.willLaunch(udid: udid, bundleId: bundle)
        await live.recordingBegan(launch, testId: "t-00000001")
        var state = await live.state
        XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, testId: "t-00000001"))

        for opened in [true, false] {
            launch = try await live.willLaunch(udid: udid, bundleId: bundle)
            await live.launchEnded(launch, opened: opened)
            state = await live.state
            XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, testId: "t-00000001", needsOpen: true))
            launch = try await live.willLaunch(udid: udid, bundleId: bundle)
            await live.recordingBegan(launch, testId: "t-00000001")
            state = await live.state
            XCTAssertFalse(state.needsOpen)
        }
        XCTAssertEqual(remotes.drivers.map(\.stops), [0])
    }

    /// The page's launch may have opened the app after the recording did.
    func testLaunchThatEndsDuringARecordingsLaunchStays() async throws {
        let live = makeLive()
        try await open(live)
        let page = try await live.willLaunch(udid: udid, bundleId: bundle)
        let recording = try await live.willLaunch(udid: udid, bundleId: bundle)
        await live.launchEnded(page, opened: true)
        await live.recordingBegan(recording, testId: nil)
        var state = await live.state
        XCTAssertTrue(state.needsOpen)
        // The next recording is the only launch.
        await live.recordingBegan(try await live.willLaunch(udid: udid, bundleId: bundle), testId: nil)
        state = await live.state
        XCTAssertFalse(state.needsOpen)
    }

    /// The remote presses whatever is in front.
    func testLaunchOfAnotherAppEndsSession() async throws {
        let live = makeLive(), remotes = remotes!, gate = Busy(true), launcher = launcher!
        try await open(live)
        let ready = await live.state
        _ = try await live.willLaunch(udid: "SIM-2", bundleId: "com.example.other")
        _ = try await live.willLaunch(udid: "SIM-2", bundleId: bundle)
        var state = await live.state
        XCTAssertEqual(state, ready)
        _ = try await live.willLaunch(udid: udid, bundleId: "com.example.other")
        state = await live.state
        XCTAssertEqual(state, LiveState(status: .idle, reason: "Another app was opened"))
        try await wait("driver stopped") { remotes.drivers.map(\.stops) == [1] }
        // Also while the session's own app is opening.
        launcher.set(onRelaunch: { while gate.ask() { try? await Task.sleep(for: .milliseconds(1)) } })
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        try await wait("app opens") { launcher.calls == 2 }
        _ = try await live.willLaunch(udid: udid, bundleId: "com.example.other")
        gate.set(false)
        try await wait("second driver stopped") { remotes.drivers.map(\.stops) == [1, 1] }
        state = await live.state
        XCTAssertEqual(state.status, .idle)
    }

    /// From before the launch until the app is known to be open.
    func testPressDuringLaunchIsRefused() async throws {
        let live = makeLive()
        try await openHome(live)
        var launch = try await live.willLaunch(udid: udid, bundleId: bundle)
        await expect(LiveError.starting) { try await live.press(.down) }
        XCTAssertEqual(remotes.drivers[0].keys, [])
        await live.launchEnded(launch, opened: true)
        let recorded = try await live.willLaunch(udid: udid, bundleId: bundle)
        await expect(LiveError.starting) { try await live.press(.down) }
        // Opened while the recording's launch is at work.
        launch = try await live.willLaunch(udid: udid, bundleId: bundle)
        await live.recordingBegan(recorded, testId: nil)
        await expect(LiveError.starting) { try await live.press(.down) }
        var state = await live.state
        XCTAssertTrue(state.needsOpen)
        await live.recordingBegan(launch, testId: nil)
        state = await live.state
        XCTAssertFalse(state.needsOpen)
        XCTAssertEqual(remotes.starts, 1)
    }

    /// The session's own open is one of the launches.
    func testLaunchWhileSessionOpensItsApp() async throws {
        let live = makeLive(), gate = Busy(true), launcher = launcher!, test = try makeTest()
        launcher.set(onRelaunch: { while gate.ask() { try? await Task.sleep(for: .milliseconds(1)) } })
        // The launch ends after the session's, then before it.
        for late in [true, false] {
            let calls = launcher.calls
            gate.set(true)
            try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
            try await wait("app opens") { launcher.calls == calls + 1 }
            let launch = try await live.willLaunch(udid: udid, bundleId: bundle)
            if !late { await live.launchEnded(launch, opened: true) }
            gate.set(false)
            try await wait(live, .ready)
            let state = await live.state
            XCTAssertTrue(state.needsOpen)
            await expect(late ? .starting : .needsOpen) { try await live.press(.down) }
            if late { await live.launchEnded(launch, opened: true) }
            await expect(.needsOpen) { try await live.press(.down) }
        }
        // Begun while the driver starts, it ends last and opens the app again without the test's mocks.
        await live.close()?.value
        let remotes = remotes!
        remotes.held = true
        try await live.open(udid: udid, bundleId: bundle, test: test, firebaseDebug: false)
        let launch = try await live.willLaunch(udid: udid, bundleId: bundle)
        remotes.held = false
        try await wait(live, .ready)
        await expect(.starting) { try await live.press(.down) }
        await live.launchEnded(launch, opened: true)
        await expect(.needsOpen) { try await live.press(.down) }
        let state = await live.state
        XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, testId: test.id, needsOpen: true))
    }

    /// They may have opened the app without the test's mocks, or another app, after the session did.
    func testLaunchThatEndsDuringTheSessionsOwnOpen() async throws {
        let live = makeLive(), gate = Busy(false), launcher = launcher!, test = try makeTest()
        launcher.set(onRelaunch: { while gate.ask() { try? await Task.sleep(for: .milliseconds(1)) } })
        for (app, opened) in [(bundle, true), ("com.example.other", false)] {
            // Another app's launch has to begin before the session, which it would end.
            if app == bundle { try await open(live) } else { await live.close()?.value }
            let launch = try await live.willLaunch(udid: udid, bundleId: app)
            let calls = launcher.calls
            gate.set(true)
            try await live.open(udid: udid, bundleId: bundle, test: test, firebaseDebug: false)
            try await wait("app opens") { launcher.calls == calls + 1 }
            await live.launchEnded(launch, opened: opened)
            gate.set(false)
            try await wait(live, .ready)
            var state = await live.state
            XCTAssertTrue(state.needsOpen, app)
            await expect(.needsOpen) { try await live.press(.down) }
            // The next open is the only launch.
            try await open(live, test: test)
            state = await live.state
            XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, testId: test.id))
        }
    }

    /// The session opens its app after it, whatever became of it.
    func testLaunchThatEndsBeforeTheSessionsOwnOpen() async throws {
        let live = makeLive(), remotes = remotes!, test = try makeTest()
        for opened in [true, false] {
            await live.close()?.value
            remotes.held = true
            try await live.open(udid: udid, bundleId: bundle, test: test, firebaseDebug: false)
            let launch = try await live.willLaunch(udid: udid, bundleId: bundle)
            await live.launchEnded(launch, opened: opened)
            remotes.held = false
            try await wait(live, .ready)
            let state = await live.state
            XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, testId: test.id))
        }
    }

    /// The next session opens its app after it, so what it opened doesn't matter.
    func testOpenEndedWhileItOpensLeavesNothing() async throws {
        let live = makeLive(), gate = Busy(true), launcher = launcher!
        launcher.set(onRelaunch: { while gate.ask() { try? await Task.sleep(for: .milliseconds(1)) } })
        try await live.open(udid: udid, bundleId: "com.example.other", test: nil, firebaseDebug: false)
        try await wait("app opens") { launcher.calls == 1 }
        await live.close()
        signals.set(snapshots: [home])
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        gate.set(false)
        try await wait(live, .ready)
        _ = try await live.press(.down)
        XCTAssertEqual(remotes.drivers.last?.keys, [.down])
    }

    /// The screen a press waits for is gone.
    func testLaunchDuringSettleEndsPress() async throws {
        let live = makeLive()
        try await openHome(live)
        signals.set(inFlight: 1)
        let press = Task { try await live.press(.down) }
        let driver = remotes.drivers[0], udid = udid, bundle = bundle
        try await wait("pressed") { driver.keys == [.down] }
        let started = Date()
        try await wait("answered") { (try? await live.willLaunch(udid: udid, bundleId: bundle)) != nil }
        await expect(LiveError.starting) { try await press.value }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testRecordingAnotherAppEndsSession() async throws {
        let live = makeLive(), remotes = remotes!
        try await open(live)
        await live.recordingBegan(try await live.willLaunch(udid: "SIM-2", bundleId: bundle), testId: nil)
        let state = await live.state
        XCTAssertEqual(state, LiveState(status: .idle, reason: otherApp))
        try await wait("driver stopped") { remotes.drivers.map(\.stops) == [1] }
    }

    /// The driver can take half a minute to stop: nobody waits for it but the next start.
    func testEndingDoesNotWaitForDriver() async throws {
        let live = makeLive(), remotes = remotes!, udid = udid, bundle = bundle
        for end in [{ _ = await live.close() }, { await live.recordingBegan(try await live.willLaunch(udid: "SIM-2", bundleId: bundle), testId: nil) }]
            as [@Sendable () async throws -> Void] {
            let held = Busy(true), ended = Busy(false)
            try await open(live)
            let driver = remotes.drivers.last!
            driver.set(onStop: { while held.ask() { try? await Task.sleep(for: .milliseconds(1)) } })
            Task { try await end(); ended.set(true) }
            try await wait("answered") { ended.ask() }
            let state = await live.state
            XCTAssertEqual(state.status, .idle)
            let starts = remotes.starts
            let next = Task { try await live.start(udid: udid, bundleId: bundle) }
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(remotes.starts, starts)
            held.set(false)
            await (try await next.value).stop()
            XCTAssertEqual(remotes.starts, starts + 1)
        }
        XCTAssertFalse(remotes.overlapped)
    }

    /// The driver's stop waits with sleeps, which end at once in a cancelled task.
    func testCancelledCallerDoesNotCancelStop() async throws {
        let live = makeLive(), cancelled = Busy(false), stopped = Busy(false)
        let handle = try await live.start(udid: udid, bundleId: bundle)
        remotes.drivers[0].set(onStop: {
            try? await Task.sleep(for: .milliseconds(20))
            cancelled.set(Task.isCancelled)
            stopped.set(true)
        })
        let request = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await handle.stop()
        }
        await request.value
        XCTAssertTrue(stopped.ask())
        XCTAssertFalse(cancelled.ask())
    }

    // MARK: Idle

    func testIdleEnds() async throws {
        let live = makeLive(idleAfter: .milliseconds(50)), remotes = remotes!
        try await open(live)
        try await wait(live, .idle)
        XCTAssertEqual(log.all.last, LiveState(status: .idle, reason: "Closed after 10 minutes without a press"))
        try await wait("driver stopped") { remotes.drivers[0].stops == 1 }
    }

    func testIdleWaitsWhileBusy() async throws {
        let busy = Busy(true)
        let live = makeLive(idleAfter: .milliseconds(50), busy: busy)
        try await open(live)
        try await wait("asked again") { busy.asked >= 2 }
        XCTAssertEqual(log.all.last?.status, .ready)
        busy.set(false)
        try await wait(live, .idle)
    }

    func testIdleWaitsWhileDriverIsLent() async throws {
        let busy = Busy(true)
        let live = makeLive(idleAfter: .milliseconds(50), busy: busy)
        try await open(live)
        let handle = try await live.start(udid: udid, bundleId: bundle)
        busy.set(false)
        let asked = busy.asked
        try await wait("asked again") { busy.asked >= asked + 2 }
        XCTAssertEqual(log.all.last?.status, .ready)
        XCTAssertEqual(remotes.drivers[0].stops, 0)
        await handle.stop()
        try await wait(live, .idle)
    }

    // MARK: Press

    private let homeFrame = Rect(x: 100, y: 200, w: 300, h: 150)

    private var home: AXSnapshot {
        AXSnapshot(nodes: [AXNode(label: "Top", value: nil, identifier: nil, traits: 0x10000, frame: Rect(x: 100, y: 20, w: 300, h: 50)),
                           AXNode(label: "Home", value: nil, identifier: "tab.home", traits: 1, frame: homeFrame)],
                   focus: homeFrame)
    }

    /// Opened with a test whose settings settle in milliseconds; `home` is on screen.
    private func openHome(_ live: LiveSession, line: UInt = #line) async throws {
        signals.set(snapshots: [home])
        let test = try makeTest()
        try store.save(test)
        try await open(live, test: test, line: line)
    }

    private func expect(_ error: LiveError, line: UInt = #line, _ work: () async throws -> LiveScreen) async {
        do {
            _ = try await work()
            XCTFail("expected \(error)", line: line)
        } catch let got { XCTAssertEqual(got as? LiveError, error, line: line) }
    }

    func testPressAnswersScreen() async throws {
        let live = makeLive()
        try await openHome(live)
        let screen = try await live.press(.down)
        XCTAssertEqual(remotes.drivers[0].keys, [.down])
        XCTAssertEqual(screen.app, bundle)
        XCTAssertTrue(screen.answered)
        XCTAssertTrue(screen.settled)
        XCTAssertEqual(screen.texts.map(\.text), ["Top", "Home"])
        XCTAssertEqual(screen.focus, screen.texts.last)
        XCTAssertEqual(screen.focus?.identifier, "tab.home")
        XCTAssertEqual(screen.left, 0)
        XCTAssertNil(screen.player)
        XCTAssertNil(screen.recordedSteps)
        let state = await live.state
        XCTAssertEqual(screen.state, state)
        XCTAssertEqual(state.status, .ready)
    }

    func testFocusWithoutNameIsStillTold() async throws {
        let live = makeLive()
        try await openHome(live)
        let focus = Rect(x: 1000, y: 800, w: 10, h: 10)
        signals.set(snapshots: [AXSnapshot(nodes: home.nodes, focus: focus)])
        var screen = try await live.press(.down)
        XCTAssertEqual(screen.focus, ScreenElement(text: "", kind: "other", focused: true, element: StepTarget(frame: focus)))
        XCTAssertEqual(screen.texts.count, 2)
        signals.set(snapshots: [AXSnapshot(nodes: home.nodes, focus: nil)])
        screen = try await live.press(.down)
        XCTAssertNil(screen.focus)
    }

    func testPressNeedsOpenAfterReplay() async throws {
        let live = makeLive()
        try await openHome(live)
        await (try await live.start(udid: udid, bundleId: bundle)).stop()
        await expect(LiveError.needsOpen) { try await live.press(.down) }
        XCTAssertEqual(remotes.drivers[0].keys, [])
        let screen = try await live.screen()
        XCTAssertEqual(screen.texts.count, 2)
        XCTAssertTrue(screen.state.needsOpen)
    }

    func testPressWhenIdle() async throws {
        let live = makeLive()
        await expect(LiveError.notOpen) { try await live.press(.down) }
        await expect(LiveError.notOpen) { try await live.screen() }
        do { _ = try await live.screenshot(); XCTFail("expected notOpen") } catch LiveError.notOpen {}
        XCTAssertEqual(remotes.starts, 0)
    }

    func testEverythingWaitsWhileStarting() async throws {
        remotes.held = true
        let live = makeLive()
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        await expect(LiveError.starting) { try await live.press(.down) }
        await expect(LiveError.starting) { try await live.screen() }
        do { _ = try await live.screenshot(); XCTFail("expected starting") } catch { XCTAssertEqual(error as? LiveError, .starting) }
        remotes.held = false
        try await wait(live, .ready)
    }

    func testTwoPressesAtOnce() async throws {
        let live = makeLive(), held = Busy(true)
        try await openHome(live)
        let driver = remotes.drivers[0]
        driver.set(onPress: { while held.ask() { try await Task.sleep(for: .milliseconds(1)) } })
        let first = Task { try await live.press(.down) }
        try await wait("first press") { driver.keys == [.down] }
        await expect(LiveError.pressing) { try await live.press(.up) }
        held.set(false)
        _ = try await first.value
        XCTAssertEqual(driver.keys, [.down])
        _ = try await live.press(.left)
        XCTAssertEqual(driver.keys, [.down, .left])
    }

    func testPressWhileReplayPlays() async throws {
        let live = makeLive()
        try await openHome(live)
        let handle = try await live.start(udid: udid, bundleId: bundle)
        do { _ = try await live.press(.down); XCTFail("expected busy") } catch RunnerError.busy {}
        XCTAssertEqual(remotes.drivers[0].keys, [])
        let screen = try await live.screen()
        XCTAssertEqual(screen.texts.count, 2)
        await handle.stop()
    }

    func testRemoteGone() async throws {
        let live = makeLive(), remotes = remotes!
        try await openHome(live)
        remotes.drivers[0].set(onPress: { throw DriverError.noReply })
        await expect(LiveError.remoteGone) { try await live.press(.down) }
        let state = await live.state
        XCTAssertEqual(state.status, .failed)
        XCTAssertEqual(state.reason, "The remote stopped answering — open the app again")
        XCTAssertEqual(state.bundleId, bundle)
        try await wait("driver stopped") { remotes.drivers[0].stops == 1 }
        await expect(LiveError.notOpen) { try await live.press(.down) }
        try await openHome(live)
        _ = try await live.press(.up)
        XCTAssertEqual(remotes.drivers[1].keys, [.up])
        XCTAssertFalse(remotes.overlapped)
    }

    func testCancelledPressKeepsRemote() async throws {
        let live = makeLive()
        try await openHome(live)
        let driver = remotes.drivers[0]
        driver.set(onPress: { try await Task.sleep(for: .seconds(60)) })
        let press = Task { try await live.press(.down) }
        try await wait("pressed") { driver.keys == [.down] }
        press.cancel()
        do { _ = try await press.value; XCTFail("expected cancellation") } catch is CancellationError {}
        let state = await live.state
        XCTAssertEqual(state.status, .ready)
        XCTAssertEqual(driver.stops, 0)
        driver.set(onPress: {})
        _ = try await live.press(.up)
    }

    func testCloseDuringPress() async throws {
        let live = makeLive()
        try await openHome(live)
        remotes.drivers[0].set(onPress: { await live.close() })
        await expect(LiveError.notOpen) { try await live.press(.down) }
        // The stopped driver fails the press it had: that says nothing about the session that is open now.
        try await openHome(live)
        remotes.drivers[1].set(onPress: { await live.close(); throw DriverError.noReply })
        await expect(LiveError.notOpen) { try await live.press(.down) }
        XCTAssertEqual(log.all.last, LiveState(status: .idle))
    }

    /// The key must reach the app it was meant for, so opening waits for the driver's answer to it.
    func testReopenWaitsForUnansweredKey() async throws {
        let live = makeLive(), held = Busy(true), launcher = launcher!
        try await openHome(live)
        let driver = remotes.drivers[0]
        driver.set(onPress: { while held.ask() { try await Task.sleep(for: .milliseconds(1)) } })
        let old = Task { try await live.press(.down) }
        try await wait("pressed") { driver.keys == [.down] }
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(launcher.calls, 1)
        held.set(false)
        await expect(LiveError.notOpen) { try await old.value }
        try await wait(live, .ready)
        XCTAssertEqual(launcher.calls, 2)
        XCTAssertEqual(remotes.starts, 1)
        _ = try await live.press(.up)
        XCTAssertEqual(driver.keys, [.down, .up])
    }

    func testReopenAfterFailedKeyReplacesDriver() async throws {
        let live = makeLive(), held = Busy(true)
        try await openHome(live)
        let driver = remotes.drivers[0]
        driver.set(onPress: {
            while held.ask() { try await Task.sleep(for: .milliseconds(1)) }
            throw DriverError.noReply
        })
        let old = Task { try await live.press(.down) }
        try await wait("pressed") { driver.keys == [.down] }
        try await live.open(udid: udid, bundleId: bundle, test: nil, firebaseDebug: false)
        held.set(false)
        await expect(LiveError.notOpen) { try await old.value }
        try await wait(live, .ready)
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 0])
        XCTAssertFalse(remotes.overlapped)
    }

    func testReplayWaitsForUnansweredKey() async throws {
        let live = makeLive(), held = Busy(true), lent = Busy(false)
        try await openHome(live)
        let driver = remotes.drivers[0], udid = udid, bundle = bundle
        driver.set(onPress: { while held.ask() { try await Task.sleep(for: .milliseconds(1)) } })
        let press = Task { try await live.press(.down) }
        try await wait("pressed") { driver.keys == [.down] }
        let start = Task {
            let handle = try await live.start(udid: udid, bundleId: bundle)
            lent.set(true)
            return handle
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(lent.ask())
        held.set(false)
        let handle = try await start.value
        do { _ = try await press.value; XCTFail("expected busy") } catch RunnerError.busy {}
        XCTAssertEqual(remotes.starts, 1)
        await handle.stop()
        let state = await live.state
        XCTAssertTrue(state.needsOpen)
        await live.close()?.value
        XCTAssertEqual(driver.stops, 1)
    }

    /// A press counts from its first wait, before the driver has the key.
    func testKeyIsPendingFromTheStart() async throws {
        let recorder = FakeRecorder(steps: nil), asked = Busy(false), held = Busy(true)
        recorder.onSteps = { n in
            guard n == 1 else { return }
            asked.set(true)
            while held.ask() { try? await Task.sleep(for: .milliseconds(1)) }
        }
        let live = makeLive(recorder: recorder)
        try await openHome(live)
        let press = Task { try await live.press(.down) }
        try await wait("asked") { asked.ask() }
        do { _ = try await live.willLaunch(udid: udid, bundleId: bundle); XCTFail("expected pressing") } catch LiveError.pressing {}
        _ = try await live.willLaunch(udid: "SIM-2", bundleId: bundle)
        // A refused launch leaves the app as it is.
        held.set(false)
        _ = try await press.value
        _ = try await live.willLaunch(udid: udid, bundleId: bundle)
    }

    func testReplayAfterFailedKeyGetsNewDriver() async throws {
        let live = makeLive(), held = Busy(true)
        try await openHome(live)
        let driver = remotes.drivers[0], udid = udid, bundle = bundle
        driver.set(onPress: {
            while held.ask() { try await Task.sleep(for: .milliseconds(1)) }
            throw DriverError.noReply
        })
        let press = Task { try await live.press(.down) }
        try await wait("pressed") { driver.keys == [.down] }
        let start = Task { try await live.start(udid: udid, bundleId: bundle) }
        try await Task.sleep(for: .milliseconds(30))
        held.set(false)
        await expect(LiveError.remoteGone) { try await press.value }
        let handle = try await start.value
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 0])
        XCTAssertFalse(remotes.overlapped)
        await handle.stop()
        XCTAssertEqual(remotes.drivers.map(\.stops), [1, 1])
    }

    func testCloseDuringSettle() async throws {
        let live = makeLive()
        try await openHome(live)
        signals.set(inFlight: 1)
        let press = Task { try await live.press(.down) }
        let driver = remotes.drivers[0]
        try await wait("pressed") { driver.keys == [.down] }
        try await Task.sleep(for: .milliseconds(30))
        let closed = Date()
        await live.close()
        await expect(LiveError.notOpen) { try await press.value }
        XCTAssertLessThan(Date().timeIntervalSince(closed), 3)
    }

    func testReplayDuringSettle() async throws {
        let live = makeLive()
        try await openHome(live)
        signals.set(inFlight: 1)
        let press = Task { try await live.press(.down) }
        let driver = remotes.drivers[0]
        try await wait("pressed") { driver.keys == [.down] }
        try await Task.sleep(for: .milliseconds(30))
        let started = Date()
        let handle = try await live.start(udid: udid, bundleId: bundle)
        do { _ = try await press.value; XCTFail("expected busy") } catch RunnerError.busy {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        await handle.stop()
    }

    func testCloseDuringRecordedPress() async throws {
        let recorder = FakeRecorder(steps: 0, doneOn: 9, slow: true)
        let live = makeLive(recorder: recorder)
        try await openHome(live)
        let press = Task { try await live.press(.down) }
        try await wait("waits for the step") { recorder.waits.count == 1 }
        let closed = Date()
        await live.close()
        await expect(LiveError.notOpen) { try await press.value }
        XCTAssertLessThan(Date().timeIntervalSince(closed), 1)
    }

    /// The replay relaunches the app: its screen is not the press's.
    func testReplayWhileScreenIsRead() async throws {
        let recorder = FakeRecorder(steps: nil)
        let live = makeLive(recorder: recorder), udid = udid, bundle = bundle
        try await openHome(live)
        // Asked once before the key and once in the reading.
        recorder.onSteps = { if $0 == 2 { _ = try? await live.start(udid: udid, bundleId: bundle) } }
        do { _ = try await live.press(.down); XCTFail("expected busy") } catch RunnerError.busy {}
    }

    func testRecordingEndsDuringWait() async throws {
        let recorder = FakeRecorder(steps: 0, doneOn: 9, endOn: 2)
        let live = makeLive(recorder: recorder)
        try await openHome(live)
        let screen = try await live.press(.down)
        XCTAssertEqual(recorder.waits, [0, 0])
        XCTAssertTrue(screen.settled)
        XCTAssertNil(screen.recordedSteps)
        XCTAssertGreaterThanOrEqual(shots.calls, 2)
    }

    func testAppDoesNotAnswer() async throws {
        let live = makeLive()
        try await openHome(live)
        signals.set(snapshots: [])
        let screen = try await live.press(.down)
        XCTAssertFalse(screen.answered)
        XCTAssertFalse(screen.settled)
        XCTAssertEqual(screen.texts, [])
        XCTAssertNil(screen.focus)
        let now = try await live.screen()
        XCTAssertFalse(now.answered)
        XCTAssertFalse(now.settled)
    }

    /// Menu on the first screen: the app in the background answers nothing, and the answer comes before the limit.
    func testPressThatLeavesTheApp() async throws {
        let live = makeLive(pressLimit: 3)
        try await openHome(live)
        signals.set(snapshots: [])
        signals.idle = .noAnswer
        let before = signals.snapshotCalls
        let started = Date()
        let screen = try await live.press(.menu)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertFalse(screen.answered)
        XCTAssertFalse(screen.settled)
        XCTAssertEqual(signals.snapshotCalls - before, 1)
    }

    func testBusyAppAnswersUnsettled() async throws {
        let live = makeLive(pressLimit: 0.1)
        try await openHome(live)
        signals.set(inFlight: 1)
        let screen = try await live.press(.down)
        XCTAssertTrue(screen.answered)
        XCTAssertFalse(screen.settled)
        XCTAssertEqual(screen.texts.count, 2)
        var now = try await live.screen()
        XCTAssertFalse(now.settled)
        signals.set(inFlight: 0)
        now = try await live.screen()
        XCTAssertTrue(now.settled)
    }

    // MARK: A blank screen after the app was opened

    private let blank = AXSnapshot(nodes: [], focus: nil)

    /// Work SCOUT can't see lets the app look idle before its first screen is up.
    func testBlankScreenIsNotSettledRightAfterOpening() async throws {
        let clock = Clock(100), live = makeLive(clock: clock), udid = udid, bundle = bundle
        try await openHome(live)
        signals.set(snapshots: [blank])
        func settled(at time: Double) async throws -> Bool {
            clock.value = time
            let screen = try await live.screen()
            XCTAssertTrue(screen.answered)
            XCTAssertEqual(screen.texts, [])
            return screen.settled
        }
        var opened = 100.0
        for launch: (() async throws -> Void)? in [
            nil,
            { await live.launchEnded(try await live.willLaunch(udid: udid, bundleId: bundle), opened: true) },
            { await live.recordingBegan(try await live.willLaunch(udid: udid, bundleId: bundle), testId: nil) },
        ] {
            try await launch?()
            var now = try await settled(at: opened)
            XCTAssertFalse(now)
            now = try await settled(at: opened + 9.9)
            XCTAssertFalse(now)
            now = try await settled(at: opened + 10)
            XCTAssertTrue(now)
            opened += 10
        }
    }

    /// Whoever has the app now can open it again at any moment.
    func testScreenIsNotSettledWhileTheAppIsUsedOrOpened() async throws {
        let live = makeLive()
        try await openHome(live)
        func settled() async throws -> Bool {
            let screen = try await live.screen()
            XCTAssertEqual(screen.texts.count, 2)
            return screen.settled
        }
        var now = try await settled()
        XCTAssertTrue(now)
        let handle = try await live.start(udid: udid, bundleId: bundle)
        now = try await settled()
        XCTAssertFalse(now, "replay")
        await handle.stop()
        now = try await settled()
        XCTAssertTrue(now)
        let other = try await live.willLaunch(udid: "SIM-2", bundleId: bundle)
        now = try await settled()
        XCTAssertTrue(now, "another Simulator")
        await live.launchEnded(other, opened: true)
        let launch = try await live.willLaunch(udid: udid, bundleId: bundle)
        now = try await settled()
        XCTAssertFalse(now, "launch")
        await live.launchEnded(launch, opened: true)
        now = try await settled()
        XCTAssertTrue(now)
    }

    func testFocusOrPlayerAloneIsAScreen() async throws {
        let live = makeLive()
        try await openHome(live)
        signals.set(snapshots: [AXSnapshot(nodes: [], focus: homeFrame)])
        var screen = try await live.screen()
        XCTAssertTrue(screen.settled)
        signals.set(snapshots: [blank])
        var players = PlayerLog()
        players.add(samples: [PlayerSample(ts: testClock(), player: 1, state: PlayerState(status: .paused, position: 0, rate: 0,
                                                                                          muted: false, players: 1))])
        signals.player = players
        screen = try await live.screen()
        XCTAssertTrue(screen.settled)
    }

    /// A still launch screen matches itself.
    func testPressWaitsForTheFirstScreen() async throws {
        for recorder in [nil, FakeRecorder(steps: 0)] {
            let live = makeLive(recorder: recorder)
            try await openHome(live)
            signals.set(snapshots: [blank, blank, home])
            let screen = try await live.press(.down)
            XCTAssertTrue(screen.settled)
            XCTAssertEqual(screen.texts.count, 2)
            XCTAssertEqual(screen.recordedSteps, recorder.map { _ in 1 })
            await live.close()?.value
        }
    }

    func testPressOnABlankScreenEndsAtItsLimit() async throws {
        let clock = Clock(), live = makeLive(pressLimit: 0.5, clock: clock)
        try await openHome(live)
        signals.set(snapshots: [blank])
        let started = Date()
        var screen = try await live.press(.down)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.5)
        XCTAssertTrue(screen.answered)
        XCTAssertFalse(screen.settled)
        clock.value = 10
        screen = try await live.press(.down)
        XCTAssertTrue(screen.settled)
    }

    func testPressDuringRecordingWaitsForStep() async throws {
        let recorder = FakeRecorder(steps: 2)
        let live = makeLive(recorder: recorder)
        try await openHome(live)
        let screen = try await live.press(.down)
        XCTAssertEqual(recorder.waits, [2])
        XCTAssertEqual(screen.recordedSteps, 3)
        XCTAssertTrue(screen.settled)
        XCTAssertEqual(screen.texts.count, 2)
        XCTAssertEqual(shots.calls, 0)
    }

    func testSlowRecordedStepIsWaitedFor() async throws {
        let recorder = FakeRecorder(steps: 0, doneOn: 3, settled: false)
        let live = makeLive(recorder: recorder)
        try await openHome(live)
        let screen = try await live.press(.down)
        XCTAssertEqual(recorder.waits, [0, 0, 0])
        XCTAssertEqual(screen.recordedSteps, 1)
        XCTAssertFalse(screen.settled)
        XCTAssertEqual(shots.calls, 0)
    }

    func testRecordedPressThatLeavesTheApp() async throws {
        let recorder = FakeRecorder(steps: 0, doneOn: 9)
        let live = makeLive(recorder: recorder)
        try await openHome(live)
        signals.set(snapshots: [])
        let screen = try await live.press(.menu)
        XCTAssertEqual(recorder.waits, [0, 0])
        XCTAssertFalse(screen.answered)
        XCTAssertEqual(screen.recordedSteps, 1)
    }

    func testUnrecordedPressStillAnswers() async throws {
        let recorder = FakeRecorder(steps: 2, stepOn: 9, doneOn: 9)
        let live = makeLive(recorder: recorder)
        try await openHome(live)
        let screen = try await live.press(.down)
        XCTAssertEqual(recorder.waits, [2])
        XCTAssertEqual(screen.recordedSteps, 2)
        XCTAssertTrue(screen.settled)
        XCTAssertGreaterThanOrEqual(shots.calls, 2)
    }

    func testScreenshotIsReducedJPEG() async throws {
        let live = makeLive(shots: PNGShots())
        try await openHome(live)
        let jpeg = try await live.screenshot()
        XCTAssertEqual(Array(jpeg.prefix(3)), [0xFF, 0xD8, 0xFF])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width, 1280)
    }

    func testUnreadableScreenshotThrows() async throws {
        let live = makeLive()
        try await openHome(live)
        do { _ = try await live.screenshot(); XCTFail("expected an error") } catch is CocoaError {}
    }

    func testPlayerInScreen() async throws {
        let live = makeLive()
        try await openHome(live)
        let state = PlayerState(status: .paused, position: 12.5, rate: 0, muted: false, audio: PlayerOption(name: "English"),
                                subtitle: PlayerOption(name: "Thai"), players: 1)
        // An old probe, then an app whose player has gone, then one with a player.
        signals.player = nil
        var screen = try await live.screen()
        XCTAssertNil(screen.player)
        var players = PlayerLog()
        players.add(samples: [PlayerSample(ts: testClock() - 5, player: 1, state: state)])
        signals.player = players
        screen = try await live.screen()
        XCTAssertNil(screen.player)
        players.add(samples: [PlayerSample(ts: testClock(), player: 1, state: state)])
        signals.player = players
        screen = try await live.screen()
        XCTAssertEqual(screen.player?.status, "paused")
        XCTAssertEqual(screen.player?.position, 12.5)
        XCTAssertEqual(screen.player?.audio, "English")
        XCTAssertEqual(screen.player?.subtitles, "Thai")
    }

    func testPressRestartsIdleTimer() async throws {
        let live = makeLive(idleAfter: .milliseconds(300)), log = log!
        try await openHome(live)
        let opened = Date()
        while Date().timeIntervalSince(opened) < 0.5 {
            _ = try await live.press(.down)
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(log.all.last?.status, .ready)
        try await wait(live, .idle)
    }

    func testIdleWaitsForPress() async throws {
        let busy = Busy(false), held = Busy(true)
        let live = makeLive(idleAfter: .milliseconds(20), busy: busy)
        signals.set(snapshots: [home])
        remotes.held = true
        let test = try makeTest(), remotes = remotes!
        try store.save(test)
        try await live.open(udid: udid, bundleId: bundle, test: test, firebaseDebug: false)
        busy.set(true)
        remotes.held = false
        try await wait(live, .ready)
        remotes.drivers[0].set(onPress: { while held.ask() { try await Task.sleep(for: .milliseconds(1)) } })
        let press = Task { try await live.press(.down) }
        try await wait("pressed") { remotes.drivers[0].keys == [.down] }
        busy.set(false)
        let asked = busy.asked
        try await wait("asked again") { busy.asked >= asked + 2 }
        XCTAssertEqual(log.all.last?.status, .ready)
        busy.set(true)
        held.set(false)
        _ = try await press.value
    }
}

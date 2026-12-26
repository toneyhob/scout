import XCTest
import UITest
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

final class LiveSessionTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private var remotes: FakeRemotes!
    private var launcher: FakeLauncher!
    private var log: StateLog!
    private let udid = "SIM-1", bundle = "com.example.app"
    private let otherApp = "Another app was played or recorded"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
        remotes = FakeRemotes(); launcher = FakeLauncher(); log = StateLog()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeLive(idleAfter: Duration = .seconds(600), busy: Busy = Busy(false)) -> LiveSession {
        let log = log!
        return LiveSession(drivers: remotes, launcher: launcher, store: store, signals: FakeSignals(), shots: FakeShots(),
                           idleAfter: idleAfter, isBusy: { busy.ask() }, onChange: { log.add($0) })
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

        await live.close()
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

    func testRecordingClearsNeedsOpen() async throws {
        let live = makeLive()
        try await open(live)
        await (try await live.start(udid: udid, bundleId: bundle)).stop()
        await live.recordingBegan(udid: udid, bundleId: bundle, testId: "t-00000001")
        var state = await live.state
        XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, testId: "t-00000001"))

        await (try await live.start(udid: udid, bundleId: bundle)).stop()
        await live.appLaunched(udid: udid, bundleId: "com.example.other")
        state = await live.state
        XCTAssertTrue(state.needsOpen)
        await live.appLaunched(udid: udid, bundleId: bundle)
        state = await live.state
        XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle))
        XCTAssertEqual(remotes.drivers.map(\.stops), [0])
    }

    func testRecordingAnotherAppEndsSession() async throws {
        let live = makeLive()
        try await open(live)
        await live.recordingBegan(udid: "SIM-2", bundleId: bundle, testId: nil)
        let state = await live.state
        XCTAssertEqual(state, LiveState(status: .idle, reason: otherApp))
        XCTAssertEqual(remotes.drivers.map(\.stops), [1])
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
}

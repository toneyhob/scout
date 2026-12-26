import Hummingbird
import UITest
import XCTest
@testable import Host

/// Keeps a fake waiting until the test lets it go on.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var _open = false
    var isOpen: Bool { lock.withLock { _open } }
    func open() { lock.withLock { _open = true } }
    func pass() async { while !isOpen { try? await Task.sleep(for: .milliseconds(1)) } }
}

final class LiveRoutesTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private var remotes: FakeDriverFactory!
    private var launcher: FakeLauncher!
    private var signals: FakeSignals!
    private let udid = "SIM-1", bundle = "com.example.app"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
        remotes = FakeDriverFactory(); launcher = FakeLauncher(); signals = FakeSignals()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeLive() -> LiveSession {
        LiveSession(drivers: remotes, launcher: launcher, store: store, signals: signals, shots: FakeShots(),
                    match: RunnerTests.sameBytes, onChange: { _ in })
    }

    private func start(_ live: LiveSession, testId: String? = nil, runtime: String? = "tvOS 27.0", recording: Bool = false,
                       playing: Bool = false) async throws -> LiveState {
        try await startLive(LiveStartRequest(udid: udid, bundleId: bundle, testId: testId), live: live, store: store,
                            runtime: { _ in runtime }, isRecording: { recording }, isPlaying: { playing })
    }

    private func wait(_ what: String, line: UInt = #line, until done: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await done()) {
            guard ContinuousClock.now < deadline else { return XCTFail("never: \(what)", line: line) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func expect<T>(_ status: HTTPResponse.Status, _ message: String, line: UInt = #line,
                           _ work: () async throws -> T) async {
        do {
            _ = try await work()
            XCTFail("expected \(status.code)", line: line)
        } catch let e as HTTPError {
            XCTAssertEqual(e.status, status, line: line)
            XCTAssertEqual(e.body, message, line: line)
        } catch { XCTFail("\(error)", line: line) }
    }

    /// A test that answers `GET example.com/x` from its data, of which it has none yet.
    private func mockedTest() throws -> UITestCase {
        var t = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        t.settings = TestSettings(mockEndpoints: ["GET example.com/x"])
        try store.save(t)
        return t
    }

    private func saveAnswer(_ t: UITestCase) throws {
        let entry = RecordedEntry(id: "d-00000001", step: nil, method: "GET", url: "https://example.com/x", op: nil, vars: nil,
                                  status: 200, headers: [:], body: "{}", edited: false)
        try store.saveData(RecordedData(entries: [entry]), bundleId: bundle, testId: t.id)
    }

    // MARK: Start

    func testStartAnswersStarting() async throws {
        let live = makeLive(), gate = Gate()
        launcher.set(onRelaunch: { await gate.pass() })
        let state = try await start(live)
        XCTAssertEqual(state, LiveState(status: .starting, udid: udid, bundleId: bundle))
        await expect(.conflict, "SCOUT is still opening the app — try again when it is open") { try await start(live) }
        gate.open()
        try await wait("ready") { await live.state.status == .ready }
    }

    func testStartRefusedWhileRecordingOrPlaying() async throws {
        let live = makeLive()
        await expect(.conflict, "Recording in progress — stop recording first") { try await start(live, recording: true) }
        await expect(.conflict, "A test is playing — stop it first") { try await start(live, playing: true) }
        let state = await live.state
        XCTAssertEqual(state, LiveState(status: .idle))
        XCTAssertEqual(remotes.starts, 0)
    }

    func testIOSIsRefused() async throws {
        let live = makeLive()
        await expect(.badRequest, "The remote works on tvOS only") { try await start(live, runtime: "iOS 27.0") }
        await expect(.badRequest, "Couldn't find this Simulator") { try await start(live, runtime: nil) }
        XCTAssertEqual(remotes.starts, 0)
    }

    func testStartWithTest() async throws {
        let live = makeLive(), noData = "No recorded data for the mocked endpoints — record the test again or set them to Real"
        await expect(.notFound, "Couldn't find this test") { try await start(live, testId: "t-00000001") }
        let test = try mockedTest()
        await expect(.conflict, noData) { try await start(live, testId: test.id) }
        try saveAnswer(test)
        // A folder in its place: the file can't be written.
        let served = try XCTUnwrap(try store.writeServed(test))
        try FileManager.default.removeItem(at: served)
        try FileManager.default.createDirectory(at: served.appendingPathComponent("x"), withIntermediateDirectories: true)
        await expect(.internalServerError, "Couldn't write the recorded data") { try await start(live, testId: test.id) }
        try FileManager.default.removeItem(at: served)
        let state = try await start(live, testId: test.id)
        XCTAssertEqual(state.testId, test.id)
        try await wait("ready") { await live.state.status == .ready }
        XCTAssertEqual(launcher.launches.first?.dataFile, served)
    }

    // MARK: Errors

    func testUnknownKeyListsKeys() async throws {
        let live = makeLive()
        for key in ["home", "", "UP"] {
            await expect(.badRequest, "Unknown key — use up, down, left, right, select, menu or playPause") {
                try await pressLive(key, live: live)
            }
        }
        for key in ["up", "down", "left", "right", "select", "menu", "playPause"] {
            await expect(.conflict, "No app is open — open one first") { try await pressLive(key, live: live) }
        }
    }

    func testErrorsMapToStatusAndText() async throws {
        let cases: [(Error, HTTPResponse.Status, String)] = [
            (LiveError.starting, .conflict, "SCOUT is still opening the app — try again when it is open"),
            (LiveError.notOpen, .conflict, "No app is open — open one first"),
            (LiveError.needsOpen, .conflict, "A test or a relaunch changed where the app is — open it again first"),
            (LiveError.pressing, .conflict, "The last press isn't done yet"),
            (LiveError.remoteGone, .badGateway, "The remote stopped answering — open the app again"),
            (LiveError.noMockData, .conflict, "No recorded data for the mocked endpoints — record the test again or set them to Real"),
            (RunnerError.busy, .conflict, "A test is playing — stop it first"),
            (CocoaError(.fileReadCorruptFile), .badGateway, "Couldn't take a screenshot of the Simulator"),
        ]
        for (error, status, text) in cases {
            await expect(status, text) { try await mapLiveError { throw error } }
        }
        do { try await mapLiveError { throw CancellationError() }; XCTFail("expected cancellation") } catch is CancellationError {}
    }

    /// What the press answers is what the session says.
    func testRemoteGoneSaysTheSessionsReason() async throws {
        let live = makeLive()
        _ = try await start(live)
        try await wait("ready") { await live.state.status == .ready }
        remotes.driver.set(onPress: { throw DriverError.noReply })
        await expect(.badGateway, "The remote stopped answering — open the app again" + keyWasSent) { try await pressLive("up", live: live) }
        let state = await live.state
        XCTAssertEqual(state.reason, "The remote stopped answering — open the app again")
    }

    /// The page opens the app while the key is on its way, so that nobody knows which of the two came first.
    func testPressSaysWhetherTheKeyWasSent() async throws {
        let live = makeLive(), gate = Gate(), driver = remotes.driver
        await expect(.conflict, LiveError.notOpen.message) { try await pressLive("up", live: live) }
        _ = try await start(live)
        try await wait("ready") { await live.state.status == .ready }
        driver.set(onPress: { await gate.pass() })
        let press = Task { try await pressLive("up", live: live) }
        try await wait("pressed") { driver.keys == [.up] }
        await live.close()
        gate.open()
        await expect(.conflict, LiveError.notOpen.message + keyWasSent) { try await press.value }
    }

    func testScreenshotThatCannotBeRead() async throws {
        let live = makeLive()
        await expect(.conflict, "No app is open — open one first") { try await liveScreenshot(live) }
        _ = try await start(live)
        try await wait("ready") { await live.state.status == .ready }
        await expect(.badGateway, "Couldn't take a screenshot of the Simulator") { try await liveScreenshot(live) }
    }

    // MARK: Beside replays, recordings and launches

    func testCheckNotOpening() async throws {
        let live = makeLive(), gate = Gate(), text = "SCOUT is still opening the app — try again when it is open"
        try await checkNotOpening(live)
        launcher.set(onRelaunch: { await gate.pass() })
        _ = try await start(live)
        await expect(.conflict, text) { try await checkNotOpening(live) }
        // A replay that got past the check says the same in its result.
        XCTAssertEqual(Runner.driverStartMessage(LiveError.starting), text)
        gate.open()
        try await wait("ready") { await live.state.status == .ready }
        try await checkNotOpening(live)
    }

    private func open(_ live: LiveSession) async throws {
        _ = try await start(live)
        try await wait("ready") { await live.state.status == .ready }
    }

    func testLaunchKeepsPressesOut() async throws {
        let live = makeLive(), udid = udid, bundle = bundle
        try await open(live)
        let needsOpen = LiveError.needsOpen.message
        let request = LaunchRequest(udid: udid, bundleId: bundle)
        struct Failed: Error {}
        do {
            _ = try await launchApp(request, live: live) { _ in throw Failed() }
            XCTFail("expected throw")
        } catch is Failed {}
        await expect(.conflict, needsOpen) { try await pressLive("up", live: live) }
        let result = try await launchApp(request, live: live) { r in
            do { _ = try await live.press(.up); XCTFail("expected starting") } catch LiveError.starting {}
            return LaunchResult(bundleId: r.bundleId ?? "", pid: 1)
        }
        XCTAssertEqual(result.bundleId, bundle)
        XCTAssertEqual(remotes.driver.keys, [])
        // It opened, but SCOUT doesn't observe it.
        await expect(.conflict, needsOpen) { try await pressLive("up", live: live) }
        let state = await live.state
        XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, needsOpen: true))
        try await open(live)
        _ = try await live.press(.up)
        XCTAssertEqual(remotes.driver.keys, [.up])
        XCTAssertEqual(remotes.starts, 1)
    }

    func testOverlappingLaunchesKeepPressesOut() async throws {
        let live = makeLive(), request = LaunchRequest(udid: udid, bundleId: bundle), driver = remotes.driver
        struct Failed: Error {}
        try await open(live)
        for fails in [true, false] {
            let begun = [Gate(), Gate()], gates = [Gate(), Gate()]
            var tasks: [Task<LaunchResult, Error>] = []
            for i in 0...1 {
                tasks.append(Task {
                    try await launchApp(request, live: live) { r in
                        begun[i].open()
                        await gates[i].pass()
                        if i == 1, fails { throw Failed() }
                        return LaunchResult(bundleId: r.bundleId ?? "", pid: i)
                    }
                })
                await begun[i].pass()
            }
            gates[0].open()
            _ = try await tasks[0].value
            await expect(.conflict, LiveError.starting.message) { try await pressLive("up", live: live) }
            gates[1].open()
            do { _ = try await tasks[1].value; XCTAssertFalse(fails) } catch is Failed { XCTAssertTrue(fails) }
            let state = await live.state
            XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, needsOpen: true))
        }
        XCTAssertEqual(driver.keys, [])
        try await open(live)
        _ = try await live.press(.up)
        XCTAssertEqual(driver.keys, [.up])
    }

    /// Its launch began before there was a session to end, and brings it to the front at any moment.
    func testAppThatOpensOverTheSessionEndsIt() async throws {
        struct Failed: Error {}
        for fails in [false, true] {
            let live = makeLive(), udid = udid, begun = Gate(), gate = Gate()
            let launch = Task {
                try await launchApp(LaunchRequest(udid: udid, bundleId: "com.example.other"), live: live) { r in
                    begun.open()
                    await gate.pass()
                    if fails { throw Failed() }
                    return LaunchResult(bundleId: r.bundleId ?? "", pid: 1)
                }
            }
            await begun.pass()
            try await open(live)
            await expect(.conflict, LiveError.starting.message) { try await pressLive("up", live: live) }
            gate.open()
            _ = try? await launch.value
            let state = await live.state
            XCTAssertEqual(state, fails ? LiveState(status: .ready, udid: udid, bundleId: bundle, needsOpen: true)
                           : LiveState(status: .idle, reason: "Another app was opened"))
            // Nothing is left behind.
            try await open(live)
            _ = try await live.press(.up)
            await live.close()?.value
        }
        XCTAssertEqual(remotes.driver.keys, [.up, .up])
    }

    func testLaunchOnAnotherSimulatorLeavesPressesAlone() async throws {
        let live = makeLive()
        try await open(live)
        _ = try await launchApp(LaunchRequest(udid: "SIM-2", bundleId: bundle), live: live) { _ in
            _ = try await live.press(.up)
            return LaunchResult(bundleId: "com.example.app", pid: 1)
        }
        XCTAssertEqual(remotes.driver.keys, [.up])
    }

    /// One left behind would refuse presses for good.
    func testEndedRecordingLeavesNoLaunchBehind() async throws {
        let live = makeLive(), gate = Gate()
        let request = RecordStartRequest(udid: udid, bundleId: bundle, testId: "t-00000001")
        struct Failed: Error {}
        let run = TestRun(id: "r-1", testId: "t-00000001", bundleId: bundle, udid: udid, device: "Apple TV", osVersion: "27.0",
                          startedAt: 0, status: .passed, steps: [])
        var stopped = run, failed = run
        stopped.status = .stopped
        failed.status = .error
        let sleep: @Sendable () async throws -> Void = { gate.open(); try await Task.sleep(for: .seconds(60)) }
        let ends: [(String, @Sendable () async throws -> Void)] = [
            ("launch failed", { try await recordApp(request, live: live, record: { try await $0(nil) }) { _ in throw Failed() } }),
            ("record failed", { try await recordApp(request, live: live, record: { try await $0(nil); throw Failed() }) { _ in } }),
            ("record cancelled", { try await recordApp(request, live: live, record: { try await $0(nil) }) { _ in try await sleep() } }),
            ("lead failed", { [failed] in _ = try await reRecordApp(request, live: live, lead: { failed }) { _ in } }),
            ("lead stopped", { [stopped] in _ = try await reRecordApp(request, live: live, lead: { stopped }) { _ in } }),
            ("lead threw", { _ = try await reRecordApp(request, live: live, lead: { throw Failed() }) { _ in } }),
            ("lead cancelled", { _ = try await reRecordApp(request, live: live, lead: { try await sleep(); return run }) { _ in } }),
            ("take-over failed", { _ = try await reRecordApp(request, live: live, lead: { run }) { _ in throw Failed() } }),
        ]
        for (i, (name, end)) in ends.enumerated() {
            try await open(live)
            let task = Task { try await end() }
            if name.hasSuffix("cancelled") {
                // The gate stays open after the first; a cancel before the sleep ends it too.
                await gate.pass()
                task.cancel()
            }
            _ = try? await task.value
            var state = await live.state
            XCTAssertTrue(state.needsOpen, name)
            try await open(live)
            do { _ = try await live.press(.up) } catch { XCTFail("\(name): \(error)") }
            state = await live.state
            XCTAssertFalse(state.needsOpen, name)
            XCTAssertEqual(remotes.driver.keys.count, i + 1, name)
        }
    }

    func testRecordingKeepsPressesOut() async throws {
        let live = makeLive(), driver = remotes.driver
        let ready = LiveState(status: .ready, udid: udid, bundleId: bundle, testId: "t-00000001")
        let request = RecordStartRequest(udid: udid, bundleId: bundle, testId: "t-00000001", keepMocks: true)
        struct Failed: Error {}
        let opening: @Sendable () async throws -> Void = {
            do { _ = try await live.press(.up); XCTFail("expected starting") } catch LiveError.starting {}
        }
        let refused: @Sendable () async throws -> Void = {
            do { _ = try await live.press(.up); XCTFail("expected needsOpen") } catch LiveError.needsOpen {}
        }
        try await open(live)
        try await recordApp(request, live: live, record: { try await $0(nil); try await opening() }) { _ in try await opening() }
        var state = await live.state
        XCTAssertEqual(state, ready)
        // The app didn't open, and it opened but didn't connect.
        do {
            try await recordApp(request, live: live, record: { try await $0(nil) }) { _ in throw Failed() }
            XCTFail("expected throw")
        } catch let e as LaunchFailed { XCTAssertTrue(e.underlying is Failed) }
        try await refused()
        try await recordApp(request, live: live, record: { try await $0(nil) }) { _ in }
        do {
            try await recordApp(request, live: live, record: { try await $0(nil); throw Failed() }) { _ in }
            XCTFail("expected throw")
        } catch is Failed {}
        try await refused()
        // The mocks are off without `keepMocks`.
        try await recordApp(RecordStartRequest(udid: udid, bundleId: bundle, testId: "t-00000001"), live: live,
                            record: { try await $0(nil) }) { _ in }
        state = await live.state
        XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle))
        XCTAssertEqual(driver.keys, [])
    }

    /// Before the recorder, which would show a recording on the page.
    func testRecordingRefusedWhileKeyIsUnanswered() async throws {
        let live = makeLive(), gate = Gate(), driver = remotes.driver
        let request = RecordStartRequest(udid: udid, bundleId: bundle, testId: "t-00000001")
        try await open(live)
        driver.set(onPress: { await gate.pass() })
        let press = Task { try await live.press(.down) }
        try await wait("pressed") { driver.keys == [.down] }
        await expect(.conflict, "The last press isn't done yet") {
            try await recordApp(request, live: live, record: { _ in XCTFail("recorded") }) { _ in }
        }
        await expect(.conflict, "The last press isn't done yet") {
            try await reRecordApp(request, live: live, lead: { XCTFail("played"); throw CancellationError() }) { _ in }
        }
        await live.close()
        gate.open()
        _ = try? await press.value
    }

    func testReRecordingKeepsPressesOut() async throws {
        let live = makeLive(), udid = udid, bundle = bundle
        let request = RecordStartRequest(udid: udid, bundleId: bundle, testId: "t-00000001", keepMocks: true)
        struct Failed: Error {}
        let opening: @Sendable () async throws -> Void = {
            do { _ = try await live.press(.up); XCTFail("expected starting") } catch LiveError.starting {}
        }
        let refused: @Sendable () async throws -> Void = {
            do { _ = try await live.press(.up); XCTFail("expected needsOpen") } catch LiveError.needsOpen {}
        }
        func lead(_ status: RunStatus, error: String? = nil) -> () async throws -> TestRun {
            {
                try await opening()
                return TestRun(id: "r-1", testId: "t-00000001", bundleId: bundle, udid: udid, device: "Apple TV", osVersion: "27.0",
                               startedAt: 0, status: status, error: error, steps: [])
            }
        }
        try await open(live)
        let played = try await reRecordApp(request, live: live, lead: lead(.passed)) { _ in try await opening() }
        XCTAssertEqual(played?.status, .passed)
        var state = await live.state
        XCTAssertEqual(state, LiveState(status: .ready, udid: udid, bundleId: bundle, testId: "t-00000001"))
        let stopped = try await reRecordApp(request, live: live, lead: lead(.stopped)) { _ in XCTFail("took over") }
        XCTAssertNil(stopped)
        try await refused()
        await expect(.badGateway, "No app") {
            try await reRecordApp(request, live: live, lead: lead(.error, error: "No app")) { _ in XCTFail("took over") }
        }
        try await refused()
        _ = try await reRecordApp(request, live: live, lead: lead(.passed)) { _ in }
        do {
            _ = try await reRecordApp(request, live: live, lead: lead(.passed)) { _ in throw Failed() }
            XCTFail("expected throw")
        } catch is Failed {}
        state = await live.state
        XCTAssertTrue(state.needsOpen)
        XCTAssertEqual(remotes.driver.keys, [])
    }

    func testLaunchRefusedWhileKeyIsUnanswered() async throws {
        let live = makeLive(), gate = Gate(), driver = remotes.driver
        try await open(live)
        driver.set(onPress: { await gate.pass() })
        let press = Task { try await live.press(.down) }
        try await wait("pressed") { driver.keys == [.down] }
        await expect(.conflict, "The last press isn't done yet") {
            try await launchApp(LaunchRequest(udid: udid, bundleId: bundle), live: live) { _ in
                XCTFail("launched")
                return LaunchResult(bundleId: "", pid: nil)
            }
        }
        await live.close()
        gate.open()
        _ = try? await press.value
    }

    /// A build is installed and opened under its own id, whatever the request says.
    func testLaunchOfABuildGoesByItsOwnId() async throws {
        let live = makeLive()
        try await open(live)
        let app = root.appendingPathComponent("Other.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.other"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        _ = try await launchApp(LaunchRequest(udid: udid, bundleId: bundle, appPath: app.path), live: live) { _ in
            LaunchResult(bundleId: "com.example.other", pid: 1)
        }
        let state = await live.state
        XCTAssertEqual(state, LiveState(status: .idle, reason: "Another app was opened"))
    }

    // MARK: Launch and terminate

    /// Only an AI is refused, by a recording anywhere and by a test on this Simulator.
    func testAIMayNotTouchAnAppUnderARecordingOrATest() async {
        let here = RunProgress(udid: udid, bundleId: bundle, queue: ["t"]), there = RunProgress(udid: "SIM-2", bundleId: bundle, queue: ["t"])
        await expect(.conflict, "Recording in progress — stop recording first") {
            try checkIdle(.ai, udid: udid, isRecording: true, playing: nil)
        }
        await expect(.conflict, "A test is playing — stop it first") {
            try checkIdle(.ai, udid: udid, isRecording: false, playing: here)
        }
        XCTAssertNoThrow(try checkIdle(.ai, udid: udid, isRecording: false, playing: there))
        XCTAssertNoThrow(try checkIdle(.page, udid: udid, isRecording: true, playing: here))
    }

    func testFailedCommandSaysWhy() async throws {
        await expect(.badGateway, "simctl install failed: wrong platform") {
            try await mapCommandError { throw CommandError(description: "simctl install failed: wrong platform") }
        }
        await expect(.conflict, "busy") { try await mapCommandError { throw HTTPError(.conflict, message: "busy") } }
    }

    // MARK: Recording with mocks on

    func testRecordStartDecodesKeepMocks() throws {
        func decode(_ more: String) throws -> RecordStartRequest {
            try JSONDecoder().decode(RecordStartRequest.self,
                                     from: Data(#"{"udid":"U","bundleId":"com.example.app","testId":"t-00000001"\#(more)}"#.utf8))
        }
        XCTAssertFalse(try decode("").keepMocks ?? false)
        XCTAssertFalse(try decode(#","keepMocks":false"#).keepMocks ?? false)
        XCTAssertTrue(try decode(#","keepMocks":true"#).keepMocks ?? false)
    }

    func testRecordingWithMocksLaunchesOnTheTestsData() async throws {
        let test = try mockedTest()
        await expect(.conflict, "No recorded data for the mocked endpoints — record the test again or set them to Real") {
            try keptMocks(test, store: store)
        }
        try Data("{".utf8).write(to: store.testDir(bundle, test.id).appendingPathComponent("data.json"))
        await expect(.internalServerError, "Couldn't read the recorded data (data.json)") { try keptMocks(test, store: store) }
        await expect(.internalServerError, "Couldn't read the recorded data (data.json)") { try await start(makeLive(), testId: test.id) }
        try saveAnswer(test)
        let file = try XCTUnwrap(try keptMocks(test, store: store))
        let request = RecordStartRequest(udid: udid, bundleId: bundle, testId: test.id, keepMocks: true)
        let player = PlayerSettings(video: .scout)
        let launch = LaunchRequest(recording: request, player: player, dataFile: file)
        XCTAssertEqual(launch.dataFile, file.path)
        XCTAssertEqual(launch.player, player)
        XCTAssertEqual(launch.recordBodies, true)
        XCTAssertNil(LaunchRequest(recording: request, player: nil).dataFile)

        var plain = test
        plain.settings = nil
        XCTAssertNil(try keptMocks(plain, store: store))
    }
}

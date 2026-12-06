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

final class FakeShots: Screenshotter, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.withLock { _calls } }
    func capture(udid: String, to url: URL) async throws {
        lock.withLock { _calls += 1 }
        try Data([1]).write(to: url)
    }
}

final class SlowShots: Screenshotter {
    let delay: Duration
    init(delay: Duration) { self.delay = delay }
    func capture(udid: String, to url: URL) async throws {
        try await Task.sleep(for: delay)
        try Data([1]).write(to: url)
    }
}

final class EmptyShots: Screenshotter {
    func capture(udid: String, to url: URL) async throws {}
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
    var changes: Changes!
    var recorder: Recorder!
    var test: UITestCase!
    let bundle = "com.tvs.truevisionsnow.stg"
    let udid = "SIM-1"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
        link = FakeLink(); shots = FakeShots(); changes = Changes()
        let c = changes!
        recorder = Recorder(store: store, link: link, shots: shots,
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200),
                            onChange: { c.add($0) })
        test = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func poll(_ cond: @escaping () async -> Bool) async -> Bool {
        for _ in 0..<100 {
            if await cond() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// Starts a session and delivers the hello.
    private func startRecording() async throws {
        let r = recorder!, b = bundle, u = udid, t = test.id
        let starting = Task { try await r.start(udid: u, bundleId: b, testId: t, launch: {}) }
        let ok = await poll { await r.state != nil }
        XCTAssertTrue(ok)
        await r.probeHello(udid: u, bundleId: b, supportsCommands: true)
        try await starting.value
    }

    private func imageExists(_ stepId: String) throws -> Bool {
        let url = try store.stepImageURL(bundleId: bundle, testId: test.id, stepId: stepId)
        return FileManager.default.fileExists(atPath: url.path)
    }

    func testStartSendsCommandsAfterHello() async throws {
        try await startRecording()
        XCTAssertEqual(link.sent, ["cmd.ax.enable", "cmd.record.start"])
        let s = await recorder.state
        XCTAssertEqual(s?.connected, true)
    }

    func testStartTimesOutWithoutHello() async throws {
        let t0 = Date()
        do {
            try await recorder.start(udid: udid, bundleId: bundle, testId: test.id, launch: {})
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
            try await recorder.start(udid: udid, bundleId: bundle, testId: test.id, launch: { throw Boom() })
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
        let slow = Recorder(store: store, link: link, shots: shots,
                            settle: .milliseconds(150), helloTimeout: .milliseconds(200), onChange: { _ in })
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
        XCTAssertEqual(shots.calls, 1)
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
        XCTAssertEqual(shots.calls, 2)
        XCTAssertTrue(try imageExists(s.steps[0].id))
        XCTAssertTrue(try imageExists(s.steps[1].id))
    }

    func testCaptureFinishingAfterNextPressIsKept() async throws {
        let slow = Recorder(store: store, link: link, shots: SlowShots(delay: .milliseconds(150)),
                            settle: .milliseconds(30), helloTimeout: .milliseconds(200), onChange: { _ in })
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
        let slow = Recorder(store: store, link: link, shots: shots,
                            settle: .seconds(5), helloTimeout: .milliseconds(200), onChange: { _ in })
        recorder = slow
        try await startRecording()
        await slow.press(udid: udid, key: .select, target: nil, ts: 1)
        let saved = try await slow.stop()
        XCTAssertEqual(saved.steps.map(\.screenshot), [true])
        XCTAssertTrue(try imageExists(saved.steps[0].id))
    }

    func testStopWaitsForCaptureInFlight() async throws {
        let slow = Recorder(store: store, link: link, shots: SlowShots(delay: .milliseconds(150)),
                            settle: .milliseconds(10), helloTimeout: .milliseconds(200), onChange: { _ in })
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
        XCTAssertEqual(link.sent, ["cmd.ax.enable", "cmd.record.start", "cmd.ax.enable", "cmd.record.start"])
        let s = await recorder.state
        XCTAssertEqual(s?.steps.count, 1)
    }

    func testSecondStartIsRejected() async throws {
        try await startRecording()
        do {
            try await recorder.start(udid: udid, bundleId: bundle, testId: test.id, launch: {})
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
        let starting = Task { try await r.start(udid: u, bundleId: b, testId: t, launch: {}) }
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
        let empty = Recorder(store: store, link: link, shots: EmptyShots(),
                             settle: .milliseconds(30), helloTimeout: .milliseconds(200), onChange: { _ in })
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

    private func takeOver(keep: Int) async throws {
        try await recorder.takeOver(udid: udid, bundleId: bundle, testId: test.id, keep: keep)
    }

    func testPausedPressesAreIgnored() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        _ = try await recorder.pause()
        let r = recorder!
        _ = await poll { await r.state?.steps.first?.screenshot == true }
        let calls = shots.calls
        await recorder.press(udid: udid, key: .select, target: nil, ts: 2)
        await recorder.focusChanged(udid: udid)
        try await Task.sleep(for: .milliseconds(100))
        let s = await recorder.state
        XCTAssertEqual(s?.paused, true)
        XCTAssertEqual(s?.steps.count, 1)
        XCTAssertEqual(shots.calls, calls)
    }

    func testResumeAddsCheckToLastStep() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        await recorder.press(udid: udid, key: .select, target: nil, ts: 2)
        let ts = try await recorder.pause()
        XCTAssertEqual(ts, 2)
        XCTAssertEqual(changes.all.last??.paused, true)
        let check = Check(id: "c-00000001", kind: .noApiErrors)
        try await recorder.resume(check: check)
        let s = await recorder.state
        XCTAssertEqual(s?.paused, false)
        XCTAssertEqual(s?.steps[1].checks.count, 1)
        XCTAssertEqual(s?.steps[0].checks.count, 0)
        XCTAssertEqual(changes.all.last??.paused, false)
        let saved = try await recorder.stop()
        XCTAssertEqual(saved.steps[1].checks, [check])
    }

    func testResumeWithoutCheckJustUnpauses() async throws {
        try await startRecording()
        await recorder.press(udid: udid, key: .right, target: nil, ts: 1)
        _ = try await recorder.pause()
        try await recorder.resume(check: nil)
        let s = await recorder.state
        XCTAssertEqual(s?.paused, false)
        XCTAssertEqual(s?.steps[0].checks.count, 0)
    }

    func testPauseWithoutStepThrows() async throws {
        try await startRecording()
        do {
            _ = try await recorder.pause()
            XCTFail("expected throw")
        } catch RecorderError.noStep {}
        let s = await recorder.state
        XCTAssertEqual(s?.paused, false)
    }

    func testPauseAndResumeWhenNotRecordingThrow() async throws {
        do { _ = try await recorder.pause(); XCTFail("expected throw") } catch RecorderError.notRecording {}
        do { try await recorder.resume(check: nil); XCTFail("expected throw") } catch RecorderError.notRecording {}
    }

    func testTakeOverKeepsPrefix() async throws {
        try saveSteps(3)
        try await takeOver(keep: 1)
        XCTAssertEqual(link.sent, ["cmd.ax.enable", "cmd.record.start"])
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

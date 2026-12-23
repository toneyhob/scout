import XCTest
import UITest
@testable import Host

/// A clock that moves only when somebody sleeps on it.
final class FakeTime: @unchecked Sendable {
    private let clock = Clock(1000)
    private let lock = NSLock()
    var now: Double { clock.value }
    func sleep(_ d: Duration) async {
        let (s, atto) = d.components
        lock.withLock { clock.value += Double(s) + Double(atto) / 1e18 }
        await Task.yield()
    }
}

final class RunnerPlayerTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private var signals: FakeSignals!
    private var time: FakeTime!
    private var driver: FakeDriver!
    private var pressTimes: PressTimes!
    private let bundle = "com.example.app"
    private let focus = Rect(x: 100, y: 200, w: 300, h: 150)
    private let settings = TestSettings(stepTimeout: 5, quiet: 0.1, selectGap: 0.5, launchTimeout: 5, focusRecheck: 15,
                                        stableFor: 0.1, idleHorizon: 0.5)

    private final class PressTimes: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [Double] = []
        var all: [Double] { lock.withLock { _all } }
        func add(_ t: Double) { lock.withLock { _all.append(t) } }
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
        signals = FakeSignals()
        time = FakeTime()
        pressTimes = PressTimes()
        driver = FakeDriver()
        onPress { _, _ in }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: - Helpers

    /// A fresh start inside a test.
    private func reset() throws {
        try tearDownWithError()
        try setUpWithError()
    }

    /// Runs inside each press with its number (from 1) and time.
    private func onPress(_ body: @escaping @Sendable (Int, Double) -> Void) {
        let time = time!, presses = pressTimes!
        driver.onPress = { _ in
            presses.add(time.now)
            body(presses.all.count, time.now)
        }
    }

    private func makeTest(_ steps: [Step], launchChecks: [Check] = [], player: PlayerSettings? = nil) throws -> UITestCase {
        var t = try store.create(name: "Player", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        t.steps = steps
        t.launchChecks = launchChecks
        t.settings = settings
        t.settings?.player = player
        return t
    }

    private func step(_ id: String, label: String? = nil, _ checks: [Check] = []) -> Step {
        Step(id: id, action: .press(.down), target: label.map { StepTarget(label: $0, frame: focus) }, checks: checks)
    }

    private func check(_ n: Int, _ kind: CheckKind, _ edit: (inout Check) -> Void = { _ in }) -> Check {
        var c = Check(id: "c-0000000\(n)", kind: kind)
        edit(&c)
        return c
    }

    private func loads(_ n: Int, _ compare: CheckCompare = .exactly, id: Int = 1, within: Double? = nil) -> Check {
        check(id, .playerLoads) { $0.number = n; $0.compare = compare; $0.within = within }
    }

    private func status(_ s: PlayerStatus, id: Int = 2, within: Double? = nil) -> Check {
        check(id, .playerStatus) { $0.status = s; $0.within = within }
    }

    private func position(_ compare: CheckCompare, _ seconds: Double, id: Int = 3, within: Double? = nil) -> Check {
        check(id, .playerPosition) { $0.compare = compare; $0.seconds = seconds; $0.within = within }
    }

    private func snapshot(_ label: String) -> AXSnapshot {
        AXSnapshot(nodes: [AXNode(label: label, value: nil, identifier: nil, traits: 0, frame: focus)], focus: focus)
    }

    private func runner(launcher: FakeLauncher = FakeLauncher()) -> Runner {
        let time = time!
        return Runner(store: store, signals: signals, launcher: launcher, shots: FakeShots(), now: { time.now },
                      match: { _, _ in true }, sleep: { await time.sleep($0) })
    }

    private func play(_ test: UITestCase, launcher: FakeLauncher = FakeLauncher(), leadSteps: Int? = nil,
                      isStopped: @escaping @Sendable () async -> Bool = { false }) async -> TestRun {
        await runner(launcher: launcher).play(test: test, udid: "SIM-1", device: "Apple TV", osVersion: "27.0",
                                              firebaseDebug: false, driver: driver, isStopped: isStopped,
                                              onUpdate: { _ in }, leadSteps: leadSteps)
    }

    private static func state(_ status: PlayerStatus, _ position: Double) -> PlayerState {
        PlayerState(status: status, position: position, rate: status == .playing ? 1 : 0, muted: false, players: 1)
    }

    private func finished(_ run: TestRun) -> Double { run.finishedAt ?? 0 }

    // MARK: - Checks judged at the end

    func testAtEndCheckDoesNotHoldUpTheTest() async throws {
        let test = try makeTest([step("a", [loads(1)]), step("b")])
        let signals = signals!
        onPress { n, t in
            guard n == 1 else { return }
            signals.player?.add(event: PlayerEvent(ts: t + 0.1, player: 1, main: true, kind: .load))
            // Long after the next press.
            signals.player?.add(event: PlayerEvent(ts: t + 10, player: 1, main: true, kind: .load))
        }
        let run = await play(test)

        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(run.steps[0].checks, [CheckResult(checkId: "c-00000001", passed: true, expected: "exactly 1 load", actual: "1 load")])
        let presses = pressTimes.all
        XCTAssertLessThan(presses[1] - presses[0], 1)
        // The check read from its press up to the next one.
        XCTAssertTrue(signals.playerWindows.contains { $0.from == presses[0] && $0.to == presses[1] })
    }

    /// The gap before a select counts from the focus change, so the check is judged inside it, not on top of it.
    func testAtEndIsJudgedBeforeTheSelectGap() async throws {
        var second = step("b", label: "Play")
        second.action = .press(.select)
        let test = try makeTest([step("a", [loads(0)]), second])
        signals.set(snapshots: [snapshot("Play")])
        let signals = signals!
        onPress { n, t in
            signals.player?.add(event: PlayerEvent(ts: t, player: 1, main: true, kind: .state))
            if n == 1 { signals.set(focusTime: t + 0.1) }
        }
        let run = await play(test)

        XCTAssertEqual(run.status, .passed)
        let presses = pressTimes.all
        let judged = try XCTUnwrap(signals.playerWindows.first { $0.from == presses[0] })
        XCTAssertLessThan(judged.to, presses[1])
        XCTAssertEqual(presses[1], presses[0] + 0.1 + settings.selectGap, accuracy: 0.001)
    }

    func testAtEndFailureFailsItsOwnStep() async throws {
        for target in ["Play", nil] {
            try reset()
            let test = try makeTest([step("a", [loads(1)]), step("b", label: target), step("c")])
            signals.set(snapshots: [snapshot("Play")])
            let signals = signals!
            onPress { _, t in
                for ts in [t, t + 0.05] { signals.player?.add(event: PlayerEvent(ts: ts, player: 1, main: true, kind: .load)) }
            }
            let run = await play(test)

            XCTAssertEqual(run.status, .failed)
            XCTAssertEqual(run.steps.map(\.status), [.failed, .skipped, .skipped])
            XCTAssertEqual(run.steps[0].error, "A check failed")
            XCTAssertEqual(run.steps[0].checks.map(\.actual), ["2 loads"])
            XCTAssertNil(run.steps[1].error)
            XCTAssertEqual(driver.keys.count, 1)
            XCTAssertEqual(run.steps[0].playerEvents?.count, 2)
        }
    }

    func testAtEndFailureOnTheOpeningScreen() async throws {
        for target in ["Play", nil] {
            try reset()
            let test = try makeTest([step("a", label: target)], launchChecks: [loads(1)])
            signals.set(snapshots: [snapshot("Play")])
            signals.player?.add(event: PlayerEvent(ts: time.now, player: 1, main: true, kind: .load))
            signals.player?.add(event: PlayerEvent(ts: time.now + 0.01, player: 1, main: true, kind: .load))
            let run = await play(test)

            XCTAssertEqual(run.status, .failed)
            XCTAssertEqual(run.launch?.checks.map(\.actual), ["2 loads"])
            XCTAssertEqual(run.launch?.playerEvents?.count, 2)
            XCTAssertEqual(run.steps.map(\.status), [.skipped])
            XCTAssertEqual(driver.keys, [])
            XCTAssertTrue(run.summary.launchFailed)
        }
    }

    func testLastStepWaitsForAtEnd() async throws {
        let test = try makeTest([step("a", [loads(1)])])
        let signals = signals!
        onPress { _, t in
            for ts in [t, t + 14] { signals.player?.add(event: PlayerEvent(ts: ts, player: 1, main: true, kind: .load)) }
        }
        let run = await play(test)

        XCTAssertEqual(run.steps[0].checks.map(\.actual), ["2 loads"])
        XCTAssertEqual(run.status, .failed)
        XCTAssertEqual(finished(run) - pressTimes.all[0], 15, accuracy: 1)
    }

    /// Judged over the first 5 s, with a step after it or not.
    func testAtEndWithWithin() async throws {
        for (second, passed) in [(4.9, false), (5.1, true)] {
            for steps in [[step("a", [loads(1, within: 5)])], [step("a", [loads(1, within: 5)]), step("b")]] {
                try reset()
                let test = try makeTest(steps)
                let signals = signals!
                onPress { n, t in
                    guard n == 1 else { return }
                    for ts in [t, t + second] { signals.player?.add(event: PlayerEvent(ts: ts, player: 1, main: true, kind: .load)) }
                }
                let run = await play(test)

                XCTAssertEqual(run.steps[0].checks.map(\.passed), [passed])
                XCTAssertEqual(try XCTUnwrap(run.steps[0].settledAt) - pressTimes.all[0], 5, accuracy: 0.01)
                XCTAssertEqual(driver.keys.count, passed ? steps.count : 1)
            }
        }
    }

    func testAtEndWhenTheNextFocusNeverComes() async throws {
        for (count, expected) in [(1, StepStatus.passed), (2, .failed)] {
            try reset()
            let test = try makeTest([step("a", [loads(1)]), step("b", label: "Play"), step("c")])
            signals.set(snapshots: [snapshot("Other")])
            let signals = signals!
            onPress { _, t in
                // The second load comes while step b still waits for its focus.
                for k in 0..<count { signals.player?.add(event: PlayerEvent(ts: t + Double(k) * 10, player: 1, main: true, kind: .load)) }
            }
            let run = await play(test)

            XCTAssertEqual(run.steps.map(\.status), [expected, .failed, .skipped])
            XCTAssertEqual(run.steps[0].checks.map(\.actual), [count == 1 ? "1 load" : "2 loads"])
            XCTAssertEqual(run.steps[1].error, "Focus isn't on the recorded element")
            XCTAssertEqual(run.status, .failed)
        }
    }

    /// No next press comes, so nothing else would judge it.
    func testAtEndIsJudgedWhenAnotherCheckFails() async throws {
        let test = try makeTest([step("a", [loads(1), status(.paused, within: 2)]), step("b")])
        let signals = signals!
        onPress { _, t in signals.player?.add(event: PlayerEvent(ts: t, player: 1, main: true, kind: .load)) }
        let run = await play(test)

        XCTAssertEqual(run.steps[0].checks.map(\.checkId), ["c-00000001", "c-00000002"])
        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true, false])
        XCTAssertEqual(run.steps.map(\.status), [.failed, .skipped])
    }

    /// Recording starts right after the lead-in, so its last step does not wait.
    func testLeadInJudgesAtEndAtOnce() async throws {
        let test = try makeTest([step("a", [loads(1)]), step("b", [loads(1, within: 60)]), step("c")])
        let signals = signals!
        onPress { _, t in signals.player?.add(event: PlayerEvent(ts: t, player: 1, main: true, kind: .load)) }
        let run = await play(test, leadSteps: 2)

        XCTAssertEqual(run.status, .passed)
        XCTAssertEqual(run.steps.map { $0.checks.map(\.passed) }, [[true], [true]])
        XCTAssertLessThan(finished(run) - pressTimes.all[1], 1)
    }

    /// A lead-in never waits for an at-end check, not even for its `within`: it is judged before the next press.
    func testLeadInJudgesEarlierStepsBeforeTheNextPress() async throws {
        for second in [0.05, 30.0] {
            try reset()
            let opening = check(5, .playerLoads) { $0.number = 0; $0.compare = .exactly; $0.within = 60 }
            let test = try makeTest([step("a", [loads(1, within: 60)]), step("b"), step("c")], launchChecks: [opening])
            let signals = signals!, start = time.now
            signals.player?.add(event: PlayerEvent(ts: start, player: 1, main: true, kind: .state))
            onPress { n, t in
                guard n == 1 else { return }
                for ts in [t, t + second] { signals.player?.add(event: PlayerEvent(ts: ts, player: 1, main: true, kind: .load)) }
            }
            let run = await play(test, leadSteps: 2)

            XCTAssertEqual(run.launch?.checks.map(\.passed), [true])
            XCTAssertLessThan(pressTimes.all[0] - start, 1)
            XCTAssertLessThan(finished(run) - start, 2)
            XCTAssertEqual(run.steps.map(\.status), second < 1 ? [.failed, .skipped] : [.passed, .passed])
            XCTAssertEqual(driver.keys.count, second < 1 ? 1 : 2)
        }
    }

    /// The last step's wait for its other checks first: the load comes with them.
    func testLeadInJudgesTheLastStepWhenItsOtherChecksAreDone() async throws {
        for within in [nil, 60.0] {
            try reset()
            let test = try makeTest([step("a", [loads(1, within: within), status(.playing)]), step("b")])
            let signals = signals!
            onPress { [self] _, t in
                signals.player?.add(event: PlayerEvent(ts: t + 3, player: 1, main: true, kind: .load))
                addPlayback(to: signals, from: t + 3, seconds: 20)
            }
            let run = await play(test, leadSteps: 1)

            XCTAssertEqual(run.steps[0].checks.map(\.passed), [true, true])
            XCTAssertEqual(run.status, .passed)
            XCTAssertLessThan(finished(run) - pressTimes.all[0], 5)
        }
    }

    /// One missed answer is tried again; two are a failure. Before the next press, and at a `within`.
    func testAtEndReadingIsTriedAgain() async throws {
        for within in [nil, 5.0] {
            for missed in [1, 2] {
                try reset()
                let test = try makeTest([step("a", [loads(1, within: within)]), step("b")])
                let signals = signals!, presses = pressTimes!
                onPress { n, t in if n == 1 { signals.player?.add(event: PlayerEvent(ts: t, player: 1, main: true, kind: .load)) } }
                let misses = Clock(0)
                signals.onReading = { w in
                    guard w.from == presses.all.first, w.to >= w.from + (within ?? 0), misses.value < Double(missed) else { return nil }
                    misses.value += 1
                    return .unreadable(known: nil)
                }
                let run = await play(test)

                XCTAssertEqual(run.steps[0].checks.map(\.actual), [missed == 1 ? "1 load" : "Couldn't read the player"])
                XCTAssertEqual(run.status, missed == 1 ? .passed : .failed)
            }
        }
    }

    // MARK: - Stop

    /// Stopped before the next step, while its focus is awaited, and while a last step waits.
    func testStopLeavesNoResult() async throws {
        for (steps, after) in [([step("a", [loads(1)]), step("b")], 0.0),
                               ([step("a", [loads(1)]), step("b", label: "Play")], 3),
                               ([step("a", [loads(1)])], 3),
                               ([step("a", [loads(1, within: 600)]), step("b")], 3)] {
            try reset()
            let test = try makeTest(steps)
            signals.set(snapshots: [snapshot("Other")])
            let signals = signals!, time = time!, presses = pressTimes!
            onPress { _, t in signals.player?.add(event: PlayerEvent(ts: t, player: 1, main: true, kind: .load)) }
            let run = await play(test, isStopped: { presses.all.first.map { time.now >= $0 + after } ?? false })

            XCTAssertEqual(run.status, .stopped)
            XCTAssertEqual(run.steps[0].checks, [])
            XCTAssertEqual(run.steps[0].status, .skipped)
            XCTAssertEqual(driver.keys.count, 1)
            XCTAssertLessThan(finished(run) - presses.all[0], after + 1)
            XCTAssertEqual(run.steps.dropFirst().map(\.status), steps.dropFirst().map { _ in .skipped })
        }
    }

    /// Stopped before step 1, while its focus is awaited, and while the opening screen's own checks are awaited; then with
    /// everything judged, by a check or by the first press.
    func testStopSaysThatTheOpeningScreensChecksWereLeftOpen() async throws {
        let open = status(.playing, within: 600), start = 1000.0
        for (checks, target, after, unjudged) in [
            ([loads(1)], nil, 0.0, true), ([loads(1)], "Play", 3, true), ([open, loads(1)], "Play", 3, true),
            ([loads(1, .atLeast)], "Play", 3, nil), ([], "Play", 3, nil), ([loads(1)], nil, 100, nil),
        ] as [([Check], String?, Double, Bool?)] {
            try reset()
            signals.set(snapshots: [snapshot("Other")])
            signals.player?.add(event: PlayerEvent(ts: start, player: 1, main: true, kind: .load))
            let time = time!, test = try makeTest([step("a", label: target), step("b", label: "Play")], launchChecks: checks)
            let run = await play(test, isStopped: { time.now >= start + after })

            XCTAssertEqual(run.launch?.unjudged, unjudged, "\(checks.map(\.kind)) \(after)")
            XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: test.id, runId: run.id).launch?.unjudged, unjudged)
            if after < 100 { XCTAssertEqual(run.status, .stopped) }
            if unjudged == true { XCTAssertEqual(run.launch?.checks, []) }
        }
    }

    /// Whatever is being waited for, a stop ends it within a poll and no press follows.
    func testStopEndsEveryWait() async throws {
        enum Wait: CaseIterable { case launchSettle, stepSettle, refreshSettle, settleAfterChecks, selectGap }
        for wait in Wait.allCases {
            try reset()
            var first = step("a"), second = step("b", label: "Play")
            second.action = .press(.select)
            if wait == .settleAfterChecks { first.checks = [loads(1, .atLeast)] }
            var test = try makeTest([first, second])
            test.settings?.stepTimeout = 100
            test.settings?.launchTimeout = 100
            test.settings?.selectGap = wait == .selectGap ? 5 : 0
            signals.set(snapshots: [snapshot("Play")])
            let signals = signals!, time = time!, presses = pressTimes!, start = time.now
            if wait == .launchSettle { signals.set(inFlight: 1) }
            onPress { _, t in
                switch wait {
                case .stepSettle: signals.set(inFlight: 1)
                case .refreshSettle:
                    // Busy from the read that finds the focus.
                    signals.onSnapshot = { signals.set(inFlight: 1) }
                case .settleAfterChecks:
                    signals.player?.add(event: PlayerEvent(ts: t + 0.4, player: 1, main: true, kind: .load))
                    signals.onReading = { w in
                        if !w.events.isEmpty { signals.set(inFlight: 1) }
                        return nil
                    }
                case .selectGap: signals.set(focusTime: t + 0.1)
                case .launchSettle: break
                }
            }
            let run = await play(test, isStopped: { time.now >= (presses.all.first ?? start) + 2 })

            let from = wait == .launchSettle ? start : presses.all.first ?? start
            XCTAssertEqual(run.status, .stopped, "\(wait)")
            XCTAssertEqual(driver.keys.count, wait == .launchSettle ? 0 : 1, "\(wait)")
            XCTAssertGreaterThanOrEqual(finished(run) - from, 2, "\(wait)")
            XCTAssertLessThan(finished(run) - from, 2.5, "\(wait)")
            XCTAssertEqual(run.steps.map(\.status), [wait == .launchSettle ? .skipped : .passed, .skipped], "\(wait)")
        }
    }

    /// The stop comes while the focus is read, and nothing waits to be judged.
    func testStopJustBeforeThePressSendsNone() async throws {
        let test = try makeTest([step("a", label: "Play")])
        signals.set(snapshots: [snapshot("Launch"), snapshot("Play")])
        let signals = signals!
        let run = await play(test, isStopped: { signals.snapshotCalls >= 2 })
        XCTAssertEqual(driver.keys, [])
        XCTAssertEqual(run.status, .stopped)
        XCTAssertEqual(run.steps.map(\.status), [.skipped])
    }

    /// The last step's settle was cut short, so the run did not get to its end.
    func testStopDuringTheLastSettleIsStopped() async throws {
        let time = time!, presses = pressTimes!, signals = signals!
        onPress { _, _ in signals.set(inFlight: 1) }
        let run = await play(try makeTest([step("a")]), isStopped: { presses.all.first.map { time.now >= $0 + 1 } ?? false })
        XCTAssertEqual(run.status, .stopped)
        XCTAssertLessThan(finished(run) - presses.all[0], 1.5)
    }

    /// A step whose checks were cut short neither passed nor failed.
    func testStopWhileAStepsChecksWait() async throws {
        let test = try makeTest([step("a", [status(.playing, within: 600), loads(1, .atLeast)]), step("b")])
        let signals = signals!, time = time!, presses = pressTimes!
        onPress { _, t in signals.player?.add(event: PlayerEvent(ts: t, player: 1, main: true, kind: .load)) }
        let run = await play(test, isStopped: { presses.all.first.map { time.now >= $0 + 30 } ?? false })

        XCTAssertEqual(run.status, .stopped)
        XCTAssertEqual(run.steps.map(\.status), [.skipped, .skipped])
        XCTAssertEqual(run.steps[0].checks.map(\.checkId), ["c-00000001"])
        XCTAssertLessThan(finished(run) - presses.all[0], 31)
    }

    /// Everything was settled and judged; only the closing reads were left.
    func testStopAfterTheLastStepIsDoneChangesNothing() async throws {
        enum Read: CaseIterable { case snapshot, player }
        for read in Read.allCases {
            for checks in [[], [loads(0, within: 5)]] {
                try reset()
                let signals = signals!, presses = pressTimes!, stop = Clock()
                signals.onSnapshot = { if read == .snapshot, !presses.all.isEmpty { stop.value = 1 } }
                signals.onReading = { w in
                    // The step's own window, read after its check was judged and the screen settled again.
                    if read == .player, let p = presses.all.first, w.from == p, w.to > p + (checks.isEmpty ? 0 : 5) { stop.value = 1 }
                    return nil
                }
                onPress { _, t in signals.player?.add(event: PlayerEvent(ts: t, player: 1, main: true, kind: .state)) }
                let run = await play(try makeTest([step("a", checks)]), isStopped: { stop.value == 1 })

                XCTAssertEqual(stop.value, 1, "\(read)")
                XCTAssertEqual(run.status, .passed, "\(read)")
                XCTAssertEqual(run.steps.map(\.status), [.passed], "\(read)")
            }
        }
    }

    func testStopAfterALaunchCheckFailedKeepsTheFailure() async throws {
        let signals = signals!, stop = Clock(), start = time.now
        signals.set(snapshots: [snapshot("Other")])
        signals.onReading = { w in
            if w.from == start { stop.value = 1 }
            return nil
        }
        let run = await play(try makeTest([step("a")], launchChecks: [check(1, .textIs) { $0.text = "Play" }]),
                             isStopped: { stop.value == 1 })
        XCTAssertEqual(stop.value, 1)
        XCTAssertEqual(run.status, .failed)
        XCTAssertEqual(run.launch?.checks.map(\.passed), [false])
        XCTAssertEqual(run.steps.map(\.status), [.skipped])
    }

    /// One check has failed at its limit while another still waits: the run can only be a failure.
    func testStopAfterACheckFailedForGoodKeepsTheFailure() async throws {
        let checks = [status(.playing, id: 1, within: 2), status(.ended, id: 2, within: 600)]
        for onLaunch in [true, false] {
            try reset()
            let time = time!, start = time.now
            let test = try makeTest([step("a", onLaunch ? [] : checks), step("b")], launchChecks: onLaunch ? checks : [])
            let run = await play(test, isStopped: { time.now >= start + 30 })

            XCTAssertEqual(run.status, .failed, "\(onLaunch)")
            XCTAssertEqual((onLaunch ? run.launch?.checks : run.steps[0].checks)?.map(\.checkId), ["c-00000001"])
            XCTAssertEqual(run.steps.map(\.status), [onLaunch ? .skipped : .failed, .skipped])
            XCTAssertLessThan(finished(run) - start, 31)
        }
    }

    /// The next focus never confirmed the frame, so it may be of a screen that was still changing.
    func testStopKeepsAnUnconfirmedFrameOutOfTheBaselines() async throws {
        let test = try makeTest([step("a"), step("b", label: "Play")])
        try store.save(test)
        signals.set(snapshots: [snapshot("Other")])
        let time = time!, presses = pressTimes!
        let run = await play(test, isStopped: { presses.all.first.map { time.now >= $0 + 3 } ?? false })

        XCTAssertEqual(run.status, .stopped)
        XCTAssertTrue(run.steps[0].screenshot)
        XCTAssertEqual(run.steps[0].frameSettled, false)
        let compared = await ScreenPass(store: store, onRun: { _ in }).compare(run)
        XCTAssertEqual(compared.steps[0].screen?.status, .noBaseline)
    }

    /// No error so far says nothing about the calls the step was still waiting for; an error is an error.
    func testNoApiErrorsDoesNotPassOnASettleCutShort() async throws {
        let failed = RunRequest(method: "GET", path: "/home", status: 500)
        for steps in [[step("a", [check(1, .noApiErrors)])], [step("a", [check(1, .noApiErrors)]), step("b")]] {
            for requests in [[], [failed]] {
                try reset()
                let time = time!, presses = pressTimes!, signals = signals!
                signals.set(activity: (requests, []))
                onPress { _, _ in signals.set(inFlight: 1) }
                let run = await play(try makeTest(steps), isStopped: { presses.all.first.map { time.now >= $0 + 1 } ?? false })

                XCTAssertEqual(run.status, requests.isEmpty ? .stopped : .failed)
                XCTAssertEqual(run.steps[0].status, requests.isEmpty ? .skipped : .failed)
                XCTAssertEqual(run.steps[0].checks.map(\.passed), requests.isEmpty ? [] : [false])
                XCTAssertEqual(run.steps.dropFirst().map(\.status), steps.dropFirst().map { _ in .skipped })
                XCTAssertLessThan(finished(run) - presses.all[0], 1.5)
            }
        }
    }

    // MARK: - Limits

    private func addPlayback(to signals: FakeSignals, from start: Double, seconds: Double) {
        signals.player?.add(samples: stride(from: 0, through: seconds, by: 0.25).map {
            PlayerSample(ts: start + $0, player: 1, item: 1, state: Self.state(.playing, $0))
        })
    }

    func testShortAndLongWithin() async throws {
        let checks = [status(.playing, within: 2), position(.atLeast, 30, within: 60)]
        // Never plays; its first check keeps what was seen at 2 s although the player changes later.
        var test = try makeTest([step("a", checks)])
        let signals = signals!
        onPress { _, t in
            signals.player?.add(samples: stride(from: 0.0, through: 70, by: 0.25).map {
                PlayerSample(ts: t + $0, player: 1, item: 1, state: Self.state($0 <= 2 ? .loading : .failed, 0))
            })
        }
        let bad = await play(test)
        XCTAssertEqual(bad.steps[0].checks.map(\.passed), [false, false])
        XCTAssertEqual(bad.steps[0].checks.map(\.actual), ["loading", "0:00"])
        XCTAssertEqual(try XCTUnwrap(bad.steps[0].settledAt) - pressTimes.all[0], 60, accuracy: 0.01)

        try reset()
        test = try makeTest([step("a", checks)])
        let good = self.signals!
        onPress { [self] _, t in addPlayback(to: good, from: t, seconds: 70) }
        let run = await play(test)
        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true, true])
        XCTAssertEqual(try XCTUnwrap(run.steps[0].settledAt) - pressTimes.all[0], 30, accuracy: 0.5)
    }

    /// Settling can take longer than the limit: the check is still about the time before it.
    func testWithinCountsFromThePressWhenSettlingIsSlow() async throws {
        let test = try makeTest([step("a", [status(.playing, within: 2)])])
        let signals = signals!
        signals.set(inFlight: 1)
        onPress { [self] _, t in addPlayback(to: signals, from: t + 3, seconds: 20) }
        let run = await play(test)
        XCTAssertEqual(run.steps[0].checks.map(\.passed), [false])
    }

    /// Judged at its limit, once the slow settle is over: a player that closed before is gone, and one whose app's main
    /// thread was blocked then, so without samples, is not.
    func testWithinWhenThePlayerHasNoSampleNearTheLimit() async throws {
        let english = PlayerOption(name: "English", language: "en")
        let audio = check(4, .playerAudio) { $0.option = english; $0.within = 2 }
        // The last one closed on the press.
        for (samples, passed) in [([0.25, 0.5, 0.75], false), ([0.25, 0.5, 0.75, 2.3], true), ([-0.1], false)] {
            try reset()
            let test = try makeTest([step("a", [audio])])
            let signals = signals!
            signals.set(inFlight: 1)
            onPress { _, t in
                var state = Self.state(.playing, 1)
                (state.audio, state.audioOptions) = (english, [english])
                signals.player?.add(samples: samples.map {
                    PlayerSample(ts: t + $0, player: 1, item: 1, state: state)
                })
            }
            let run = await play(test)
            XCTAssertEqual(run.steps[0].checks.map(\.passed), [passed])
            if !passed { XCTAssertEqual(run.steps[0].checks.map(\.actual), ["No player now"]) }
        }
    }

    // MARK: - What sticks

    func testStickingCheckStaysPassed() async throws {
        let test = try makeTest([step("a", [position(.at, 10), status(.paused)])])
        let signals = signals!
        onPress { _, t in
            signals.player?.add(samples: [
                PlayerSample(ts: t, player: 1, item: 1, state: Self.state(.playing, 10)),
                PlayerSample(ts: t + 3, player: 1, item: 1, state: Self.state(.playing, 40)),
                PlayerSample(ts: t + 5, player: 1, item: 1, state: Self.state(.paused, 40)),
            ])
        }
        let run = await play(test)

        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true, true])
        XCTAssertEqual(run.steps[0].checks[0].actual, "0:10")
        XCTAssertEqual(run.status, .passed)
    }

    func testNowChecksHoldTogether() async throws {
        let english = PlayerOption(name: "English", language: "en")
        let subtitles = check(4, .playerSubtitles) { $0.option = english }
        let test = try makeTest([step("a", [status(.paused), subtitles])])
        let signals = signals!
        onPress { _, t in
            // Paused until 3 s; the subtitles come on when it plays again.
            signals.player?.add(samples: stride(from: 0.0, through: 20, by: 0.25).map {
                var state = Self.state($0 < 3 ? .paused : .playing, 1)
                state.subtitleOptions = [english]
                state.subtitle = $0 < 3 ? nil : english
                return PlayerSample(ts: t + $0, player: 1, item: 1, state: state)
            })
        }
        let run = await play(test)

        XCTAssertEqual(run.steps[0].checks.map(\.passed), [false, true])
        XCTAssertEqual(run.status, .failed)
    }

    /// Checks that held together are done: what the player does while an at-end check waits is not theirs.
    func testNowChecksAreDoneBeforeTheAtEndWait() async throws {
        let test = try makeTest([step("a", [status(.playing), loads(0)])])
        let signals = signals!
        onPress { [self] _, t in
            addPlayback(to: signals, from: t, seconds: 5)
            signals.player?.add(samples: [PlayerSample(ts: t + 5.25, player: 1, item: 1, state: Self.state(.ended, 5))])
        }
        let run = await play(test)
        XCTAssertEqual(run.steps[0].checks.map(\.passed), [true, true])
    }

    // MARK: - No answer

    func testOutOfDateProbe() async throws {
        signals.player = nil
        let test = try makeTest([step("a", [status(.playing, within: 600), loads(1, .atMost, within: 600)])])
        let run = await play(test)

        XCTAssertEqual(run.steps[0].checks.map(\.actual), Array(repeating: "The probe in the app is out of date", count: 2))
        // Waiting can't change that.
        XCTAssertLessThan(finished(run) - pressTimes.all[0], 1)
    }

    func testUnreadablePlayer() async throws {
        signals.player = nil
        signals.noWindow = .unreadable(known: nil)
        let run = await play(try makeTest([step("a", [status(.playing)])]))
        XCTAssertEqual(run.steps[0].checks.map(\.actual), ["Couldn't read the player"])
        XCTAssertEqual(finished(run) - pressTimes.all[0], 15, accuracy: 1)
    }

    func testNoPlayer() async throws {
        let test = try makeTest([step("a", [status(.playing)]), step("b", [loads(0)]), step("c")])
        let run = await play(test)
        XCTAssertEqual(run.steps[0].checks.map(\.actual), ["No AVPlayer found in the app"])

        let atEnd = await play(try makeTest([step("b", [loads(0)]), step("c")]))
        XCTAssertEqual(atEnd.steps[0].checks.map(\.actual), ["No AVPlayer found in the app"])
        XCTAssertEqual(atEnd.steps.map(\.status), [.failed, .skipped])
    }

    // MARK: - The record

    func testStepHoldsThePlayer() async throws {
        let test = try makeTest([step("a"), step("b")])
        let signals = signals!, start = time.now
        signals.player?.add(event: PlayerEvent(ts: time.now, player: 1, main: true, kind: .load, name: "launch"))
        onPress { n, t in
            // The first belongs to the step before, the other two to this one.
            for (ts, name) in [(t - 0.01, "before \(n)"), (t, "at \(n)"), (t + 0.01, "after \(n)")] {
                signals.player?.add(event: PlayerEvent(ts: ts, player: 1, main: true, kind: .load, name: name))
            }
            signals.player?.add(samples: [(-0.01, 10), (0.01, 20)].map {
                PlayerSample(ts: t + $0.0, player: 1, item: 1, state: Self.state(.playing, Double(n) * 100 + $0.1))
            })
        }
        let run = await play(test)

        XCTAssertEqual(run.launch?.playerEvents?.map(\.name), ["launch", "before 1"])
        XCTAssertEqual(run.launch?.player?.position, 110)
        XCTAssertEqual(run.steps.map { $0.playerEvents?.map(\.name) }, [["at 1", "after 1", "before 2"], ["at 2", "after 2"]])
        XCTAssertEqual(run.steps.map(\.player?.position), [210, 220])
        // One reading per window, and none to poll with. The settles read the last half second.
        XCTAssertEqual(signals.playerWindows.map(\.from).filter { ([start] + pressTimes.all).contains($0) }.count, 3)
    }

    /// The report counts the events' times from here, as `within` does.
    func testKeepsWhenItLaunchedAndPressed() async throws {
        let start = time.now
        // Step b waits for its focus and the gap after it, so its press comes well after its start.
        var second = step("b", label: "Play")
        second.action = .press(.select)
        signals.set(snapshots: [snapshot("Play")])
        let signals = signals!
        onPress { n, t in if n == 1 { signals.set(focusTime: t + 0.1) } }
        let run = await play(try makeTest([step("a"), second]))

        XCTAssertEqual(run.launch?.launchedAt, start)
        XCTAssertEqual(run.steps.map(\.pressedAt), pressTimes.all)
        XCTAssertGreaterThan(try XCTUnwrap(run.steps[1].pressedAt), try XCTUnwrap(run.steps[1].startedAt))
    }

    func testAStepThatNeverPressedHasNoPressTime() async throws {
        signals.set(snapshots: [snapshot("Other")])
        let run = await play(try makeTest([step("a"), step("b", label: "Play"), step("c")]))

        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed, .skipped])
        XCTAssertEqual(run.steps.map(\.pressedAt), [pressTimes.all[0], nil, nil])
    }

    /// Wherever a frame is kept, it comes with the place of the video on it. Here `x` is the time of the reading.
    func testFramesKeepTheirVideoRect() async throws {
        let signals = signals!
        signals.set(snapshots: [snapshot("Play")])
        signals.onReading = { w in
            var w = w
            var state = Self.state(.paused, 0)
            state.videoRect = PlayerRect(x: w.to, y: 0, width: 100, height: 100)
            w.samples = [PlayerSample(ts: w.to, player: 1, item: 1, state: state)]
            return .window(w)
        }
        onPress { n, t in
            if n == 2 { signals.player?.add(event: PlayerEvent(ts: t + 2, player: 1, main: true, kind: .load)) }
        }
        let test = try makeTest([step("a"), step("b", label: "Play", [loads(1, .atLeast)]), step("c"), step("d", label: "Gone")])
        let run = await play(test)

        XCTAssertEqual(run.steps.map(\.status), [.passed, .passed, .passed, .failed])
        XCTAssertEqual(run.steps.map(\.screenshot), [true, true, true, true])
        let presses = pressTimes.all, at = run.steps.map { $0.videoRect?.x ?? 0 }
        XCTAssertLessThanOrEqual(try XCTUnwrap(run.launch?.videoRect?.x), presses[0])
        // Taken again once the next focus was there.
        XCTAssertGreaterThan(at[0], try XCTUnwrap(run.steps[0].settledAt))
        XCTAssertLessThanOrEqual(at[0], presses[1])
        // Taken again after the check had waited for the load.
        XCTAssertGreaterThan(at[1], presses[1] + 2)
        XCTAssertLessThanOrEqual(at[1], presses[2])
        // d never got its focus: the frame it failed on is c's, and d shows a copy.
        XCTAssertGreaterThan(at[2], presses[2] + 15)
        XCTAssertEqual(at[3], at[2])
        XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: test.id, runId: run.id), run)
    }

    /// The opening screen taken again after its check had waited, and a focus that fails after a step with checks.
    func testOtherFramesKeepTheirVideoRect() async throws {
        let signals = signals!, rect = PlayerRect(x: 1, y: 2, width: 3, height: 4)
        signals.set(snapshots: [snapshot("Play")])
        signals.onReading = { w in
            var w = w
            var state = Self.state(.paused, 0)
            // No picture until the opening screen's first settle is over.
            state.videoRect = w.to > 1001 ? rect : nil
            w.samples = [PlayerSample(ts: w.to, player: 1, item: 1, state: state)]
            return .window(w)
        }
        signals.player?.add(event: PlayerEvent(ts: time.now + 3, player: 1, main: true, kind: .load))
        let run = await play(try makeTest([step("a", [status(.paused)]), step("b", label: "Gone")], launchChecks: [loads(1, .atLeast)]))
        XCTAssertEqual(run.launch?.videoRect, rect)
        XCTAssertEqual(run.steps.map(\.videoRect), [rect, rect])
        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed])
    }

    // MARK: - Controls that hide by themselves

    /// Every frame takes `cost` seconds.
    private struct TimedShots: Screenshotter {
        let time: FakeTime, cost: Double
        func capture(udid: String, to url: URL) async throws {
            await time.sleep(.seconds(cost))
            try Data([1]).write(to: url)
        }
    }

    /// Step a shows the controls of a playing video, which hide 2 s after its press on a timer of the app; step b
    /// presses "Play" on them, which gets its focus `focusAfter` seconds after a's press.
    /// The video leaves the screen after `videoFor` seconds, and read number `unreadable` after a's press gets no answer.
    private func playOnControls(focusAfter: Double, videoFor: Double = .infinity, unreadable: Int? = nil) async throws -> TestRun {
        let signals = signals!, time = time!, presses = pressTimes!
        let play = snapshot("Play"), other = snapshot("Other"), hidden = AXSnapshot(nodes: [], focus: nil)
        let update: @Sendable () -> Void = {
            guard let shown = presses.all.first else { return }
            let t = time.now - shown
            signals.set(snapshots: [t >= 2 ? hidden : t >= focusAfter ? play : other])
            signals.idle = IdleReport(timers: t >= 1.5 && t < 2 ? 1 : 0, animations: 0, loads: 0)
        }
        signals.set(snapshots: [other])
        let reads = PressTimes()
        signals.onSnapshot = {
            update()
            guard !presses.all.isEmpty else { return }
            reads.add(time.now)
            if reads.all.count == unreadable { signals.set(snapshots: [nil]) }
        }
        signals.onReading = { w in
            var w = w
            var state = Self.state(.playing, 0)
            let gone = presses.all.first.map { w.to - $0 >= videoFor } ?? false
            state.videoRect = gone ? nil : PlayerRect(x: 0, y: 0, width: 1920, height: 1080)
            w.samples = [PlayerSample(ts: w.to, player: 1, item: 1, state: state)]
            return .window(w)
        }
        let runner = Runner(store: store, signals: signals, launcher: FakeLauncher(), shots: TimedShots(time: time, cost: 0.4),
                            now: { time.now }, match: { _, _ in false }, sleep: { await time.sleep($0); update() })
        return await runner.play(test: try makeTest([step("a"), step("b", label: "Play")]), udid: "SIM-1", device: "Apple TV",
                                 osVersion: "27.0", firebaseDebug: false, driver: driver, isStopped: { false }, onUpdate: { _ in })
    }

    func testControlsArePressedBeforeTheyHide() async throws {
        let run = try await playOnControls(focusAfter: 0)
        XCTAssertEqual(run.steps.map(\.status), [.passed, .passed])
        let presses = pressTimes.all
        XCTAssertLessThan(presses[1] - presses[0], 1.5)
        // The frame of the step's own settle is its screen.
        XCTAssertTrue(run.steps[0].screenshot)
        XCTAssertEqual(run.steps[0].frameSettled, true)
    }

    /// The focus came late, so the frame is taken again; the controls hide meanwhile. Pressing now would act on the
    /// screen behind them.
    func testNoPressOnControlsThatHidDuringTheRetake() async throws {
        let run = try await playOnControls(focusAfter: 1.2)
        XCTAssertEqual(pressTimes.all.count, 1)
        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed])
        XCTAssertEqual(run.steps[1].error, "Focus isn't on the recorded element")
        XCTAssertEqual(run.steps[1].actual, "Nothing is focused")
    }

    /// The same when the video is no longer on the retaken frame.
    func testNoPressAfterARetakeTheVideoLeft() async throws {
        let run = try await playOnControls(focusAfter: 1.2, videoFor: 1.8)
        XCTAssertEqual(pressTimes.all.count, 1)
        XCTAssertEqual(run.steps.map(\.status), [.passed, .failed])
    }

    /// One missed answer does not mean that the focus came late. The settle of a reads the elements twice.
    func testAMissedAnswerDoesNotHoldUpThePress() async throws {
        let run = try await playOnControls(focusAfter: 0, unreadable: 3)
        XCTAssertEqual(run.steps.map(\.status), [.passed, .passed])
        XCTAssertLessThan(try XCTUnwrap(pressTimes.all.last) - pressTimes.all[0], 1.5)
    }

    /// The app crashes in step a: its check fails, but what had been heard stays in the report.
    func testACrashKeepsWhatWasHeard() async throws {
        let test = try makeTest([step("a", [status(.paused, within: 2)]), step("b")], player: PlayerSettings(video: .scout))
        let signals = signals!
        onPress { _, t in
            signals.player?.add(event: PlayerEvent(ts: t + 0.1, player: 1, main: true, kind: .load, name: "example.com/a.m3u8"))
            signals.player?.add(samples: [PlayerSample(ts: t + 0.1, player: 1, item: 1, state: Self.state(.playing, 7))])
            signals.onReading = { .unreadable(known: $0) }
        }
        let run = await play(test)

        XCTAssertEqual(run.steps[0].checks.map(\.actual), ["Couldn't read the player"])
        XCTAssertEqual(run.steps[0].playerEvents?.map(\.name), ["example.com/a.m3u8"])
        XCTAssertEqual(run.steps[0].player?.position, 7)
        XCTAssertEqual(run.warning, "The app's video was not replaced")
    }

    func testAppWithoutAPlayerHasNoRecord() async throws {
        let run = await play(try makeTest([step("a")]))
        XCTAssertNil(run.steps[0].player)
        XCTAssertNil(run.steps[0].playerEvents)
        XCTAssertNil(run.launch?.playerEvents)
        XCTAssertNil(run.warning)
    }

    func testWarnsWhenNothingWasReplaced() async throws {
        let scout = PlayerSettings(video: .scout), warning = "The app's video was not replaced"
        for (player, kinds, expected) in [
            (scout, [.load], warning), (PlayerSettings(video: .app, fail: .init(status: 404)), [.load], warning),
            (scout, [], nil), (scout, [.load, .answer], nil), (PlayerSettings(video: .app), [.load], nil), (nil, [.load], nil),
        ] as [(PlayerSettings?, [PlayerEvent.Kind], String?)] {
            try reset()
            let signals = signals!
            onPress { _, t in
                for kind in kinds { signals.player?.add(event: PlayerEvent(ts: t, player: 1, main: kind == .load, kind: kind)) }
            }
            let run = await play(try makeTest([step("a")], player: player))
            XCTAssertEqual(run.warning, expected, "\(kinds)")
            XCTAssertEqual(run.status, .passed)
        }
    }

    /// A replaced preview does not hide that the video itself was not. One answer is enough for a video loaded twice.
    func testWarnsForEachVideoThatWasNotReplaced() async throws {
        let preview = "example.com/preview.m3u8", video = "example.com/video.mp4", warning = "The app's video was not replaced"
        for (loads, answers, expected) in [
            ([preview, video], [preview], warning), ([preview, "example.com/video.m3u8"], [preview, "example.com/video.m3u8"], nil),
            ([preview, preview], [preview], nil),
        ] as [([String], [String], String?)] {
            try reset()
            let signals = signals!
            signals.player?.add(event: PlayerEvent(ts: 1000, player: 1, main: true, kind: .load, name: loads[0]))
            for name in answers { signals.player?.add(event: PlayerEvent(ts: 1000, player: 0, main: false, kind: .answer, name: name)) }
            onPress { _, t in signals.player?.add(event: PlayerEvent(ts: t, player: 2, main: true, kind: .load, name: loads[1])) }
            let run = await play(try makeTest([step("a")], player: PlayerSettings(video: .scout)))
            XCTAssertEqual(run.warning, expected, "\(loads)")
        }
    }
}

import Foundation
import Hummingbird
import UITest

protocol ReplayDriver: Sendable {
    func press(_ key: RemoteKey) async throws -> Int
}

protocol DriverStopping: Sendable {
    func stop() async
    /// False once it can press no more.
    var isAlive: Bool { get async }
}

extension DriverStopping {
    var isAlive: Bool { get async { true } }
}

protocol DriverFactory: Sendable {
    func start(udid: String, bundleId: String) async throws -> ReplayDriver & DriverStopping
}

/// `Driver` as a `ReplayDriver`, with the driver's default press timeout.
struct DriverReplayAdapter: ReplayDriver, DriverStopping {
    let driver: Driver
    func press(_ key: RemoteKey) async throws -> Int { try await driver.press(key) }
    func stop() async { await driver.stop() }
    var isAlive: Bool { get async { await driver.isConnected } }
}

/// Boots the simulator, then starts the shared `Driver` against the app installed on it.
struct SimulatorDriverFactory: DriverFactory {
    let driver: Driver
    var boot: @Sendable (String) async throws -> Void = { udid in
        try await Simctl.boot(udid)
        await Simctl.showWindow(udid)
    }
    var appContainer: @Sendable (String, String) async throws -> String = { udid, bundleId in
        try await Simctl.appContainer(udid: udid, bundleId: bundleId)
    }

    func start(udid: String, bundleId: String) async throws -> ReplayDriver & DriverStopping {
        // `get_app_container` fails on a shut-down simulator, so boot first.
        do { try await boot(udid) } catch let e as CancellationError { throw e } catch {
            throw RunnerError.bootFailed(String(describing: error))
        }
        let app: String
        do { app = try await appContainer(udid, bundleId) } catch let e as CancellationError { throw e } catch {
            throw RunnerError.appNotInstalled
        }
        try await driver.start(udid: udid, bundleId: bundleId, platform: .tvOS, targetApp: app)
        return DriverReplayAdapter(driver: driver)
    }
}

protocol ReplaySignals: SettleSignals {
    func stepActivity(udid: String, from: Double, to: Double) async -> (requests: [RunRequest], events: [RunEvent])
    /// "<version> (<build>)" of the launched app; nil when it did not say.
    func appVersion(udid: String, bundleId: String) async -> String?
}

extension ReplaySignals {
    func appVersion(udid: String, bundleId: String) async -> String? { nil }
}

extension Hub: ReplaySignals {
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot? {
        await axSnapshot(udid: udid, bundleId: bundleId, timeout: .seconds(2))
    }

    func appVersion(udid: String, bundleId: String) async -> String? {
        guard let p = replayProbe(udid: udid, bundleId: bundleId), !p.appVersion.isEmpty else { return nil }
        return p.appBuild.isEmpty ? p.appVersion : "\(p.appVersion) (\(p.appBuild))"
    }
}

protocol AppRelauncher: Sendable {
    /// Terminates and launches the app through SCOUT. Returns once the new probe said `hello` with `replay`
    /// and has been sent `cmd.ax.enable` and `cmd.watch.start`; throws `.appDidNotConnect` or `.probeTooOld`.
    /// `dataFile` is the served file the probe answers from (Recorded mode); `recordBodies` asks for whole API bodies.
    /// `player` says which video plays; with `readPlayer` the probe reads the app's players from the start.
    func relaunch(udid: String, bundleId: String, firebaseDebug: Bool, dataFile: URL?, recordBodies: Bool,
                  player: PlayerSettings?, readPlayer: Bool) async throws
}

enum RunnerError: Error {
    case busy, notRunning, appDidNotConnect, probeTooOld, unsupportedPlatform, appNotInstalled
    case bootFailed(String)
}

/// Stands in for the driver of a lead-in with no steps; never pressed.
private struct NoDriver: ReplayDriver {
    func press(_ key: RemoteKey) async throws -> Int { 0 }
}

/// When the checks that can only be judged once a step is over (`Check.isAtEnd`) get their result.
private enum AtEnd {
    /// Just before the next press; those with a `within` at that time.
    case beforeNextPress
    /// At their limit: no press follows.
    case atLimit
    /// Just before the next press, `within` or not: a lead-in never waits for them.
    case leadIn
    /// Once the step's other checks are done: the last step of a lead-in, which recording follows.
    case leadInEnd

    /// Whether the checks of the step wait for the limit of this one.
    func waits(for c: Check) -> Bool {
        switch self {
        case .beforeNextPress: return c.within != nil
        case .atLimit: return true
        case .leadIn, .leadInEnd: return false
        }
    }
}

private struct ChecksDone {
    /// In the order of the checks; nil for one not judged.
    var results: [CheckResult?]
    var activity: (requests: [RunRequest], events: [RunEvent])
    /// It polled more than once.
    var waited: Bool
    /// The last one read; nil when the last poll read none.
    var snapshot: AXSnapshot??
    /// A stop came first; the checks still open have no result.
    var stopped: Bool

    var failed: Bool { results.contains { $0?.passed == false } }
}

/// The checks of a step, or of the launch when `bucket` is nil, that wait for the next press.
private struct PendingChecks {
    var bucket: Int?
    var checks: [Check]
    var results: [CheckResult?]
    var since: Double

    init?(_ done: ChecksDone, bucket: Int?, checks: [Check], since: Double) {
        guard !done.stopped, done.results.contains(where: { $0 == nil }) else { return nil }
        self.bucket = bucket; self.checks = checks; self.results = done.results; self.since = since
    }
}

private extension PlayerReading {
    /// What was known at `limit`: a check with a limit is not about what came later.
    func cut(at limit: Double) -> PlayerReading {
        guard case .window(var w) = self, limit < w.to else { return self }
        w.to = limit
        w.next = w.samples.first { $0.ts > limit } ?? w.next
        w.samples.removeAll { $0.ts > limit }
        w.events.removeAll { $0.ts >= limit }
        return .window(w)
    }
}

extension PlayerReading {
    /// What a step keeps of its window, in a recording and in a run: the state at its end and the events. An app
    /// that has gone leaves what was known of it; an old probe leaves nothing.
    var kept: (state: PlayerState?, events: [PlayerEvent]?) {
        switch self {
        case .window(let w), .unreadable(let w?): return (w.state, w.events.isEmpty ? nil : w.events)
        case .outOfDate, .unreadable(nil): return (nil, nil)
        }
    }
}

/// Replays recorded UI tests: relaunch, then per step check focus, press, wait to settle and screenshot.
/// A queue plays one or more tests with one driver; one queue at a time.
actor Runner {
    private let store: TestStore
    private let signals: ReplaySignals
    private let launcher: AppRelauncher
    private let settler: Settler
    private let now: @Sendable () -> Double
    private let sleep: @Sendable (Duration) async throws -> Void
    /// The running queue; nil when idle.
    private(set) var progress: RunProgress?
    private var onProgress: (@Sendable (RunProgress?) -> Void)?
    private var stopped = false
    /// Compares the screens of every run a queue saved, once the queue ended.
    private let screens: (@Sendable ([TestRun]) async -> Void)?

    init(store: TestStore, signals: ReplaySignals, launcher: AppRelauncher, shots: Screenshotter,
         now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
         match: @escaping @Sendable (URL, URL) -> Bool = { Snapshot.framesMatch($0, $1) },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         screens: (@Sendable ([TestRun]) async -> Void)? = nil) {
        self.store = store; self.signals = signals; self.launcher = launcher; self.screens = screens
        self.settler = Settler(signals: signals, shots: shots, now: now, match: match, sleep: sleep)
        self.now = now; self.sleep = sleep
    }

    /// Starts a queue on its own task and returns at once; throws `.busy` while one runs.
    func start(udid: String, bundleId: String, tests: [UITestCase], device: String, osVersion: String,
               firebaseDebug: Bool, drivers: DriverFactory,
               onProgress: @escaping @Sendable (RunProgress?) -> Void) throws {
        guard progress == nil else { throw RunnerError.busy }
        stopped = false
        self.onProgress = onProgress
        progress = RunProgress(udid: udid, bundleId: bundleId, queue: tests.map(\.id))
        onProgress(progress)
        Task {
            await runQueue(tests, udid: udid, bundleId: bundleId, device: device, osVersion: osVersion,
                           firebaseDebug: firebaseDebug, drivers: drivers)
        }
    }

    /// The test being played sends no further press and ends `.stopped`; the tests after it are not played. A test that
    /// had nothing left to wait for keeps its result, and so does one that had already failed.
    func stop() throws {
        guard progress != nil else { throw RunnerError.notRunning }
        stopped = true
    }

    private func runQueue(_ tests: [UITestCase], udid: String, bundleId: String, device: String, osVersion: String,
                          firebaseDebug: Bool, drivers: DriverFactory) async {
        let driver: ReplayDriver & DriverStopping
        do {
            driver = try await drivers.start(udid: udid, bundleId: bundleId)
        } catch {
            let message = Self.driverStartMessage(error)
            for test in tests {
                let run = TestRun(id: store.newRunId(), testId: test.id, bundleId: test.bundleId, udid: udid,
                                  device: device, osVersion: osVersion, startedAt: now(), finishedAt: now(),
                                  status: .error, error: message, steps: test.steps.map { RunStep(stepId: $0.id) })
                try? store.savePlayed(store.played(test, appVersion: nil), runId: run.id)
                try? store.saveRun(run)
            }
            end()
            return
        }

        var saved: [TestRun] = []
        for (i, test) in tests.enumerated() where !stopped {
            update { $0.index = i; $0.phase = .launching; $0.current = nil }
            // `play` runs on this actor and calls `onUpdate` synchronously, so the update can touch actor state.
            let run = await play(test: test, udid: udid, device: device, osVersion: osVersion,
                                 firebaseDebug: firebaseDebug, driver: driver, isStopped: { await self.stopped },
                                 onUpdate: { run in self.assumeIsolated { $0.update { $0.current = run } } },
                                 screensPending: screens != nil)
            saved.append(run)
            update { $0.finished[test.id] = run.summary }
        }
        await driver.stop()
        // The pass can take seconds: the queue has already ended for whoever watches its progress.
        end()
        await screens?(saved)
    }

    /// Relaunches and plays the launch checks and the first `steps` steps of `test` with checks, stopping at the first
    /// failure; saves no run and takes no screenshots. Reports progress like a queue of one and stops the driver before
    /// returning. With `steps == 0` it only relaunches. Throws `.busy` while a queue runs.
    func lead(test: UITestCase, steps: Int, udid: String, device: String, osVersion: String, firebaseDebug: Bool,
              drivers: DriverFactory, onProgress: @escaping @Sendable (RunProgress?) -> Void) async throws -> TestRun {
        guard progress == nil else { throw RunnerError.busy }
        stopped = false
        self.onProgress = onProgress
        progress = RunProgress(udid: udid, bundleId: test.bundleId, queue: [test.id])
        onProgress(progress)

        var driver: (ReplayDriver & DriverStopping)?
        if steps > 0 {
            do {
                driver = try await drivers.start(udid: udid, bundleId: test.bundleId)
            } catch {
                end()
                return TestRun(id: store.newRunId(), testId: test.id, bundleId: test.bundleId, udid: udid,
                               device: device, osVersion: osVersion, startedAt: now(), finishedAt: now(),
                               status: .error, error: Self.driverStartMessage(error),
                               steps: test.steps.prefix(steps).map { RunStep(stepId: $0.id) })
            }
        }
        update { $0.index = 0; $0.phase = .launching }
        var run = await play(test: test, udid: udid, device: device, osVersion: osVersion, firebaseDebug: firebaseDebug,
                             driver: driver ?? NoDriver(), isStopped: { await self.stopped },
                             onUpdate: { run in self.assumeIsolated { $0.update { $0.current = run } } },
                             leadSteps: steps)
        // Also a stop that came too late to change the result must not hand over to a recording.
        if stopped { run.status = .stopped }
        await driver?.stop()
        end()
        return run
    }

    /// How many saved steps a re-record keeps after its lead-in: all lead steps when it passed; after a failure at
    /// step n, the steps before it, plus step n itself when its press was sent and only its checks failed.
    static func keep(after lead: TestRun) -> Int {
        // A failed launch check stops before step 1.
        if lead.launch?.checks.contains(where: { !$0.passed }) == true { return 0 }
        guard let n = lead.steps.firstIndex(where: { $0.status == .failed }) else { return lead.steps.count }
        return lead.steps[n].checks.contains { !$0.passed } ? n + 1 : n
    }

    /// Changes the running queue's progress and reports it; does nothing when no queue runs.
    private func update(_ change: (inout RunProgress) -> Void) {
        guard var p = progress else { return }
        change(&p)
        progress = p
        onProgress?(p)
    }

    private func end() {
        progress = nil
        onProgress?(nil)
        onProgress = nil
    }

    /// Never throws: a run that could not start ends `.error` with its steps still `.pending`. The run is saved at the end.
    /// With `leadSteps` only that many steps are played, no screenshots are taken and the run is not saved.
    func play(test: UITestCase, udid: String, device: String, osVersion: String, firebaseDebug: Bool,
              driver: ReplayDriver, isStopped: @Sendable () async -> Bool,
              onUpdate: @Sendable (TestRun) -> Void, leadSteps: Int? = nil, screensPending: Bool = false) async -> TestRun {
        let s = test.settings ?? TestSettings()
        let steps = leadSteps.map { Array(test.steps.prefix($0)) } ?? test.steps
        let save = leadSteps == nil
        var run = TestRun(id: store.newRunId(), testId: test.id, bundleId: test.bundleId, udid: udid,
                          device: device, osVersion: osVersion, startedAt: now(), status: .running,
                          steps: steps.map { RunStep(stepId: $0.id) })
        run.screenInputs = screenInputs(test, settings: s)
        run.screensPending = screensPending && save
        // Written before anything can end the run, so every run has it.
        let played = save ? store.played(test, appVersion: nil) : nil
        if let played { try? store.savePlayed(played, runId: run.id) }
        guard test.platform == "tvOS" else {
            return finish(&run, .error, error: "Replay supports tvOS first — iOS comes later", save: save, onUpdate: onUpdate)
        }
        onUpdate(run)

        var dataFile: URL?
        if !s.mockEndpoints.isEmpty {
            do {
                dataFile = try store.writeServed(test)
            } catch {
                return finish(&run, .error, error: Self.servedMessage(error), save: save, onUpdate: onUpdate)
            }
            // Playing on the real API while endpoints are set to mock would hide that the data is gone.
            guard dataFile != nil else {
                return finish(&run, .error, error: Self.noMockData, save: save, onUpdate: onUpdate)
            }
        }
        let baseline = store.apiBaseline(test)
        let launchFrom = now()
        do {
            // A lead-in is followed by recording, which keeps whole API bodies.
            try await launcher.relaunch(udid: udid, bundleId: test.bundleId, firebaseDebug: firebaseDebug,
                                        dataFile: dataFile, recordBodies: leadSteps != nil, player: s.player, readPlayer: true)
        } catch {
            return finish(&run, .error, error: Self.launchMessage(error), save: save, onUpdate: onUpdate)
        }
        // The version is known only once the app said hello.
        if var played {
            played.appVersion = await signals.appVersion(udid: udid, bundleId: test.bundleId)
            try? store.savePlayed(played, runId: run.id)
        }
        let launchImage = save ? runImage(run, test, stepId: LaunchScreen.id) : nil
        let launchPrev = save ? prevImage(run, test, stepId: LaunchScreen.id) : nil
        let launched = await settler.settledFrame(udid: udid, bundleId: test.bundleId, to: launchImage, prev: launchPrev,
                                                  after: now(), deadline: now() + s.launchTimeout, settings: s,
                                                  isStopped: isStopped)
        var launch = RunLaunch(settledAt: launched.settledAt ?? now(), screenshot: launched.image,
                               settled: launched.settled, settleReason: launched.reason, videoRect: launched.videoRect,
                               launchedAt: launchFrom)
        update { $0.phase = .playing }
        /// A stop ended the wait for the opening screen.
        var launchCut = launched.stopped
        var launchSnapshot: AXSnapshot??
        var pending: PendingChecks?
        var launchStopped = false
        // A lead-in of no steps only relaunches.
        if !test.launchChecks.isEmpty, leadSteps != 0 {
            let done = await runChecks(test.launchChecks, test: test, recorded: baseline.launch, udid: udid,
                                       since: launchFrom, settings: s, background: baseline.background,
                                       atEnd: steps.isEmpty ? .atLimit : save ? .beforeNextPress : .leadIn,
                                       cutShort: launchCut, isStopped: isStopped)
            // As for steps, the strict check and the diff both look at the calls until the checks ended.
            launch.settledAt = now()
            if done.waited, !done.stopped {
                let again = await settle(run, test, stepId: save ? LaunchScreen.id : nil, afterPress: true, udid: udid, settings: s, isStopped: isStopped)
                if again.image {
                    launch.screenshot = true
                    launch.videoRect = again.videoRect
                }
                launch.settled = again.settled
                launch.settleReason = again.reason
                launchCut = again.stopped
            }
            launch.checks = done.results.compactMap { $0 }
            launchSnapshot = done.snapshot
            launchStopped = done.stopped
            if done.stopped { launch.unjudged = true }
            pending = PendingChecks(done, bucket: nil, checks: test.launchChecks, since: launchFrom)
        }
        if save { await saveSnapshot(run, test, stepId: LaunchScreen.id, read: launchSnapshot, udid: udid) }
        run.launch = launch
        let launchFailed = launch.checks.contains { !$0.passed }
        if launchStopped || launchFailed {
            await closeWindow(&run, bucket: nil, from: launchFrom, to: now(), settings: s, baseline: baseline)
            skip(&run, from: 0, onUpdate: onUpdate)
            run.warning = swapWarning(run, settings: s)
            return finish(&run, launchFailed ? .failed : .stopped, save: save, onUpdate: onUpdate)
        }

        let status = await playSteps(steps, test: test, run: &run, udid: udid, settings: s, driver: driver,
                                     capture: save, isStopped: isStopped, onUpdate: onUpdate,
                                     baseline: baseline, launchFrom: launchFrom, launchCut: launchCut, pending: pending)
        run.warning = swapWarning(run, settings: s)
        return finish(&run, status, save: save, onUpdate: onUpdate)
    }

    /// Plays `steps` into `run.steps` (same order). Returns `.passed` when every step passed; after a failure or a stop
    /// the remaining steps are marked skipped. Does not save or finish the run. Takes no screenshots when `capture` is false.
    /// A request belongs to the last step pressed before it started, or to the launch before the first press:
    /// each window runs from its press (or `launchFrom`) to the next press, or to the end of play.
    /// `launchCut` says that a stop ended the wait for the opening screen. `pending` holds the launch checks to judge
    /// before the first press.
    private func playSteps(_ steps: [Step], test: UITestCase, run: inout TestRun, udid: String, settings s: TestSettings,
                           driver: ReplayDriver, capture: Bool, isStopped: @Sendable () async -> Bool,
                           onUpdate: @Sendable (TestRun) -> Void, baseline: ApiBaseline, launchFrom: Double,
                           launchCut: Bool, pending: PendingChecks?) async -> RunStatus {
        var pending = pending
        /// A stop ended the newest wait for a screen, so that screen is not known to be complete.
        var cut = launchCut
        /// A step without checks waits for the next step's focus check before its screenshot, so the image shows
        /// the screen the test expects next. Holds that step's index until then.
        var deferred: Int?
        /// The deferred step settled over a playing video.
        var overVideo = false
        /// The window collecting requests now; `bucket` nil is the launch.
        var open: (bucket: Int?, from: Double)? = (nil, launchFrom)
        func close(at to: Double) async {
            guard let w = open else { return }
            open = nil
            await closeWindow(&run, bucket: w.bucket, from: w.from, to: to, settings: s, baseline: baseline)
            onUpdate(run)
        }
        /// Judges the checks that waited for the next press. False when one failed, which fails the step they belong to.
        func judgePending() async -> Bool {
            guard var p = pending else { return true }
            pending = nil
            await judge(p.checks, into: &p.results, since: p.since, udid: udid, bundleId: test.bundleId)
            let results = p.results.compactMap { $0 }
            let failed = results.contains { !$0.passed }
            if let b = p.bucket {
                run.steps[b].checks = results
                if failed {
                    run.steps[b].status = .failed
                    run.steps[b].error = "A check failed"
                }
            } else {
                run.launch?.checks = results
            }
            onUpdate(run)
            return !failed
        }
        /// Ends the play before the press of step `i`.
        func stop(before i: Int) async -> RunStatus {
            // The deferred step keeps the frame of its own settle, which no focus confirmed: never a baseline.
            if let d = deferred {
                run.steps[d].frameSettled = false
                await saveSnapshot(run, test, stepId: steps[d].id, read: nil, udid: udid)
            }
            // A step with a check nobody judged did not pass.
            if let p = pending {
                if let b = p.bucket { run.steps[b].status = .skipped } else { run.launch?.unjudged = true }
            }
            await close(at: now())
            skip(&run, from: i, onUpdate: onUpdate)
            return .stopped
        }
        for (i, step) in steps.enumerated() {
            let stepStart = now()
            if await isStopped() { return await stop(before: i) }
            var result = run.steps[i]
            result.startedAt = stepStart
            var flushTime = 0.0
            /// The snapshot the step's checks read last; nil when they read none.
            var checkSnapshot: AXSnapshot??
            var pendingFailed = false
            var checksStopped = false
            var settledOverVideo = false
            let pressed = await perform(step, into: &result, test: test, udid: udid, settings: s, driver: driver,
                                        settle: {
                let r = await settle(run, test, stepId: capture ? step.id : nil, afterPress: true, udid: udid, settings: s, isStopped: isStopped)
                cut = r.stopped
                settledOverVideo = r.overVideo
                return r
            },
                                        focusReady: { focusSnapshot, waited in
                var retook = false
                if let d = deferred {
                    let t = now()
                    // A player's controls hide by themselves, so nothing is waited for while they have the focus: the
                    // frame of the step's own settle is its screen, unless the focus came later.
                    if overVideo, !waited {
                        run.steps[d].frameSettled = true
                        await saveSnapshot(run, test, stepId: steps[d].id, read: .some(focusSnapshot), udid: udid)
                        deferred = nil
                        flushTime = now() - t
                        return true
                    }
                    // The step's own settle decided settled/reason; this only refreshes its image.
                    let again = await settle(run, test, stepId: steps[d].id, udid: udid, settings: s, isStopped: isStopped)
                    run.steps[d].frameSettled = again.settled
                    if again.image { run.steps[d].videoRect = again.videoRect }
                    // The focus check just read the screen this image shows.
                    await saveSnapshot(run, test, stepId: steps[d].id, read: .some(focusSnapshot), udid: udid)
                    deferred = nil
                    flushTime = now() - t
                    retook = overVideo || again.videoRect != nil
                }
                return !retook
            }, beforePress: {
                guard pending != nil else { return true }
                let t = now()
                pendingFailed = !(await judgePending())
                flushTime += now() - t
                return !pendingFailed
            }, isStopped: isStopped)
            if pressed == nil, result.error == nil {
                guard pendingFailed else { return await stop(before: i) }
                await close(at: now())
                skip(&run, from: i, onUpdate: onUpdate)
                return .failed
            }
            // Press to settled: the checks and the previous step's deferred screenshot do not count.
            result.durationMs = Int(((now() - stepStart - flushTime) * 1000).rounded())

            if let pressed {
                await close(at: pressed)
                open = (i, pressed)
                // Live progress until the window closes at the next press.
                var checked: (requests: [RunRequest], events: [RunEvent])?
                if result.error == nil, !step.checks.isEmpty {
                    let last = i == steps.count - 1
                    let done = await runChecks(step.checks, test: test, recorded: baseline.steps[step.id], udid: udid,
                                               since: pressed, settings: s, background: baseline.background,
                                               atEnd: capture ? (last ? .atLimit : .beforeNextPress) : last ? .leadInEnd : .leadIn,
                                               cutShort: cut, isStopped: isStopped)
                    // The strict check and the diff both look at the calls until the checks ended.
                    let checksEnd = now()
                    result.settledAt = checksEnd
                    if done.waited, !done.stopped {
                        let again = await settle(run, test, stepId: capture ? step.id : nil, afterPress: true, udid: udid, settings: s, isStopped: isStopped)
                        if again.image {
                            result.screenshot = true
                            result.videoRect = again.videoRect
                        }
                        // The frame after the checks is the step's screen: its settle decides.
                        result.settled = again.settled
                        result.settleReason = again.reason
                        cut = again.stopped
                    }
                    result.checks = done.results.compactMap { $0 }
                    checksStopped = done.stopped
                    pending = PendingChecks(done, bucket: i, checks: step.checks, since: pressed)
                    checked = done.activity
                    checkSnapshot = done.snapshot
                    if done.failed { result.error = "A check failed" }
                }
                let final: (requests: [RunRequest], events: [RunEvent])
                if let checked { final = checked } else { final = await signals.stepActivity(udid: udid, from: pressed, to: now()) }
                result.requests = final.requests
                result.dataMisses = misses(final.requests, settings: s)
                result.events = final.events.map(\.name)
            } else {
                // The focus check failed: no press ends the step before, so its checks are judged now.
                _ = await judgePending()
                await close(at: now())
            }
            // Checks cut short by a stop neither passed nor failed.
            result.status = result.error != nil ? .failed : checksStopped ? .skipped : .passed

            if capture, result.error == nil, step.checks.isEmpty, deferred == nil, i + 1 < steps.count, steps[i + 1].target != nil {
                deferred = i
                overVideo = settledOverVideo
            } else {
                if capture, result.settledAt == nil, let d = deferred {
                    // This step's focus check or press failed before it pressed: the screen it failed on is the
                    // deferred step's own screen. That step keeps it; this step shows a copy, never compared.
                    let own = await settle(run, test, stepId: steps[d].id, udid: udid, settings: s, isStopped: isStopped)
                    run.steps[d].frameSettled = own.settled
                    if own.image { run.steps[d].videoRect = own.videoRect }
                    let shown = await saveSnapshot(run, test, stepId: steps[d].id, read: nil, udid: udid)
                    result.screenshot = own.image && copyImage(run, test, from: steps[d].id, to: step.id)
                    if result.screenshot {
                        result.frameCopied = true
                        result.videoRect = own.videoRect
                    }
                    await saveSnapshot(run, test, stepId: step.id, read: .some(shown), udid: udid)
                    deferred = nil
                } else {
                    // A failed focus check or press has not settled yet: take the screen it failed on. That screen is
                    // the one before the press, not this step's, so it is never compared or made a baseline.
                    if capture, result.settledAt == nil {
                        let own = await settle(run, test, stepId: step.id, udid: udid, settings: s, isStopped: isStopped)
                        result.screenshot = own.image
                        result.videoRect = own.videoRect
                        if result.screenshot { result.frameCopied = true }
                    }
                    let shown = capture ? await saveSnapshot(run, test, stepId: step.id, read: checkSnapshot, udid: udid) : nil
                    if let d = deferred {
                        // This step pressed and then failed: the deferred step never got its screen.
                        let copied = result.screenshot && copyImage(run, test, from: step.id, to: steps[d].id)
                        run.steps[d].screenshot = copied
                        run.steps[d].videoRect = copied ? result.videoRect : nil
                        if copied { run.steps[d].frameCopied = true }
                        await saveSnapshot(run, test, stepId: steps[d].id, read: .some(shown), udid: udid)
                        deferred = nil
                    }
                }
            }
            run.steps[i] = result
            onUpdate(run)

            if result.status == .failed || checksStopped {
                await close(at: now())
                skip(&run, from: i + 1, onUpdate: onUpdate)
                return result.status == .failed ? .failed : .stopped
            }
        }
        await close(at: now())
        return cut ? .stopped : .passed
    }

    /// Gives one window's requests and events, data misses and API diff to its step, or to the launch when `bucket` is nil.
    private func closeWindow(_ run: inout TestRun, bucket: Int?, from: Double, to: Double, settings: TestSettings,
                             baseline: ApiBaseline) async {
        let activity = await signals.stepActivity(udid: run.udid, from: from, to: to)
        let events = activity.events.map(\.name)
        let dataMisses = misses(activity.requests, settings: settings)
        let player = await signals.playerReading(udid: run.udid, bundleId: run.bundleId, from: from, to: to).kept
        if let b = bucket {
            run.steps[b].player = player.state
            run.steps[b].playerEvents = player.events
            run.steps[b].requests = activity.requests
            run.steps[b].events = events
            run.steps[b].dataMisses = dataMisses
            run.steps[b].api = ApiCompare.diff(activity.requests, until: run.steps[b].settledAt,
                                               baseline: baseline.steps[run.steps[b].stepId], background: baseline.background)
        } else {
            var launch = run.launch ?? RunLaunch()
            launch.player = player.state
            launch.playerEvents = player.events
            launch.requests = activity.requests
            launch.events = events
            launch.dataMisses = dataMisses
            launch.api = ApiCompare.diff(activity.requests, until: launch.settledAt, baseline: baseline.launch,
                                         background: baseline.background)
            run.launch = launch
        }
    }

    /// The app loaded a video that did not come from SCOUT although the test asks for it. A load and its answer have the
    /// same name; a cached video is loaded again without another answer.
    private func swapWarning(_ run: TestRun, settings: TestSettings) -> String? {
        guard settings.player?.replaces == true else { return nil }
        let events = ([run.launch?.playerEvents] + run.steps.map(\.playerEvents)).flatMap { $0 ?? [] }
        let answered = Set(events.filter { $0.kind == .answer }.map(\.name))
        return events.contains { $0.kind == .load && !answered.contains($0.name) } ? "The app's video was not replaced" : nil
    }

    /// Unserved calls to mocked endpoints that failed for real: what the recorded data is missing.
    private func misses(_ requests: [RunRequest], settings s: TestSettings) -> [RunRequest] {
        guard !s.mockEndpoints.isEmpty else { return [] }
        let mocked = Set(s.mockEndpoints)
        return requests.filter {
            $0.served != true && !DataRules.isExcluded(host: $0.host ?? "", list: s.dataExcludeHosts)
                && mocked.contains(Endpoint.key(method: $0.method ?? "", host: $0.host ?? "", path: $0.path ?? "", op: $0.op))
                && (($0.status ?? 0) >= 400 || $0.error != nil)
        }
    }

    /// Settles the screen now, with a `stepTimeout` deadline. The frame goes to the run image of `stepId`
    /// (nil: no image). `afterPress` is false for a settle with no press before it: then only the focus-quiet rule applies.
    /// A stop ends it early.
    private func settle(_ run: TestRun, _ test: UITestCase, stepId: String?, afterPress: Bool = false, udid: String,
                        settings s: TestSettings, isStopped: @Sendable () async -> Bool) async -> SettleResult {
        let url = stepId.flatMap { runImage(run, test, stepId: $0) }
        let prev = stepId.flatMap { prevImage(run, test, stepId: $0) }
        let t = now()
        return await settler.settledFrame(udid: udid, bundleId: test.bundleId, to: url, prev: prev, after: afterPress ? t : 0,
                                          deadline: t + s.stepTimeout, settings: s, isStopped: isStopped)
    }

    /// Where the frame before the kept one of `stepId` goes when the screen did not settle.
    private func prevImage(_ run: TestRun, _ test: UITestCase, stepId: String) -> URL? {
        try? store.runPrevURL(bundleId: test.bundleId, testId: test.id, runId: run.id, stepId: stepId)
    }

    /// Saves the accessibility snapshot of the screen kept for `stepId`: `read` when one was read for it (even nil),
    /// otherwise one read now. Writes nothing for nil. Returns the snapshot.
    @discardableResult
    private func saveSnapshot(_ run: TestRun, _ test: UITestCase, stepId: String, read: AXSnapshot??,
                              udid: String) async -> AXSnapshot? {
        let snap: AXSnapshot?
        if let read { snap = read } else { snap = await signals.axSnapshot(udid: udid, bundleId: test.bundleId) }
        guard let snap, let url = try? store.runSnapshotURL(bundleId: test.bundleId, testId: test.id, runId: run.id, stepId: stepId),
              let data = try? JSONEncoder().encode(snap) else { return snap }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
        return snap
    }

    /// The edited endpoints and thresholds this run compares its screens with.
    private func screenInputs(_ test: UITestCase, settings s: TestSettings) -> ScreenInputs {
        let data = (try? store.loadData(bundleId: test.bundleId, testId: test.id)) ?? RecordedData()
        var keys: [String] = []
        for e in data.entries where e.edited {
            let k = Endpoint.key(method: e.method, url: e.url, op: e.op)
            if !keys.contains(k) { keys.append(k) }
        }
        return ScreenInputs(editedEndpoints: keys, maxDiffPercent: s.screenMaxDiffPercent, minSpotPercent: s.screenMinSpotPercent)
    }

    /// The run image of `stepId`, with its folder made; nil when it has no valid path.
    private func runImage(_ run: TestRun, _ test: UITestCase, stepId: String) -> URL? {
        guard let u = try? store.runImageURL(bundleId: test.bundleId, testId: test.id, runId: run.id, stepId: stepId) else { return nil }
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        return u
    }

    private func copyImage(_ run: TestRun, _ test: UITestCase, from: String, to: String) -> Bool {
        guard let src = try? store.runImageURL(bundleId: test.bundleId, testId: test.id, runId: run.id, stepId: from),
              let dst = try? store.runImageURL(bundleId: test.bundleId, testId: test.id, runId: run.id, stepId: to)
        else { return false }
        try? FileManager.default.removeItem(at: dst)
        return (try? FileManager.default.copyItem(at: src, to: dst)) != nil
    }

    /// Polls every 300 ms until every check except `noApiErrors` has its result, then evaluates `noApiErrors` once over
    /// the final window. A check's limit is `since` plus its `within`, or else `focusRecheck` from now.
    /// - Something that happened (`sticks`, `apiMatchesRecording`) stays passed.
    /// - The others are read again on each poll until all pass in the same one, or until their own limit.
    /// - An at-end check is judged once, at the time `atEnd` says.
    /// A stop ends the wait between two polls. When one already cut the settle before the checks short (`cutShort`),
    /// a passed `noApiErrors` counts as not judged: the calls still to come are unknown.
    /// `recorded` is the baseline of the screen being checked: a step's, or the launch's.
    private func runChecks(_ checks: [Check], test: UITestCase, recorded: StepBaseline?, udid: String, since: Double,
                           settings s: TestSettings, background: Set<String>, atEnd: AtEnd,
                           cutShort: Bool, isStopped: @Sendable () async -> Bool) async -> ChecksDone {
        let start = now()
        func limit(_ c: Check) -> Double {
            c.within.map { since + $0 } ?? start + s.focusRecheck
        }
        var done = ChecksDone(results: Array(repeating: nil, count: checks.count), activity: ([], []), waited: false,
                              snapshot: nil, stopped: false)
        var open = checks.indices.filter {
            let c = checks[$0]
            return c.kind != .noApiErrors && (!c.isAtEnd || atEnd.waits(for: c))
        }
        if open.isEmpty { done.activity = await signals.stepActivity(udid: udid, from: since, to: now()) }
        while !open.isEmpty {
            var snap: AXSnapshot?
            if open.contains(where: { !checks[$0].isPlayer }) {
                snap = await signals.axSnapshot(udid: udid, bundleId: test.bundleId)
                done.snapshot = .some(snap)
            } else {
                done.snapshot = nil
            }
            let at = now()
            done.activity = await signals.stepActivity(udid: udid, from: since, to: at)
            var player = PlayerReading.unreadable(known: nil)
            if open.contains(where: { checks[$0].isPlayer }) {
                let due = open.contains { checks[$0].isAtEnd && at >= limit(checks[$0]) }
                player = await readPlayer(udid: udid, bundleId: test.bundleId, from: since, to: at, again: due)
            }
            // Waiting does not update the probe.
            var outOfDate = false
            if case .outOfDate = player { outOfDate = true }
            for j in open where !checks[j].isAtEnd || at >= limit(checks[j]) || outOfDate {
                done.results[j] = CheckEval.evaluate(checks[j], snapshot: snap, requests: done.activity.requests,
                                                     events: done.activity.events, baseline: recorded, background: background,
                                                     player: player.cut(at: limit(checks[j])))
            }

            let end = now()
            open.removeAll { j in
                let c = checks[j]
                guard let result = done.results[j] else { return false }
                if c.isAtEnd || c.isPlayer && outOfDate { return true }
                // A late call while another check polls does not undo a passed `apiMatchesRecording`.
                if result.passed, c.sticks || c.kind == .apiMatchesRecording { return true }
                return (c.isPlayer ? at : end) >= limit(c)
            }
            if open.allSatisfy({ checks[$0].isAtEnd || done.results[$0]?.passed == true }) {
                open.removeAll { !checks[$0].isAtEnd }
            }
            if open.isEmpty { break }
            if await isStopped() {
                for j in open { done.results[j] = nil }
                done.stopped = true
                return done
            }
            // A poll falls on each limit QA chose.
            let next = open.compactMap { checks[$0].within == nil ? nil : limit(checks[$0]) }.min() ?? .infinity
            try? await sleep(.seconds(max(0, min(0.3, next - now()))))
            done.waited = true
        }
        for j in checks.indices where checks[j].kind == .noApiErrors {
            let result = CheckEval.evaluate(checks[j], snapshot: nil, requests: done.activity.requests,
                                            events: done.activity.events, baseline: recorded, background: background)
            if cutShort, result.passed { done.stopped = true } else { done.results[j] = result }
        }
        if done.stopped { return done }
        // After a failure, and at the end of a lead-in, no press follows to judge the rest before.
        if done.failed || atEnd == .leadInEnd, done.results.contains(where: { $0 == nil }) {
            if await isStopped() {
                done.stopped = true
                return done
            }
            await judge(checks, into: &done.results, since: since, udid: udid, bundleId: test.bundleId)
        }
        return done
    }

    /// What the player did in a window. An at-end check is judged on one reading, so for it (`again`) a missed answer
    /// is asked for once more.
    private func readPlayer(udid: String, bundleId: String, from: Double, to: Double, again: Bool) async -> PlayerReading {
        let reading = await signals.playerReading(udid: udid, bundleId: bundleId, from: from, to: to)
        guard again, case .unreadable = reading else { return reading }
        return await signals.playerReading(udid: udid, bundleId: bundleId, from: from, to: to)
    }

    /// Judges the at-end checks that have no result yet, over the time from `since` to now, or to their `within`.
    private func judge(_ checks: [Check], into results: inout [CheckResult?], since: Double, udid: String, bundleId: String) async {
        let reading = await readPlayer(udid: udid, bundleId: bundleId, from: since, to: now(), again: true)
        for j in checks.indices where results[j] == nil {
            let own = checks[j].within.map { reading.cut(at: since + $0) } ?? reading
            results[j] = PlayerCheckEval.evaluate(checks[j], own)
        }
    }

    /// Focus check, select gap, press and settle. A failure is left in `result.error`.
    /// `focusReady` runs once the recorded focus is confirmed, before the press, with the snapshot that confirmed it
    /// and whether the focus had to be waited for; false reads the focus again, as the screen had time to change.
    /// `beforePress` runs next, also without a recorded focus; false keeps the press from being sent.
    /// Returns when the press was sent (or tried); nil when the focus check failed first, or, with no `result.error`,
    /// when `beforePress` or a stop prevented it.
    private func perform(_ step: Step, into result: inout RunStep, test: UITestCase, udid: String,
                         settings s: TestSettings, driver: ReplayDriver, settle: () async -> SettleResult,
                         focusReady: (AXSnapshot?, Bool) async -> Bool, beforePress: () async -> Bool,
                         isStopped: @Sendable () async -> Bool) async -> Double? {
        guard case .press(let key) = step.action else { return nil }

        // The checks of the screen before this press: a text check there that renames the target (QA changed the
        // recorded data) sets the name the focus must have now.
        let index = test.steps.firstIndex(where: { $0.id == step.id })
        let before = index.map { $0 == 0 ? test.launchChecks : test.steps[$0 - 1].checks } ?? []
        let recorded = index.flatMap { i in
            i == 0 ? store.launchScreen(bundleId: test.bundleId, testId: test.id)
                : try? store.stepScreen(bundleId: test.bundleId, testId: test.id, stepId: test.steps[i - 1].id)
        }
        if let target = step.target?.corrected(by: recorded?.snapshot).renamed(by: before) {
            var deadline = now() + s.focusRecheck
            var waited = false
            var snap: AXSnapshot?
            var actual: StepTarget?
            while true {
                snap = await signals.axSnapshot(udid: udid, bundleId: test.bundleId)
                actual = snap.flatMap { sn in sn.focus.map { AXMatch.target(forFocus: $0, in: sn.nodes) } }
                if let actual, target.sameElement(as: actual) {
                    if await focusReady(snap, waited) { break }
                    deadline = now() + s.focusRecheck
                    continue
                }
                if snap != nil { waited = true }
                if await isStopped() { return nil }
                if now() >= deadline {
                    result.error = snap == nil ? "Couldn't read the screen" : "Focus isn't on the recorded element"
                    result.expected = target.describe
                    result.actual = actual?.describe ?? "Nothing is focused"
                    return nil
                }
                try? await sleep(.milliseconds(300))
            }
        }
        if await isStopped() { return nil }
        guard await beforePress() else { return nil }

        if key == .select, let last = await signals.lastFocusChange(udid: udid) {
            // A loop rather than one sleep: the injected clock decides when the gap has passed.
            while now() - last < s.selectGap {
                if await isStopped() { return nil }
                try? await sleep(.seconds(min(s.selectGap - (now() - last), 0.3)))
            }
        }

        // Nothing is waited for between this and the press.
        if await isStopped() { return nil }
        let pressed = now()
        result.pressedAt = pressed
        do {
            _ = try await driver.press(key)
        } catch {
            result.error = Self.pressMessage(error)
            return pressed
        }
        let r = await settle()
        result.settled = r.settled
        result.settleReason = r.reason
        result.screenshot = r.image
        result.videoRect = r.videoRect
        // The window of this step's requests ends when it settled; at `now()` when it never did.
        result.settledAt = r.settledAt ?? now()
        return pressed
    }

    private func skip(_ run: inout TestRun, from index: Int, onUpdate: @Sendable (TestRun) -> Void) {
        guard index < run.steps.count else { return }
        for j in index..<run.steps.count { run.steps[j].status = .skipped }
        onUpdate(run)
    }

    private func finish(_ run: inout TestRun, _ status: RunStatus, error: String? = nil, save: Bool = true,
                        onUpdate: @Sendable (TestRun) -> Void) -> TestRun {
        run.status = status
        run.error = error
        run.finishedAt = now()
        if save { try? store.saveRun(run) }
        onUpdate(run)
        return run
    }

    static let dataNotRead = "Couldn't read the recorded data (data.json)"
    static let noMockData = "No recorded data for the mocked endpoints — record the test again or set them to Real"

    /// Why `writeServed` failed.
    static func servedMessage(_ error: Error) -> String {
        if case TestStoreError.dataUnreadable = error { return dataNotRead }
        return "Couldn't write the recorded data"
    }

    static func launchMessage(_ error: Error) -> String {
        switch error {
        case RunnerError.appDidNotConnect: return "The app didn't connect in time"
        case RunnerError.probeTooOld: return "The probe in the app is out of date — run scripts/build-probe.sh and try again"
        // Launcher answers with Thai HTTP errors.
        case let e as HTTPError: return "Couldn't open the app: \(e.body ?? "")"
        default: return "Couldn't open the app: \(String(describing: error))"
        }
    }

    static func driverStartMessage(_ error: Error) -> String {
        switch error {
        case let e as DriverError: return e.message
        case RunnerError.appNotInstalled: return "Couldn't find this app in the Simulator — install the app first"
        case let e as LiveError: return e.message
        case RunnerError.bootFailed(let detail): return "Couldn't boot the Simulator: \(detail)"
        default: return "Couldn't start the driver: \(String(describing: error))"
        }
    }

    private static func pressMessage(_ error: Error) -> String {
        switch error {
        // Its message already starts with "Couldn't press the button: ".
        case let e as DriverPressFailed: return e.message
        case let e as DriverError: return "Couldn't press the button: \(e.message)"
        default: return "Couldn't press the button: \(String(describing: error))"
        }
    }
}

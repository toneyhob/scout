import Foundation
import Hummingbird
import UITest

protocol ReplayDriver: Sendable {
    func press(_ key: RemoteKey) async throws -> Int
}

protocol DriverStopping: Sendable {
    func stop() async
}

protocol DriverFactory: Sendable {
    func start(udid: String, bundleId: String) async throws -> ReplayDriver & DriverStopping
}

/// `Driver` as a `ReplayDriver`, with the driver's default press timeout.
struct DriverReplayAdapter: ReplayDriver, DriverStopping {
    let driver: Driver
    func press(_ key: RemoteKey) async throws -> Int { try await driver.press(key) }
    func stop() async { await driver.stop() }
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
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot?
    func stepActivity(udid: String, from: Double, to: Double) async -> (requests: [RunRequest], events: [RunEvent])
}

extension Hub: ReplaySignals {
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot? {
        await axSnapshot(udid: udid, bundleId: bundleId, timeout: .seconds(2))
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

/// Replays recorded UI tests: relaunch, then per step check focus, press, wait to settle and screenshot.
/// A queue plays one or more tests with one driver; one queue at a time.
actor Runner {
    private let store: TestStore
    private let signals: ReplaySignals
    private let launcher: AppRelauncher
    private let settler: Settler
    private let now: @Sendable () -> Double
    /// The running queue; nil when idle.
    private(set) var progress: RunProgress?
    private var onProgress: (@Sendable (RunProgress?) -> Void)?
    private var stopped = false
    /// Compares the screens of every run a queue saved, once the queue ended.
    private let screens: (@Sendable ([TestRun]) async -> Void)?

    init(store: TestStore, signals: ReplaySignals, launcher: AppRelauncher, shots: Screenshotter,
         now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
         match: @escaping @Sendable (URL, URL) -> Bool = { Snapshot.framesMatch($0, $1) },
         screens: (@Sendable ([TestRun]) async -> Void)? = nil) {
        self.store = store; self.signals = signals; self.launcher = launcher; self.screens = screens
        self.settler = Settler(signals: signals, shots: shots, now: now, match: match); self.now = now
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

    /// The test being played ends `.stopped` before its next step; the tests after it are not played.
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
        // A stop during the relaunch or the last step comes after `playSteps` last looked; it still must not hand over.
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
        guard test.platform == "tvOS" else {
            return finish(&run, .error, error: "Replay supports tvOS first — iOS comes later", save: save, onUpdate: onUpdate)
        }
        onUpdate(run)

        var dataFile: URL?
        if !s.mockEndpoints.isEmpty {
            do {
                dataFile = try store.writeServed(test)
            } catch {
                return finish(&run, .error, error: "Couldn't write the recorded data", save: save, onUpdate: onUpdate)
            }
            // Playing on the real API while endpoints are set to mock would hide that the data is gone.
            guard dataFile != nil else {
                return finish(&run, .error, error: "No recorded data for the mocked endpoints — record the test again or set them to Real",
                              save: save, onUpdate: onUpdate)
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
        let launchImage = save ? runImage(run, test, stepId: LaunchScreen.id) : nil
        let launchPrev = save ? prevImage(run, test, stepId: LaunchScreen.id) : nil
        let launched = await settler.settledFrame(udid: udid, bundleId: test.bundleId, to: launchImage, prev: launchPrev,
                                                  after: now(), deadline: now() + s.launchTimeout, settings: s)
        var launch = RunLaunch(settledAt: launched.settledAt ?? now(), screenshot: launched.image,
                               settled: launched.settled, settleReason: launched.reason)
        update { $0.phase = .playing }
        var launchSnapshot: AXSnapshot??
        // A lead-in of no steps only relaunches.
        if !test.launchChecks.isEmpty, leadSteps != 0 {
            let done = await runChecks(test.launchChecks, test: test, recorded: baseline.launch, udid: udid,
                                       since: launchFrom, settings: s, background: baseline.background)
            // As for steps, the strict check and the diff both look at the calls until the checks ended.
            launch.settledAt = now()
            if done.waited {
                let again = await settle(run, test, stepId: save ? LaunchScreen.id : nil, afterPress: true, udid: udid, settings: s)
                if again.image { launch.screenshot = true }
                launch.settled = again.settled
                launch.settleReason = again.reason
            }
            launch.checks = done.results
            launchSnapshot = done.snapshot
        }
        if save { await saveSnapshot(run, test, stepId: LaunchScreen.id, read: launchSnapshot, udid: udid) }
        run.launch = launch
        if launch.checks.contains(where: { !$0.passed }) {
            await closeWindow(&run, bucket: nil, from: launchFrom, to: now(), settings: s, baseline: baseline)
            skip(&run, from: 0, onUpdate: onUpdate)
            // A stop while the checks polled ends the run as a stop, as it would before any step.
            return finish(&run, await isStopped() ? .stopped : .failed, save: save, onUpdate: onUpdate)
        }

        let status = await playSteps(steps, test: test, run: &run, udid: udid, settings: s, driver: driver,
                                     capture: save, isStopped: isStopped, onUpdate: onUpdate,
                                     baseline: baseline, launchFrom: launchFrom)
        return finish(&run, status, save: save, onUpdate: onUpdate)
    }

    /// Plays `steps` into `run.steps` (same order). Returns `.passed` when every step passed; after a failure or a stop
    /// the remaining steps are marked skipped. Does not save or finish the run. Takes no screenshots when `capture` is false.
    /// A request belongs to the last step pressed before it started, or to the launch before the first press:
    /// each window runs from its press (or `launchFrom`) to the next press, or to the end of play.
    private func playSteps(_ steps: [Step], test: UITestCase, run: inout TestRun, udid: String, settings s: TestSettings,
                           driver: ReplayDriver, capture: Bool, isStopped: @Sendable () async -> Bool,
                           onUpdate: @Sendable (TestRun) -> Void, baseline: ApiBaseline, launchFrom: Double) async -> RunStatus {
        /// A step without checks waits for the next step's focus check before its screenshot, so the image shows
        /// the screen the test expects next. Holds that step's index until then.
        var deferred: Int?
        /// The window collecting requests now; `bucket` nil is the launch.
        var open: (bucket: Int?, from: Double)? = (nil, launchFrom)
        func close(at to: Double) async {
            guard let w = open else { return }
            open = nil
            await closeWindow(&run, bucket: w.bucket, from: w.from, to: to, settings: s, baseline: baseline)
            onUpdate(run)
        }
        for (i, step) in steps.enumerated() {
            let stepStart = now()
            if await isStopped() {
                if let d = deferred {
                    run.steps[d].frameSettled = await settle(run, test, stepId: steps[d].id, udid: udid, settings: s).settled
                    await saveSnapshot(run, test, stepId: steps[d].id, read: nil, udid: udid)
                }
                await close(at: now())
                skip(&run, from: i, onUpdate: onUpdate)
                return .stopped
            }
            var result = run.steps[i]
            result.startedAt = stepStart
            var flushTime = 0.0
            /// The snapshot the step's checks read last; nil when they read none.
            var checkSnapshot: AXSnapshot??
            let pressed = await perform(step, into: &result, test: test, udid: udid, settings: s, driver: driver,
                                        settle: { await settle(run, test, stepId: capture ? step.id : nil, afterPress: true, udid: udid, settings: s) },
                                        focusReady: { focusSnapshot in
                if let d = deferred {
                    let t = now()
                    // The step's own settle decided settled/reason; this only refreshes its image.
                    run.steps[d].frameSettled = await settle(run, test, stepId: steps[d].id, udid: udid, settings: s).settled
                    // The focus check just read the screen this image shows.
                    await saveSnapshot(run, test, stepId: steps[d].id, read: .some(focusSnapshot), udid: udid)
                    deferred = nil
                    flushTime = now() - t
                }
            })
            // Press to settled: the checks and the previous step's deferred screenshot do not count.
            result.durationMs = Int(((now() - stepStart - flushTime) * 1000).rounded())

            if let pressed {
                await close(at: pressed)
                open = (i, pressed)
                // Live progress until the window closes at the next press.
                var checked: (requests: [RunRequest], events: [RunEvent])?
                if result.error == nil, !step.checks.isEmpty {
                    let done = await runChecks(step.checks, test: test, recorded: baseline.steps[step.id], udid: udid,
                                               since: pressed, settings: s, background: baseline.background)
                    // The strict check and the diff both look at the calls until the checks ended.
                    let checksEnd = now()
                    result.settledAt = checksEnd
                    if done.waited {
                        let again = await settle(run, test, stepId: capture ? step.id : nil, afterPress: true, udid: udid, settings: s)
                        if again.image { result.screenshot = true }
                        // The frame after the checks is the step's screen: its settle decides.
                        result.settled = again.settled
                        result.settleReason = again.reason
                    }
                    result.checks = done.results
                    checked = done.activity
                    checkSnapshot = done.snapshot
                    if done.results.contains(where: { !$0.passed }) { result.error = "A check failed" }
                }
                let final: (requests: [RunRequest], events: [RunEvent])
                if let checked { final = checked } else { final = await signals.stepActivity(udid: udid, from: pressed, to: now()) }
                result.requests = final.requests
                result.dataMisses = misses(final.requests, settings: s)
                result.events = final.events.map(\.name)
            } else {
                await close(at: now())
            }
            result.status = result.error == nil ? .passed : .failed

            if capture, result.error == nil, step.checks.isEmpty, deferred == nil, i + 1 < steps.count, steps[i + 1].target != nil {
                deferred = i
            } else {
                if capture, result.settledAt == nil, let d = deferred {
                    // This step's focus check or press failed before it pressed: the screen it failed on is the
                    // deferred step's own screen. That step keeps it; this step shows a copy, never compared.
                    let own = await settle(run, test, stepId: steps[d].id, udid: udid, settings: s)
                    run.steps[d].frameSettled = own.settled
                    let shown = await saveSnapshot(run, test, stepId: steps[d].id, read: nil, udid: udid)
                    result.screenshot = own.image && copyImage(run, test, from: steps[d].id, to: step.id)
                    if result.screenshot { result.frameCopied = true }
                    await saveSnapshot(run, test, stepId: step.id, read: .some(shown), udid: udid)
                    deferred = nil
                } else {
                    // A failed focus check or press has not settled yet: take the screen it failed on. That screen is
                    // the one before the press, not this step's, so it is never compared or made a baseline.
                    if capture, result.settledAt == nil {
                        result.screenshot = await settle(run, test, stepId: step.id, udid: udid, settings: s).image
                        if result.screenshot { result.frameCopied = true }
                    }
                    let shown = capture ? await saveSnapshot(run, test, stepId: step.id, read: checkSnapshot, udid: udid) : nil
                    if let d = deferred {
                        // This step pressed and then failed: the deferred step never got its screen.
                        let copied = result.screenshot && copyImage(run, test, from: step.id, to: steps[d].id)
                        run.steps[d].screenshot = copied
                        if copied { run.steps[d].frameCopied = true }
                        await saveSnapshot(run, test, stepId: steps[d].id, read: .some(shown), udid: udid)
                        deferred = nil
                    }
                }
            }
            run.steps[i] = result
            onUpdate(run)

            if result.status == .failed {
                await close(at: now())
                skip(&run, from: i + 1, onUpdate: onUpdate)
                return .failed
            }
        }
        await close(at: now())
        return .passed
    }

    /// Gives one window's requests and events, data misses and API diff to its step, or to the launch when `bucket` is nil.
    private func closeWindow(_ run: inout TestRun, bucket: Int?, from: Double, to: Double, settings: TestSettings,
                             baseline: ApiBaseline) async {
        let activity = await signals.stepActivity(udid: run.udid, from: from, to: to)
        let events = activity.events.map(\.name)
        let dataMisses = misses(activity.requests, settings: settings)
        if let b = bucket {
            run.steps[b].requests = activity.requests
            run.steps[b].events = events
            run.steps[b].dataMisses = dataMisses
            run.steps[b].api = ApiCompare.diff(activity.requests, until: run.steps[b].settledAt,
                                               baseline: baseline.steps[run.steps[b].stepId], background: baseline.background)
        } else {
            var launch = run.launch ?? RunLaunch()
            launch.requests = activity.requests
            launch.events = events
            launch.dataMisses = dataMisses
            launch.api = ApiCompare.diff(activity.requests, until: launch.settledAt, baseline: baseline.launch,
                                         background: baseline.background)
            run.launch = launch
        }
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
    private func settle(_ run: TestRun, _ test: UITestCase, stepId: String?, afterPress: Bool = false, udid: String,
                        settings s: TestSettings) async -> SettleResult {
        let url = stepId.flatMap { runImage(run, test, stepId: $0) }
        let prev = stepId.flatMap { prevImage(run, test, stepId: $0) }
        let t = now()
        return await settler.settledFrame(udid: udid, bundleId: test.bundleId, to: url, prev: prev, after: afterPress ? t : 0,
                                          deadline: t + s.stepTimeout, settings: s)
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

    /// Polls every 300 ms until every check except `noApiErrors` passes or `focusRecheck` runs out, then evaluates
    /// `noApiErrors` once over the final window. A passed `apiMatchesRecording` is not evaluated again. Results come in
    /// the order of `checks`; `waited` is true when it polled more than once. `recorded` is the baseline of the screen
    /// being checked: a step's, or the launch's. `snapshot` is the last one read; nil when none was read.
    private func runChecks(_ checks: [Check], test: UITestCase, recorded: StepBaseline?, udid: String, since: Double,
                           settings s: TestSettings, background: Set<String>)
        async -> (results: [CheckResult], activity: (requests: [RunRequest], events: [RunEvent]), waited: Bool,
                  snapshot: AXSnapshot??) {
        let deadline = now() + s.focusRecheck
        var results = [CheckResult?](repeating: nil, count: checks.count)
        var activity = (requests: [RunRequest](), events: [RunEvent]())
        var polls = 0
        var last: AXSnapshot??
        let polled = checks.indices.filter { checks[$0].kind != .noApiErrors }
        if !polled.isEmpty {
            while true {
                polls += 1
                let snap = await signals.axSnapshot(udid: udid, bundleId: test.bundleId)
                last = .some(snap)
                activity = await signals.stepActivity(udid: udid, from: since, to: now())
                // A passed `apiMatchesRecording` stays passed: a late call while another check polls does not undo it.
                for j in polled where !(checks[j].kind == .apiMatchesRecording && results[j]?.passed == true) {
                    results[j] = CheckEval.evaluate(checks[j], snapshot: snap, requests: activity.requests, events: activity.events,
                                                    baseline: recorded, background: background)
                }
                if polled.allSatisfy({ results[$0]?.passed == true }) || now() >= deadline { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
        } else {
            activity = await signals.stepActivity(udid: udid, from: since, to: now())
        }
        for j in checks.indices where checks[j].kind == .noApiErrors {
            results[j] = CheckEval.evaluate(checks[j], snapshot: nil, requests: activity.requests, events: activity.events,
                                            baseline: recorded, background: background)
        }
        return (results.compactMap { $0 }, activity, polls > 1, last)
    }

    /// Focus check, select gap, press and settle. A failure is left in `result.error`.
    /// `focusReady` runs once the recorded focus is confirmed, before the press, with the snapshot that confirmed it.
    /// Returns when the press was sent (or tried); nil when the focus check failed first.
    private func perform(_ step: Step, into result: inout RunStep, test: UITestCase, udid: String,
                         settings s: TestSettings, driver: ReplayDriver, settle: () async -> SettleResult,
                         focusReady: (AXSnapshot?) async -> Void) async -> Double? {
        guard case .press(let key) = step.action else { return nil }

        // The checks of the screen before this press: a text check there that renames the target (QA changed the
        // recorded data) sets the name the focus must have now.
        let index = test.steps.firstIndex(where: { $0.id == step.id })
        let before = index.map { $0 == 0 ? test.launchChecks : test.steps[$0 - 1].checks } ?? []
        if let target = step.target?.renamed(by: before) {
            let deadline = now() + s.focusRecheck
            var snap: AXSnapshot?
            var actual: StepTarget?
            while true {
                snap = await signals.axSnapshot(udid: udid, bundleId: test.bundleId)
                actual = snap.flatMap { sn in sn.focus.map { AXMatch.target(forFocus: $0, in: sn.nodes) } }
                if let actual, target.sameElement(as: actual) { await focusReady(snap); break }
                if now() >= deadline {
                    result.error = snap == nil ? "Couldn't read the screen" : "Focus isn't on the recorded element"
                    result.expected = target.describe
                    result.actual = actual?.describe ?? "Nothing is focused"
                    return nil
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }

        if key == .select, let last = await signals.lastFocusChange(udid: udid) {
            // A loop rather than one sleep: the injected clock decides when the gap has passed.
            while now() - last < s.selectGap {
                try? await Task.sleep(for: .seconds(s.selectGap - (now() - last)))
            }
        }

        let pressed = now()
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

    private static func launchMessage(_ error: Error) -> String {
        switch error {
        case RunnerError.appDidNotConnect: return "The app didn't connect in time"
        case RunnerError.probeTooOld: return "The probe in the app is out of date — run scripts/build-probe.sh and try again"
        // Launcher answers with Thai HTTP errors.
        case let e as HTTPError: return "Couldn't open the app: \(e.body ?? "")"
        default: return "Couldn't open the app: \(String(describing: error))"
        }
    }

    private static func driverStartMessage(_ error: Error) -> String {
        switch error {
        case let e as DriverError: return e.message
        case RunnerError.appNotInstalled: return "Couldn't find this app in the Simulator — install the app first"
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

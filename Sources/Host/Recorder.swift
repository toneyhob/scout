import Foundation
import UITest

protocol ProbeLink: Sendable {
    func send(udid: String, bundleId: String, type: String) async -> Bool
}

protocol Screenshotter: Sendable {
    func capture(udid: String, to url: URL) async throws
}

/// What the Recorder reads from the app to keep each step's screen: the Hub in production.
protocol ScreenSource: SettleSignals {
    func stepActivity(udid: String, from: Double, to: Double) async -> (requests: [RunRequest], events: [RunEvent])
}

extension Hub: ScreenSource {}

struct SnapshotScreenshotter: Screenshotter {
    func capture(udid: String, to url: URL) async throws {
        _ = try Snapshot.capture(udid: udid, to: url)
    }
}

struct RecordingState: Codable, Sendable {
    var udid: String
    var bundleId: String
    var testId: String
    var connected: Bool
    var steps: [Step]
    /// Saved steps kept in front of the recorded ones: all of them for a plain start, the first N for a re-record.
    var keep = 0
}

enum RecorderError: Error { case alreadyRecording, appDidNotConnect, notRecording, probeTooOld }

/// What a press made outside a replay asks about the recording it may be part of.
protocol PressRecorder: Sendable {
    /// Steps recorded so far in a recording of this app; nil when none runs.
    func recordedSteps(udid: String, bundleId: String) async -> Int?
    /// Waits until a step after the first `count` exists and has its final screenshot; says whether the screen had
    /// settled on it. nil after `timeout`, and once the recording has ended or the caller is cancelled.
    func waitForStep(after count: Int, timeout: Duration) async -> Bool?
}

extension Recorder: PressRecorder {}

/// A response the probe reported while recording, as received (secrets still in it).
struct CapturedResponse: Sendable {
    var ts: Double
    var method: String
    var url: String
    var host: String
    var path: String
    var mime: String?
    var status: Int?
    var reqBody: String?
    var respHeaders: [String: String]
    var respBody: String?
    /// Answered by the probe from the test's recorded data.
    var served = false
}

/// Turns probe events into test steps. Every step gets a screenshot: the latest one once the
/// screen has been quiet for `settle`, the previous one at once if a new press comes before
/// that, and the last one at stop if it still has none. A capture that finishes after a newer
/// press still belongs to its own step.
///
/// A page can keep appearing after its first capture. While a step is the last one, it is
/// captured again (screenshot and AX snapshot) once the screen is quiet after a focus change
/// with no press, and once more at stop. A retake replaces the earlier capture only if it got
/// a snapshot and no newer press came while it ran.
///
/// Each step also keeps its screen data (`steps/<id>.json`): the AX snapshot taken just before
/// its screenshot (only while the step is still the last one, else none), and the activity
/// between its press and the next press (or stop), with what the app's players did then. When a next step
/// exists, the focused element is that step's target: what replay sees before pressing it.
///
/// A plain recording of a test without steps captures the screen the app opens on the same way, under
/// `LaunchScreen.id` (`steps/launch.png`, `launch.json`): until the first press, with retakes after focus changes.
///
/// API responses of the session become the test's recorded data at stop (`data.json`), per step, with
/// secrets removed; see `recordedData`.
actor Recorder {
    private let store: TestStore
    private let link: ProbeLink
    private let shots: Screenshotter
    private let screens: ScreenSource
    private let settle: Duration
    private let settler: Settler
    private let helloTimeout: Duration
    private let now: @Sendable () -> Double
    private let onChange: @Sendable (RecordingState?) -> Void

    private(set) var state: RecordingState?
    private var session = UUID()
    private var helloWaiter: CheckedContinuation<Bool, Never>?
    private var settleTask: Task<Void, Never>?
    /// Settle timers whose task has not ended, with the capture it waits for.
    private var settling = 0
    /// Captures in flight, by step id (`LaunchScreen.id` for the launch screen): at most one per id.
    private var captures: [String: Task<Void, Never>] = [:]
    /// AX snapshots waiting for their step's window to close, by step id (`LaunchScreen.id` for the launch screen).
    private var snapshots: [String: AXSnapshot] = [:]
    /// The newest snapshot read while a screen settles, by screen id; taken when its capture ends.
    private var fallbacks: [String: AXSnapshot] = [:]
    /// The test's settings for this session, read at `start` / `takeOver`.
    private var settings = TestSettings()
    /// Where each step's first settle attempt ended, by step id (`LaunchScreen.id` for the launch): when it settled,
    /// else when it gave up or was cut short. Replay cuts its windows the same way. Retakes never move it.
    private var settledAt: [String: Double] = [:]
    /// Whether the frame finally kept for each screen settled (the first capture, or the retake that replaced it).
    private var keptSettled: [String: Bool] = [:]
    /// Where the video was on the frame kept for each screen.
    private var keptVideoRect: [String: PlayerRect] = [:]
    /// When the launch began; the launch window ends at the first press.
    private var launchStart: Double?
    /// The launch screen has its screenshot (`steps/launch.png`) in this session.
    private var launchShot = false
    /// What the players did before the first press. Read then, not at stop: the probe keeps only so much.
    private var launchPlayer: Task<PlayerReading, Never>?
    /// Steps whose window has closed; each one has a task writing its screen file.
    private var windowed: Set<String> = []
    private var screenTasks: [Task<Void, Never>] = []
    private var stopping = false
    /// SCOUT is about to end: a first capture keeps the frame it has, and no screenshot is retaken.
    private var finishing = false
    /// Stop has closed the last step's window: a later press is after the recording, and so is the screen, so no
    /// settle timer or capture starts. Reset by the next session.
    private var stepsClosed = false
    private var probeOld = false
    /// API responses of this session, in arrival order.
    private var captured: [CapturedResponse] = []
    /// This session captures the opening screen: a plain recording, or a take-over from step 1.
    private var openingScreen = false
    /// The session began with `takeOver` (re-record), not `start`.
    private var tookOver = false
    /// Mocked endpoints answer from the test's data during this session, and keep those answers.
    private var keepMocks = false

    init(store: TestStore, link: ProbeLink, shots: Screenshotter, screens: ScreenSource,
         settle: Duration = .milliseconds(300), helloTimeout: Duration = .seconds(15),
         now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
         match: @escaping @Sendable (URL, URL) -> Bool = Snapshot.framesMatch,
         onChange: @escaping @Sendable (RecordingState?) -> Void) {
        self.store = store; self.link = link; self.shots = shots; self.screens = screens
        self.settle = settle; self.settler = Settler(signals: screens, shots: shots, match: match)
        self.helloTimeout = helloTimeout; self.now = now; self.onChange = onChange
    }

    /// `launch` gets the test's saved choice of video. With `keepMocks` it also starts the app on the test's data.
    func start(udid: String, bundleId: String, testId: String, keepMocks: Bool = false,
               launch: @Sendable (PlayerSettings?) async throws -> Void) async throws {
        guard state == nil else { throw RecorderError.alreadyRecording }
        let mine = UUID()
        session = mine
        probeOld = false
        stepsClosed = false
        captured = []
        openingScreen = true
        tookOver = false
        self.keepMocks = keepMocks
        let saved = try? store.load(bundleId: bundleId, id: testId)
        settings = saved?.settings ?? TestSettings()
        state = RecordingState(udid: udid, bundleId: bundleId, testId: testId, connected: false, steps: [],
                               keep: saved?.steps.count ?? 0)
        onChange(state)
        launchStart = now()
        launchShot = false
        launchPlayer = nil
        // `launch` is a fixed key: nothing of an earlier session may stand in for this launch.
        settledAt[LaunchScreen.id] = nil
        snapshots[LaunchScreen.id] = nil
        do {
            try await launch(settings.player)
        } catch {
            abort(mine)
            throw error
        }
        guard session == mine, state != nil else { throw RecorderError.appDidNotConnect }
        if probeOld {
            abort(mine)
            throw RecorderError.probeTooOld
        }
        if state?.connected != true {
            let timeout = helloTimeout
            let timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.helloTimedOut(mine)
            }
            let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                helloWaiter = c
            }
            timer.cancel()
            guard ok, session == mine, state != nil else {
                let old = probeOld && session == mine
                abort(mine)
                throw old ? RecorderError.probeTooOld : RecorderError.appDidNotConnect
            }
        }
        if session == mine { settleLaunch() }
    }

    /// Captures the launch screen of a plain recording of a test without steps, or of a take-over from step 1 (the
    /// only ones that keep a launch screen), like a step's, until the first press; unless a capture is already in
    /// flight. Once it has a screenshot it is only captured again (a retake). A zero `launchTimeout` (tests only)
    /// skips it.
    @discardableResult
    private func settleLaunch() -> Task<Void, Never>? {
        if let inFlight = captures[LaunchScreen.id] { return inFlight }
        guard !stopping, !stepsClosed, openingScreen, let s = state, s.keep == 0, s.steps.isEmpty, let start = launchStart,
              settings.launchTimeout > 0 else { return nil }
        let started = Date().timeIntervalSince1970
        // The first attempt waits for the app to open; a retake waits like a step's.
        let deadline = launchShot ? started + settings.stepTimeout : start + settings.launchTimeout
        return startCapture(id: LaunchScreen.id, again: launchShot, after: launchShot ? started : start, deadline: deadline,
                            current: { $0.state?.steps.isEmpty == true })
    }

    /// `supportsCommands` is false for a probe built before the command channel: it would
    /// look connected but never record anything.
    func probeHello(udid: String, bundleId: String, supportsCommands: Bool) async {
        guard let s = state, s.udid == udid, s.bundleId == bundleId else { return }
        let mine = session
        guard supportsCommands else {
            probeOld = true
            resumeWaiter(false)
            return
        }
        state?.connected = true
        onChange(state)
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.ax.enable")
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.record.start")
        // `cmd.record.stop` leaves it on: a live session goes on with the app, and settles by its focus changes.
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.watch.start")
        if session == mine { resumeWaiter(true) }
    }

    /// Takes over an app that is already running and connected (re-record after a replay): the
    /// probe said hello long ago, so there is no hello to wait for. With `openingScreen` (a take-over from step 1,
    /// whose lead-in has just relaunched the app) it captures the opening screen too, from `launchStart`; its cut is
    /// `launchSettledAt`, when the lead-in saw it settle. `keepMocks` leaves the lead-in's mocked answers on.
    func takeOver(udid: String, bundleId: String, testId: String, keep: Int,
                  openingScreen: Bool = false, launchStart: Double? = nil, launchSettledAt: Double? = nil,
                  keepMocks: Bool = false) async throws {
        guard state == nil else { throw RecorderError.alreadyRecording }
        session = UUID()
        probeOld = false
        stepsClosed = false
        captured = []
        self.openingScreen = openingScreen
        tookOver = true
        self.keepMocks = keepMocks
        self.launchStart = openingScreen ? launchStart : nil
        launchShot = false
        launchPlayer = nil
        // The opening screen settled during the lead-in: that is its cut, and the first attempt keeps it.
        settledAt[LaunchScreen.id] = openingScreen ? launchSettledAt : nil
        snapshots[LaunchScreen.id] = nil
        settings = (try? store.load(bundleId: bundleId, id: testId))?.settings ?? TestSettings()
        state = RecordingState(udid: udid, bundleId: bundleId, testId: testId, connected: true, steps: [], keep: keep)
        onChange(state)
        // The lead-in may have played on recorded data; record what the real API answers.
        if !keepMocks { _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.data.off") }
        // Read from now on, if the app was launched without.
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.player.start")
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.ax.enable")
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.record.start")
        settleLaunch()
    }

    func press(udid: String, key: RemoteKey, target: StepTarget?, ts: Double) async {
        guard state?.udid == udid, !stepsClosed else { return }
        // The first press cuts the launch's capture short.
        captures[LaunchScreen.id]?.cancel()
        if openingScreen, let s = state, s.keep == 0, s.steps.isEmpty, let start = launchStart {
            launchPlayer = Task { [screens] in
                await screens.playerReading(udid: s.udid, bundleId: s.bundleId, from: start, to: ts)
            }
        }
        if let prev = state?.steps.last {
            // The next press cuts the settle short: the capture keeps its last frame.
            captures[prev.id]?.cancel()
            if !prev.screenshot { startCapture(stepId: prev.id) }
            closeWindow(stepId: prev.id, to: ts)
        }
        let id = "s-" + String(format: "%08x", UInt32.random(in: .min ... .max))
        state?.steps.append(Step(id: id, action: .press(key), target: target, screenshot: false, ts: ts))
        onChange(state)
        restartSettle()
    }

    func response(udid: String, _ r: CapturedResponse) {
        guard state?.udid == udid else { return }
        captured.append(r)
    }

    /// Before the first press it retakes the launch screen, like a step's.
    func focusChanged(udid: String) async {
        guard let s = state, s.udid == udid else { return }
        restartSettle()
    }

    func recordedSteps(udid: String, bundleId: String) -> Int? {
        guard let s = state, s.udid == udid, s.bundleId == bundleId else { return nil }
        return s.steps.count
    }

    func waitForStep(after count: Int, timeout: Duration) async -> Bool? {
        let mine = session, end = ContinuousClock.now + timeout
        while session == mine, let steps = state?.steps {
            if steps.count > count, let last = steps.last, last.screenshot, settling == 0, captures.isEmpty {
                return keptSettled[last.id] ?? false
            }
            guard ContinuousClock.now < end else { return nil }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return nil }
        }
        return nil
    }

    /// `by` is who asked for the recording, for the test's list of changes.
    func stop(by: ChangeAuthor = .page) async throws -> UITestCase {
        // Claim the session before the first suspension so an overlapping stop() cannot save it twice.
        guard state != nil, !stopping else { throw RecorderError.notRecording }
        stopping = true
        defer { stopping = false }
        settleTask?.cancel()
        // Stopping before the first press keeps no launch screen: its capture is cut short and discarded.
        captures[LaunchScreen.id]?.cancel()
        await settleTask?.value
        while let inFlight = captures.values.first { await inFlight.value }
        if let last = state?.steps.last {
            // The screen QA is looking at when they stop is the step's screen at rest.
            await startCapture(stepId: last.id, again: last.screenshot)?.value
        }
        // A press that arrived during the awaits may have started a new timer.
        settleTask?.cancel()
        settleTask = nil
        // The last step's window ends now; every screen file is written before the test is saved.
        if let last = state?.steps.last { closeWindow(stepId: last.id, to: Date().timeIntervalSince1970) }
        stepsClosed = true
        while let task = screenTasks.popLast() { await task.value }
        // Before `final`, so that nothing changes between it and the save.
        let player = await launchPlayer?.value.kept
        // Re-read: the captures above have marked their steps.
        guard let final = state else { throw RecorderError.notRecording }
        resumeWaiter(false)
        // Save while the session is still announced, so a failure loses no steps and other
        // tabs only re-fetch once test.json is on disk. The session ends either way.
        let launchScreen = await launchWindow(final, player: player)
        let saved: Result<UITestCase, Error> = Result {
            var test = try store.load(bundleId: final.bundleId, id: final.testId)
            // Nothing recorded replaces nothing, and an open copy of the test can still be saved.
            guard !final.steps.isEmpty else { return test }
            let replaced = test.steps.dropFirst(final.keep)
            test.steps = Array(test.steps.prefix(final.keep)) + final.steps
            if let launchScreen {
                // A new launch screen (a recording from step 1) makes the launch's baselines stale. Failing to drop
                // them must not lose the recording.
                try? store.dropBaselines(bundleId: final.bundleId, testId: final.testId, stepId: LaunchScreen.id)
                try store.saveLaunchScreen(launchScreen, bundleId: final.bundleId, testId: final.testId)
                test.launchScreenshot = launchShot
            }
            // Saving the test drops the answers of replaced steps, and the mocked ones are to stay: they move to the
            // new steps first, so that no failure in between loses an edited one.
            let before = keepMocks ? try store.loadData(bundleId: final.bundleId, testId: final.testId) : nil
            if let before {
                try store.saveData(recordedData(old: before, test: test, session: final),
                                   bundleId: final.bundleId, testId: final.testId)
            }
            do { try store.save(test) } catch {
                // It also throws after writing the test: the old answers no longer fit that one.
                if let before, (try? store.load(bundleId: final.bundleId, id: final.testId))?.steps.map(\.id) != test.steps.map(\.id) {
                    try? store.saveData(before, bundleId: final.bundleId, testId: final.testId)
                }
                throw error
            }
            // Failing to log must not lose the recording.
            if final.keep == 0 {
                // A take-over keeps the launch's recorded answers, `keepMocks` the mocked ones; edited ones
                // too (`recordedData`).
                try? store.removeUndoneChanges(bundleId: final.bundleId, testId: final.testId, keepAnswers: tookOver || keepMocks)
            } else {
                let change = TestChange(at: Date().timeIntervalSince1970, by: by, kind: .rerecorded, step: final.keep + 1,
                                        weakens: replaced.contains { !$0.checks.isEmpty })
                try? store.addChanges([change], bundleId: final.bundleId, testId: final.testId)
            }
            // Without kept mocks the data follows the steps: saved only once the test is.
            if before == nil {
                // The first recording of a test keeps nothing of the old data, so it needn't be readable.
                let old = final.keep == 0 && !tookOver ? RecordedData()
                    : try store.loadData(bundleId: final.bundleId, testId: final.testId)
                try store.saveData(recordedData(old: old, test: test, session: final),
                                   bundleId: final.bundleId, testId: final.testId)
            }
            // Return what is on disk, including the updatedAt that save stamped.
            return try store.load(bundleId: final.bundleId, id: final.testId)
        }
        snapshots = [:]
        settledAt = [:]
        keptSettled = [:]
        keptVideoRect = [:]
        windowed = []
        captured = []
        launchPlayer = nil
        state = nil
        onChange(nil)
        _ = await link.send(udid: final.udid, bundleId: final.bundleId, type: "cmd.record.stop")
        return try saved.get()
    }

    /// Saves what was recorded before SCOUT ends, like `stop`, but without waiting for a screen to settle. Also waits for a
    /// stop that is under way.
    func finish() async {
        finishing = true
        captures.values.forEach { $0.cancel() }
        // The AI app that started this SCOUT has quit.
        if !stopping { _ = try? await stop(by: .ai) }
        while stopping { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// The launch's screen: what happened before the first press, for a plain recording of a test without steps or
    /// a take-over from step 1.
    private func launchWindow(_ session: RecordingState,
                              player: (state: PlayerState?, events: [PlayerEvent]?)?) async -> StepScreen? {
        guard openingScreen, session.keep == 0, let start = launchStart, let first = session.steps.first else { return nil }
        let snapshot = snapshots.removeValue(forKey: LaunchScreen.id)
        let activity = await screens.stepActivity(udid: session.udid, from: start, to: first.ts)
        // A settle the first press cut short ended at that press.
        return StepScreen(snapshot: snapshot, focused: Self.focused(next: first, snapshot: snapshot),
                          requests: activity.requests, events: activity.events,
                          settledAt: settledAt[LaunchScreen.id].map { min($0, first.ts) },
                          settled: keptSettled[LaunchScreen.id], player: player?.state,
                          playerEvents: player?.events, videoRect: keptVideoRect[LaunchScreen.id], launchedAt: start)
    }

    /// The test's data after this session. Kept captures: API rows with a status, not on an excluded host.
    /// Each belongs to the last session step pressed before its request started; earlier ones are the launch,
    /// taken only by a plain recording of a test without steps (else the test's first launch data stays). A take-over
    /// keeps it even from step 1: the launch's responses came during the lead-in, before this session.
    /// With `keepMocks`, answers served from the old data are not captures: the old entries of mocked endpoints stay.
    private func recordedData(old: RecordedData, test: UITestCase, session: RecordingState) -> RecordedData {
        let exclude = test.settings?.dataExcludeHosts ?? []
        var ids = Set(old.entries.map(\.id))
        let volatile = settings.volatileParams.isEmpty ? DataRules.defaultVolatileParams : settings.volatileParams
        var launch: [RecordedEntry] = [], new: [RecordedEntry] = []
        var served: [String: String] = [:]
        let ordered = captured.enumerated().sorted { ($0.element.ts, $0.offset) < ($1.element.ts, $1.offset) }.map(\.element)
        for c in ordered {
            let step = session.steps.last(where: { $0.ts <= c.ts })?.id
            if keepMocks, c.served {
                if let step, let key = DataMatch.key(method: c.method, url: c.url, body: c.reqBody.map { Data($0.utf8) }, volatile: volatile),
                   served[key] == nil { served[key] = step }
                continue
            }
            guard let status = c.status, Classifier.category(host: c.host, path: c.path, mime: c.mime) == "api",
                  !DataRules.isExcluded(host: c.host, list: exclude) else { continue }
            var id: String
            repeat { id = "d-" + String(format: "%08x", UInt32.random(in: .min ... .max)) } while ids.contains(id)
            ids.insert(id)
            let gql = DataMatch.graphQL(body: c.reqBody.map { Data($0.utf8) })
            let e = RecordedEntry(id: id, step: step, method: c.method, url: Scrub.url(c.url), op: gql?.op, vars: gql?.vars,
                                  status: status, headers: Scrub.headers(c.respHeaders), body: Scrub.json(c.respBody ?? ""),
                                  edited: false)
            if step == nil { launch.append(e) } else { new.append(e) }
        }
        let kept = test.steps.prefix(session.keep).map(\.id)
        let takeLaunch = !tookOver && session.keep == 0
        guard keepMocks else { return RecordedData.merged(old: old, keptSteps: kept, launch: takeLaunch ? launch : nil, new: new) }
        // The mocks of the session's start: the ones the app was answered with.
        return RecordedData.merged(old: old, keptSteps: kept, launch: takeLaunch ? launch : nil, new: new,
                                   mocked: Set(settings.mockEndpoints), served: served, volatile: volatile)
    }

    private func abort(_ mine: UUID) {
        guard session == mine, state != nil else { return }
        settleTask?.cancel()
        settleTask = nil
        captures.values.forEach { $0.cancel() }
        captures = [:]
        screenTasks.forEach { $0.cancel() }
        screenTasks = []
        snapshots = [:]
        settledAt = [:]
        keptSettled = [:]
        keptVideoRect = [:]
        windowed = []
        captured = []
        launchPlayer = nil
        helloWaiter = nil
        state = nil
        onChange(nil)
    }

    private func helloTimedOut(_ mine: UUID) {
        if session == mine { resumeWaiter(false) }
    }

    private func resumeWaiter(_ ok: Bool) {
        let w = helloWaiter
        helloWaiter = nil
        w?.resume(returning: ok)
    }

    private func restartSettle() {
        guard !stepsClosed else { return }
        settleTask?.cancel()
        let mine = session
        let delay = settle
        settling += 1
        settleTask = Task { [weak self] in
            if (try? await Task.sleep(for: delay)) != nil { await self?.captureLast(mine) }
            await self?.settleEnded()
        }
    }

    private func settleEnded() { settling -= 1 }

    private func captureLast(_ mine: UUID) async {
        guard session == mine, let s = state else { return }
        if let last = s.steps.last {
            await startCapture(stepId: last.id, again: last.screenshot)?.value
        } else {
            await settleLaunch()?.value
        }
    }

    /// Starts a capture for the step unless one is already in flight. A step that has a
    /// screenshot is only captured `again`.
    @discardableResult
    private func startCapture(stepId: String, again: Bool = false) -> Task<Void, Never>? {
        if let inFlight = captures[stepId] { return inFlight }
        let again = again && !finishing
        guard !stepsClosed, let s = state, let step = s.steps.first(where: { $0.id == stepId }), again || !step.screenshot else { return nil }
        // The settle clock is the wall clock, not the injected `now`: a fixed test clock would never
        // reach the deadline. `now` only stamps the launch window.
        let started = Date().timeIntervalSince1970
        let count = s.steps.count
        return startCapture(id: stepId, again: again, after: again ? started : step.ts, deadline: started + settings.stepTimeout,
                            current: { $0.state?.steps.last?.id == stepId && $0.state?.steps.count == count })
    }

    /// `current` says whether the screen being captured is still on show: for a step, while it is the last one;
    /// for the launch, until the first press. Only a current screen waits for `deadline` to settle.
    private func startCapture(id: String, again: Bool, after: Double, deadline: Double,
                              current: @escaping @Sendable (isolated Recorder) -> Bool) -> Task<Void, Never> {
        let mine = session
        let task = Task { [weak self] () -> Void in
            await self?.capture(id: id, again: again, after: after, deadline: deadline, current: current, mine: mine)
        }
        captures[id] = task
        if finishing { task.cancel() }
        return task
    }

    /// How often the fallback snapshot is read again while a screen settles.
    static let fallbackEvery: Duration = .milliseconds(500)

    /// Reads the fallback snapshot of a screen still on show; false once it is not (stop refreshing).
    private func refreshFallback(id: String, udid: String, bundleId: String, mine: UUID,
                                 current: @Sendable (isolated Recorder) -> Bool) async -> Bool {
        guard session == mine, current(self) else { return false }
        let snapshot = await screens.axSnapshot(udid: udid, bundleId: bundleId)
        // A press during the read: the snapshot may show the next screen. A read that outlives its capture
        // (the screen settled) is dropped rather than waited for.
        guard session == mine, current(self), !Task.isCancelled else { return false }
        if let snapshot { fallbacks[id] = snapshot }
        return true
    }

    private func capture(id: String, again: Bool, after: Double, deadline: Double,
                         current: @escaping @Sendable (isolated Recorder) -> Bool, mine: UUID) async {
        defer { captures[id] = nil }
        guard session == mine, let s = state,
              let url = try? store.stepImageURL(bundleId: s.bundleId, testId: s.testId, stepId: id),
              let prevUrl = try? store.stepPrevURL(bundleId: s.bundleId, testId: s.testId, stepId: id)
        else { return }
        // A screen no longer on show (a newer press came) keeps a frame at once.
        let deadline = current(self) ? deadline : Date().timeIntervalSince1970
        // A retake goes to its own file so a failure keeps the earlier screenshot. So does the launch's first
        // attempt: a stop before the first press discards it, and an earlier launch.png stays.
        let dir = url.deletingLastPathComponent()
        let out = again ? dir.appendingPathComponent("\(id).retake.png")
            : id == LaunchScreen.id ? dir.appendingPathComponent("\(id).new.png") : url
        // The frame before `out`, kept beside it when it did not settle; it follows `out` wherever `out` goes.
        let prevOut = out.deletingPathExtension().appendingPathExtension("prev.png")
        let discard = {
            try? FileManager.default.removeItem(at: out)
            try? FileManager.default.removeItem(at: prevOut)
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch { return }
        // Fallback snapshot, read again and again while the screen settles and is still current: a press
        // that cuts the settle short skips the post-frame read, and the screen keeps the newest one, so its
        // elements are those of the page on show then, not of the half-drawn page the settle began on. A
        // retake never falls back; a cut-short retake keeps the first capture.
        fallbacks[id] = nil
        let refresher: Task<Void, Never>? = again || !current(self) ? nil : Task { [weak self] in
            while !Task.isCancelled {
                guard let self, await self.refreshFallback(id: id, udid: s.udid, bundleId: s.bundleId,
                                                           mine: mine, current: current) else { return }
                try? await Task.sleep(for: Self.fallbackEvery)
            }
        }
        let result = await settler.settledFrame(udid: s.udid, bundleId: s.bundleId, to: out, prev: prevOut,
                                                after: after, deadline: deadline, settings: settings, busyFrames: true)
        refresher?.cancel()
        let fallback = fallbacks.removeValue(forKey: id)
        guard session == mine, state != nil else {
            discard()
            return
        }
        // The first attempt decides the cut, settled or not; the window's end caps it.
        if !again, settledAt[id] == nil { settledAt[id] = result.settledAt ?? Date().timeIntervalSince1970 }
        // Preferred snapshot: read after the frame, so both describe the same moment; it only describes
        // this screen while it is still current (no newer press has happened).
        var snapshot: AXSnapshot?
        var postFrame = false
        if current(self) {
            snapshot = await screens.axSnapshot(udid: s.udid, bundleId: s.bundleId)
            if session != mine || !current(self) { snapshot = nil } else { postFrame = true }
        }
        if !postFrame { snapshot = fallback }
        // A retake without a snapshot would only swap the screenshot, and one that `finish` cut short would swap it for
        // a frame that did not settle; keep the first capture.
        guard session == mine, !again || (snapshot != nil && !finishing) else {
            discard()
            return
        }
        // A failed capture can leave nothing or a partial file; only a non-empty image counts.
        let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
        guard size > 0 else {
            discard()
            return
        }
        // The session may have ended (abort) while the capture ran; a retake also needs the
        // screen to still be current, or the screenshot may show the next step's screen. A stop
        // before the first press keeps no launch screen.
        let stoppedBeforePress = id == LaunchScreen.id && stopping && state?.steps.isEmpty == true
        guard session == mine, state != nil, !again || current(self), !stoppedBeforePress else {
            discard()
            return
        }
        // A retake replaces the first screenshot even when it did not settle (the existing retake rule);
        // the launch's first attempt takes its place.
        if out != url {
            let fm = FileManager.default
            let placed = fm.fileExists(atPath: url.path) ? (try? fm.replaceItemAt(url, withItemAt: out)) != nil
                : (try? fm.moveItem(at: out, to: url)) != nil
            guard placed else {
                discard()
                return
            }
            // The kept frame's previous frame goes with it; a settled frame has none.
            if fm.fileExists(atPath: prevOut.path) {
                let movedPrev = fm.fileExists(atPath: prevUrl.path) ? (try? fm.replaceItemAt(prevUrl, withItemAt: prevOut)) != nil
                    : (try? fm.moveItem(at: prevOut, to: prevUrl)) != nil
                if !movedPrev {
                    try? fm.removeItem(at: prevOut)
                    try? fm.removeItem(at: prevUrl)
                }
            } else {
                try? fm.removeItem(at: prevUrl)
            }
        }
        keptSettled[id] = result.settled
        keptVideoRect[id] = result.videoRect
        if id == LaunchScreen.id {
            launchShot = true
        } else if let idx = state?.steps.firstIndex(where: { $0.id == id }) {
            state?.steps[idx].screenshot = true
            onChange(state)
        }
        if let snapshot { snapshots[id] = snapshot }
    }

    /// Ends the step's window at `end` and writes its screen file once its capture is done.
    private func closeWindow(stepId: String, to end: Double) {
        guard windowed.insert(stepId).inserted else { return }
        let mine = session
        let pending = captures[stepId]
        screenTasks.append(Task { [weak self] in
            await pending?.value
            await self?.writeScreen(stepId: stepId, to: end, mine: mine)
        })
    }

    private func writeScreen(stepId: String, to end: Double, mine: UUID) async {
        guard session == mine, let s = state, let step = s.steps.first(where: { $0.id == stepId }) else { return }
        let snapshot = snapshots.removeValue(forKey: stepId)
        let activity = await screens.stepActivity(udid: s.udid, from: step.ts, to: end)
        let player = await screens.playerReading(udid: s.udid, bundleId: s.bundleId, from: step.ts, to: end).kept
        // The session may have ended (abort) while these were read.
        guard session == mine, let idx = state?.steps.firstIndex(where: { $0.id == stepId }) else { return }
        let next = state?.steps.dropFirst(idx + 1).first
        // A settle the next press cut short ended at that press.
        let screen = StepScreen(snapshot: snapshot, focused: Self.focused(next: next, snapshot: snapshot),
                                requests: activity.requests, events: activity.events, settledAt: settledAt[stepId].map { min($0, end) },
                                settled: keptSettled[stepId], player: player.state, playerEvents: player.events,
                                videoRect: keptVideoRect[stepId])
        guard (try? store.saveStepScreen(screen, bundleId: s.bundleId, testId: s.testId, stepId: stepId)) != nil else { return }
        state?.steps[idx].screen = true
        onChange(state)
    }

    /// The element a screen's checks treat as focused: the next step's target when there is one (what replay sees
    /// before pressing it), else the snapshot's focused node.
    private static func focused(next: Step?, snapshot: AXSnapshot?) -> StepTarget? {
        next?.target ?? snapshot?.focus.map { AXMatch.target(forFocus: $0, in: snapshot?.nodes ?? []) }
    }
}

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
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot?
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
/// between its press and the next press (or stop). When a next step exists, the focused element
/// is that step's target: what replay sees before pressing it.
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
    /// Captures in flight, by step id: at most one per step.
    private var captures: [String: Task<Void, Never>] = [:]
    /// AX snapshots waiting for their step's window to close, by step id.
    private var snapshots: [String: AXSnapshot] = [:]
    /// The test's settings for this session, read at `start` / `takeOver`.
    private var settings = TestSettings()
    /// Where each step's first settle attempt ended, by step id: when it settled, else when it gave up or was cut
    /// short. Replay cuts its windows the same way. Retakes never move it.
    private var settledAt: [String: Double] = [:]
    /// When the launch began; the launch window ends at the first press.
    private var launchStart: Double?
    /// Settles the launch screen; the first press cancels it.
    private var launchTask: Task<Void, Never>?
    /// Where the launch's settle attempt ended, like `settledAt` for steps.
    private var launchSettledAt: Double?
    /// Steps whose window has closed; each one has a task writing its screen file.
    private var windowed: Set<String> = []
    private var screenTasks: [Task<Void, Never>] = []
    private var stopping = false
    private var probeOld = false
    /// API responses of this session, in arrival order.
    private var captured: [CapturedResponse] = []
    /// The session began with `takeOver` (re-record), not `start`.
    private var tookOver = false

    init(store: TestStore, link: ProbeLink, shots: Screenshotter, screens: ScreenSource,
         settle: Duration = .milliseconds(300), helloTimeout: Duration = .seconds(15),
         now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
         match: @escaping @Sendable (URL, URL) -> Bool = Snapshot.framesMatch,
         onChange: @escaping @Sendable (RecordingState?) -> Void) {
        self.store = store; self.link = link; self.shots = shots; self.screens = screens
        self.settle = settle; self.settler = Settler(signals: screens, shots: shots, match: match)
        self.helloTimeout = helloTimeout; self.now = now; self.onChange = onChange
    }

    func start(udid: String, bundleId: String, testId: String,
               launch: @Sendable () async throws -> Void) async throws {
        guard state == nil else { throw RecorderError.alreadyRecording }
        let mine = UUID()
        session = mine
        probeOld = false
        captured = []
        tookOver = false
        let saved = try? store.load(bundleId: bundleId, id: testId)
        settings = saved?.settings ?? TestSettings()
        state = RecordingState(udid: udid, bundleId: bundleId, testId: testId, connected: false, steps: [],
                               keep: saved?.steps.count ?? 0)
        onChange(state)
        launchStart = now()
        launchSettledAt = nil
        do {
            try await launch()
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
        settleLaunch(mine)
    }

    /// Settles the launch screen of a plain recording of a test without steps (the only one that keeps a launch screen).
    private func settleLaunch(_ mine: UUID) {
        guard session == mine, let s = state, s.keep == 0, s.steps.isEmpty, let start = launchStart else { return }
        let settler = settler, settings = settings
        launchTask = Task { [weak self] in
            let result = await settler.settledFrame(udid: s.udid, bundleId: s.bundleId, to: nil, after: start,
                                                    deadline: start + settings.launchTimeout, settings: settings)
            await self?.launchSettled(result.settledAt ?? Date().timeIntervalSince1970, mine: mine)
        }
    }

    private func launchSettled(_ at: Double, mine: UUID) {
        if session == mine { launchSettledAt = at }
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
        if session == mine { resumeWaiter(true) }
    }

    /// Takes over an app that is already running and connected (re-record after a replay): the
    /// probe said hello long ago, so there is no hello to wait for.
    func takeOver(udid: String, bundleId: String, testId: String, keep: Int) async throws {
        guard state == nil else { throw RecorderError.alreadyRecording }
        session = UUID()
        probeOld = false
        captured = []
        tookOver = true
        launchStart = nil
        settings = (try? store.load(bundleId: bundleId, id: testId))?.settings ?? TestSettings()
        state = RecordingState(udid: udid, bundleId: bundleId, testId: testId, connected: true, steps: [], keep: keep)
        onChange(state)
        // The lead-in may have played on recorded data; record what the real API answers.
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.data.off")
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.ax.enable")
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.record.start")
    }

    func press(udid: String, key: RemoteKey, target: StepTarget?, ts: Double) async {
        guard state?.udid == udid else { return }
        // The first press cuts the launch's settle short.
        launchTask?.cancel()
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

    func focusChanged(udid: String) async {
        guard let s = state, s.udid == udid, s.steps.last != nil else { return }
        restartSettle()
    }

    func stop() async throws -> UITestCase {
        // Claim the session before the first suspension so an overlapping stop() cannot save it twice.
        guard state != nil, !stopping else { throw RecorderError.notRecording }
        stopping = true
        defer { stopping = false }
        settleTask?.cancel()
        await settleTask?.value
        launchTask?.cancel()
        await launchTask?.value
        launchTask = nil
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
        while let task = screenTasks.popLast() { await task.value }
        // Re-read: the captures above have marked their steps.
        guard let final = state else { throw RecorderError.notRecording }
        resumeWaiter(false)
        // Save while the session is still announced, so a failure loses no steps and other
        // tabs only re-fetch once test.json is on disk. The session ends either way.
        let launchScreen = await launchWindow(final)
        let saved: Result<UITestCase, Error> = Result {
            var test = try store.load(bundleId: final.bundleId, id: final.testId)
            // A re-record that recorded nothing replaces nothing.
            if !final.steps.isEmpty { test.steps = Array(test.steps.prefix(final.keep)) + final.steps }
            if let launchScreen {
                try store.saveLaunchScreen(launchScreen, bundleId: final.bundleId, testId: final.testId)
            }
            try store.save(test)
            // The data follows the steps: saved only once the test is, and untouched when nothing was recorded.
            if !final.steps.isEmpty {
                let old = try store.loadData(bundleId: final.bundleId, testId: final.testId)
                try store.saveData(recordedData(old: old, test: test, session: final),
                                   bundleId: final.bundleId, testId: final.testId)
            }
            // Return what is on disk, including the updatedAt that save stamped.
            return try store.load(bundleId: final.bundleId, id: final.testId)
        }
        snapshots = [:]
        settledAt = [:]
        launchSettledAt = nil
        windowed = []
        captured = []
        state = nil
        onChange(nil)
        _ = await link.send(udid: final.udid, bundleId: final.bundleId, type: "cmd.record.stop")
        return try saved.get()
    }

    /// The launch's screen: what happened before the first press, for a plain recording of a test without steps.
    private func launchWindow(_ session: RecordingState) async -> StepScreen? {
        guard !tookOver, session.keep == 0, let start = launchStart, let first = session.steps.first else { return nil }
        let activity = await screens.stepActivity(udid: session.udid, from: start, to: first.ts)
        // A settle the first press cut short ended at that press.
        return StepScreen(requests: activity.requests, events: activity.events, settledAt: launchSettledAt.map { min($0, first.ts) })
    }

    /// The test's data after this session. Kept captures: API rows with a status, not on an excluded host.
    /// Each belongs to the last session step pressed before its request started; earlier ones are the launch,
    /// taken only by a plain recording of a test without steps (else the test's first launch data stays).
    private func recordedData(old: RecordedData, test: UITestCase, session: RecordingState) -> RecordedData {
        let exclude = test.settings?.dataExcludeHosts ?? []
        var ids = Set(old.entries.map(\.id))
        var launch: [RecordedEntry] = [], new: [RecordedEntry] = []
        let ordered = captured.enumerated().sorted { ($0.element.ts, $0.offset) < ($1.element.ts, $1.offset) }.map(\.element)
        for c in ordered {
            guard let status = c.status, Classifier.category(host: c.host, path: c.path, mime: c.mime) == "api",
                  !DataRules.isExcluded(host: c.host, list: exclude) else { continue }
            var id: String
            repeat { id = "d-" + String(format: "%08x", UInt32.random(in: .min ... .max)) } while ids.contains(id)
            ids.insert(id)
            let step = session.steps.last(where: { $0.ts <= c.ts })?.id
            let gql = DataMatch.graphQL(body: c.reqBody.map { Data($0.utf8) })
            let e = RecordedEntry(id: id, step: step, method: c.method, url: Scrub.url(c.url), op: gql?.op, vars: gql?.vars,
                                  status: status, headers: Scrub.headers(c.respHeaders), body: Scrub.json(c.respBody ?? ""),
                                  edited: false)
            if step == nil { launch.append(e) } else { new.append(e) }
        }
        let kept = test.steps.prefix(session.keep).map(\.id)
        let takeLaunch = !tookOver && session.keep == 0
        return RecordedData.merged(old: old, keptSteps: kept, launch: takeLaunch ? launch : nil, new: new)
    }

    private func abort(_ mine: UUID) {
        guard session == mine, state != nil else { return }
        settleTask?.cancel()
        settleTask = nil
        launchTask?.cancel()
        launchTask = nil
        captures.values.forEach { $0.cancel() }
        captures = [:]
        screenTasks.forEach { $0.cancel() }
        screenTasks = []
        snapshots = [:]
        settledAt = [:]
        windowed = []
        captured = []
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
        settleTask?.cancel()
        let mine = session
        let delay = settle
        settleTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.captureLast(mine)
        }
    }

    private func captureLast(_ mine: UUID) async {
        guard session == mine, let last = state?.steps.last else { return }
        await startCapture(stepId: last.id, again: last.screenshot)?.value
    }

    /// Starts a capture for the step unless one is already in flight. A step that has a
    /// screenshot is only captured `again`.
    @discardableResult
    private func startCapture(stepId: String, again: Bool = false) -> Task<Void, Never>? {
        if let inFlight = captures[stepId] { return inFlight }
        guard let step = state?.steps.first(where: { $0.id == stepId }), again || !step.screenshot else { return nil }
        let mine = session
        let task = Task { [weak self] () -> Void in await self?.capture(stepId: stepId, again: again, mine: mine) }
        captures[stepId] = task
        return task
    }

    private func capture(stepId: String, again: Bool, mine: UUID) async {
        defer { captures[stepId] = nil }
        guard session == mine, let s = state,
              let url = try? store.stepImageURL(bundleId: s.bundleId, testId: s.testId, stepId: stepId)
        else { return }
        // The settle clock is the wall clock, not the injected `now`: a fixed test clock would never
        // reach the deadline. `now` only stamps the launch window.
        let count = s.steps.count
        let isLast = s.steps.last?.id == stepId
        let pressTs = s.steps.first(where: { $0.id == stepId })?.ts ?? 0
        let started = Date().timeIntervalSince1970
        let deadline = isLast ? started + settings.stepTimeout : started
        // A retake goes to its own file so a failure keeps the earlier screenshot.
        let out = again ? url.deletingLastPathComponent().appendingPathComponent("\(stepId).retake.png") : url
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { return }
        // Fallback snapshot, read where the debounce ends while the step is still the last one: a press
        // that cuts the settle short skips the post-frame read, and the step keeps this one. A retake
        // never falls back; a cut-short retake keeps the first capture.
        var fallback: AXSnapshot?
        if !again, isLast {
            fallback = await screens.axSnapshot(udid: s.udid, bundleId: s.bundleId)
            if session != mine || state?.steps.count != count { fallback = nil }
        }
        let result = await settler.settledFrame(udid: s.udid, bundleId: s.bundleId, to: out,
                                                after: again ? started : pressTs, deadline: deadline, settings: settings)
        guard session == mine else {
            try? FileManager.default.removeItem(at: out)
            return
        }
        // The first attempt decides the step's cut, settled or not; `writeScreen` caps it at the window's end.
        if !again, settledAt[stepId] == nil { settledAt[stepId] = result.settledAt ?? Date().timeIntervalSince1970 }
        // Preferred snapshot: read after the frame, so both describe the same moment; it only describes
        // this step's screen while the step is still the last one and no newer press has happened.
        var snapshot: AXSnapshot?
        var postFrame = false
        if state?.steps.last?.id == stepId, state?.steps.count == count {
            snapshot = await screens.axSnapshot(udid: s.udid, bundleId: s.bundleId)
            if session != mine || state?.steps.count != count { snapshot = nil } else { postFrame = true }
        }
        if !postFrame { snapshot = fallback }
        // A retake without a snapshot would only swap the screenshot; keep the first capture.
        guard session == mine, !again || snapshot != nil else {
            try? FileManager.default.removeItem(at: out)
            return
        }
        // A failed capture can leave nothing or a partial file; only a non-empty image counts.
        let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: out)
            return
        }
        // The session may have ended (abort) while the capture ran; a retake also needs the
        // step to still be the last one, or the screenshot may show the next step's screen.
        guard session == mine, let idx = state?.steps.firstIndex(where: { $0.id == stepId }),
              !again || state?.steps.count == count else {
            try? FileManager.default.removeItem(at: out)
            return
        }
        // A retake replaces the first screenshot even when it did not settle (the existing retake rule).
        if again {
            guard (try? FileManager.default.replaceItemAt(url, withItemAt: out)) != nil else {
                try? FileManager.default.removeItem(at: out)
                return
            }
        }
        state?.steps[idx].screenshot = true
        onChange(state)
        if let snapshot { snapshots[stepId] = snapshot }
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
        // The session may have ended (abort) while the activity was read.
        guard session == mine, let idx = state?.steps.firstIndex(where: { $0.id == stepId }) else { return }
        let next = state?.steps.dropFirst(idx + 1).first
        let focused = next?.target ?? snapshot?.focus.map { AXMatch.target(forFocus: $0, in: snapshot?.nodes ?? []) }
        // A settle the next press cut short ended at that press.
        let screen = StepScreen(snapshot: snapshot, focused: focused, requests: activity.requests, events: activity.events,
                                settledAt: settledAt[stepId].map { min($0, end) })
        guard (try? store.saveStepScreen(screen, bundleId: s.bundleId, testId: s.testId, stepId: stepId)) != nil else { return }
        state?.steps[idx].screen = true
        onChange(state)
    }
}

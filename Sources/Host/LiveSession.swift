import Foundation
import Hummingbird
import UITest

struct LiveState: Codable, Sendable, Equatable, ResponseEncodable {
    enum Status: String, Codable { case idle, starting, ready, failed }
    var status: Status
    var udid, bundleId: String?
    /// The test whose mocks and video the app runs with.
    var testId: String?
    /// The app is in a test's state, or was opened without SCOUT observing it: open it again before pressing.
    var needsOpen = false
    /// Of `failed`, or of an `idle` that nobody asked for.
    var reason: String?
}

enum LiveError: Error, Equatable {
    case starting, notOpen, needsOpen, pressing, remoteGone, noMockData

    var message: String {
        switch self {
        case .starting: return "SCOUT is still opening the app — try again when it is open"
        case .notOpen: return "No app is open — open one first"
        case .needsOpen: return "A test or a relaunch changed where the app is — open it again first"
        case .pressing: return "The last press isn't done yet"
        case .remoteGone: return LiveSession.noRemote
        case .noMockData: return Runner.noMockData
        }
    }
}

/// An app being opened by anyone but the session; `number` counts the launches on its Simulator.
struct LiveLaunch: Sendable { let udid, bundleId: String; let number: Int }

/// The app's screen as a script or an AI reads it.
struct LiveScreen: Codable, Sendable, ResponseEncodable {
    struct Player: Codable, Sendable {
        var status: String
        var position: Double
        var audio, subtitles: String?
    }
    var app: String
    /// False: the app did not answer; `texts` is then empty and means nothing.
    var answered: Bool
    var settled: Bool
    var focus: ScreenElement?
    var texts: [ScreenElement]
    /// How many more texts there were.
    var left: Int
    /// nil when the app has no player.
    var player: Player?
    var state: LiveState
    /// While recording.
    var recordedSteps: Int?
}

/// Owns the driver: keeps it open with one app between requests, and lends it to replays and lead-ins of that app.
/// Every other replay gets a driver of its own, started and stopped with it.
actor LiveSession: DriverFactory {
    typealias Remote = ReplayDriver & DriverStopping

    private let drivers: DriverFactory
    private let launcher: AppRelauncher
    private let store: TestStore
    private let signals: ScreenSource
    private let shots: Screenshotter
    private let settler: Settler
    private let recorder: PressRecorder?
    private let idleAfter: Duration
    /// Seconds a press waits for the screen, and for its step in a recording.
    private let pressLimit, stepLimit: Double
    /// Only for `openedAt`: presses wait by the wall clock.
    private let now: @Sendable () -> Double
    private let isBusy: @Sendable () async -> Bool
    private let onChange: @Sendable (LiveState) -> Void

    private(set) var state = LiveState(status: .idle)
    /// The open driver; only while `ready`. An `open` that is still at work holds its own.
    private var driver: Remote?
    /// A replay has `driver` now, and stops it when the session ended meanwhile.
    private var lent = false
    /// Changes when a session opens or ends; work under an old token stops its driver and changes nothing.
    private var token = 0
    /// When the last launch of the session's app ended.
    private var openedAt = 0.0
    private var idle: Task<Void, Never>?
    /// A press of this session is not answered yet.
    private var pressing = false
    /// Keys no driver has answered yet, those of ended sessions too, by Simulator.
    private var unanswered: [String: Int] = [:]
    /// The number of the latest launch on each Simulator, the session's own included; `launchEnded` raises it too.
    private var launches: [String: Int] = [:]
    /// How many of them have not ended. Any of them can bring its app to the front, so no press goes out meanwhile.
    private var inFlight: [String: Int] = [:]
    /// The key that this session's driver has not answered yet, and what became of it.
    private var call: Task<Error?, Never>?
    /// A press's wait for its screen; cancelled when the session ends or a replay takes the driver.
    private var settling: Task<Bool?, Never>?

    /// The inner factory starts one shared driver, so each start waits until the driver before it has stopped.
    private var slotTaken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(drivers: DriverFactory, launcher: AppRelauncher, store: TestStore, signals: ScreenSource, shots: Screenshotter,
         idleAfter: Duration = .seconds(600), recorder: PressRecorder? = nil, pressLimit: Double = 10, stepLimit: Double = 2,
         now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
         match: @escaping @Sendable (URL, URL) -> Bool = Snapshot.framesMatch,
         isBusy: @escaping @Sendable () async -> Bool = { false },
         onChange: @escaping @Sendable (LiveState) -> Void) {
        self.drivers = drivers; self.launcher = launcher; self.store = store; self.signals = signals; self.shots = shots
        self.settler = Settler(signals: signals, shots: shots, match: match)
        self.recorder = recorder; self.pressLimit = pressLimit; self.stepLimit = stepLimit
        self.now = now; self.idleAfter = idleAfter; self.isBusy = isBusy; self.onChange = onChange
    }

    /// Returns at once with `.starting`; `.ready` once the app is connected. Throws `.starting` while one is starting,
    /// `.noMockData` when the test mocks endpoints but holds no data for them.
    func open(udid: String, bundleId: String, test: UITestCase?, firebaseDebug: Bool) throws {
        guard state.status != .starting else { throw LiveError.starting }
        var dataFile: URL?
        if let test, test.settings?.mockEndpoints.isEmpty == false {
            dataFile = try store.writeServed(test)
            guard dataFile != nil else { throw LiveError.noMockData }
        }
        let same = isOpen(udid, bundleId)
        let unanswered = same ? call : nil
        let old = detach()
        let t = token
        set(LiveState(status: .starting, udid: udid, bundleId: bundleId, testId: test?.id))
        Task {
            // The key was meant for the app as it was: the driver answers it before the app opens again.
            let failed = await unanswered?.value is LiveError
            await finishOpen(t, old: old, keepOld: same && !failed, udid: udid, bundleId: bundleId,
                             firebaseDebug: firebaseDebug, testId: test?.id, dataFile: dataFile, player: test?.settings?.player)
        }
    }

    private func finishOpen(_ t: Int, old: Remote?, keepOld: Bool, udid: String, bundleId: String, firebaseDebug: Bool,
                            testId: String?, dataFile: URL?, player: PlayerSettings?) async {
        var remote = old
        var launch = 0
        if let old {
            let keep = keepOld ? await old.isAlive : false
            if !keep {
                await discard(old).value
                remote = nil
            }
        }
        do {
            if remote == nil { remote = try await startDriver(udid: udid, bundleId: bundleId, for: t) }
            if t == token {
                launch = beginLaunch(udid)
                defer { inFlight[udid]! -= 1 }
                // What launches did before this one is past; what they do from here on stays in the state.
                opened(testId: testId)
                try await launcher.relaunch(udid: udid, bundleId: bundleId, firebaseDebug: firebaseDebug, dataFile: dataFile,
                                            recordBodies: false, player: player, readPlayer: true)
            }
        } catch {
            if t == token {
                state.reason = remote == nil ? Runner.driverStartMessage(error) : Runner.launchMessage(error)
                state.status = .failed
                onChange(state)
            }
            if let remote { discard(remote) }
            return
        }
        guard t == token else {
            if let remote { discard(remote) }
            return
        }
        driver = remote
        openedAt = now()
        state.needsOpen = state.needsOpen || launch != launches[udid]
        state.status = .ready
        onChange(state)
        restartIdle()
    }

    /// Ends the session at once and returns the driver's stop, which can take half a minute; a start that follows waits
    /// for it. nil when a replay still has the driver or a start is at work: those stop it when they are done.
    @discardableResult
    func close() -> Task<Void, Never>? {
        end(reason: nil)
    }

    /// The open driver when the session is on this app; otherwise a new one, after ending a session on something else.
    func start(udid: String, bundleId: String) async throws -> ReplayDriver & DriverStopping {
        if state.status == .starting { throw LiveError.starting }
        if let driver {
            guard !lent else { throw RunnerError.busy }
            if isOpen(udid, bundleId) {
                // A key must not land in the app the replay opens.
                if let call {
                    _ = await call.value
                    return try await start(udid: udid, bundleId: bundleId)
                }
                let t = token
                // Before the wait, so that a session ending during it leaves the driver to this replay.
                lent = true
                settling?.cancel()
                if await driver.isAlive { return LentDriver(driver: driver, owner: self, token: t) }
                if t == token {
                    lent = false
                    await end(reason: Self.noRemote)?.value
                } else {
                    await discard(driver).value
                }
            } else {
                await end(reason: Self.otherApp)?.value
            }
            // A session may have opened during the waits, and it would keep the slot: look again.
            return try await start(udid: udid, bundleId: bundleId)
        }
        return LentDriver(driver: try await startDriver(udid: udid, bundleId: bundleId), owner: self, token: nil)
    }

    /// Throws `.pressing` while a key is on its way to the Simulator: it could land in an app that opens now.
    func checkAnswered(udid: String) throws {
        if unanswered[udid, default: 0] > 0 { throw LiveError.pressing }
    }

    /// Asked right before anyone but the session opens an app; throws as `checkAnswered`. Presses on the Simulator are
    /// refused until `launchEnded` or `recordingBegan` gets what this returns: every path must end it, also a failed one.
    func willLaunch(udid: String, bundleId: String) throws -> LiveLaunch {
        try checkAnswered(udid: udid)
        let launch = LiveLaunch(udid: udid, bundleId: bundleId, number: beginLaunch(udid))
        guard state.udid == udid, state.status == .starting || state.status == .ready else { return launch }
        if state.bundleId == bundleId { settling?.cancel() } else { end(reason: Self.otherOpened) }
        return launch
    }

    /// The app was opened to record it, with the mocks and video of `testId`, or of no test. When another launch began
    /// after this one, nobody knows which of them the app in front is from.
    func recordingBegan(_ launch: LiveLaunch, testId: String?) {
        ended(launch, opened: true) {
            if launch.number == launches[launch.udid] { opened(testId: testId) } else { needOpen() }
        }
        guard state.status == .ready else { return }
        if state.udid == launch.udid { restartIdle() } else { end(reason: Self.otherApp) }
    }

    /// Any other launch, or a recording's that failed. Also when it opened the session's app it has to be opened again:
    /// SCOUT doesn't observe an app that the page opened.
    func launchEnded(_ launch: LiveLaunch, opened: Bool) {
        // Counts as one more launch, so that a recording's that is still at work doesn't take the app for its own.
        launches[launch.udid]! += 1
        ended(launch, opened: opened) { needOpen() }
    }

    /// `own` runs when it was the session's app.
    private func ended(_ launch: LiveLaunch, opened: Bool, own: () -> Void) {
        inFlight[launch.udid]! -= 1
        guard state.udid == launch.udid, state.status == .starting || state.status == .ready else { return }
        if state.bundleId == launch.bundleId {
            openedAt = now()
            own()
        } else if opened {
            // Its launch began before the session, or it would have ended it then.
            end(reason: Self.otherOpened)
        } else {
            // It may be in front all the same.
            needOpen()
        }
    }

    /// Returns the launch's number.
    private func beginLaunch(_ udid: String) -> Int {
        inFlight[udid, default: 0] += 1
        launches[udid, default: 0] += 1
        return launches[udid]!
    }

    // MARK: Press and read

    /// Presses the key and answers the screen it led to, settled or not, in about `pressLimit`. `onSend` is called right
    /// before the key goes out: what is thrown after that says nothing about whether the app got it.
    func press(_ key: RemoteKey, onSend: @Sendable () -> Void = {}) async throws -> LiveScreen {
        let t = token
        try checkPressable(t)
        guard !pressing else { throw LiveError.pressing }
        guard let driver, let udid = state.udid, let bundleId = state.bundleId else { throw LiveError.notOpen }
        pressing = true
        // A session opened since has a flag of its own.
        defer { if t == token { pressing = false } }
        restartIdle()
        let steps: Int?
        do {
            unanswered[udid, default: 0] += 1
            defer { unanswered[udid, default: 0] -= 1 }
            steps = await recorder?.recordedSteps(udid: udid, bundleId: bundleId)
            try checkPressable(t)
            onSend()
            let call = Task { await send(key, with: driver, t) }
            self.call = call
            if let error = await value(of: call) { throw error }
        }
        try checkPressable(t)
        let wait = Task { await settle(udid: udid, bundleId: bundleId, recorded: steps) }
        settling = wait
        let settled = await value(of: wait)
        try Task.checkCancellation()
        try checkPressable(t)
        let screen = try await read(t, udid: udid, bundleId: bundleId, settled: settled)
        try checkPressable(t)
        return screen
    }

    /// Returns what the press throws; nil when the driver pressed the key. A dead driver has ended the session by then.
    private func send(_ key: RemoteKey, with driver: Remote, _ t: Int) async -> Error? {
        defer { if t == token { call = nil } }
        do {
            _ = try await driver.press(key)
            return nil
        } catch let e as CancellationError {
            // The caller went away, not the remote.
            return e
        } catch {
            guard t == token else { return LiveError.notOpen }
            remoteGone()
            return LiveError.remoteGone
        }
    }

    /// The value of `task`, which is cancelled with the caller.
    private func value<T: Sendable>(of task: Task<T, Never>) async -> T {
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// The screen as it is now; `settled` says whether the app looks idle and shows something, without comparing frames.
    /// Never while a replay has the app or it is being opened.
    func screen() async throws -> LiveScreen {
        let t = token
        try checkOpen()
        guard let udid = state.udid, let bundleId = state.bundleId else { throw LiveError.notOpen }
        let idle = await settler.gateClear(udid: udid, bundleId: bundleId, after: 0, settings: settings(bundleId))
        return try await read(t, udid: udid, bundleId: bundleId, settled: idle)
    }

    /// A small JPEG of the screen.
    func screenshot() async throws -> Data {
        let t = token
        try checkOpen()
        guard let udid = state.udid else { throw LiveError.notOpen }
        let png = Settler.scratchRoot.appendingPathComponent("scout-live-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        try FileManager.default.createDirectory(at: Settler.scratchRoot, withIntermediateDirectories: true)
        try await shots.capture(udid: udid, to: png)
        guard t == token else { throw LiveError.notOpen }
        guard let jpeg = ReportImage.jpeg(png: png) else { throw CocoaError(.fileReadCorruptFile) }
        return jpeg
    }

    private func checkOpen() throws {
        guard state.status != .starting else { throw LiveError.starting }
        guard state.status == .ready else { throw LiveError.notOpen }
    }

    /// Asked again after each wait of a press.
    private func checkPressable(_ t: Int) throws {
        guard t == token else { throw LiveError.notOpen }
        try checkOpen()
        guard !lent else { throw RunnerError.busy }
        if let udid = state.udid, inFlight[udid, default: 0] > 0 { throw LiveError.starting }
        guard !state.needsOpen else { throw LiveError.needsOpen }
    }

    private func remoteGone() {
        let old = detach()
        var s = state
        s.status = .failed
        s.reason = Self.noRemote
        set(s)
        // Not waited for: a dead driver can take half a minute to stop.
        if let old { discard(old) }
    }

    private func settings(_ bundleId: String) -> TestSettings {
        state.testId.flatMap { try? store.load(bundleId: bundleId, id: $0) }?.settings ?? TestSettings()
    }

    /// Waits for the screen after a press made now. False when it did not settle; nil when the app does not answer.
    /// `steps`: how many the recording had before the press.
    private func settle(udid: String, bundleId: String, recorded steps: Int?) async -> Bool? {
        let pressed = Date().timeIntervalSince1970, deadline = pressed + pressLimit
        // Early enough that an app that has left the screen is known to be gone by the deadline.
        let askAt = pressed + pressLimit * 0.7
        let signals = signals
        let answers: @Sendable () async -> Bool = { await signals.axSnapshot(udid: udid, bundleId: bundleId) != nil }

        if let steps, let recorder {
            // The recording captures the step itself; a second settle would compete with it.
            for end in [pressed + stepLimit, askAt, deadline] {
                let timeout = Duration.seconds(max(0, end - Date().timeIntervalSince1970))
                if let settled = await recorder.waitForStep(after: steps, timeout: timeout) {
                    guard settled, await isStillBlank(udid: udid, bundleId: bundleId) else { return settled }
                    // The step has its screenshot; what comes on the screen is waited for below.
                    break
                }
                // The press was not recorded, or the recording has ended.
                guard let now = await recorder.recordedSteps(udid: udid, bundleId: bundleId), now > steps else { break }
                if end == askAt, !(await answers()) { return nil }
                if end == deadline { return false }
            }
        }
        let check = AnswerCheck(at: askAt, answers: answers)
        while true {
            // Not settled once the deadline has passed or the wait is cancelled.
            let result = await settler.settledFrame(udid: udid, bundleId: bundleId, to: nil, after: pressed, deadline: deadline,
                                                    settings: settings(bundleId), isStopped: { await check.isGone() })
            if await check.gone { return nil }
            guard result.settled, await isStillBlank(udid: udid, bundleId: bundleId) else { return result.settled }
        }
    }

    /// Seconds after an open in which a blank screen may be one that is not up yet.
    private static let blankFor = 10.0

    /// Whether the app was opened just now and shows nothing: work SCOUT can't see lets it look idle by then, and a
    /// launch screen that stands still matches itself.
    private func isStillBlank(_ snapshot: AXSnapshot, player: LiveScreen.Player?) -> Bool {
        now() - openedAt < Self.blankFor && player == nil && snapshot.focus == nil && ScreenText.elements(snapshot).items.isEmpty
    }

    private func isStillBlank(udid: String, bundleId: String) async -> Bool {
        guard now() - openedAt < Self.blankFor, let snapshot = await signals.axSnapshot(udid: udid, bundleId: bundleId) else {
            return false
        }
        return isStillBlank(snapshot, player: await player(udid: udid, bundleId: bundleId))
    }

    /// The app's player now; nil when it has none.
    private func player(udid: String, bundleId: String) async -> LiveScreen.Player? {
        let now = Date().timeIntervalSince1970
        guard case .window(let w) = await signals.playerReading(udid: udid, bundleId: bundleId, from: now - 1, to: now),
              let p = w.current?.state else { return nil }
        return .init(status: p.status.rawValue, position: p.position, audio: p.audio?.name, subtitles: p.subtitle?.name)
    }

    /// `settled` nil: the app is known not to answer.
    private func read(_ t: Int, udid: String, bundleId: String, settled: Bool?) async throws -> LiveScreen {
        let snapshot = settled == nil ? nil : await signals.axSnapshot(udid: udid, bundleId: bundleId)
        let player = snapshot == nil ? nil : await player(udid: udid, bundleId: bundleId)
        let steps = await recorder?.recordedSteps(udid: udid, bundleId: bundleId)
        guard t == token else { throw LiveError.notOpen }
        let (texts, left) = snapshot.map { ScreenText.elements($0) } ?? ([], 0)
        let focus = texts.first(where: \.focused) ?? snapshot.flatMap { ScreenText.focus($0) }.map {
            ScreenElement(text: $0.label ?? "", identifier: $0.identifier, kind: "other", focused: true, element: $0)
        }
        let blank = snapshot.map { isStillBlank($0, player: player) } ?? true
        let inUse = lent || inFlight[udid, default: 0] > 0
        return LiveScreen(app: bundleId, answered: snapshot != nil, settled: settled == true && !blank && !inUse,
                          focus: focus, texts: texts, left: left, player: player, state: state, recordedSteps: steps)
    }

    // MARK: Session

    private static let otherOpened = "Another app was opened"
    private static let otherApp = "Another app was played or recorded"
    fileprivate static let noRemote = "The remote stopped answering — open the app again"

    private func isOpen(_ udid: String, _ bundleId: String) -> Bool {
        state.udid == udid && state.bundleId == bundleId
    }

    private func opened(testId: String?) {
        var s = state
        s.needsOpen = false
        s.testId = testId
        set(s)
    }

    private func needOpen() {
        var s = state
        s.needsOpen = true
        set(s)
    }

    private func set(_ s: LiveState) {
        guard s != state else { return }
        state = s
        onChange(s)
    }

    /// Returns the driver's stop; nil when the session had none to stop.
    @discardableResult
    private func end(reason: String?) -> Task<Void, Never>? {
        let old = detach()
        set(LiveState(status: .idle, reason: reason))
        return old.map { discard($0) }
    }

    /// Makes all work of the session old. Returns the driver, which is now the caller's; nil while a replay has it.
    private func detach() -> Remote? {
        defer { driver = nil; lent = false; pressing = false; call = nil; settling = nil }
        token += 1
        settling?.cancel()
        idle?.cancel()
        idle = nil
        return lent ? nil : driver
    }

    fileprivate func returned(_ remote: Remote, token t: Int?) async {
        guard t == token else { return await discard(remote).value }
        lent = false
        needOpen()
        restartIdle()
    }

    private func restartIdle() {
        idle?.cancel()
        let t = token
        idle = Task { [weak self, idleAfter] in
            do { try await Task.sleep(for: idleAfter) } catch { return }
            await self?.idleEnded(t)
        }
    }

    private func idleEnded(_ t: Int) async {
        let busy = await isBusy()
        // Cancelled: something restarted the timer during the wait.
        guard t == token, !Task.isCancelled else { return }
        if busy || lent || pressing { return restartIdle() }
        end(reason: "Closed after 10 minutes without a press")
    }

    // MARK: Driver

    /// `t` is the token of the session it is for; it starts nothing once that is old.
    private func startDriver(udid: String, bundleId: String, for t: Int? = nil) async throws -> Remote {
        await takeSlot()
        do {
            if let t, t != token { throw CancellationError() }
            return try await drivers.start(udid: udid, bundleId: bundleId)
        } catch {
            freeSlot()
            throw error
        }
    }

    /// In a task of its own: the driver's stop waits with sleeps, which end at once in a cancelled task, and a request's
    /// can be cancelled.
    @discardableResult
    private func discard(_ remote: Remote) -> Task<Void, Never> {
        Task {
            await remote.stop()
            freeSlot()
        }
    }

    private func takeSlot() async {
        guard slotTaken else { slotTaken = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Hands the slot to the first that waits.
    private func freeSlot() {
        if waiting.isEmpty { slotTaken = false } else { waiting.removeFirst().resume() }
    }
}

/// Asks an app that is not settled at `at` whether it answers at all: in the background it never does.
private actor AnswerCheck {
    private let at: Double
    private let answers: @Sendable () async -> Bool
    private var asked = false
    private(set) var gone = false

    init(at: Double, answers: @escaping @Sendable () async -> Bool) { self.at = at; self.answers = answers }

    func isGone() async -> Bool {
        guard !asked, Date().timeIntervalSince1970 >= at else { return gone }
        asked = true
        gone = !(await answers())
        return gone
    }
}

/// A driver as a replay gets it from `LiveSession`; its `stop` gives it back.
private struct LentDriver: ReplayDriver, DriverStopping {
    let driver: LiveSession.Remote
    let owner: LiveSession
    /// Of the session that lent it; nil for a driver started for this replay alone.
    let token: Int?

    func press(_ key: RemoteKey) async throws -> Int { try await driver.press(key) }
    func stop() async { await owner.returned(driver, token: token) }
    var isAlive: Bool { get async { await driver.isAlive } }
}

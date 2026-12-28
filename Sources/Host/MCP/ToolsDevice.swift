import Foundation
import UITest

/// What the tools of one `scout mcp` share.
struct ToolContext: Sendable {
    let scout: ScoutClient
    let confirmations = Confirmations()
    let opening = Opening()
    let edits = EditLock()
    let queue = LastQueue()
    /// A call answers within this, done or not: some clients give up after a minute.
    var limit = Duration.seconds(45)
    var poll = Duration.milliseconds(500)
}

/// The app that open_app opens. The work goes on when the call that began it has answered.
actor Opening {
    struct Opened { var text: String; var hasScreen: Bool }
    enum State { case none, working(String), opened(Opened) }

    private var app = "", what = ""
    /// Why it can take long; empty on iOS, which has no remote.
    private(set) var note = ""
    private var task: Task<Void, Never>?
    /// Until a call has told it.
    private var result: Result<Opened, Error>?
    /// A failure that no call has told, and whose place another opening or a close has taken.
    private var untold: String?
    private var number = 0
    /// The test whose recording opens the app, as it was before.
    struct Recording { var test: String; var steps: [String]; var isNew: Bool }
    private var recording: Recording?

    func begin(_ app: String, _ what: String, hasRemote: Bool, _ work: @escaping @Sendable () async throws -> Opened) throws {
        try checkIdle()
        keepFailure()
        self.app = app; self.what = what
        note = hasRemote ? " The first time, SCOUT builds its remote, which can take minutes." : ""
        result = nil
        recording = nil
        number += 1
        task = Task { [number] in
            do { finish(number, .success(try await work())) } catch { finish(number, .failure(error)) }
        }
    }

    /// Throws while an opening is at work.
    func checkIdle() throws {
        if task != nil, result == nil { throw MCPToolError(message: "SCOUT is still opening \(what) — call get_screen to wait for it") }
    }

    private func keepFailure() {
        guard case .failure(let error)? = result else { return }
        untold = "Opening \(what) failed before this: \((error as? MCPToolError)?.message ?? error.localizedDescription)"
    }

    /// For the start of the next answer, once.
    func takeUntold() -> String? {
        defer { untold = nil }
        return untold
    }

    private func finish(_ n: Int, _ r: Result<Opened, Error>) {
        guard n == number else { return }
        result = r
        // It records now, so there is no start to cancel any more.
        if case .success = r { recording = nil }
    }

    /// Waits until the app is open or `deadline`. Throws why it didn't open. An outcome is told once.
    func wait(until deadline: ContinuousClock.Instant, poll: Duration, call: MCPCall = MCPCall()) async throws -> State {
        var nextReport = ContinuousClock.now
        while true {
            if let result {
                self.result = nil
                task = nil
                return .opened(try result.get())
            }
            guard task != nil else { return .none }
            guard ContinuousClock.now < deadline else { return .working(what) }
            if ContinuousClock.now >= nextReport {
                nextReport += .seconds(5)
                await call.progress("Opening \(what).\(note)")
            }
            try await Task.sleep(for: poll)
        }
    }

    /// Another tool has used the app since it opened, so that it did is old news. A failure is still to be told: the tool
    /// may have used the app from before. One still at work goes on.
    func drop() {
        guard case .success? = result else { return }
        result = nil
        task = nil
    }

    /// Throws why the app didn't open, if that wasn't told yet.
    func checkFailure() throws {
        guard case .failure(let error)? = result else { return }
        result = nil
        task = nil
        throw error
    }

    func records(_ r: Recording) { recording = r }

    /// The recording that is still opening the app.
    var starting: Recording? { task != nil && result == nil ? recording : nil }

    /// Ends the opening for a recording that was stopped meanwhile. False when the app opened first.
    func cancel(_ r: Recording) -> Bool {
        guard recording?.test == r.test else { return false }
        if case .success? = result { return false }
        forget(app)
        return true
    }

    func forget(_ app: String) {
        guard app == self.app else { return }
        keepFailure()
        task?.cancel()
        task = nil
        result = nil
        number += 1
    }
}

extension MCPField {
    static let simulator = MCPField(name: "simulator", type: .string,
                                    description: "A Simulator's udid or name. Can be left out while only one is running.")
}

extension MCPTool {
    static func device(_ c: ToolContext) -> [MCPTool] {
        let group = "Simulators and the app"
        let app = MCPField(name: "app", type: .string, description: "The app's bundle id, from list_apps.", required: true)
        let step = [
            MCPField(name: "key", type: .oneOf(["up", "down", "left", "right", "select", "menu", "playPause"]),
                     description: "The key of the Apple TV remote. menu goes back.", required: true),
            MCPField(name: "times", type: .integer, description: "How many times, 1 if left out."),
            MCPField(name: "if_focus", type: .string, description: """
                Text or identifier that the focused element must contain, in any case, before the first of these presses. \
                Otherwise nothing more is pressed.
                """),
        ]
        return [
            MCPTool(name: "list_simulators", title: "List Simulators", group: group, description: """
                Lists the tvOS and iOS Simulators on this Mac, running ones first, with their udids. Start here, then call list_apps.
                """, input: [], readOnly: true) { _, _ in
                let all = try await c.scout.simulators()
                guard !all.isEmpty else { throw MCPToolError(message: "This Mac has no tvOS or iOS Simulators — add one in Xcode") }
                return MCPResult(text: (all.filter(\.isRunning) + all.filter { !$0.isRunning }).map(\.line).joined(separator: "\n"))
            },
            MCPTool(name: "list_apps", title: "List apps", group: group, description: """
                Lists the apps installed on a Simulator, then the builds for it found on this Mac, newest first. Use it to get \
                the bundle id, or the path of a build, that open_app needs.
                """, input: [.simulator], readOnly: true) { args, _ in
                MCPResult(text: try await c.apps(on: c.scout.simulator(try? args.string("simulator"))))
            },
            MCPTool(name: "open_app", title: "Open an app", group: group, description: """
                Opens an app through SCOUT, or opens it again from its start, so that its screen, requests and events can be read. \
                Answers its first screen and the address of SCOUT's page; then call press or get_screen. On iOS only requests, \
                events and storage are available.
                """, input: [
                    app, .simulator,
                    MCPField(name: "build", type: .string, description: "Full path of a build from list_apps, which is installed first."),
                    MCPField(name: "test", type: .string, description: """
                        Id or exact name of a test of this app: opens it with the test's mocked answers and video. tvOS only.
                        """),
                    .firebaseDebug,
                ]) { args, call in
                try await c.open(app: args.string("app"), simulator: try? args.string("simulator"), build: try? args.string("build"),
                                 test: try? args.string("test"), firebaseDebug: try? args.bool("firebase_debug"), call)
            },
            MCPTool(name: "close_app", title: "Close an app", group: group, description: """
                Closes an app and SCOUT's remote for it; without inputs, the one that open_app opened. open_app opens it again.
                """, input: [
                    MCPField(name: "app", type: .string, description: "Its bundle id. Can be left out for the app that is open in SCOUT."),
                    .simulator,
                ]) { args, _ in
                MCPResult(text: try await c.close(app: try? args.string("app"), simulator: try? args.string("simulator")))
            },
            MCPTool(name: "get_screen", title: "Read the screen", group: group, description: """
                Answers what the open tvOS app shows, as text: one line an element in reading order, its text in quotes, `> ` before \
                the focused one, its kind in [ ], its identifier in ( ), then the player. Also waits for an app that open_app is still opening.
                """, input: [], readOnly: true) { _, call in
                try await c.screen(until: .now + c.limit, call)
            },
            MCPTool(name: "screenshot", title: "Take a screenshot", group: group, description: """
                Answers an image of the open tvOS app. Use it for what text can't tell, such as layout and pictures; get_screen \
                is quicker for everything else.
                """, input: [], readOnly: true) { _, _ in
                do {
                    let image = try await c.scout.data("GET", "/api/live/screenshot")
                    await c.opening.drop()
                    return MCPResult(text: "The screen as it is now.", image: (image, "image/jpeg"))
                } catch { throw await c.advised(error) }
            },
            MCPTool(name: "press", title: "Press the remote", group: group, description: """
                Presses keys of the Apple TV remote in the app that open_app opened, waits for the screen after each, and answers \
                the last screen. It stops early when the screen doesn't settle, the app is gone or focus isn't where `if_focus` \
                expects, and says after how many presses.
                """, input: [
                    MCPField(name: "steps", type: .list(of: step), description: "The keys in order, at most 50 presses in all.", required: true),
                ]) { args, call in
                try await c.press(args.list("steps").map {
                    (try $0.string("key"), (try? $0.int("times")) ?? 1, try? $0.string("if_focus"))
                }, call)
            },
        ]
    }
}

// MARK: - Simulators and apps

extension Simulator {
    var isRunning: Bool { state == "Booted" }
    var isTV: Bool { runtime.hasPrefix("tvOS") }
    var label: String { "\(name) (\(runtime), \(udid))" }
    var line: String { "\(name), \(runtime), \(isRunning ? "running" : "not running"), udid \(udid)" }
}

extension ScoutClient {
    /// Those SCOUT can open apps on.
    func simulators() async throws -> [Simulator] {
        try await get("/api/simulators", as: Items<Simulator>.self).items
            .filter { $0.isTV || $0.runtime.hasPrefix("iOS") }
    }

    /// The one with this udid or name; without either, the only one that is running.
    func simulator(_ wanted: String?) async throws -> Simulator {
        let all = try await simulators()
        var found = all.filter { wanted == nil ? $0.isRunning : $0.udid.lowercased() == wanted?.lowercased() }
        if let wanted, found.isEmpty { found = all.filter { $0.name.lowercased() == wanted.lowercased() } }
        if found.count == 1 { return found[0] }
        if found.isEmpty {
            throw MCPToolError(message: wanted.map { "There is no Simulator “\($0)” — list_simulators shows them" }
                ?? "No Simulator is running — give one as `simulator`; list_simulators shows them")
        }
        throw MCPToolError(message: (wanted.map { "Several Simulators are called “\($0)”" } ?? "Several Simulators are running")
            + " — give the udid of one as `simulator`:\n" + found.map(\.line).joined(separator: "\n"))
    }

    func tests(of app: String) async throws -> [TestSummary] {
        try await get("/api/tests", ["bundleId": app], as: Items<TestSummary>.self).items
    }

    /// The test of `app` with this id or exact name.
    func test(_ wanted: String, of app: String) async throws -> TestSummary {
        try await test(wanted, in: tests(of: app), of: app)
    }

    /// The one of `all` with this id or exact name; `owner` is whose they are.
    nonisolated func test(_ wanted: String, in all: [TestSummary], of owner: String) throws -> TestSummary {
        let byId = all.filter { $0.id == wanted }, found = byId.isEmpty ? all.filter { $0.name == wanted } : byId
        if found.count == 1 { return found[0] }
        throw MCPToolError(message: found.isEmpty ? "“\(wanted)” isn't a test of \(owner) — list_tests shows them"
            : "Several tests are called “\(wanted)” — give the id of one:\n"
                + found.map { "\($0.id), \($0.stepCount) steps, \($0.bundleId)" }.joined(separator: "\n"))
    }

    func installedApps(on sim: Simulator) async throws -> [InstalledApp] {
        try await get("/api/simulators/\(sim.udid)/apps", as: Items<InstalledApp>.self).items
    }

    /// For routes whose answer says nothing.
    func post(_ path: String, _ body: some Encodable) async throws {
        _ = try await data("POST", path, body: try JSONEncoder().encode(body))
    }

    /// Opens a live session and returns once the app is connected.
    func openLive(_ r: LiveStartRequest, poll: Duration) async throws {
        var state: LiveState
        do { state = try await send("POST", "/api/live/start", body: r, as: LiveState.self) } catch { throw busy(error) ?? error }
        while state.status == .starting {
            try await Task.sleep(for: poll)
            state = try await get("/api/live", as: LiveState.self)
        }
        guard state.status == .ready, state.udid == r.udid, state.bundleId == r.bundleId else {
            throw MCPToolError(message: "\(r.bundleId) didn't open. \(state.reason ?? "Another app was opened, or this one closed"). "
                + "Call open_app again; list_apps shows the installed apps and the builds.")
        }
    }
}

/// `path` with its `~` written out. A relative one would count from wherever the AI client runs.
func fullPath(_ path: String, for input: String, like example: String) throws -> String {
    let full = (path as NSString).expandingTildeInPath
    guard full.hasPrefix("/") else { throw MCPToolError(message: "`\(input)` must be a full path, like \(example)") }
    return full
}

/// SCOUT's refusals during a recording or a test, with the tool that ends it; nil for any other error.
func busy(_ error: Error) -> MCPToolError? {
    switch (error as? MCPToolError)?.message {
    case Busy.recording: MCPToolError(message: "A recording is running, so this can't be done now — end it with stop_recording first")
    case "This test is being recorded — stop recording first":
        MCPToolError(message: "This test is being recorded, so it can't be changed now — end that with stop_recording first")
    case Busy.playing: MCPToolError(message: "A test is playing, so this can't be done now — wait for it or call stop_run")
    default: nil
    }
}

/// A time of the log or a build, on this Mac's clock.
func clock(_ ts: Double, _ format: String = "HH:mm:ss") -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = format
    return f.string(from: Date(timeIntervalSince1970: ts))
}

// MARK: - The app

extension ToolContext {
    var page: String { "http://127.0.0.1:\(scout.port)" }

    fileprivate func apps(on sim: Simulator) async throws -> String {
        var parts: [String] = []
        if sim.isRunning {
            let apps = try await scout.installedApps(on: sim).filter { !$0.bundleId.hasPrefix(DriverBuilder.bundleId) }
            parts.append(apps.isEmpty ? "No apps are installed on \(sim.label)." : "Installed on \(sim.label):\n"
                + apps.map { oneLine("\($0.bundleId), \($0.name) \($0.version)") }.joined(separator: "\n"))
        } else {
            parts.append("\(sim.label) isn't running, so its apps can't be listed. open_app starts it.")
        }
        let platform = sim.isTV ? "appletvsimulator" : "iphonesimulator"
        let builds = try await scout.get("/api/builds", as: Items<AppBuild>.self).items.filter { $0.configuration.hasSuffix(platform) }
        parts.append(builds.isEmpty ? "No builds for it were found on this Mac." : "Builds on this Mac:\n" + builds.map {
            oneLine("\($0.bundleId), \($0.name) \($0.version) (\($0.build)), \($0.configuration), \(clock($0.modified, "yyyy-MM-dd HH:mm")): \($0.path)")
        }.joined(separator: "\n"))
        return shorten(parts.joined(separator: "\n\n"))
    }

    fileprivate func open(app: String, simulator: String?, build: String?, test wanted: String?, firebaseDebug: Bool?,
                          _ call: MCPCall) async throws -> MCPResult {
        let deadline = ContinuousClock.now + limit
        let sim = try await scout.simulator(simulator)
        if !sim.isTV, wanted != nil { throw MCPToolError(message: "`test` works on tvOS only, and \(sim.label) isn't") }
        let build = try build.map { try fullPath($0, for: "build", like: "/Users/me/Example.app") }
        if let build {
            // Its own id wins over the one asked for, so check before it is installed.
            guard let id = Simctl.appInfo(at: build)?.bundleId else {
                throw MCPToolError(message: "\(build) isn't an app — list_apps shows the builds")
            }
            guard id == app else { throw MCPToolError(message: "That build is \(id), not \(app) — give its id as `app`") }
        } else if sim.isRunning, try await !scout.installedApps(on: sim).contains(where: { $0.bundleId == app }) {
            throw MCPToolError(message: "\(app) isn't installed on \(sim.label) — list_apps shows what is, and builds to give as `build`")
        }
        var test: TestSummary?
        if let wanted { test = try await scout.test(wanted, of: app) }
        let live = LiveStartRequest(udid: sim.udid, bundleId: app, testId: test?.id, firebaseDebug: firebaseDebug)
        let text = "Opened \(app) on \(sim.label)\(test.map { ", with the mocked answers and video of “\(oneLine($0.name))”" } ?? ""). "
            + "A person can watch at \(page)."
        try await opening.begin(app, "\(app) on \(sim.label)", hasRemote: sim.isTV) { [scout, poll] in
            if build != nil || !sim.isTV {
                // `live/start` refuses this by itself.
                guard try await scout.get("/api/run", as: RunNow.self).run == nil else {
                    throw busy(MCPToolError(message: Busy.playing))!
                }
                do {
                    try await scout.post("/api/launch", LaunchRequest(udid: sim.udid, bundleId: app, appPath: build, firebaseDebug: firebaseDebug))
                } catch let e as MCPToolError {
                    throw busy(e) ?? MCPToolError(message: "\(app) couldn't be \(build == nil ? "" : "installed or ")opened on \(sim.label): \(e.message) — "
                        + "list_apps shows the installed apps and the builds")
                }
            }
            guard sim.isTV else {
                return .init(text: text + " The remote and the screen work on tvOS only; list_requests, list_events and "
                    + "read_storage work here.", hasScreen: false)
            }
            try await scout.openLive(live, poll: poll)
            return .init(text: text, hasScreen: true)
        }
        return try await screen(until: deadline, call)
    }

    /// The screen, after the end of an opening that nobody was told of yet.
    func screen(until deadline: ContinuousClock.Instant, _ call: MCPCall) async throws -> MCPResult {
        switch try await opening.wait(until: deadline, poll: poll, call: call) {
        case .working(let what):
            return MCPResult(text: "Still opening \(what).\(await opening.note) "
                + "Call get_screen to go on waiting. A person can watch at \(page).")
        case .opened(let opened) where !opened.hasScreen:
            return MCPResult(text: opened.text)
        case .opened(let opened):
            // Nearly every app needs a moment for its first content.
            let until = min(deadline, .now + limit / 4)
            var s = try await readScreen()
            while !(s.answered && s.settled), ContinuousClock.now < until {
                try await Task.sleep(for: poll)
                s = try await readScreen()
            }
            return MCPResult(text: opened.text + "\n\n" + screenText(s, isNew: true))
        case .none:
            let s = try await readScreen()
            guard s.answered else { throw MCPToolError(message: lost(s)) }
            return MCPResult(text: screenText(s))
        }
    }

    fileprivate func close(app wanted: String?, simulator: String?) async throws -> String {
        let live = try await scout.get("/api/live", as: LiveState.self)
        let sim = try await scout.simulator(simulator ?? (wanted == nil || wanted == live.bundleId ? live.udid : nil))
        let open = live.udid == sim.udid ? live.bundleId : nil
        guard let app = wanted ?? open else {
            throw MCPToolError(message: "SCOUT has no app open on \(sim.label) — give its bundle id as `app`")
        }
        try await scout.checkNotPlaying(on: sim)
        // First: SCOUT refuses it during a recording, and then nothing may be closed.
        var closed = try await scout.terminate(app, on: sim)
        await opening.forget(app)
        if app == open {
            _ = try await scout.data("POST", "/api/live/stop")
            // It can have started since.
            if live.status == .starting, try await scout.terminate(app, on: sim) { closed = true }
        }
        return closed ? "Closed \(app) on \(sim.label)." : "\(app) wasn't running on \(sim.label)."
    }
}

extension ScoutClient {
    func isRunning(_ app: String, on sim: Simulator) async throws -> Bool {
        try await get("/api/simulators/\(sim.udid)/status", ["bundleId": app], as: AppStatus.self).running
    }

    /// False when it wasn't running. Asks SCOUT also then: only its refusal tells that a recording runs, and the app can
    /// have started since. simctl fails when there is nothing to close.
    func terminate(_ app: String, on sim: Simulator) async throws -> Bool {
        let wasRunning = try await isRunning(app, on: sim)
        do { try await post("/api/terminate", LaunchRequest(udid: sim.udid, bundleId: app)) } catch {
            if let busy = busy(error) { throw busy }
            if wasRunning { throw error }
            return false
        }
        return true
    }

    /// Changes nothing, unlike `terminate`, so it can be asked before a person is.
    func checkNotPlaying(on sim: Simulator) async throws {
        if try await get("/api/run", as: RunNow.self).run?.udid == sim.udid { throw busy(MCPToolError(message: Busy.playing))! }
    }
}

// MARK: - The screen and the remote

extension ToolContext {
    func readScreen() async throws -> LiveScreen {
        do { return try await scout.get("/api/live/screen", as: LiveScreen.self) } catch { throw await advised(error) }
    }

    /// An error of the live routes with why nothing is open, which they don't say, and what to call next.
    func advised(_ error: Error) async -> Error {
        guard let message = (error as? MCPToolError)?.message else { return error }
        switch message {
        case LiveError.starting.message:
            return MCPToolError(message: "SCOUT is still opening the app — call get_screen until it is open")
        case LiveError.notOpen.message:
            do {
                if case .working(let what) = try await opening.wait(until: .now, poll: poll) {
                    return MCPToolError(message: "SCOUT is still opening \(what) — call get_screen to wait for it")
                }
            } catch { return error }
            let reason = try? await scout.get("/api/live", as: LiveState.self).reason
            return MCPToolError(message: "No tvOS app is open\(reason.map { ": \($0)" } ?? "") — call open_app")
        case LiveError.needsOpen.message, LiveError.remoteGone.message:
            return MCPToolError(message: message + ", with open_app")
        default: return busy(error) ?? error
        }
    }

    fileprivate func lost(_ s: LiveScreen) -> String {
        "\(s.app) didn't answer: it isn't in front any more, or it hangs. Call open_app to open it again."
    }

    fileprivate func press(_ steps: [(key: String, times: Int, focus: String?)], _ call: MCPCall) async throws -> MCPResult {
        // Each first: the sum of any numbers could overflow.
        guard steps.allSatisfy({ (1...50).contains($0.times) }), case let total = steps.reduce(0, { $0 + $1.times }),
              (1...50).contains(total) else {
            throw MCPToolError(message: "`steps` must hold 1 to 50 presses in all; for more, call press again")
        }
        // A recording that couldn't start must not take these for its steps.
        try await opening.checkFailure()
        // Until it is done, a key would go to what was open before.
        try await opening.checkIdle()
        // One press can take 10 s, so none starts late.
        let end = ContinuousClock.now + limit * 3 / 4
        var done = 0
        var screen: LiveScreen?
        func stopped(_ why: String, _ screen: LiveScreen? = nil, isSure: Bool = true) -> String {
            (done == 0 ? (isSure ? "Nothing was pressed: " : "The first press failed: ") : "Stopped after \(done) of \(total) presses: ") + why
                + (screen.map { "\n\n" + screenText($0) } ?? "")
        }
        func failure(_ error: Error) async -> Error {
            var error = error, isSure = true
            if let message = (error as? MCPToolError)?.message {
                if message.hasSuffix(keyWasSent) { error = MCPToolError(message: String(message.dropLast(keyWasSent.count))) }
                isSure = !message.hasSuffix(keyWasSent) && !message.hasPrefix("SCOUT didn't answer POST")
            }
            let e = await advised(error)
            return (e as? MCPToolError).map {
                MCPToolError(message: stopped($0.message, isSure: isSure) + (isSure ? "" : ". The last press may have reached the app."))
            } ?? e
        }
        for step in steps {
            if let wanted = step.focus, !wanted.isEmpty {
                if screen == nil {
                    do { screen = try await scout.get("/api/live/screen", as: LiveScreen.self) } catch { throw await failure(error) }
                }
                let s = screen!, focus = s.focus
                guard s.answered else { throw MCPToolError(message: stopped(lost(s))) }
                func isOn(_ wanted: String) -> Bool {
                    [focus?.text, focus?.value, focus?.identifier].contains { $0?.range(of: wanted, options: .caseInsensitive) != nil }
                }
                guard isOn(wanted) || unquoted(wanted).map(isOn) == true else {
                    let place = focus.map { "on “\(oneLine($0.text.isEmpty ? $0.identifier ?? "" : $0.text))”" } ?? "nowhere"
                    throw MCPToolError(message: stopped("focus is \(place), not on “\(wanted)”.", s))
                }
            }
            for _ in 0..<step.times {
                guard ContinuousClock.now < end else {
                    return MCPResult(text: stopped("one call can't take longer. Call press again with the rest.", screen))
                }
                let s: LiveScreen
                do { s = try await scout.send("POST", "/api/live/press", body: LivePressRequest(key: step.key), as: LiveScreen.self) }
                catch { throw await failure(error) }
                done += 1
                await opening.drop()
                screen = s
                await call.progress("Pressed \(step.key) (\(done) of \(total))")
                guard s.answered else { throw MCPToolError(message: stopped(lost(s))) }
                guard s.settled || done == total else { throw MCPToolError(message: stopped("the screen didn't settle.", s)) }
            }
        }
        return MCPResult(text: "Pressed \(done == 1 ? "once" : "\(done) times").\n\n" + screenText(screen!))
    }
}

/// The screen as an AI reads it. `isNew`: the app was opened just now.
func screenText(_ s: LiveScreen, isNew: Bool = false) -> String {
    guard s.answered else { return "\(s.app) hasn't answered yet: it may still be opening. Call get_screen again." }
    var lines: [String] = []
    if s.texts.isEmpty, s.focus == nil {
        lines.append(s.settled ? "\(s.app) shows no text, and nothing has focus; screenshot shows what it looks like."
            : "\(s.app) shows nothing yet: it may still be opening. Call get_screen again.")
    } else {
        lines.append("\(s.app) shows:")
        if !s.settled {
            lines.append("(The screen is still changing\(isNew ? ", and the app may still be opening": ""). Call get_screen for how it ends.)")
        }
        if let focus = s.focus, !s.texts.contains(where: \.focused) { lines.append(elementText(focus)) }
        lines += s.texts.map(elementText)
        if s.focus == nil { lines.append("Nothing has focus.") }
    }
    if let p = s.player {
        lines.append(oneLine("Player: \(p.status) at \(String(format: "%.1f", p.position)) s" + (p.audio.map { ", audio \($0)" } ?? "")
            + (p.subtitles.map { ", subtitles \($0)" } ?? ", no subtitles")))
    }
    if s.left > 0 { lines.append("\(s.left) more text\(s.left == 1 ? " is" : "s are") left out.") }
    if let steps = s.recordedSteps { lines.append("Recording: \(steps) step\(steps == 1 ? "" : "s") so far.") }
    if s.state.needsOpen { lines.append("Keys can't be pressed now: a test or a relaunch changed where the app is. Call open_app first.") }
    return lines.joined(separator: "\n")
}

/// `> "Live" = "value" [button, selected] (tab_live)`
func elementText(_ e: ScreenElement) -> String {
    let kinds = (["text", "other"].contains(e.kind) ? [] : [e.kind]) + (e.selected ? ["selected"] : [])
    let parts = [e.text.isEmpty ? "(no text)" : "\"\(e.text)\"", e.value.map { "= \"\($0)\"" }, kinds.isEmpty ? nil : "[\(kinds.joined(separator: ", "))]",
                 e.identifier.map { "(\($0))" }]
    return (e.focused ? "> " : "") + oneLine(parts.compactMap { $0 }.joined(separator: " "))
}

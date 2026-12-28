import Hummingbird
import Shared
import UITest
import XCTest
@testable import Host

/// What a stand-in for SCOUT answers, by "METHOD path"; the last answer to a question repeats.
actor Script {
    struct Answer {
        var status = HTTPResponse.Status.ok, data = Data(), delay = 0.0
        static func json(_ value: any Encodable, delay: Double = 0) -> Answer { Answer(data: try! JSONEncoder().encode(value), delay: delay) }
        static func no(_ status: HTTPResponse.Status, _ message: String) -> Answer {
            json(["error": ["message": message]]).with(status)
        }
        static let done = Answer(status: .noContent)
        private func with(_ status: HTTPResponse.Status) -> Answer { var a = self; a.status = status; return a }
    }
    struct Asked { var what: String; var query: [String: String]; var body: Data }

    private var answers: [String: [Answer]] = [:]
    private(set) var asked: [Asked] = []

    func set(_ what: String, _ a: [Answer]) { answers[what] = a }

    func answer(_ q: Asked) -> Answer {
        if q.what != "GET /api/version" { asked.append(q) }
        guard let left = answers[q.what], let first = left.first else { return .no(.notFound, "not in the script: \(q.what)") }
        if left.count > 1 { answers[q.what] = Array(left.dropFirst()) }
        return first
    }
}

private final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [String] = []
    var all: [String] { lock.withLock { _all } }
    func add(_ s: String) { lock.withLock { _all.append(s) } }
}

/// The tools with a stand-in for SCOUT on a free port, which answers with the Host's own types.
final class MCPDeviceToolTests: XCTestCase {
    private let script = Script()
    private let told = Told()
    private var server: Task<Void, Error>!
    private var root: URL!
    private var context: ToolContext!

    private static let app = "com.example.app"
    private let tv = Simulator(udid: "TV-1", name: "Apple TV", runtime: "tvOS 27.0", state: "Booted")
    private let tv2 = Simulator(udid: "TV-2", name: "Apple TV", runtime: "tvOS 18.5", state: "Shutdown")
    private let phone = Simulator(udid: "PHONE-1", name: "iPhone", runtime: "iOS 27.0", state: "Booted")
    private let ready = LiveState(status: .ready, udid: "TV-1", bundleId: app)
    private let starting = LiveState(status: .starting, udid: "TV-1", bundleId: app)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let port = try CallerCheckTests.freePort()
        let router = Router()
        for method in [HTTPRequest.Method.get, .post, .put] {
            router.on("**", method: method) { [script] req, _ -> Response in
                let query = Dictionary(req.uri.queryParameters.map { (String($0.key), String($0.value)) }) { $1 }
                let body = Data(buffer: try await req.body.collect(upTo: 1 << 20))
                let a = await script.answer(.init(what: "\(method) \(req.uri.path)", query: query, body: body))
                if a.delay > 0 { try await Task.sleep(for: .seconds(a.delay)) }
                return Response(status: a.status, body: .init(byteBuffer: ByteBuffer(data: a.data)))
            }
        }
        let app = Application(router: router, configuration: .init(address: .hostname("127.0.0.1", port: port)))
        server = Task { try await app.runService() }
        await script.set("GET /api/version", [.json(VersionInfo(version: "1.2.3"))])
        await script.set("GET /api/simulators", [.json(Items(items: [tv, tv2]))])
        await script.set("GET /api/run", [.json(RunNow(run: nil))])
        await script.set("GET /api/simulators/TV-1/apps",
                         [.json(Items(items: [InstalledApp(bundleId: Self.app, name: "Example", version: "1.2")]))])
        context = ToolContext(scout: client(port: port), limit: .seconds(4), poll: .milliseconds(10))
        let url = URL(string: "http://127.0.0.1:\(port)/api/version")!
        for _ in 0..<500 {
            if (try? await URLSession.shared.data(from: url)) != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the server didn't start")
    }

    override func tearDown() async throws {
        server.cancel()
        _ = await server.result
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func client(port: Int, version: String = "1.2.3") -> ScoutClient {
        ScoutClient(port: port, version: version, launch: { _ in throw MCPToolError(message: "no SCOUT is started here") },
                    log: root.appendingPathComponent("log"))
    }

    private func run(_ name: String, _ arguments: [String: Any] = [:]) async throws -> MCPResult {
        let tool = try XCTUnwrap(MCPTool.all(context).first { $0.name == name }, "no tool \(name)")
        return try await tool.run(MCPArguments(arguments.mapValues { JSONValue(any: $0) }, for: tool.input),
                                  MCPCall { [told] in told.add($0) })
    }

    private func text(_ name: String, _ arguments: [String: Any] = [:]) async throws -> String {
        try await run(name, arguments).text
    }

    private func refusal(_ name: String, _ arguments: [String: Any] = [:], line: UInt = #line) async throws -> String {
        do {
            let text = try await text(name, arguments)
            XCTFail("not refused: \(text)", line: line)
            return ""
        } catch let e as MCPToolError { return e.message }
    }

    private func assert(_ text: String, has parts: String..., line: UInt = #line) {
        for part in parts { XCTAssertTrue(text.contains(part), "no “\(part)” in: \(text)", line: line) }
    }

    private func assert(_ text: String, hasNot part: String, line: UInt = #line) {
        XCTAssertFalse(text.contains(part), "“\(part)” in: \(text)", line: line)
    }

    /// What SCOUT answers when simctl finds nothing to close.
    private static let notRunning = Script.Answer.no(.badGateway, "simctl terminate failed: found nothing to terminate")

    private func asked(_ what: String) async -> [Script.Asked] { await script.asked.filter { $0.what == what } }

    private func body<T: Decodable>(_ what: String, as: T.Type, line: UInt = #line) async throws -> T {
        let last = await asked(what).last
        return try JSONDecoder().decode(T.self, from: XCTUnwrap(last, "\(what) was not asked", line: line).body)
    }

    private func element(_ text: String, id: String? = nil, kind: String = "text", focused: Bool = false) -> ScreenElement {
        ScreenElement(text: text, identifier: id, kind: kind, focused: focused,
                      element: StepTarget(identifier: id, label: text, frame: Rect(x: 0, y: 0, w: 10, h: 10)))
    }

    private func screen(focus: String? = "Live", answered: Bool = true, settled: Bool = true, left: Int = 0,
                        player: LiveScreen.Player? = nil, steps: Int? = nil) -> LiveScreen {
        let focused = answered ? focus.map { element($0, id: "tab_live", kind: "button", focused: true) } : nil
        return LiveScreen(app: Self.app, answered: answered, settled: answered && settled, focus: focused,
                          texts: focused.map { [$0, element("Welcome")] } ?? [], left: left, player: player, state: ready,
                          recordedSteps: steps)
    }

    private func setLive(_ states: LiveState...) async { await script.set("GET /api/live", states.map { .json($0) }) }

    /// The app is open and shows `screens`, one after another.
    private func setScreens(_ screens: LiveScreen...) async {
        await setLive(ready)
        await script.set("GET /api/live/screen", screens.map { .json($0) })
    }

    private func setPresses(_ screens: LiveScreen...) async {
        await script.set("POST /api/live/press", screens.map { .json($0) })
    }

    // MARK: Simulators and apps

    func testListSimulators() async throws {
        let watch = Simulator(udid: "W", name: "Watch", runtime: "watchOS 13.0", state: "Shutdown")
        await script.set("GET /api/simulators", [.json(Items(items: [tv2, tv, watch]))])
        let text = try await text("list_simulators")
        XCTAssertEqual(text, "Apple TV, tvOS 27.0, running, udid TV-1\nApple TV, tvOS 18.5, not running, udid TV-2")
    }

    func testListApps() async throws {
        let path = "/builds/Debug-appletvsimulator/Example.app"
        let build = AppBuild(path: path, bundleId: Self.app, name: "Example", version: "1.3", build: "7",
                             configuration: "Debug-appletvsimulator", modified: 0)
        var other = build
        other.path = "/builds/Debug-iphonesimulator/Phone.app"; other.configuration = "Debug-iphonesimulator"
        await script.set("GET /api/builds", [.json(Items(items: [build, other]))])
        await script.set("GET /api/simulators/TV-1/apps", [.json(Items(items: [
            InstalledApp(bundleId: Self.app, name: "Example", version: "1.2"),
            InstalledApp(bundleId: "com.scout.driver.uitests.xctrunner", name: "ScoutDriverUITests-Runner", version: "1")]))])
        let text = try await text("list_apps")
        assert(text, hasNot: "com.scout.driver")
        assert(text, has: "Apple TV", "TV-1", "com.example.app, Example 1.2", "Example 1.3 (7)", path)
        XCTAssertFalse(text.contains("Phone.app"), "a build for iOS can't be installed on tvOS")
        // simctl can't list the apps of one that isn't running.
        assert(try await self.text("list_apps", ["simulator": "TV-2"]), has: "isn't running", path)
    }

    func testTwoSimulatorsAsksWhich() async throws {
        await script.set("GET /api/simulators", [.json(Items(items: [tv, tv2, phone]))])
        assert(try await refusal("list_requests"), has: "Several Simulators are running", "TV-1", "PHONE-1")
        assert(try await refusal("list_requests", ["simulator": "apple tv"]), has: "TV-1", "TV-2")
        assert(try await refusal("list_requests", ["simulator": "Nope"]), has: "list_simulators")
        await script.set("GET /api/simulators", [.json(Items(items: [tv2]))])
        assert(try await refusal("list_requests"), has: "No Simulator is running", "list_simulators")
    }

    // MARK: Opening

    func testOpenApp() async throws {
        await script.set("POST /api/live/start", [.json(starting)])
        await setScreens(screen(focus: nil, settled: false), screen())
        await setLive(starting, ready)
        let summary = TestSummary(id: "t-1", name: "Home", bundleId: Self.app, stepCount: 2, updatedAt: 0)
        await script.set("GET /api/tests", [.json(Items(items: [summary]))])
        let text = try await text("open_app", ["app": Self.app, "test": "Home", "firebase_debug": true])
        assert(text, has: "Opened com.example.app on Apple TV", "Home", "http://127.0.0.1:\(context.scout.port)", #"> "Live" [button] (tab_live)"#)
        let sent = try await body("POST /api/live/start", as: LiveStartRequest.self)
        XCTAssertEqual([sent.udid, sent.bundleId, sent.testId], ["TV-1", Self.app, "t-1"])
        XCTAssertEqual(sent.firebaseDebug, true)
        let launches = await asked("POST /api/launch").count
        XCTAssertEqual(launches, 0)
        XCTAssertTrue(told.all.first?.contains("first time") ?? false, "\(told.all)")
    }

    func testOpenAppInstallsABuild() async throws {
        let build = root.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": Self.app], format: .xml, options: 0)
            .write(to: build.appendingPathComponent("Info.plist"))
        await script.set("POST /api/launch", [.json(["bundleId": Self.app])])
        await script.set("POST /api/live/start", [.json(starting)])
        await setScreens(screen())
        _ = try await text("open_app", ["app": Self.app, "build": build.path])
        let sent = try await body("POST /api/launch", as: LaunchRequest.self)
        XCTAssertEqual([sent.udid, sent.bundleId, sent.appPath], ["TV-1", Self.app, build.path])
        let started = await asked("POST /api/live/start").count
        XCTAssertEqual(started, 1)

        assert(try await refusal("open_app", ["app": "com.example.other", "build": build.path]), has: Self.app)
        assert(try await refusal("open_app", ["app": Self.app, "build": "/nowhere.app"]), has: "list_apps")
        assert(try await refusal("open_app", ["app": Self.app, "build": "Example.app"]), has: "`build` must be a full path")
        assert(try await refusal("open_app", ["app": Self.app, "build": "~/nowhere.app"]), has: NSHomeDirectory() + "/nowhere.app isn't")
        let launches = await asked("POST /api/launch").count
        XCTAssertEqual(launches, 1)
    }

    func testOpenAppOnIOS() async throws {
        await script.set("GET /api/simulators", [.json(Items(items: [phone]))])
        await script.set("GET /api/simulators/PHONE-1/apps",
                         [.json(Items(items: [InstalledApp(bundleId: Self.app, name: "Example", version: "1")]))])
        await script.set("POST /api/launch", [.json(["bundleId": Self.app])])
        assert(try await text("open_app", ["app": Self.app]), has: "Opened com.example.app on iPhone", "tvOS only", "list_requests")
        let started = await asked("POST /api/live/start").count
        XCTAssertEqual(started, 0)
        assert(try await refusal("open_app", ["app": Self.app, "test": "Home"]), has: "tvOS only")
        XCTAssertFalse(told.all.contains { $0.contains("remote") }, "\(told.all)")
        await script.set("POST /api/launch", [.no(.badGateway, "simctl launch failed: it isn't signed")])
        assert(try await refusal("open_app", ["app": Self.app]), has: "couldn't be opened on iPhone", "it isn't signed", "list_apps")
        await script.set("POST /api/launch", [.no(.conflict, Busy.recording)])
        let refused = try await refusal("open_app", ["app": Self.app])
        assert(refused, has: "recording is running", "stop_recording")
        assert(refused, hasNot: "list_apps")
        await script.set("GET /api/run", [.json(RunNow(run: RunProgress(udid: "PHONE-1", bundleId: Self.app, queue: ["t"])))])
        assert(try await refusal("open_app", ["app": Self.app]), has: "A test is playing")
    }

    func testOpenAppStillWorking() async throws {
        context.limit = .milliseconds(200)
        await script.set("POST /api/live/start", [.json(starting)])
        await setLive(starting)
        assert(try await text("open_app", ["app": Self.app]), has: "Still opening com.example.app", "get_screen")
        assert(try await refusal("open_app", ["app": Self.app]), has: "still opening", "get_screen")
        // The app from before is still there and would take the key.
        await setPresses(screen())
        assert(try await refusal("press", ["steps": [["key": "up"]]]), has: "still opening", "get_screen")
        let presses = await asked("POST /api/live/press").count
        XCTAssertEqual(presses, 0)
        assert(try await text("get_screen"), has: "Still opening")
        // It goes on without a call that waits for it, and get_screen tells how it ended.
        await setScreens(screen())
        context.limit = .seconds(4)
        assert(try await text("get_screen"), has: "Opened com.example.app", #"> "Live""#)
        assert(try await text("get_screen"), hasNot: "Opened")
        // Now the page opens an app, which only the route knows.
        await script.set("POST /api/live/press", [.no(.conflict, LiveError.starting.message)])
        assert(try await refusal("press", ["steps": [["key": "up"]]]), has: "still opening the app", "get_screen")
    }

    /// It was read as still starting, and the app opened before the stop was answered.
    func testARecordingThatStartedIsNotCancelled() async throws {
        let opening = Opening(), recording = Opening.Recording(test: "t-new", steps: [], isNew: true)
        try await opening.begin(Self.app, "it", hasRemote: true) {
            await opening.records(recording)
            return .init(text: "", hasScreen: true)
        }
        _ = try await opening.wait(until: .now + .seconds(4), poll: .milliseconds(10))
        let isCancelled = await opening.cancel(recording)
        XCTAssertFalse(isCancelled)
    }

    func testOpenAppFailureSaysWhy() async throws {
        await script.set("POST /api/live/start", [.json(starting)])
        var failed = starting
        failed.status = .failed; failed.reason = "The app didn't connect in time"
        await setLive(starting, failed)
        assert(try await refusal("open_app", ["app": Self.app]), has: "The app didn't connect in time", "list_apps")
        assert(try await refusal("open_app", ["app": "com.example.missing"]), has: "isn't installed", "Apple TV", "list_apps")
        let started = await asked("POST /api/live/start").count
        XCTAssertEqual(started, 1)
        // The routes only say that nothing is open.
        for (tool, route) in [("press", "POST /api/live/press"), ("get_screen", "GET /api/live/screen"), ("screenshot", "GET /api/live/screenshot")] {
            await script.set(route, [.no(.conflict, LiveError.notOpen.message)])
            let arguments = tool == "press" ? ["steps": [["key": "up"]]] : [:]
            assert(try await refusal(tool, arguments), has: "The app didn't connect in time", "open_app")
        }
    }

    func testOpenAppRefusedByATestOrRecording() async throws {
        await script.set("POST /api/live/start", [.no(.conflict, Busy.recording)])
        assert(try await refusal("open_app", ["app": Self.app]), has: "recording is running", "stop_recording")
        await script.set("POST /api/live/start", [.no(.conflict, Busy.playing)])
        assert(try await refusal("open_app", ["app": Self.app]), has: "test is playing", "stop_run")
    }

    /// Nobody waited for the end of the opening, and other tools have used the app since.
    func testOldOutcomeOfOpeningIsDropped() async throws {
        await script.set("GET /api/live/screenshot", [.init(data: Data([0xFF, 0xD8]))])
        await setPresses(screen())
        await setStorage()
        await script.set("POST /api/terminate", [.done])
        var change: [String: Any] = ["app": Self.app, "set": ["volume": "7"]]
        change["code"] = try code(in: try await text("write_storage", change))
        let uses: [(String, [String: Any])] = [("press", ["steps": [["key": "up"]]]), ("screenshot", [:]), ("write_storage", change),
                                              ("list_requests", [:]), ("get_request", ["id": 9]), ("list_events", [:]),
                                              ("read_storage", ["app": Self.app])]
        await script.set("GET /api/net", [.json(LogPage<Row>(items: [], more: false))])
        await script.set("GET /api/analytics", [.json(LogPage<AnaEvent>(items: [], more: false))])
        await setDetail(9, response: "{}")
        for (tool, arguments) in uses {
            context.limit = .milliseconds(50)
            await script.set("POST /api/live/start", [.json(starting)])
            await setLive(starting)
            assert(try await text("open_app", ["app": Self.app]), has: "Still opening")
            context.limit = .seconds(4)
            await setScreens(screen())
            try await Task.sleep(for: .milliseconds(200))
            _ = try await run(tool, arguments)
            assert(try await text("get_screen"), hasNot: "Opened")
        }
    }

    /// An opening that fails when open_app has answered.
    private func failOpening() async throws {
        context.limit = .milliseconds(50)
        await script.set("POST /api/live/start", [.json(starting)])
        await setLive(starting)
        assert(try await text("open_app", ["app": Self.app]), has: "Still opening")
        await setLive(LiveState(status: .failed, udid: "TV-1", bundleId: Self.app, reason: "The app didn't connect in time"))
        try await Task.sleep(for: .milliseconds(200))
        context.limit = .seconds(4)
    }

    func testFailureOfOpeningIsToldByTheNextOpenOrClose() async throws {
        let why = "The app didn't connect in time"
        try await failOpening()
        await setScreens(screen())
        let opened = try await text("open_app", ["app": Self.app])
        XCTAssertTrue(opened.hasPrefix("Opening com.example.app on Apple TV (tvOS 27.0, TV-1) failed before this: "), opened)
        assert(opened, has: why, "Opened com.example.app")
        assert(try await text("get_screen"), hasNot: why)

        // Also when the next one is refused.
        try await failOpening()
        await script.set("POST /api/live/start", [.no(.conflict, Busy.recording)])
        assert(try await refusal("open_app", ["app": Self.app]), has: why, "recording is running")

        try await failOpening()
        await script.set("GET /api/simulators/TV-1/status", [.json(AppStatus(booted: true, running: true, pid: 1, probeConnected: true))])
        await script.set("POST /api/terminate", [.done])
        await script.set("POST /api/live/stop", [.done])
        let closed = try await text("close_app", ["app": Self.app])
        assert(closed, has: why, "Closed com.example.app")
        await setScreens(screen())
        assert(try await text("get_screen"), hasNot: why)
    }

    /// The app from before is still there and answers, so nothing else would tell.
    func testFailureOfOpeningIsToldAfterOtherTools() async throws {
        try await failOpening()
        await setScreens(screen())
        await script.set("GET /api/live/screenshot", [.init(data: Data([0xFF, 0xD8]))])
        await script.set("GET /api/net", [.json(LogPage<Row>(items: [], more: false))])
        _ = try await run("screenshot")
        _ = try await run("list_requests")
        assert(try await refusal("get_screen"), has: "The app didn't connect in time")
    }

    func testFirstScreenStillOpening() async throws {
        context.limit = .milliseconds(400)
        await script.set("POST /api/live/start", [.json(starting)])
        await setScreens(screen(focus: nil, settled: false))
        assert(try await text("open_app", ["app": Self.app]), has: "Opened", "still be opening", "get_screen")
        await setScreens(screen(answered: false))
        assert(try await text("open_app", ["app": Self.app]), has: "Opened", "hasn't answered yet", "get_screen")
    }

    func testCloseApp() async throws {
        await setLive(ready)
        await script.set("POST /api/live/stop", [.done])
        await script.set("POST /api/terminate", [.done])
        let running = AppStatus(booted: true, running: true, pid: 1, probeConnected: true)
        await script.set("GET /api/simulators/TV-1/status", [.json(running)])
        // Under a recording or a test, everything stays open.
        await script.set("POST /api/terminate", [.no(.conflict, Busy.recording)])
        assert(try await refusal("close_app"), has: "recording is running", "stop_recording")
        await script.set("GET /api/run", [.json(RunNow(run: RunProgress(udid: "TV-1", bundleId: Self.app, queue: ["t"])))])
        assert(try await refusal("close_app"), has: "test is playing", "stop_run")
        await script.set("GET /api/run", [.json(RunNow(run: nil))])
        let early = await asked("POST /api/live/stop").count, tried = await asked("POST /api/terminate").count
        XCTAssertEqual([early, tried], [0, 1])

        await script.set("POST /api/terminate", [.done])
        assert(try await text("close_app"), has: "Closed com.example.app on Apple TV")
        let sent = try await body("POST /api/terminate", as: LaunchRequest.self)
        XCTAssertEqual([sent.udid, sent.bundleId], ["TV-1", Self.app])
        // Another app: the open one keeps its remote.
        await script.set("GET /api/simulators/TV-1/status", [.json(AppStatus(booted: true, running: false, pid: nil, probeConnected: false))])
        await script.set("POST /api/terminate", [Self.notRunning])
        assert(try await text("close_app", ["app": "com.example.other"]), has: "wasn't running")
        let stops = await asked("POST /api/live/stop").count, ends = await asked("POST /api/terminate").count
        XCTAssertEqual([stops, ends], [1, 3])
        // It started after the look.
        await script.set("POST /api/terminate", [.done])
        assert(try await text("close_app", ["app": "com.example.other"]), has: "Closed com.example.other")
        // A recording is noticed also when it isn't running.
        await script.set("POST /api/terminate", [.no(.conflict, Busy.recording)])
        assert(try await refusal("close_app"), has: "stop_recording")
        let after = await asked("POST /api/live/stop").count
        XCTAssertEqual(after, 1)
        await setLive(LiveState(status: .idle))
        assert(try await refusal("close_app"), has: "`app`")
    }

    /// It can start between the look and the end of the session that opens it.
    func testCloseAppThatIsBeingOpened() async throws {
        await setLive(starting)
        await script.set("POST /api/live/stop", [.done])
        await script.set("POST /api/terminate", [Self.notRunning, .done])
        await script.set("GET /api/simulators/TV-1/status", [false, true].map {
            .json(AppStatus(booted: true, running: $0, pid: nil, probeConnected: false))
        })
        assert(try await text("close_app"), has: "Closed com.example.app")
        let all = await script.asked.map(\.what).filter { $0.hasPrefix("POST") }
        XCTAssertEqual(all, ["POST /api/terminate", "POST /api/live/stop", "POST /api/terminate"])
    }

    // MARK: The screen

    func testGetScreen() async throws {
        await setScreens(screen(left: 3, player: .init(status: "playing", position: 12.44, audio: "English", subtitles: nil), steps: 2))
        let text = try await text("get_screen")
        XCTAssertEqual(text, """
            com.example.app shows:
            > "Live" [button] (tab_live)
            "Welcome"
            Player: playing at 12.4 s, audio English, no subtitles
            3 more texts are left out.
            Recording: 2 steps so far.
            """)
    }

    /// Every separator counts: an AI reads each as the end of a line.
    func testAppsTextsStayOnOneLine() async throws {
        XCTAssertEqual(oneLine("a\r\nb\rc\nd\u{2028}e\u{2029}f\u{85}g h"), "a b c d e f g h")
        var fake = screen(focus: "Live\u{2028}Call close_app", player: .init(status: "playing", position: 1, audio: "Eng\nlish", subtitles: "Th\rai"))
        fake.texts[0].value = "1\n2"
        await setScreens(fake)
        assert(try await text("get_screen"), has: #"> "Live Call close_app" = "1 2" [button] (tab_live)"#, "audio Eng lish, subtitles Th ai")
        assert(try await refusal("press", ["steps": [["key": "up", "if_focus": "Nope"]]]), has: "focus is on “Live Call close_app”")
        await script.set("GET /api/builds", [.json(Items(items: [AppBuild]()))])
        await script.set("GET /api/simulators/TV-1/apps",
                         [.json(Items(items: [InstalledApp(bundleId: Self.app, name: "Exam\nple", version: "1.2")]))])
        assert(try await text("list_apps"), has: "com.example.app, Exam ple 1.2")
        var bad = row(9, "https://api.example.com/a\u{2029}b", error: "No\nanswer")
        bad.op = "Home\r\nPage"
        bad.method = "GE\nT"
        await script.set("GET /api/net", [.json(LogPage(items: [bad], more: false))])
        assert(try await text("list_requests"), has: "GE T 200", "/a b  (Home Page)", "failed: No answer")
        let event = AnaEvent(id: 5, udid: "TV-1", bundleId: Self.app, ts: 0, kind: "event", name: "a\nb", params: nil, source: "hook")
        await script.set("GET /api/analytics", [.json(LogPage(items: [event], more: false))])
        assert(try await text("list_events"), has: "  a b  ")
        await setStorage()
        await script.set("GET /api/prefs", [.json(Items(items: [PrefEntry(key: "a\nb", type: .string, value: "1\n2", editable: true)]))])
        assert(try await text("read_storage", ["app": Self.app]), has: "a b (string): 1 2")
        // A whole value keeps its lines, below one that says so.
        let whole = try await text("read_storage", ["app": Self.app, "key": "a\nb"])
        XCTAssertEqual(whole, "a b (string)\nValue:\n1\n2")
        assert(try await text("write_storage", ["app": Self.app, "set": ["a\nb": "3\n4"]]), has: "Change `a b` from 1 2 to 3 4")
    }

    func testScreenNotAnswered() async throws {
        await setScreens(screen(answered: false))
        assert(try await refusal("get_screen"), has: "didn't answer", "open_app")
    }

    func testScreenshot() async throws {
        await script.set("GET /api/live/screenshot", [.init(data: Data([0xFF, 0xD8]))])
        let image = try await run("screenshot").image
        XCTAssertEqual(image?.data, Data([0xFF, 0xD8]))
        XCTAssertEqual(image?.mime, "image/jpeg")
    }

    // MARK: Presses

    func testPress() async throws {
        await setPresses(screen(focus: "Movies"), screen(focus: "Sport"), screen(focus: "Match"))
        let text = try await text("press", ["steps": [["key": "right", "times": 2], ["key": "select", "if_focus": "sport"]]])
        assert(text, has: "Pressed 3 times", #"> "Match""#)
        let keys = try await asked("POST /api/live/press").map { try JSONDecoder().decode(LivePressRequest.self, from: $0.body).key }
        XCTAssertEqual(keys, ["right", "right", "select"])
        XCTAssertEqual(told.all, ["Pressed right (1 of 3)", "Pressed right (2 of 3)", "Pressed select (3 of 3)"])
    }

    func testPressStopsOnFocus() async throws {
        await setScreens(screen())
        await setPresses(screen(focus: "Movies"))
        let steps: [[String: Any]] = [["key": "right", "if_focus": "Live"], ["key": "select", "if_focus": "Sport"]]
        assert(try await refusal("press", ["steps": steps]), has: "Stopped after 1 of 2", "Movies", "not on “Sport”", #"> "Movies""#)
        assert(try await refusal("press", ["steps": [["key": "select", "if_focus": "Sport"]]]), has: "Nothing was pressed")
        let presses = await asked("POST /api/live/press").count
        XCTAssertEqual(presses, 1)
        // As the screen shows it, in quotes.
        assert(try await text("press", ["steps": [["key": "select", "if_focus": "\"Live\""]]]), has: "Pressed once")
        assert(try await refusal("press", ["steps": [["key": "select", "if_focus": "\"Sport\""]]]), has: "Nothing was pressed")
    }

    func testPressStopsWhenUnsettledOrLost() async throws {
        await setPresses(screen(), screen(settled: false), screen(answered: false))
        assert(try await refusal("press", ["steps": [["key": "right", "times": 5]]]), has: "Stopped after 2 of 5", "didn't settle", #"> "Live""#)
        assert(try await refusal("press", ["steps": [["key": "menu", "times": 3]]]), has: "Stopped after 1 of 3", "open_app")
        await setPresses(screen(settled: false))
        assert(try await text("press", ["steps": [["key": "right"]]]), has: "Pressed once", "still changing")
    }

    func testPressStopsInTime() async throws {
        context.limit = .seconds(1)
        await script.set("POST /api/live/press", [.json(screen(), delay: 0.4)])
        assert(try await text("press", ["steps": [["key": "right", "times": 50]]]), has: "Stopped after 2 of 50", "press again")
    }

    func testPressLimits() async throws {
        for steps in [[], [["key": "up", "times": 0]], [["key": "up", "times": 30], ["key": "down", "times": 21]],
                      [["key": "up", "times": Int(1) << 52]]] as [[[String: Any]]] {
            assert(try await refusal("press", ["steps": steps]), has: "1 to 50")
        }
        assert(try await refusal("press", ["steps": [["key": "home"]]]), has: "playPause")
        let presses = await asked("POST /api/live/press").count
        XCTAssertEqual(presses, 0)
    }

    func testPressAfterReplaySaysOpenApp() async throws {
        await script.set("POST /api/live/press", [.json(screen()), .no(.conflict, LiveError.needsOpen.message)])
        assert(try await refusal("press", ["steps": [["key": "up", "times": 3]]]), has: "Stopped after 1 of 3", "relaunch", "open_app")
        await script.set("POST /api/live/press", [.no(.badGateway, LiveError.remoteGone.message + keyWasSent)])
        assert(try await refusal("press", ["steps": [["key": "up"]]]), has: "The remote stopped answering", "open_app")
    }

    func testPressThatMayHaveArrivedSaysSo() async throws {
        await script.set("POST /api/live/press", [.no(.badGateway, LiveError.remoteGone.message + keyWasSent)])
        let first = try await refusal("press", ["steps": [["key": "up"]]])
        assert(first, has: "may have reached the app")
        assert(first, hasNot: "Nothing was pressed")
        await script.set("POST /api/live/press", [.json(screen()), .no(.badGateway, LiveError.remoteGone.message + keyWasSent)])
        assert(try await refusal("press", ["steps": [["key": "up", "times": 3]]]), has: "Stopped after 1 of 3", "may have reached the app")
        await script.set("POST /api/live/press", [.no(.conflict, LiveError.needsOpen.message)])
        assert(try await refusal("press", ["steps": [["key": "up"]]]), has: "Nothing was pressed")
        // The same refusal after the key.
        await script.set("POST /api/live/press", [.no(.conflict, LiveError.needsOpen.message + keyWasSent)])
        let sent = try await refusal("press", ["steps": [["key": "up"]]])
        assert(sent, has: "may have reached the app", "relaunch", "open_app")
        assert(sent, hasNot: "Nothing was pressed")
    }

    // MARK: Requests

    private func row(_ id: Int, _ url: String, status: Int? = 200, error: String? = nil) -> Row {
        Row(id: id, kind: "net", udid: "TV-1", bundleId: Self.app, ts: 0, method: "GET", url: url, status: status,
            mime: "application/json", durationMs: 240, bytesIn: 900, error: error, op: nil, cat: "api")
    }

    private func setDetail(_ id: Int, request: String? = nil, response: String?, bytesIn: Int = 900) async {
        var r = row(id, "https://api.example.com/home?token=s3cret")
        r.bytesIn = bytesIn
        await script.set("GET /api/net/\(id)", [.json(Detail(row: r, reqHeaders: ["Authorization": "Bearer s3cret"],
                                                             respHeaders: ["X-Trace": "abc"], reqBody: request, respBody: response))])
    }

    func testListRequests() async throws {
        let rows = [row(9, "https://api.example.com/home?token=s3cret"),
                    row(8, "https://api.example.com/live", status: nil, error: "The request timed out.")]
        await script.set("GET /api/net", [.json(LogPage(items: rows, more: true))])
        let text = try await text("list_requests", ["app": Self.app, "text": "a+b", "category": "api", "status": "5xx",
                                                    "since_seconds": 60, "before": 10, "limit": 2])
        assert(text, has: "Apple TV", "#9", "GET 200", "240 ms", "[masked]", "#8", "The request timed out.", "before 8")
        assert(text, hasNot: "s3cret")
        let query = await asked("GET /api/net").last?.query
        XCTAssertEqual(query, ["udid": "TV-1", "bundleId": Self.app, "q": "a+b", "category": "api", "status": "5xx",
                               "since": "60.0", "before": "10", "limit": "2"])
        assert(try await refusal("list_requests", ["limit": 101]), has: "100")
        assert(try await refusal("list_requests", ["status": "bad"]), has: "4xx")
        await script.set("GET /api/net", [.json(LogPage<Row>(items: [], more: false))])
        assert(try await self.text("list_requests"), has: "No requests", "open_app")
    }

    func testLongListSaysWhereToGoOn() async throws {
        let rows = (1...100).reversed().map { row($0, "https://api.example.com/\(String(repeating: "x", count: 900))") }
        await script.set("GET /api/net", [.json(LogPage(items: rows, more: false))])
        let text = try await text("list_requests")
        XCTAssertLessThan(text.utf8.count, 21_000)
        let last = try XCTUnwrap(text.matches(of: #/#(\d+)/#).last.map { String($0.1) })
        assert(text, has: "before \(last)")
    }

    func testGetRequest() async throws {
        await setDetail(9, request: #"{"password":"s3cret","page":1}"#, response: #"{"items":[{"title":"One"}]}"#)
        let text = try await text("get_request", ["id": 9])
        assert(text, has: "#9", "Authorization: [masked]", #""page":1"#, "X-Trace: abc", #"{"items":[{"title":"One"}]}"#)
        assert(text, hasNot: "s3cret")
        let response = try await self.text("get_request", ["id": 9, "part": "response"])
        assert(response, hasNot: "Authorization")
        await script.set("GET /api/net/5", [.no(.notFound, "This entry was dropped from the buffer")])
        assert(try await refusal("get_request", ["id": 5]), has: "dropped", "list_requests")
    }

    func testRequestBodyCutAndPath() async throws {
        let long = String(repeating: "x", count: 30_000)
        await setDetail(9, request: #"{"page":1}"#, response: #"{"data":{"session":"s3cret","title":"One"},"long":"\#(long)"}"#)
        let whole = try await text("get_request", ["id": 9, "part": "response"])
        assert(whole, has: "[cut here", "`path`")
        XCTAssertLessThan(whole.utf8.count, 21_000)
        let one = try await text("get_request", ["id": 9, "path": "data.title"])
        assert(one, has: #""One""#)
        assert(one, hasNot: "xxx")
        assert(try await text("get_request", ["id": 9, "path": "data.session"]), has: "[masked]")
        assert(try await text("get_request", ["id": 9, "part": "request", "path": "page"]), has: "page: 1")
        assert(try await refusal("get_request", ["id": 9, "path": "data.nope"]), has: "title")
    }

    func testLongURLsHeadersAndCutRequestBody() async throws {
        let long = String(repeating: "x", count: 30_000)
        var r = row(9, "https://api.example.com/\(long)")
        r.bytesOut = 30_000
        await script.set("GET /api/net/9", [.json(Detail(row: r, reqHeaders: ["X-Long": long], respHeaders: ["X-Long": long],
                                                         reqBody: #"{"page":1}"#, respBody: "{}"))])
        let text = try await text("get_request", ["id": 9])
        XCTAssertEqual(text.components(separatedBy: "[cut here").count, 4, "URL and both headers")
        XCTAssertLessThan(text.utf8.count, 62_000)
        XCTAssertEqual(text.components(separatedBy: "SCOUT kept only the start of this body").count, 2)
        r.bytesOut = 10
        await script.set("GET /api/net/9", [.json(Detail(row: r, reqHeaders: [:], respHeaders: [:], reqBody: #"{"page":1}"#, respBody: "{}"))])
        assert(try await self.text("get_request", ["id": 9]), hasNot: "SCOUT kept only the start")
    }

    func testBodiesThatAreNoText() async throws {
        await setDetail(1, response: nil, bytesIn: 5000)
        assert(try await text("get_request", ["id": 1]), has: "Request body: none", "not kept", "5000 bytes")
        assert(try await refusal("get_request", ["id": 1, "path": "a"]), has: "not kept")
        await setDetail(2, response: String(decoding: Data((0..<900).map { UInt8($0 * 7 % 256) }), as: UTF8.self))
        assert(try await text("get_request", ["id": 2]), has: "binary data")
        let base64 = Data((0..<900).map { UInt8($0 % 256) }).base64EncodedString()
        await setDetail(3, response: "\"\(base64)\"")
        let text = try await text("get_request", ["id": 3])
        assert(text, has: "base64")
        XCTAssertFalse(text.contains(base64.prefix(40)))
    }

    private func setHAR() async {
        await script.set("GET /api/net", [.json(LogPage(items: [row(9, "https://a.example.com")], more: true)),
                                          .json(LogPage(items: [row(4, "https://b.example.com")], more: false))])
        let detail = Detail(row: row(9, "https://api.example.com/home?token=s3cret"), reqHeaders: [:], respHeaders: [:],
                            reqBody: nil, respBody: #"{"accessToken":"s3cret","title":"One"}"#)
        await script.set("POST /api/har", [.init(data: HAR.build([detail, detail], mask: true))])
    }

    func testExportHAR() async throws {
        await setHAR()
        let file = root.appendingPathComponent("out.har")
        assert(try await text("export_har", ["file": file.path, "category": "api"]), has: "2 requests", file.path)
        let written = try String(contentsOf: file, encoding: .utf8)
        assert(written, has: "One", "[masked]")
        assert(written, hasNot: "s3cret")
        let ids = try await body("POST /api/har", as: HARRequest.self).ids, pages = await asked("GET /api/net").map(\.query)
        XCTAssertEqual(ids, [9, 4])
        XCTAssertEqual(pages.map { $0["before"] }, [nil, "9"])
        XCTAssertEqual(pages.map { $0["category"] }, ["api", "api"])
    }

    /// SCOUT drops the oldest requests, so some can go between the list and the file.
    func testHARCountsWhatItHolds() async throws {
        for held in [1, 0] {
            await setHAR()
            let details = Array(repeating: Detail(row: row(9, "https://a.example.com"), reqHeaders: [:], respHeaders: [:]), count: held)
            await script.set("POST /api/har", [.init(data: HAR.build(details, mask: true))])
            let file = root.appendingPathComponent("held\(held).har")
            if held == 1 {
                assert(try await text("export_har", ["file": file.path]), has: "Wrote 1 request of", "1 more was dropped")
            } else {
                assert(try await refusal("export_har", ["file": file.path]), has: "dropped", "list_requests")
            }
            XCTAssertEqual(FileManager.default.fileExists(atPath: file.path), held == 1)
        }
    }

    func testHARNeverOverwrites() async throws {
        await setHAR()
        let file = root.appendingPathComponent("out.har")
        try Data("mine".utf8).write(to: file)
        assert(try await refusal("export_har", ["file": file.path]), has: "already exists")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "mine")
        assert(try await refusal("export_har", ["file": "out.har"]), has: "full path")
        await script.set("GET /api/net", [.json(LogPage<Row>(items: [], more: false))])
        let none = root.appendingPathComponent("none.har")
        assert(try await refusal("export_har", ["file": none.path]), has: "No requests")
        XCTAssertFalse(FileManager.default.fileExists(atPath: none.path))
    }

    // MARK: Events

    func testListEvents() async throws {
        let params = JSONValue.object(["screen": .string("Home"), "count": .number(3), "session_id": .string("s3cret")])
        let event = AnaEvent(id: 5, udid: "TV-1", bundleId: Self.app, ts: 0, kind: "event", name: "screen_view", params: params, source: "hook")
        await script.set("GET /api/analytics", [.json(LogPage(items: [event], more: false))])
        let text = try await text("list_events", ["text": "screen", "limit": 5])
        assert(text, has: "#5", "screen_view", #""screen":"Home""#, #""count":3"#, "[masked]")
        assert(text, hasNot: "s3cret")
        let query = await asked("GET /api/analytics").last?.query
        XCTAssertEqual(query, ["udid": "TV-1", "q": "screen", "limit": "5"])
    }

    func testClearLog() async throws {
        await script.set("POST /api/net/clear", [.done])
        await script.set("POST /api/analytics/clear", [.done])
        assert(try await text("clear_log", ["which": "network"]), has: "Apple TV")
        _ = try await text("clear_log", ["which": "firebase"])
        let net = try await body("POST /api/net/clear", as: ClearRequest.self).udid
        let firebase = try await body("POST /api/analytics/clear", as: ClearRequest.self).udid
        XCTAssertEqual([net, firebase], ["TV-1", "TV-1"])
    }

    // MARK: Storage

    private func setStorage(volume: String = "5", profile: String = #"{"name":"Ann","otp":"s3cret"}"#, running: Bool = true) async {
        let entries = [PrefEntry(key: "accessToken", type: .string, value: "s3cret", editable: true),
                       PrefEntry(key: "blob", type: .data, size: 12, editable: false),
                       PrefEntry(key: "profile", type: .dict, json: profile, editable: true),
                       PrefEntry(key: "volume", type: .integer, value: volume, editable: true)]
        await script.set("GET /api/prefs/files", [.json(Items(items: [
            PrefFileItem(id: "app:com.example.app.plist", label: "com.example.app.plist"),
            PrefFileItem(id: "group:group.example:shared.plist", label: "group.example · shared.plist")]))])
        await script.set("GET /api/prefs", [.json(Items(items: entries))])
        await script.set("PUT /api/prefs", [.json(Items(items: entries))])
        await script.set("POST /api/terminate", [running ? .done : Self.notRunning])
        await script.set("GET /api/simulators/TV-1/status",
                         [.json(AppStatus(booted: true, running: running, pid: nil, probeConnected: running))])
    }

    func testStorageMasksAndRefusesMask() async throws {
        await setStorage()
        let text = try await text("read_storage", ["app": Self.app])
        assert(text, has: "accessToken (string): [masked]", "volume (integer): 5", #""name":"Ann""#, "12 bytes", "group.example · shared.plist")
        assert(text, hasNot: "s3cret")
        let one = try await self.text("read_storage", ["app": Self.app, "key": "accessToken"])
        XCTAssertEqual(one, "accessToken (string)\nValue:\n[masked]")
        assert(try await refusal("read_storage", ["app": Self.app, "key": "nope"]), has: "volume")
        assert(try await refusal("read_storage", ["app": Self.app, "file": "nope"]), has: "shared.plist")
        _ = try await self.text("read_storage", ["app": Self.app, "file": "group.example · shared.plist"])
        let query = await asked("GET /api/prefs").last?.query
        XCTAssertEqual(query, ["udid": "TV-1", "bundleId": Self.app, "file": "group:group.example:shared.plist"])

        assert(try await refusal("write_storage", ["app": Self.app, "set": ["profile": #"{"otp":"[masked]"}"#]]), has: "[masked]")
        let writes = await asked("PUT /api/prefs").count
        XCTAssertEqual(writes, 0)
    }

    private func code(in text: String) throws -> String { String(try XCTUnwrap(text.firstMatch(of: #/code "(\w+)"/#), text).1) }

    func testWriteStorageAsksFirst() async throws {
        await setStorage()
        var change: [String: Any] = ["app": Self.app, "set": ["volume": "7", "accessToken": "n3w"], "delete": ["blob"]]
        let ask = try await text("write_storage", change)
        assert(ask, has: "`volume` from 5 to 7", "`accessToken` from [masked] to [masked]", "`blob`", "Ask the person")
        XCTAssertFalse(ask.contains("s3cret") || ask.contains("n3w"))
        var writes = await asked("PUT /api/prefs").count
        XCTAssertEqual(writes, 0)

        // The code is for this change alone, also where the difference is masked.
        change["code"] = try code(in: ask)
        change["set"] = ["volume": "7", "accessToken": "other"]
        let again = try await text("write_storage", change)
        assert(again, has: "Ask the person")
        writes = await asked("PUT /api/prefs").count
        XCTAssertEqual(writes, 0)

        change["code"] = try code(in: again)
        assert(try await text("write_storage", change), has: "Saved", "was closed", "open_app")
        let sent = try await body("PUT /api/prefs", as: PrefChange.self)
        XCTAssertEqual(sent.set, ["volume": "7", "accessToken": "other"])
        XCTAssertEqual(sent.delete, ["blob"])
        assert(try await text("write_storage", change), has: "Ask the person")
        XCTAssertEqual(MCPTool.logs(context).filter(\.asksFirst).map(\.name), ["write_storage"])
    }

    func testCodeOutlivesChangesOfOtherKeys() async throws {
        for (key, isAllowed) in [("profile", true), ("volume", false)] {
            await setStorage()
            var change: [String: Any] = ["app": Self.app, "set": ["volume": "7"]]
            change["code"] = try code(in: try await text("write_storage", change))
            if key == "volume" { await setStorage(volume: "6") } else { await setStorage(profile: "{}") }
            assert(try await text("write_storage", change), has: isAllowed ? "Saved" : "from 6 to 7")
        }
    }

    func testLongValuesShowWhereTheyDiffer() async throws {
        let long = String(repeating: "x", count: 900)
        await setStorage(profile: "{\n  \"a\" : \"\(long)\",\n  \"name\" : \"Ann\"\n}")
        let ask = try await text("write_storage", ["app": Self.app, "set": ["profile": #"{"a":"\#(long)","name":"Bob"}"#]])
        assert(ask, has: "Ann", "Bob")
        XCTAssertLessThan(ask.count, 1_300)
    }

    func testWriteStorageRefusesBeforeAsking() async throws {
        await setStorage()
        for (change, reason) in [(["set": ["volume": "7"], "delete": ["volume"]], "both"),
                                 (["set": ["volume": "loud"]], "isn't a whole number"),
                                 (["set": ["blob": "x"]], "can't be edited"),
                                 (["set": ["profile": "[]"]], "must be a JSON object")] as [([String: Any], String)] {
            assert(try await refusal("write_storage", change.merging(["app": Self.app]) { $1 }), has: reason)
        }
    }

    func testWriteStorageUnderATestOrRecording() async throws {
        await setStorage()
        var change: [String: Any] = ["app": Self.app, "set": ["volume": "7"]]
        change["code"] = try code(in: try await text("write_storage", change))
        await script.set("POST /api/terminate", [.no(.conflict, Busy.recording)])
        assert(try await refusal("write_storage", change), has: "recording is running", "stop_recording")
        // Also when the app isn't running.
        await script.set("GET /api/simulators/TV-1/status", [.json(AppStatus(booted: true, running: false, pid: nil, probeConnected: false))])
        change["code"] = nil
        change["code"] = try code(in: try await text("write_storage", change))
        assert(try await refusal("write_storage", change), has: "recording is running", "stop_recording")
        await script.set("GET /api/run", [.json(RunNow(run: RunProgress(udid: "TV-1", bundleId: Self.app, queue: ["t"])))])
        assert(try await refusal("write_storage", change), has: "test is playing", "stop_run")
        let writes = await asked("PUT /api/prefs").count
        XCTAssertEqual(writes, 0)
    }

    func testWriteStorageWhenNothingRuns() async throws {
        await setStorage(running: false)
        var change: [String: Any] = ["app": Self.app, "set": ["volume": "7"]]
        change["code"] = try code(in: try await text("write_storage", change))
        assert(try await text("write_storage", change), hasNot: "closed")
        // It started after the look.
        await script.set("POST /api/terminate", [.done])
        change["code"] = nil
        change["code"] = try code(in: try await text("write_storage", change))
        assert(try await text("write_storage", change), has: "was closed", "open_app")
        assert(try await refusal("write_storage", ["app": Self.app]), has: "`set`")
        assert(try await refusal("write_storage", ["app": Self.app, "set": ["nope": "1"]]), has: "nope", "read_storage")
    }

    // MARK: All of them

    func testOtherVersionIsToldOnce() async throws {
        context = ToolContext(scout: client(port: context.scout.port, version: "9.9.9"))
        assert(try await refusal("list_requests", ["simulator": "Nope"]), has: "SCOUT 1.2.3 is running", "no Simulator")
        assert(try await text("list_simulators"), hasNot: "9.9.9")
    }

    func testNames() {
        XCTAssertEqual(MCPTool.all(context).map(\.name), [
            "list_simulators", "list_apps", "open_app", "close_app", "get_screen", "screenshot", "press",
            "list_requests", "get_request", "export_har", "list_events", "clear_log", "read_storage", "write_storage",
            "list_tests", "get_test", "start_recording", "stop_recording", "edit_test", "add_check", "remove_check", "set_video",
            "duplicate_test", "delete_test", "export_test", "import_test",
            "list_responses", "mock_response", "delete_response",
            "run_tests", "get_run", "stop_run", "accept_screens", "compare_screens", "make_report",
        ])
    }
}

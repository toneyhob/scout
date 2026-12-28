import Hummingbird
import Shared
import UITest
import XCTest
@testable import Host

/// The tools for tests: what they save with the real server on a temporary root, what needs an app with a stand-in.
final class MCPTestToolTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private var servers: [Task<Void, Error>] = []
    private var context: ToolContext!

    private static let app = "com.example.app"
    private let tv = Simulator(udid: "TV-1", name: "Apple TV", runtime: "tvOS 27.0", state: "Booted")
    private let ready = LiveState(status: .ready, udid: "TV-1", bundleId: app)

    /// What step 1 was recorded with: a screen, a request, an event and a player.
    private static let recorded = #"""
    {"snapshot": {"nodes": [
        {"label": "Live", "identifier": "tab_live", "traits": 1, "frame": {"x": 0, "y": 0, "w": 100, "h": 50}},
        {"label": "Watch now", "traits": 1, "frame": {"x": 100, "y": 400, "w": 300, "h": 80}},
        {"value": "Episode 3", "traits": 64, "frame": {"x": 100, "y": 600, "w": 200, "h": 40}},
        {"label": "More", "traits": 1, "frame": {"x": 100, "y": 700, "w": 200, "h": 40}},
        {"label": "More", "traits": 1, "frame": {"x": 400, "y": 700, "w": 200, "h": 40}}],
      "focus": {"x": 100, "y": 400, "w": 300, "h": 80}},
     "focused": {"label": "Watch now", "frame": {"x": 96, "y": 396, "w": 308, "h": 88}},
     "requests": [{"method": "GET", "host": "api.example.com", "path": "/home", "status": 200, "ts": 10}],
     "events": [{"name": "screen_view", "params": {"screen": "home", "user_token": "s3cret"}}],
     "settledAt": 20, "settled": true,
     "player": {"status": "playing", "position": 22.4, "rate": 1, "muted": false, "audio": {"name": "English", "language": "en"},
        "audioOptions": [{"name": "English", "language": "en"}, {"name": "French", "language": "fr"}],
        "subtitle": {"name": "French", "language": "fr"}, "subtitleOptions": [{"name": "French", "language": "fr"}],
        "subtitleText": "Bonjour", "videoHeight": 1080, "stalls": 0, "droppedFrames": 0, "players": 1, "tracksKnown": true},
     "playerEvents": [{"ts": 11, "player": 1, "main": true, "kind": "load"},
        {"ts": 15, "player": 1, "main": true, "kind": "jump", "from": 10, "to": 20},
        {"ts": 16, "player": 1, "main": true, "kind": "error", "http": 404}]}
    """#

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("test-tools-\(UUID().uuidString)")
        let web = root.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
        try Data("page".utf8).write(to: web.appendingPathComponent("index.html"))
        store = TestStore(root: root.appendingPathComponent("tests"))
        var opt = ServerOptions()
        opt.port = try CallerCheckTests.freePort()
        opt.version = "1.2.3"
        opt.webDir = web.path
        opt.testRoot = store.root
        try await serve(on: opt.port) { [opt] in try await Server.run(opt) }
    }

    override func tearDown() async throws {
        servers.forEach { $0.cancel() }
        for server in servers { _ = await server.result }
        servers = []
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    /// Points the tools at `service` once it answers.
    private func serve(on port: Int, _ service: @escaping @Sendable () async throws -> Void) async throws {
        servers.append(Task { try await service() })
        let scout = ScoutClient(port: port, version: "1.2.3", launch: { _ in throw MCPToolError(message: "no SCOUT is started here") },
                                log: root.appendingPathComponent("log"))
        context = ToolContext(scout: scout, limit: .seconds(4), poll: .milliseconds(10))
        let url = URL(string: "http://127.0.0.1:\(port)/api/version")!
        for _ in 0..<1000 {
            if (try? await URLSession.shared.data(from: url)) != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the server didn't start")
    }

    /// From here on a stand-in answers instead of the real server.
    private func useScript() async throws -> Script {
        let script = Script(), port = try CallerCheckTests.freePort(), router = Router()
        for method in [HTTPRequest.Method.get, .post, .put, .delete] {
            router.on("**", method: method) { req, _ -> Response in
                let query = Dictionary(req.uri.queryParameters.map { (String($0.key), String($0.value)) }) { $1 }
                let body = Data(buffer: try await req.body.collect(upTo: 1 << 20))
                let a = await script.answer(.init(what: "\(method) \(req.uri.path)", query: query, body: body))
                if a.delay > 0 { try await Task.sleep(for: .seconds(a.delay)) }
                return Response(status: a.status, body: .init(byteBuffer: ByteBuffer(data: a.data)))
            }
        }
        await script.set("GET /api/version", [.json(VersionInfo(version: "1.2.3"))])
        await script.set("GET /api/simulators", [.json(Items(items: [tv]))])
        await script.set("GET /api/simulators/TV-1/apps",
                         [.json(Items(items: [InstalledApp(bundleId: Self.app, name: "Example", version: "1")]))])
        await script.set("GET /api/live", [.json(ready)])
        let app = Application(router: router, configuration: .init(address: .hostname("127.0.0.1", port: port)))
        try await serve(on: port) { try await app.runService() }
        return script
    }

    /// Scripts what the tools read of `test`.
    private func show(_ tests: UITestCase..., in script: Script) async {
        await script.set("GET /api/tests", [.json(Items(items: tests.map {
            TestSummary(id: $0.id, name: $0.name, bundleId: $0.bundleId, stepCount: $0.steps.count, updatedAt: 0)
        }))])
        for t in tests {
            await script.set("GET /api/tests/\(Self.app)/\(t.id)", [.json(t)])
            await script.set("GET /api/tests/\(Self.app)/\(t.id)/data", [.json(Items(items: answers(of: t).map(DataEntrySummary.init)))])
            for e in answers(of: t) { await script.set("GET /api/tests/\(Self.app)/\(t.id)/data/\(e.id)", [.json(e)]) }
        }
    }

    /// One of the app's start, then two of each step: the first is mocked, the second edited.
    private func answers(of t: UITestCase) -> [RecordedEntry] {
        func entry(_ n: Int, _ step: String?, _ path: String, edited: Bool = false) -> RecordedEntry {
            RecordedEntry(id: "d-0000000\(n)", step: step, method: "GET", url: "https://api.example.com\(path)", op: nil, vars: nil,
                          status: 200, headers: [:], body: "{}", edited: edited)
        }
        return [entry(0, nil, "/start", edited: true)] + t.steps.enumerated().flatMap { i, step in
            [entry(2 * i + 1, step.id, "/home"), entry(2 * i + 2, step.id, "/news", edited: true)]
        }
    }

    private func saveAnswers(of t: UITestCase) throws {
        try store.saveData(RecordedData(entries: answers(of: t)), bundleId: Self.app, testId: t.id)
    }

    private func text(_ name: String, _ arguments: [String: Any] = [:]) async throws -> String {
        let tool = try XCTUnwrap(MCPTool.all(context).first { $0.name == name }, "no tool \(name)")
        return try await tool.run(MCPArguments(arguments.mapValues { JSONValue(any: $0) }, for: tool.input), MCPCall()).text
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

    private func assert(_ text: String, hasNot parts: String..., line: UInt = #line) {
        for part in parts { XCTAssertFalse(text.contains(part), "“\(part)” in: \(text)", line: line) }
    }

    private func code(in text: String) throws -> String { String(try XCTUnwrap(text.firstMatch(of: #/code "(\w+)"/#), text).1) }

    /// The same inputs for the real server's tools, with the app: without it they ask which apps the Simulators have.
    private func of(_ test: UITestCase, _ more: [String: Any] = [:]) -> [String: Any] {
        ["test": test.name, "app": Self.app].merging(more) { $1 }
    }

    /// A saved test of three steps; the first has the recorded screen and a check.
    private func saveTest(_ name: String = "Home") throws -> UITestCase {
        var t = try store.create(name: name, bundleId: Self.app, platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        t.steps = [.down, .select, .menu].enumerated().map { i, key in
            Step(id: "s-0000000\(i + 1)", action: .press(key), screen: i == 0)
        }
        t.steps[1].target = StepTarget(identifier: "tab_live", label: "Live", frame: Rect(x: 0, y: 0, w: 100, h: 50))
        t.steps[0].checks = [Check(id: "c-00000001", kind: .noApiErrors)]
        t.settings = TestSettings(stepTimeout: 12, waitIgnore: ["/ping"], mockEndpoints: ["GET api.example.com/home"],
                                  backgroundOverrides: ["GET api.example.com/beat": true], player: PlayerSettings(video: .scout))
        try store.save(t)
        let screen = try JSONDecoder().decode(StepScreen.self, from: Data(Self.recorded.utf8))
        try store.saveStepScreen(screen, bundleId: Self.app, testId: t.id, stepId: t.steps[0].id)
        return try load(t)
    }

    private func load(_ t: UITestCase) throws -> UITestCase { try store.load(bundleId: Self.app, id: t.id) }

    // MARK: Reading

    func testListTests() async throws {
        let test = try saveTest()
        assert(try await text("list_tests", ["app": Self.app]), has: Self.app, "Home", test.id, "3 steps", "not played yet")
        try store.saveRun(TestRun(id: store.newRunId(), testId: test.id, bundleId: Self.app, udid: "TV-1", device: "Apple TV",
                                  osVersion: "27.0", startedAt: 0, finishedAt: 1, status: .failed,
                                  steps: [RunStep(stepId: "s-00000001", status: .passed),
                                          RunStep(stepId: "s-00000002", status: .failed, screen: ScreenResult(status: .differs))]))
        assert(try await text("list_tests", ["app": Self.app]), has: "last run failed", "1 passed", "1 failed", "1 screen differs")
        assert(try await text("list_tests", ["app": "com.example.other"]), has: "no tests", "start_recording")
    }

    func testListTestsFindsTheApps() async throws {
        let script = try await useScript()
        await show(UITestCase(id: "t-1", name: "Home", bundleId: Self.app, platform: "tvOS", device: "Apple TV", osVersion: "27.0",
                              createdAt: 0, updatedAt: 0, steps: []), in: script)
        // SCOUT refuses to list the tests of a bundle id like the second.
        await script.set("GET /api/simulators/TV-1/apps", [.json(Items(items: [Self.app, "com.example.my_app"].map {
            InstalledApp(bundleId: $0, name: "Example", version: "1")
        }))])
        assert(try await text("list_tests"), has: Self.app, "t-1")
        let lists = await script.asked.filter { $0.what == "GET /api/tests" }
        XCTAssertEqual(lists.map(\.query), [["bundleId": Self.app]], "the open app is also an installed one")
        await script.set("GET /api/live", [.json(LiveState(status: .idle))])
        await script.set("GET /api/simulators", [.json(Items(items: [Simulator]()))])
        assert(try await refusal("list_tests"), has: "`app`")
    }

    func testGetTest() async throws {
        let test = try saveTest()
        let text = try await text("get_test", of(test))
        assert(text, has: "Home", test.id, "0. ", "1. down", "c-00000001", "No API errors", #"2. select on "Live" (tab_live)"#,
               "stepTimeout 12", "waitIgnore /ping", "SCOUT's test video", "GET api.example.com/home")
        let step = try await self.text("get_test", of(test, ["step": 1]))
        assert(step, has: #""Live" [button] (tab_live)"#, #"> "Watch now""#, #""Episode 3""#, "GET /home 200", "screen_view", "user_token=[masked]",
               "playing at 22.4 s")
        assert(step, hasNot: "s3cret")
        assert(try await refusal("get_test", of(test, ["step": 2])), has: "No screen data", "start_recording")
        assert(try await refusal("get_test", of(test, ["step": 4])), has: "3 steps", "0 ")
        assert(try await refusal("get_test", ["test": "Nope", "app": Self.app]), has: "Nope", "list_tests")
    }

    func testSameNameListsCandidates() async throws {
        let a = try saveTest(), b = try saveTest()
        assert(try await refusal("get_test", of(a)), has: a.id, b.id)
        assert(try await refusal("delete_test", of(a)), has: a.id, b.id)
        assert(try await text("get_test", of(a, ["test": b.id])), has: b.id)
    }

    // MARK: Checks

    /// The inputs of each kind, and the check the page saves for the same choice on the recorded screen: the player kinds
    /// as `playerCheck` of web/src/lib/player.ts answers, the others as `build` of AddCheck.svelte makes them.
    private static let kinds: [(input: [String: Any], page: String, holds: Bool)] = [
        (["kind": "textIs", "element": "Watch now", "text": "Watch now"], #"""
            {"id":"","kind":"textIs","element":{"label":"Watch now","frame":{"x":100,"y":400,"w":300,"h":80}},"onFocus":true,"text":"Watch now"}
            """#, true),
        (["kind": "textContains", "element": "tab_live", "text": "News"], #"""
            {"id":"","kind":"textContains","element":{"identifier":"tab_live","label":"Live","frame":{"x":0,"y":0,"w":100,"h":50}},"onFocus":false,"text":"News"}
            """#, false),
        (["kind": "visible", "element": "Episode 3"], #"""
            {"id":"","kind":"visible","element":{"frame":{"x":100,"y":600,"w":200,"h":40}}}
            """#, true),
        (["kind": "focusIs", "element": "Watch now"], #"""
            {"id":"","kind":"focusIs","element":{"label":"Watch now","frame":{"x":96,"y":396,"w":308,"h":88}}}
            """#, true),
        (["kind": "apiCalled", "api": " /home "], #"{"id":"","kind":"apiCalled","api":"/home"}"#, true),
        (["kind": "noApiErrors"], #"{"id":"","kind":"noApiErrors"}"#, true),
        (["kind": "eventSent", "event": "screen_view", "params": ["screen": "home"]],
         #"{"id":"","kind":"eventSent","event":"screen_view","params":{"screen":"home"}}"#, true),
        (["kind": "apiMatchesRecording"], #"{"id":"","kind":"apiMatchesRecording"}"#, true),
        (["kind": "playerStatus", "status": "playing"], #"{"status":"playing","id":"","kind":"playerStatus"}"#, true),
        (["kind": "playerPosition", "seconds": 22], #"{"compare":"at","seconds":22,"id":"","kind":"playerPosition"}"#, true),
        (["kind": "playerSkipped", "seconds": 10], #"{"seconds":10,"id":"","kind":"playerSkipped"}"#, true),
        (["kind": "playerAudio", "text": "English"], #"{"option":{"name":"English","language":"en"},"id":"","kind":"playerAudio"}"#, true),
        (["kind": "playerSubtitles", "language": "fr"],
         #"{"option":{"name":"French","language":"fr"},"id":"","kind":"playerSubtitles"}"#, true),
        (["kind": "playerSubtitles", "off": true], #"{"id":"","kind":"playerSubtitles"}"#, false),
        (["kind": "playerSubtitleText", "text": "Bonjour"], #"{"text":"Bonjour","id":"","kind":"playerSubtitleText"}"#, true),
        (["kind": "playerPicture", "number": 720, "compare": "atMost", "within": 5],
         #"{"compare":"atMost","number":720,"within":5,"id":"","kind":"playerPicture"}"#, false),
        (["kind": "playerLoads", "number": 1], #"{"compare":"exactly","number":1,"id":"","kind":"playerLoads"}"#, true),
        (["kind": "playerError", "code_number": 404], #"{"code":404,"id":"","kind":"playerError"}"#, true),
        (["kind": "playerNoErrors"], #"{"id":"","kind":"playerNoErrors"}"#, false),
    ]

    /// The checks of step 1 in test.json, as they are written there but without their ids.
    private func savedChecks(_ t: UITestCase) throws -> [NSDictionary] {
        let file = try store.testDir(Self.app, t.id).appendingPathComponent("test.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let checks = try XCTUnwrap((json["steps"] as? [[String: Any]])?.first?["checks"] as? [[String: Any]])
        return checks.map { c in
            XCTAssertNotNil((c["id"] as? String)?.wholeMatch(of: #/c-[0-9a-f]{8}/#), "\(c)")
            return c.filter { $0.key != "id" } as NSDictionary
        }
    }

    func testAddCheckEveryKind() async throws {
        XCTAssertEqual(Set(Self.kinds.map { $0.input["kind"] as! String }).count, 18)
        let byTool = try saveTest("Tool"), byPage = try saveTest("Page")
        for (input, page, holds) in Self.kinds {
            let answer = try await text("add_check", of(byTool, ["step": 1]).merging(input) { $1 })
            assert(answer, has: "step 1", holds ? "It holds on the recorded screen" : "It doesn't hold on the recorded screen")

            // As the page saves: the test it has, with the check at the end of the step's.
            let path = "/api/tests/\(Self.app)/\(byPage.id)"
            let saved = try await context.scout.data("GET", path)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
            var steps = try XCTUnwrap(json["steps"] as? [[String: Any]])
            let check = try JSONSerialization.jsonObject(with: Data(page.utf8))
            steps[0]["checks"] = try XCTUnwrap(steps[0]["checks"] as? [Any]) + [check]
            json["steps"] = steps
            _ = try await context.scout.data("PUT", path, body: try JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(try savedChecks(byTool).last, try savedChecks(byPage).last, "\(input)")
        }
        XCTAssertEqual(try savedChecks(byTool).count, Self.kinds.count + 1)
    }

    func testAddCheckNamesWhatIsMissing() async throws {
        let test = try saveTest()
        for (input, parts) in [
            (["kind": "textIs", "element": "Live"], ["`text`"]), (["kind": "visible"], ["`element`"]),
            (["kind": "apiCalled"], ["`api`"]), (["kind": "eventSent"], ["`event`"]),
            (["kind": "playerStatus"], ["`status`"]), (["kind": "playerPosition"], ["`seconds`"]),
            (["kind": "playerAudio"], ["`text`", "`language`"]), (["kind": "playerSubtitles"], ["`off`"]),
            (["kind": "playerPicture"], ["`number`"]), (["kind": "playerSubtitleText"], ["`text`"]),
            // What the page doesn't offer either.
            (["kind": "textIs", "element": "Live", "text": "Live", "within": 5], ["`within`", "textIs"]),
            (["kind": "playerAudio", "text": "Thai"], ["Thai", "English", "French"]),
            (["kind": "eventSent", "event": "nope"], ["nope", "screen_view"]),
            (["kind": "eventSent", "event": "screen_view", "params": ["nope": "1"]], ["nope", "user_token"]),
            (["kind": "eventSent", "event": "screen_view", "params": ["user_token": "[masked]"]], ["[masked]"]),
            (["kind": "playerPosition", "seconds": 5, "compare": "atMost"], ["at or at least"]),
        ] as [([String: Any], [String])] {
            let refused = try await refusal("add_check", of(test, ["step": 1]).merging(input) { $1 })
            for part in parts { assert(refused, has: part) }
            assert(refused, hasNot: "s3cret")
        }
        XCTAssertEqual(try load(test), test)
        // Nothing was recorded that such a check could be about.
        try store.saveStepScreen(StepScreen(), bundleId: Self.app, testId: test.id, stepId: "s-00000001")
        for (input, part) in [(["kind": "apiCalled", "api": "/home"], "no requests"), (["kind": "eventSent", "event": "x"], "no events"),
                              (["kind": "playerNoErrors"], "no player")] as [([String: Any], String)] {
            assert(try await refusal("add_check", of(test, ["step": 1]).merging(input) { $1 }), has: part)
        }
    }

    func testAddCheckMasksItsAnswer() async throws {
        let test = try saveTest()
        let answer = try await text("add_check", of(test, ["step": 1, "kind": "eventSent", "event": "screen_view",
                                                          "params": ["user_token": "n0pe", "screen": "home"]]))
        assert(answer, has: "user_token=[masked]", "doesn't hold", "behind [masked]")
        assert(answer, hasNot: "s3cret", "n0pe")
    }

    func testSeveralElementsAreListed() async throws {
        let test = try saveTest(), input: [String: Any] = ["step": 1, "kind": "visible"]
        assert(try await refusal("add_check", of(test, input).merging(["element": "More"]) { $1 }),
               has: "2 elements", "More #1", "More #2", "400, 700")
        assert(try await text("add_check", of(test, input).merging(["element": "More #2"]) { $1 }), has: "It holds")
        XCTAssertEqual(try load(test).steps[0].checks.last?.element?.frame.x, 400)
    }

    /// Lists show a text in quotes, so it can come back with them.
    func testElementInQuotes() async throws {
        let test = try saveTest(), input: [String: Any] = ["step": 1, "kind": "visible"]
        for given in ["\"Live\"", "\"More\" #2"] {
            assert(try await text("add_check", of(test, input).merging(["element": given]) { $1 }), has: "It holds")
        }
        XCTAssertEqual(try load(test).steps[0].checks.last?.element?.frame.x, 400)
        assert(try await refusal("add_check", of(test, input).merging(["element": "\"More\""]) { $1 }), has: "2 elements", "#2")
    }

    private func element(_ text: String, id: String? = nil, focused: Bool = false) -> ScreenElement {
        ScreenElement(text: text, identifier: id, kind: "button", focused: focused,
                      element: StepTarget(identifier: id, label: text, frame: Rect(x: 0, y: 0, w: 10, h: 10)))
    }

    private func screen(_ elements: ScreenElement..., steps: Int? = nil) -> LiveScreen {
        LiveScreen(app: Self.app, answered: true, settled: true, focus: elements.first(where: \.focused), texts: elements, left: 0,
                   player: nil, state: ready, recordedSteps: steps)
    }

    /// Scripts `test`, which has `check` at step 1 from the second time it is read.
    private func show(_ test: UITestCase, with check: Check, in script: Script) async {
        await show(test, in: script)
        var saved = test
        saved.steps[0].checks.append(check)
        await script.set("GET /api/tests/\(Self.app)/\(test.id)", [.json(test), .json(saved)])
    }

    func testAddCheckThatIsNotSavedFails() async throws {
        let test = try saveTest(), script = try await useScript()
        await show(test, in: script)
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/steps/s-00000001/screen", [.json(StepScreen())])
        await script.set("PUT /api/tests/\(Self.app)/\(test.id)", [.done])
        assert(try await refusal("add_check", ["test": "Home", "step": 1, "kind": "noApiErrors"]), has: "wasn't kept", "get_test")
    }

    func testParallelEditsAreAllKept() async throws {
        let test = try saveTest()
        async let a = text("add_check", of(test, ["step": 0, "kind": "noApiErrors"]))
        async let b = text("add_check", of(test, ["step": 1, "kind": "visible", "element": "Live"]))
        async let c = text("edit_test", of(test, ["settings": ["quiet": 1]]))
        async let d = text("set_video", of(test, ["video": "app"]))
        _ = try await [a, b, c, d]
        let now = try load(test)
        XCTAssertEqual(now.launchChecks.count, 1)
        XCTAssertEqual(now.steps[0].checks.map(\.kind), [.noApiErrors, .visible])
        XCTAssertEqual(now.settings?.quiet, 1)
        XCTAssertNil(now.settings?.player)
    }

    private let changedSince = Script.Answer.no(.conflict, testChanged)

    /// A stand-in where the page saves the test just after a tool has read it.
    private func changedMeanwhile(_ test: UITestCase) async throws -> (Script, UITestCase) {
        let script = try await useScript()
        var later = test
        later.updatedAt += 1
        later.settings?.stepTimeout = 33
        await show(test, in: script)
        await script.set("GET /api/tests/\(Self.app)/\(test.id)", [.json(test), .json(later)])
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/steps/\(test.steps[0].id)/screen", [.json(StepScreen())])
        await script.set("POST /api/tests/\(Self.app)/\(test.id)/duplicate", [.json(test)])
        return (script, later)
    }

    /// The change is made again on the test as the page left it, once.
    func testAnEditOnAnOldCopyIsMadeAgain() async throws {
        let test = try saveTest(), path = "/api/tests/\(Self.app)/\(test.id)"
        let edits: [(tool: String, input: [String: Any])] = [
            ("edit_test", ["settings": ["quiet": 1]]), ("set_video", ["video": "app"]),
            ("add_check", ["step": 1, "kind": "noApiErrors"]), ("duplicate_test", ["name": "Copy"]),
        ]
        for (tool, input) in edits {
            let (script, later) = try await changedMeanwhile(test)
            await script.set("PUT \(path)", [changedSince, .json(SavedAt(updatedAt: 9))])
            if tool == "add_check" {
                var made = later
                made.steps[0].checks.append(Check(id: "c-0000000a", kind: .noApiErrors))
                await script.set("GET \(path)", [.json(test), .json(later), .json(made)])
            } else if tool == "duplicate_test" {
                await script.set("GET \(path)", [.json(test), .json(test), .json(later)])
            }
            _ = try await text(tool, of(test, input))
            let puts = await script.asked.filter { $0.what == "PUT \(path)" }
            XCTAssertEqual(puts.count, 2, tool)
            let sent = try JSONDecoder().decode(UITestCase.self, from: XCTUnwrap(puts.last).body)
            XCTAssertEqual(sent.updatedAt, later.updatedAt, tool)
            XCTAssertEqual(sent.settings?.stepTimeout, 33, tool)
            switch tool {
            case "edit_test": XCTAssertEqual(sent.settings?.quiet, 1)
            case "set_video": XCTAssertNil(sent.settings?.player)
            case "add_check": XCTAssertEqual(sent.steps[0].checks.last?.kind, .noApiErrors)
            default: XCTAssertEqual(sent.name, "Copy")
            }

            await script.set("GET \(path)", [.json(test)])
            await script.set("PUT \(path)", [changedSince])
            let refused = try await refusal(tool, of(test, input))
            XCTAssertEqual(refused, "This test was changed on the page at the same moment; read it again with get_test", tool)
            let all = await script.asked.filter { $0.what == "PUT \(path)" }
            XCTAssertEqual(all.count, 4, tool)
        }
    }

    /// The page deleted the first step in between, so the second is now the first.
    func testACheckStaysOnItsStep() async throws {
        let test = try saveTest(), path = "/api/tests/\(Self.app)/\(test.id)"
        var moved = test, made: UITestCase, gone = test
        moved.updatedAt += 1
        moved.steps.removeFirst()
        made = moved
        made.steps[0].checks.append(Check(id: "c-0000000a", kind: .noApiErrors))
        gone.updatedAt += 1
        gone.steps.remove(at: 1)
        let input = of(test, ["step": 2, "kind": "noApiErrors"]), script = try await useScript()
        await show(test, in: script)
        await script.set("GET \(path)/steps/\(test.steps[1].id)/screen", [.json(StepScreen())])
        await script.set("GET \(path)", [.json(test), .json(moved), .json(made)])
        await script.set("PUT \(path)", [changedSince, .json(SavedAt(updatedAt: 9))])
        assert(try await text("add_check", input), has: "Added to step 1 (select on ", "Live")
        let last = await script.asked.last { $0.what == "PUT \(path)" }
        let sent = try JSONDecoder().decode(UITestCase.self, from: XCTUnwrap(last).body)
        XCTAssertEqual(sent.steps.map(\.checks.count), [1, 0])

        await script.set("GET \(path)", [.json(test), .json(gone)])
        await script.set("PUT \(path)", [changedSince, .json(SavedAt(updatedAt: 9))])
        let before = await script.asked.count
        assert(try await refusal("add_check", input), has: "step 2", "deleted", "Nothing was added", "get_test")
        let puts = await script.asked[before...].filter { $0.what == "PUT \(path)" }
        XCTAssertEqual(puts.count, 1)
    }

    /// The person agreed to a change of another state, so they are asked again.
    func testACodeIsVoidAfterAChangeInBetween() async throws {
        var test = try saveTest()
        test.steps[0].checks = [Check(id: "c-0000000b", kind: .noApiErrors)]
        let path = "/api/tests/\(Self.app)/\(test.id)"
        for (tool, input) in [("remove_check", ["check": "c-0000000b"]), ("edit_test", ["delete_step": 1])] as [(String, [String: Any])] {
            let (script, later) = try await changedMeanwhile(test)
            await script.set("GET \(path)", [.json(test), .json(test), .json(later)])
            await script.set("PUT \(path)", [changedSince, .json(SavedAt(updatedAt: 9))])
            var input = of(test, input)
            input["code"] = try code(in: try await text(tool, input))
            let again = try await text(tool, input)
            assert(again, has: "That code doesn't allow this", "Nothing has changed yet")
            var puts = await script.asked.filter { $0.what == "PUT \(path)" }
            XCTAssertEqual(puts.count, 1, tool)

            input["code"] = try code(in: again)
            _ = try await text(tool, input)
            puts = await script.asked.filter { $0.what == "PUT \(path)" }
            XCTAssertEqual(puts.count, 2, tool)
            XCTAssertEqual(try JSONDecoder().decode(UITestCase.self, from: XCTUnwrap(puts.last).body).updatedAt, later.updatedAt)
        }
    }

    func testEditLockGoesOnInOrder() async throws {
        actor Log {
            var all: [Int] = []
            func add(_ n: Int) { all.append(n) }
        }
        let lock = EditLock(), log = Log()
        let first = Task { try await lock.run { try? await Task.sleep(for: .milliseconds(300)); await log.add(0) } }
        var next: [Task<Void, Error>] = []
        for n in 1...4 {
            try await Task.sleep(for: .milliseconds(20))
            next.append(Task {
                try await lock.run {
                    await log.add(n)
                    if n == 1 { throw MCPToolError(message: "failed") }
                }
            })
        }
        try await Task.sleep(for: .milliseconds(20))
        // One that waits leaves the line at once, and one that fails lets the next go.
        next[1].cancel()
        do { try await next[1].value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        let early = await log.all
        XCTAssertEqual(early, [])
        try await first.value
        _ = await next[0].result
        try await next[2].value
        try await next[3].value
        let all = await log.all
        XCTAssertEqual(all, [0, 1, 3, 4])
    }

    /// A text of the app can't look like a line of the answer.
    func testTextsStayOnOneLine() async throws {
        var test = try saveTest()
        test.steps[1].target?.label = "Live\n3. menu"
        test.steps[1].checks = [Check(id: "c-00000002", kind: .textIs, element: test.steps[1].target, onFocus: false, text: "A\nB")]
        test.settings?.mockEndpoints = ["GET api.example.com/a\nb"]
        try store.save(test)
        var screen = try XCTUnwrap(store.stepScreen(bundleId: Self.app, testId: test.id, stepId: "s-00000001"))
        screen.snapshot?.nodes[0].label = "Live\r\nnow"
        screen.events = [RunEvent(name: "a\u{2028}b", params: ["x": "1\n2"])]
        screen.player?.audioOptions[1].name = "Fre\nnch"
        try store.saveStepScreen(screen, bundleId: Self.app, testId: test.id, stepId: "s-00000001")
        assert(try await text("get_test", of(test)), has: #""Live 3. menu""#, #""A B""#, "Mocked: GET api.example.com/a b")
        assert(try await text("get_test", of(test, ["step": 1])), has: #""Live now""#, "a b  x=1 2", "Fre nch")
        assert(try await refusal("add_check", of(test, ["step": 1, "kind": "visible", "element": "Nope"])), has: #""Live now" (tab_live)"#)
        assert(try await refusal("add_check", of(test, ["step": 1, "kind": "eventSent", "event": "Nope"])), has: "recorded: a b")
        assert(try await refusal("add_check", of(test, ["step": 1, "kind": "playerAudio", "text": "Nope"])), has: "Fre nch (fr)")
        // As it was listed.
        assert(try await text("add_check", of(test, ["step": 1, "kind": "textIs", "element": "Live now", "text": "Nope"])),
               has: #"found "Live now""#)
        assert(try await text("edit_test", of(test, ["name": "C\nD"])), has: "name to “C D”")
    }

    func testCheckOnLiveScreen() async throws {
        let test = try saveTest(), script = try await useScript()
        await show(test, in: script)
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/steps/s-00000001/screen",
                         [.json(try JSONDecoder().decode(StepScreen.self, from: Data(Self.recorded.utf8)))])
        await script.set("GET /api/live/screen", [.json(screen(element("Try again", id: "retry", focused: true)))])
        await script.set("PUT /api/tests/\(Self.app)/\(test.id)", [.done])
        let made = Check(id: "c-00000009", kind: .textIs, element: StepTarget(
            identifier: "retry", label: "Try again", frame: Rect(x: 0, y: 0, w: 10, h: 10)), onFocus: true, text: "Try again")
        await show(test, with: made, in: script)
        let answer = try await text("add_check", ["test": "Home", "step": 1, "kind": "textIs", "element": "retry", "text": "Try again"])
        assert(answer, has: "isn't on the recorded screen", "It holds on the screen as it is now")
        let put = await script.asked.last { $0.what.hasPrefix("PUT") }
        let sent = try JSONDecoder().decode(UITestCase.self, from: try XCTUnwrap(put).body)
        XCTAssertEqual(sent.steps[0].checks.last, Check(id: "", kind: .textIs, element: StepTarget(
            identifier: "retry", label: "Try again", frame: Rect(x: 0, y: 0, w: 10, h: 10)), onFocus: true, text: "Try again"))
        // Not at rest, and with more texts than were read.
        var moving = screen(element("Try again", id: "retry"))
        moving.settled = false
        moving.left = 5
        await script.set("GET /api/live/screen", [.json(moving)])
        await show(test, with: Check(id: "c-00000009", kind: .visible, element: moving.texts[0].element), in: script)
        assert(try await text("add_check", ["test": "Home", "step": 1, "kind": "visible", "element": "retry"]),
               has: "still changing", "5 more texts")
        await show(test, in: script)
        assert(try await refusal("add_check", ["test": "Home", "step": 1, "kind": "visible", "element": "Nope"]),
               has: "still changing", "5 more texts")

        // The recorded screen comes first.
        await show(test, with: Check(id: "c-00000009", kind: .visible, element: StepTarget(
            identifier: "tab_live", label: "Live", frame: Rect(x: 0, y: 0, w: 100, h: 50))), in: script)
        let recorded = try await text("add_check", ["test": "Home", "step": 1, "kind": "visible", "element": "Live"])
        assert(recorded, has: "It holds on the recorded screen")
    }

    func testElementNotFoundListsTexts() async throws {
        let test = try saveTest()
        let input = of(test, ["step": 1, "kind": "visible", "element": "Nope"])
        // It plays with a mock and SCOUT's video, which the app shows only when it is opened with the test.
        assert(try await refusal("add_check", input), has: "Nope", #""Live" (tab_live)"#, #""Episode 3""#, "open_app with `test`")
        let script = try await useScript()
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/steps/s-00000001/screen",
                         [.json(try JSONDecoder().decode(StepScreen.self, from: Data(Self.recorded.utf8)))])
        for settings in [TestSettings(mockEndpoints: ["GET api.example.com/home"]), TestSettings(player: PlayerSettings(video: .scout)),
                         TestSettings()] {
            var other = test
            other.settings = settings
            await show(other, in: script)
            let answer = try await refusal("add_check", input)
            if settings == TestSettings() { assert(answer, hasNot: "open_app with `test`") } else { assert(answer, has: "open_app with `test`") }
        }
        await show(test, in: script)
        await script.set("GET /api/live/screen", [.json(screen(element("Try again", id: "retry")))])
        assert(try await refusal("add_check", input), has: #""Live" (tab_live)"#, #""Try again" (retry)"#, "open_app with `test`")
    }

    func testRemoveCheck() async throws {
        let test = try saveTest()
        var input = of(test, ["check": "c-00000001"])
        let ask = try await text("remove_check", input)
        assert(ask, has: "No API errors", "step 1", "Ask the person")
        XCTAssertEqual(try load(test), test)
        // The test changed since, so the code is for something else.
        input["code"] = try code(in: ask)
        _ = try await text("add_check", of(test, ["step": 0, "kind": "noApiErrors"]))
        let again = try await text("remove_check", input)
        assert(again, has: "That code doesn't allow this")
        input["code"] = try code(in: again)
        assert(try await text("remove_check", input), has: "Removed", "No API errors")
        XCTAssertEqual(try load(test).steps[0].checks, [])
        XCTAssertEqual(try load(test).launchChecks.count, 1)
        assert(try await refusal("remove_check", input), has: "c-00000001", "get_test")
    }

    // MARK: Editing

    func testEditKeepsOtherSettings() async throws {
        let test = try saveTest()
        let answer = try await text("edit_test", of(test, ["name": "Start", "settings": ["stepTimeout": 20, "dataExcludeHosts": [" ads.example.com ", ""]]]))
        assert(answer, has: "Start", "stepTimeout from 12 to 20", "ads.example.com")
        var expected = test
        expected.name = "Start"
        expected.settings?.stepTimeout = 20
        expected.settings?.dataExcludeHosts = ["ads.example.com"]
        expected.updatedAt = try load(test).updatedAt
        XCTAssertEqual(try load(test), expected)

        // Nothing of this is new.
        let same = try await text("edit_test", of(expected, ["name": "Start", "settings": ["stepTimeout": 20, "dataExcludeHosts": ["ads.example.com"]]]))
        assert(same, has: "Nothing to change", "Start")
        let partly = try await text("edit_test", of(expected, ["settings": ["stepTimeout": 20, "quiet": 1]]))
        assert(partly, has: "quiet")
        assert(partly, hasNot: "stepTimeout")
        _ = try await text("edit_test", of(expected, ["settings": #"{"quiet":1}"#]))
        expected.settings?.quiet = 1
        expected.updatedAt = try load(test).updatedAt

        assert(try await refusal("edit_test", of(expected)), has: "`name`", "`settings`", "`delete_step`")
        assert(try await refusal("edit_test", of(expected, ["settings": [String: Any]()])), has: "Nothing to change")
        assert(try await refusal("edit_test", of(expected, ["settings": ["mockEndpoints": ["x"]]])), has: "settings.mockEndpoints", "stepTimeout")
        assert(try await refusal("edit_test", of(expected, ["settings": ["stepTimeout": 500]])), has: "between 1–120")
        assert(try await refusal("edit_test", of(expected, ["name": " "])), has: "`name`")
        XCTAssertEqual(try load(test), expected)
    }

    /// Of a SCOUT that knows more settings than this program does.
    func testEditKeepsUnknownFields() async throws {
        let script = try await useScript()
        let test = UITestCase(id: "t-1", name: "Home", bundleId: Self.app, platform: "tvOS", device: "Apple TV", osVersion: "27.0",
                              createdAt: 0, updatedAt: 0, steps: [], settings: TestSettings())
        await show(test, in: script)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(test)) as? [String: Any])
        json["settings"] = (json["settings"] as! [String: Any]).merging(["later": 1]) { $1 }
        await script.set("GET /api/tests/\(Self.app)/t-1", [.init(data: try JSONSerialization.data(withJSONObject: json))])
        await script.set("PUT /api/tests/\(Self.app)/t-1", [.done])
        for (tool, input) in [("edit_test", ["settings": ["quiet": 1]]), ("set_video", ["video": "scout"])] as [(String, [String: Any])] {
            _ = try await text(tool, ["test": "t-1"].merging(input) { $1 })
            let put = await script.asked.last
            let sent = try JSONSerialization.jsonObject(with: try XCTUnwrap(put).body) as? [String: Any]
            XCTAssertEqual((sent?["settings"] as? [String: Any])?["later"] as? Int, 1, tool)
        }
    }

    func testDeleteStepAsksFirst() async throws {
        let test = try saveTest()
        var input = of(test, ["delete_step": 2])
        let ask = try await text("edit_test", input)
        assert(ask, has: "2. select", "Live", "Ask the person")
        XCTAssertEqual(try load(test), test)
        // The code is for that step alone, and not for another change with it.
        input["code"] = try code(in: ask)
        assert(try await text("edit_test", input.merging(["delete_step": 1]) { $1 }), has: "That code doesn't allow this")
        assert(try await text("edit_test", input.merging(["name": "Start"]) { $1 }), has: "That code doesn't allow this")
        XCTAssertEqual(try load(test), test)
        assert(try await text("edit_test", input), has: "2. select")
        XCTAssertEqual(try load(test).steps.map(\.id), ["s-00000001", "s-00000003"])
        assert(try await text("edit_test", input), has: "That code doesn't allow this")
        XCTAssertEqual(try load(test).steps.count, 2)
        assert(try await refusal("edit_test", of(test, ["delete_step": 0])), has: "1 to 2")
    }

    func testDeleteStepNamesItsAnswers() async throws {
        let test = try saveTest()
        try saveAnswers(of: test)
        var input = of(test, ["delete_step": 2])
        let ask = try await text("edit_test", input)
        assert(ask, has: "2 recorded answers", "1 of them edited", "accepted screens")
        // The one that was as recorded is edited now.
        var data = try store.loadData(bundleId: Self.app, testId: test.id)
        data.entries[3].edited = true
        try store.saveData(data, bundleId: Self.app, testId: test.id)
        input["code"] = try code(in: ask)
        var again = try await text("edit_test", input)
        assert(again, has: "That code doesn't allow this", "2 of them edited")
        input["code"] = try code(in: again)
        data.entries[3].body = "[]"
        try store.saveData(data, bundleId: Self.app, testId: test.id)
        again = try await text("edit_test", input)
        assert(again, has: "That code doesn't allow this")
        assert(again, hasNot: "[]")
        input["code"] = try code(in: again)
        assert(try await text("edit_test", input), has: "2 recorded answers", "2 of them edited")
        XCTAssertEqual(try store.loadData(bundleId: Self.app, testId: test.id).entries.map(\.step),
                       [nil, "s-00000001", "s-00000001", "s-00000003", "s-00000003"])
        // Data that can't be read is no reason to refuse.
        try Data("no JSON".utf8).write(to: store.testDir(Self.app, test.id).appendingPathComponent("data.json"))
        assert(try await text("edit_test", of(test, ["delete_step": 2])), has: "can't be read", "Ask the person")
    }

    func testSetVideo() async throws {
        let test = try saveTest()
        func player() throws -> PlayerSettings? { try load(test).settings?.player }
        assert(try await text("set_video", of(test, ["video": "url", "url": " https://example.com/a.m3u8?token=s3cret ", "fail_status": 404])),
               has: "https://example.com/a.m3u8?token=[masked]", "404", "every")
        XCTAssertEqual(try player(), PlayerSettings(video: .url, url: "https://example.com/a.m3u8?token=s3cret", fail: .init(status: 404)))
        _ = try await text("set_video", of(test, ["video": "url", "fail_loads": 2]))
        XCTAssertEqual(try player(), PlayerSettings(video: .url, url: "https://example.com/a.m3u8?token=s3cret", fail: .init(status: 404, loads: 2)))
        _ = try await text("set_video", of(test, ["video": "app"]))
        XCTAssertEqual(try player(), PlayerSettings(video: .app, fail: .init(status: 404, loads: 2)))
        let before = try load(test).updatedAt
        assert(try await text("set_video", of(test, ["video": "app", "fail_status": 404])), has: "Nothing to change")
        XCTAssertEqual(try load(test).updatedAt, before)
        assert(try await text("set_video", of(test, ["video": "app", "fail_status": 0])), has: "own video")
        // As in a test that never had one.
        XCTAssertNil(try player())
        XCTAssertEqual(try load(test).settings?.stepTimeout, 12)
        assert(try await refusal("set_video", of(test, ["video": "url"])), has: "`url`")
        assert(try await refusal("set_video", of(test, ["video": "scout", "url": "https://example.com/a.m3u8"])), has: "`url`")
        assert(try await refusal("set_video", of(test, ["video": "scout", "fail_loads": 1])), has: "`fail_status`")
        assert(try await refusal("set_video", of(test, ["video": "url", "url": "http://example.com/a.m3u8"])), has: "https")
        assert(try await refusal("set_video", of(test, ["video": "url", "url": "https://example.com/a?token=[masked]"])), has: "[masked]")
    }

    func testDuplicateTest() async throws {
        let test = try saveTest()
        assert(try await text("duplicate_test", of(test)), has: "Home (copy)")
        assert(try await text("duplicate_test", of(test, ["name": "Second"])), has: "Second")
        let all = try store.list(bundleId: Self.app)
        XCTAssertEqual(Set(all.map(\.name)), ["Home", "Home (copy)", "Second"])
        XCTAssertEqual(all.map(\.stepCount), [3, 3, 3])
    }

    func testDeleteTest() async throws {
        let test = try saveTest(), other = try saveTest("Other")
        let ask = try await text("delete_test", of(test))
        assert(ask, has: "Home", test.id, "3 steps", "Ask the person")
        let code = try code(in: ask)
        assert(try await text("delete_test", of(other, ["code": code])), has: "That code doesn't allow this")
        XCTAssertEqual(try store.list(bundleId: Self.app).count, 2)
        assert(try await text("delete_test", of(test, ["code": code])), has: "Deleted", "Home")
        XCTAssertEqual(try store.list(bundleId: Self.app).map(\.id), [other.id])
    }

    func testDeleteCodeEndsWithNewAnswersOrRuns() async throws {
        let test = try saveTest()
        try saveAnswers(of: test)
        var input = of(test)
        let ask = try await text("delete_test", input)
        assert(ask, has: "7 recorded answers", "4 of them edited", "no runs", "accepted screens")
        input["code"] = try code(in: ask)
        var data = try store.loadData(bundleId: Self.app, testId: test.id)
        data.entries[1].status = 500
        try store.saveData(data, bundleId: Self.app, testId: test.id)
        var edited = try await text("delete_test", input)
        assert(edited, has: "That code doesn't allow this")
        // Edited once more, to a body as long as the one before, which only the answer itself tells.
        input["code"] = try code(in: edited)
        data.entries[2].body = "[]"
        try store.saveData(data, bundleId: Self.app, testId: test.id)
        edited = try await text("delete_test", input)
        assert(edited, has: "That code doesn't allow this")
        input["code"] = try code(in: edited)
        try store.saveRun(TestRun(id: "r-00000001", testId: test.id, bundleId: Self.app, udid: "TV-1", device: "Apple TV", osVersion: "27.0",
                                  startedAt: 1, status: .passed, steps: []))
        let played = try await text("delete_test", input)
        assert(played, has: "That code doesn't allow this", "1 run")
        input["code"] = try code(in: played)
        assert(try await text("delete_test", input), has: "Deleted")
    }

    func testChangesAreLoggedAsAI() async throws {
        let test = try saveTest()
        _ = try await text("add_check", of(test, ["step": 0, "kind": "noApiErrors"]))
        _ = try await text("edit_test", of(test, ["settings": ["quiet": 1]]))
        _ = try await text("set_video", of(test, ["video": "app"]))
        for (tool, input) in [("remove_check", ["check": "c-00000001"]), ("edit_test", ["delete_step": 3])] as [(String, [String: Any])] {
            let ask = try await text(tool, of(test, input))
            _ = try await text(tool, of(test, input).merging(["code": try code(in: ask)]) { $1 })
        }
        let changes = store.loadChanges(bundleId: Self.app, testId: test.id)
        XCTAssertEqual(changes.map(\.kind), [.checkAdded, .settingChanged, .videoChanged, .checkRemoved, .stepDeleted])
        XCTAssertEqual(Set(changes.map(\.by)), [.ai])
    }

    // MARK: Files

    func testExportTest() async throws {
        let test = try saveTest(), file = root.appendingPathComponent("home.scout").path
        assert(try await text("export_test", of(test, ["file": file])), has: file, "not masked")
        XCTAssertTrue(MCPTool.all(context).first { $0.name == "export_test" }!.description.contains("not masked"))
        let size = try Data(contentsOf: URL(fileURLWithPath: file)).count
        XCTAssertGreaterThan(size, 0)
        assert(try await refusal("export_test", of(test, ["file": file])), has: "already exists")
        assert(try await refusal("export_test", of(test, ["file": "home.scout"])), has: "full path")
    }

    /// Exports a test, then deletes it.
    private func exported() async throws -> (test: UITestCase, file: String) {
        let test = try saveTest(), file = root.appendingPathComponent("home.scout").path
        _ = try await text("export_test", of(test, ["file": file]))
        return (test, file)
    }

    func testImportTest() async throws {
        let (test, file) = try await exported()
        // There already: which of the two is for the person to say.
        assert(try await refusal("import_test", ["file": file]), has: "Home", test.id, "copy", "replace")
        assert(try await text("import_test", ["file": file, "mode": "copy"]), has: "Home", "3 steps", Self.app)
        XCTAssertEqual(try store.list(bundleId: Self.app).count, 2)
        try store.delete(bundleId: Self.app, id: test.id)
        assert(try await text("import_test", ["file": file]), has: test.id, "3 steps")
        XCTAssertEqual(try load(test).steps, test.steps)

        assert(try await refusal("import_test", ["file": "home.scout"]), has: "full path")
        assert(try await refusal("import_test", ["file": root.path + "/none.scout"]), has: "Couldn't read")
        try Data("no zip".utf8).write(to: root.appendingPathComponent("bad.scout"))
        let bad = try await refusal("import_test", ["file": root.path + "/bad.scout"])
        XCTAssertFalse(bad.isEmpty || bad.contains("SCOUT answered"), bad)
        let held = try FileManager.default.contentsOfDirectory(atPath: store.root.appendingPathComponent("imports").path)
        XCTAssertEqual(held, [], "an upload that isn't used is dropped")
    }

    func testReplaceImportAsksFirst() async throws {
        let (test, file) = try await exported()
        _ = try await text("edit_test", of(test, ["name": "Changed"]))
        var input: [String: Any] = ["file": file, "mode": "replace"]
        let ask = try await text("import_test", input)
        assert(ask, has: "Changed", "3 steps", "Ask the person", "edited responses", "accepted baselines", "run history stays")
        XCTAssertEqual(try load(test).name, "Changed")
        input["code"] = try code(in: ask)
        _ = try await text("edit_test", of(test, ["test": test.id, "settings": ["quiet": 1]]))
        var again = try await text("import_test", input)
        assert(again, has: "That code doesn't allow this")
        input["code"] = try code(in: again)
        // The test itself is the same, its answers aren't.
        try saveAnswers(of: test)
        again = try await text("import_test", input)
        assert(again, has: "That code doesn't allow this")
        input["code"] = try code(in: again)
        assert(try await text("import_test", input), has: "Replaced", "Home")
        XCTAssertEqual(try load(test).name, "Home")
        XCTAssertEqual(try store.list(bundleId: Self.app).count, 1)
    }

    // MARK: Recording

    /// A stand-in where recording works, with a test of three steps and an app that is open.
    private func recorder() async throws -> (Script, UITestCase) {
        let test = try saveTest(), script = try await useScript()
        await show(test, in: script)
        var made = test
        made.id = "t-new"; made.name = "New"; made.steps = []
        await script.set("POST /api/tests", [.json(made)])
        await script.set("DELETE /api/tests/\(Self.app)/t-new", [.done])
        await script.set("POST /api/record/start", [.done])
        await script.set("GET /api/live/screen", [.json(screen(element("Live", id: "tab_live", focused: true), steps: 0))])
        return (script, test)
    }

    private func sent(_ what: String, to script: Script) async throws -> [String: AnyHashable]? {
        guard let asked = await script.asked.last(where: { $0.what == what }) else { return nil }
        return try JSONSerialization.jsonObject(with: asked.body) as? [String: AnyHashable]
    }

    /// A test from another Mac can have such an id, which SCOUT refuses to read by itself.
    func testAnswerWithAnUnusualId() async throws {
        let (script, test) = try await recorder(), path = "/api/tests/\(Self.app)/\(test.id)"
        var odd = answers(of: test)[4]
        odd.id = "entry 1"
        await script.set("GET \(path)/data", [.json(Items(items: [DataEntrySummary(odd)]))])
        await script.set("GET \(path)/data/entry 1", [.no(.badRequest, "Invalid id")])
        await script.set("GET \(path)/data/entry%201", [.no(.badRequest, "Invalid id")])
        await script.set("GET \(path)/runs", [.json(Items(items: [RunSummary]()))])
        assert(try await text("delete_test", of(test)), has: "1 recorded answer, 1 of them edited", "Ask the person")
        assert(try await text("edit_test", of(test, ["delete_step": 2])), has: "Ask the person")
        assert(try await text("start_recording", of(test, ["from_step": 2])), has: "Ask the person")
    }

    /// Two of the same name are allowed, but may not be meant.
    func testNameOfAnotherTestIsTold() async throws {
        let (_, test) = try await recorder()
        assert(try await text("start_recording", ["name": "Home", "app": Self.app]), has: "Recording “Home” (t-new)", "called “Home” already", test.id)
        assert(try await text("start_recording", ["name": "New", "app": Self.app]), hasNot: "already")
    }

    func testStillComparingNamesGetRun() async throws {
        let (script, test) = try await recorder(), path = "/api/tests/\(Self.app)/\(test.id)"
        await script.set("GET \(path)/runs", [.json(Items(items: [RunSummary]()))])
        await script.set("DELETE \(path)", [.no(.conflict, "This test's screens are still being compared — try again in a moment")])
        var input = of(test)
        input["code"] = try code(in: try await text("delete_test", input))
        assert(try await refusal("delete_test", input), has: "still being compared", "get_run with `wait` true")
    }

    func testStartRecording() async throws {
        let (script, _) = try await recorder()
        assert(try await text("start_recording", ["name": "New", "app": Self.app]),
               has: "Recording “New”", "t-new", "press", "stop_recording", #"> "Live" [button] (tab_live)"#, "0 steps so far")
        let created = try await sent("POST /api/tests", to: script), started = try await sent("POST /api/record/start", to: script)
        XCTAssertEqual(created, ["name": "New", "bundleId": Self.app, "udid": "TV-1"])
        XCTAssertEqual(started, ["udid": "TV-1", "bundleId": Self.app, "testId": "t-new", "keepMocks": false])
        var opened = await script.asked.contains { $0.what == "POST /api/live/start" }
        XCTAssertFalse(opened, "the app is open already")

        // Without a session, press could do nothing.
        await script.set("GET /api/live", [.json(LiveState(status: .idle)), .json(ready)])
        await script.set("POST /api/live/start", [.json(LiveState(status: .starting, udid: "TV-1", bundleId: Self.app))])
        _ = try await text("start_recording", ["name": "New", "app": Self.app, "firebase_debug": true])
        let debug = try await sent("POST /api/record/start", to: script)
        XCTAssertEqual(debug?["firebaseDebug"], true)
        opened = await script.asked.contains { $0.what == "POST /api/live/start" }
        XCTAssertTrue(opened)

        assert(try await refusal("start_recording", ["app": Self.app]), has: "`name`", "`test`")
        assert(try await refusal("start_recording", ["app": Self.app, "name": "New", "test": "Home"]), has: "`name`", "`test`")
        await script.set("GET /api/simulators", [.json(Items(items: [Simulator(udid: "P", name: "iPhone", runtime: "iOS 27.0", state: "Booted")]))])
        assert(try await refusal("start_recording", ["app": Self.app, "name": "New"]), has: "tvOS only")
    }

    func testRecordOverStepsAsksFirst() async throws {
        let (script, test) = try await recorder()
        assert(try await refusal("start_recording", ["app": Self.app, "test": "Home"]), has: "3 steps", "`from_step`")
        assert(try await refusal("start_recording", ["app": Self.app, "test": "Home", "from_step": 4]), has: "1 to 3")
        var input: [String: Any] = ["app": Self.app, "test": "Home", "from_step": 2, "keep_mocks": true]
        let ask = try await text("start_recording", input)
        assert(ask, has: "2. select", "3. menu", "Ask the person")
        assert(ask, hasNot: "1. down")
        input["code"] = try code(in: ask)
        var started = try await sent("POST /api/record/start", to: script)
        XCTAssertNil(started)
        assert(try await text("start_recording", input.merging(["from_step": 1]) { $1 }), has: "That code doesn't allow this")
        assert(try await text("start_recording", input.merging(["firebase_debug": true]) { $1 }), has: "Recording “Home”", "from step 2", "press")
        started = try await sent("POST /api/record/start", to: script)
        XCTAssertEqual(started, ["udid": "TV-1", "bundleId": Self.app, "testId": test.id, "fromStepId": "s-00000002", "keepMocks": true,
                                 "firebaseDebug": true])

        // A step before failed at its check alone, so what is replaced is what was agreed.
        input["code"] = nil
        input["code"] = try code(in: try await text("start_recording", input))
        await script.set("POST /api/record/start", [.json(["leadFailed": JSONValue.string("step 1: a check failed"), "from": .number(2)])])
        assert(try await text("start_recording", input), has: "step 1: a check failed", "from step 2")
        let stops = await script.asked.filter { $0.what == "POST /api/record/stop" }.count
        XCTAssertEqual(stops, 0)

        // Someone stopped it on the page: answered like a success, but nothing records.
        input["code"] = nil
        input["code"] = try code(in: try await text("start_recording", input))
        await script.set("POST /api/record/start", [.done])
        await script.set("GET /api/live/screen", [.json(screen(element("Live")))])
        assert(try await refusal("start_recording", input), has: "stopped")
        let deleted = await script.asked.contains { $0.what.hasPrefix("DELETE") }
        XCTAssertFalse(deleted)
    }

    func testRecordingSaysWhichAnswersGo() async throws {
        let (script, test) = try await recorder()
        let input: [String: Any] = ["app": Self.app, "test": "Home", "from_step": 2]
        let all = try await text("start_recording", input)
        assert(all, has: "4 recorded answers", "2 of them edited", "also mocked", "keep_mocks", "accepted screens")
        assert(all, hasNot: "opening screen")
        assert(try await text("start_recording", input.merging(["keep_mocks": true]) { $1 }),
               has: "mocked answers stay", "mock is off", "2 recorded answers, 2 of them edited")
        assert(try await text("start_recording", input.merging(["from_step": 1]) { $1 }), has: "opening screen", "6 recorded answers")
        // None is of these steps.
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/data", [.json(Items(items: [DataEntrySummary(answers(of: test)[0])]))])
        for keep in [true, false] {
            let ask = try await text("start_recording", input.merging(["keep_mocks": keep]) { $1 })
            assert(ask, has: "Ask the person")
            assert(ask, hasNot: "answers")
        }
        // The only one is mocked.
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/data", [.json(Items(items: [DataEntrySummary(answers(of: test)[3])]))])
        let kept = try await text("start_recording", input.merging(["keep_mocks": true]) { $1 })
        assert(kept, has: "Its mocked answers stay.")
        assert(kept, hasNot: "no recorded answers")
    }

    func testRecordingCodeEndsWithNewAnswers() async throws {
        let (script, test) = try await recorder()
        var input: [String: Any] = ["app": Self.app, "test": "Home", "from_step": 2]
        input["code"] = try code(in: try await text("start_recording", input))
        var changed = answers(of: test)
        changed[1].status = 500
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/data", [.json(Items(items: changed.map(DataEntrySummary.init)))])
        let again = try await text("start_recording", input)
        assert(again, has: "That code doesn't allow this")
        input["code"] = try code(in: again)
        changed[2].body = "[]"
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/data/\(changed[2].id)", [.json(changed[2])])
        assert(try await text("start_recording", input), has: "That code doesn't allow this")
    }

    func testRecordingWithoutStepsAsksForItsAnswers() async throws {
        let (script, saved) = try await recorder()
        var test = saved
        test.steps = []
        await show(test, in: script)
        var input: [String: Any] = ["app": Self.app, "test": "Home"]
        let ask = try await text("start_recording", input)
        assert(ask, has: "opening screen", "1 recorded answer, 1 of them edited", "keep_mocks", "Ask the person")
        input["code"] = try code(in: ask)
        assert(try await text("start_recording", input), has: "Recording “Home”")
        input["code"] = nil
        // The only one is mocked, so it stays.
        var mocked = answers(of: test)[0]
        mocked.url = "https://api.example.com/home"
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/data", [.json(Items(items: [DataEntrySummary(mocked)]))])
        assert(try await text("start_recording", input.merging(["keep_mocks": true]) { $1 }), has: "Recording “Home”")
        assert(try await text("start_recording", input), has: "Ask the person")
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/data", [.json(Items(items: [DataEntrySummary]()))])
        assert(try await text("start_recording", input), has: "Recording “Home”")
    }

    /// The end of a recording saves its test, so it waits for an edit that has read one.
    func testStopWaitsForAnEdit() async throws {
        let (script, test) = try await recorder()
        var other = test
        other.id = "t-other"; other.name = "Other"
        await show(test, other, in: script)
        await script.set("PUT /api/tests/\(Self.app)/t-other", [.done])
        await script.set("POST /api/record/start", [leadFailed])
        await script.set("POST /api/record/stop", [.json(test)])
        var input: [String: Any] = ["app": Self.app, "test": "Home", "from_step": 3]
        input["code"] = try code(in: try await text("start_recording", input))
        for tool in ["stop_recording", "start_recording"] {
            await script.set("GET /api/tests/\(Self.app)/t-other", [.json(other, delay: 0.5)])
            let before = await script.asked.count
            async let edit = text("edit_test", ["app": Self.app, "test": "Other", "settings": ["quiet": 1]])
            try await Task.sleep(for: .milliseconds(150))
            if tool == "stop_recording" { _ = try await text(tool) } else { _ = try await refusal(tool, input) }
            _ = try await edit
            let asked = await script.asked[before...].map(\.what).filter { $0.hasPrefix("PUT") || $0.hasSuffix("record/stop") }
            XCTAssertEqual(asked, ["PUT /api/tests/\(Self.app)/t-other", "POST /api/record/stop"], tool)
        }
    }

    private let leadFailed = Script.Answer.json(["leadFailed": JSONValue.string("step 1: no focus"), "from": .number(1)])

    /// More would be replaced than was agreed.
    func testRecordingFromAnEarlierStepIsStopped() async throws {
        let (script, test) = try await recorder()
        await script.set("POST /api/record/start", [leadFailed])
        await script.set("POST /api/record/stop", [.json(test)])
        var input: [String: Any] = ["app": Self.app, "test": "Home", "from_step": 3]
        input["code"] = try code(in: try await text("start_recording", input))
        assert(try await refusal("start_recording", input), has: "step 1: no focus", "stopped", "as it was", "`from_step` 1", "new code")
        let stops = await script.asked.filter { $0.what == "POST /api/record/stop" }.count
        XCTAssertEqual(stops, 1)

        // Stopped on the page meanwhile, which is as good.
        await script.set("POST /api/record/stop", [.no(.conflict, "Not recording")])
        input["code"] = try code(in: try await text("start_recording", input))
        assert(try await refusal("start_recording", input), has: "as it was")

        // Someone pressed before it was stopped.
        var pressed = test
        pressed.steps = [Step(id: "s-00000009", action: .press(.up))]
        await script.set("POST /api/record/stop", [.json(pressed)])
        input["code"] = try code(in: try await text("start_recording", input))
        let changed = try await refusal("start_recording", input)
        assert(changed, has: "isn't as it was", "get_test")
        assert(changed, hasNot: "before any press")

        // SCOUT ends a recording also when it can't save it.
        await script.set("POST /api/record/stop", [.no(.internalServerError, "disk full")])
        await script.set("GET /api/live/screen", [.json(screen(element("Live")))])
        input["code"] = try code(in: try await text("start_recording", input))
        let ended = try await refusal("start_recording", input)
        assert(ended, has: "disk full", "get_test")
        assert(ended, hasNot: "still runs")
        for answer in [Script.Answer.json(screen(element("Live"), steps: 0)), .no(.conflict, LiveError.notOpen.message)] {
            await script.set("GET /api/live/screen", [answer])
            input["code"] = try code(in: try await text("start_recording", input))
            assert(try await refusal("start_recording", input), has: "disk full", "still run", "stop_recording", "before any press")
        }
    }

    /// The call that began it has answered already.
    func testLateFailureIsStoppedAndToldBeforeAPress() async throws {
        let (script, test) = try await recorder()
        var late = leadFailed
        late.delay = 0.4
        await script.set("POST /api/record/start", [late])
        await script.set("POST /api/record/stop", [.json(test)])
        await script.set("POST /api/live/press", [.json(screen(element("Live")))])
        for tool in ["press", "get_screen"] {
            var input: [String: Any] = ["app": Self.app, "test": "Home", "from_step": 3]
            input["code"] = try code(in: try await text("start_recording", input))
            context.limit = .milliseconds(100)
            assert(try await text("start_recording", input), has: "Still opening")
            context.limit = .seconds(4)
            if tool == "press" { try await Task.sleep(for: .milliseconds(800)) }
            assert(try await refusal(tool, tool == "press" ? ["steps": [["key": "up"]]] : [:]), has: "step 1: no focus", "`from_step` 1")
        }
        let asked = await script.asked.map(\.what)
        XCTAssertEqual(asked.filter { $0 == "POST /api/record/stop" }.count, 2)
        XCTAssertFalse(asked.contains("POST /api/live/press"))
    }

    func testNewRecordingThatFailsLeavesNoTest() async throws {
        let (script, _) = try await recorder()
        await script.set("POST /api/record/start", [.no(.conflict, "Already recording")])
        assert(try await refusal("start_recording", ["name": "New", "app": Self.app]), has: "Already recording", "stop_recording")
        let deleted = await script.asked.filter { $0.what == "DELETE /api/tests/\(Self.app)/t-new" }.count
        XCTAssertEqual(deleted, 1)
        // Before there is a test.
        await script.set("GET /api/live", [.json(LiveState(status: .idle))])
        await script.set("POST /api/live/start", [.no(.conflict, "A test is playing — stop it first")])
        assert(try await refusal("start_recording", ["name": "New", "app": Self.app]), has: "A test is playing", "stop_run")
        let made = await script.asked.filter { $0.what == "POST /api/tests" }.count
        XCTAssertEqual(made, 1)
    }

    func testStartRecordingStillWorking() async throws {
        let (script, _) = try await recorder()
        context.limit = .milliseconds(200)
        await script.set("GET /api/live", [.json(LiveState(status: .starting, udid: "TV-1", bundleId: Self.app))])
        await script.set("POST /api/live/start", [.json(LiveState(status: .starting, udid: "TV-1", bundleId: Self.app))])
        assert(try await text("start_recording", ["name": "New", "app": Self.app]), has: "Still opening", "get_screen")
        await script.set("GET /api/live", [.json(ready)])
        context.limit = .seconds(4)
        assert(try await text("get_screen"), has: "Recording “New”", "stop_recording")
    }

    func testStartRecordingTellsAnUntoldFailure() async throws {
        let (script, _) = try await recorder()
        context.limit = .milliseconds(50)
        let starting = LiveState(status: .starting, udid: "TV-1", bundleId: Self.app)
        await script.set("GET /api/live", [.json(starting)])
        await script.set("POST /api/live/start", [.json(starting)])
        let input: [String: Any] = ["name": "New", "app": Self.app]
        assert(try await text("start_recording", input), has: "Still opening")
        await script.set("GET /api/live", [.json(LiveState(status: .failed, reason: "The app didn't connect in time"))])
        try await Task.sleep(for: .milliseconds(200))
        await script.set("GET /api/live", [.json(ready)])
        context.limit = .seconds(4)
        assert(try await text("start_recording", input), has: "The app didn't connect in time", "Recording “New”")
    }

    func testStopRecording() async throws {
        let (script, test) = try await recorder()
        await script.set("POST /api/record/stop", [.json(test)])
        // Steps are there, but none is of this recording.
        let none = try await text("stop_recording")
        assert(none, has: "Nothing was recorded", "Home", "as it was", "3 steps")
        assert(none, hasNot: "add_check")
        await script.set("GET /api/live/screen", [.no(.conflict, LiveError.notOpen.message)])
        assert(try await text("stop_recording"), has: "Home", "1. down", "couldn't tell")
        await script.set("GET /api/live/screen", [.json(screen(element("Live"), steps: 2))])
        let some = try await text("stop_recording")
        assert(some, has: "Home", test.id, "1. down", "2. select", "add_check")
        assert(some, hasNot: "couldn't tell")
        var empty = test
        empty.steps = []
        await script.set("POST /api/record/stop", [.json(empty)])
        assert(try await text("stop_recording"), has: "no steps", "start_recording")
        await script.set("POST /api/record/stop", [.no(.conflict, "Not recording")])
        assert(try await refusal("stop_recording"), has: "Not recording", "start_recording")
        // SCOUT ends a recording also when it can't save it.
        await script.set("POST /api/record/stop", [.no(.internalServerError, "disk full")])
        assert(try await refusal("stop_recording"), hasNot: "has ended")
        await script.set("GET /api/live/screen", [.json(screen(element("Live"), steps: 2)), .json(screen(element("Live")))])
        assert(try await refusal("stop_recording"), has: "disk full", "The recording has ended", "get_test")
    }

    func testStopWhileStillStarting() async throws {
        let (script, test) = try await recorder()
        await script.set("POST /api/record/start", [.init(status: .noContent, delay: 0.5)])
        await script.set("POST /api/record/stop", [.no(.conflict, "Not recording")])
        context.limit = .milliseconds(100)
        assert(try await text("start_recording", ["name": "New", "app": Self.app]), has: "Still opening")
        let early = try await refusal("stop_recording")
        assert(early, has: "still opening", "“New”", "get_screen")

        // Stopped before anyone was told that it started: no news any more.
        try await Task.sleep(for: .milliseconds(700))
        await script.set("POST /api/record/stop", [.json(test)])
        context.limit = .seconds(4)
        _ = try await text("stop_recording")
        assert(try await text("get_screen"), hasNot: "Recording “New”")
    }

    /// SCOUT records from before the app is launched, and its start fails once it is stopped.
    func testStopWhileTheAppLaunches() async throws {
        let (script, test) = try await recorder()
        var empty = test
        empty.steps = []
        await show(empty, in: script)
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/data", [.json(Items(items: [DataEntrySummary]()))])
        await script.set("GET /api/live/screen", [.no(.conflict, LiveError.starting.message)])
        for (input, name) in [(["name": "New"], "New"), (["test": "Home"], "Home")] {
            let isNew = name == "New"
            await script.set("POST /api/record/start", [.init(status: .noContent, delay: 0.6)])
            var stopped = empty
            if isNew { stopped.id = "t-new"; stopped.name = "New" }
            await script.set("POST /api/record/stop", [.json(stopped)])
            context.limit = .milliseconds(100)
            assert(try await text("start_recording", input.merging(["app": Self.app]) { $1 }), has: "Still opening")
            let answer = try await text("stop_recording")
            assert(answer, has: "cancelled", name, isNew ? "is deleted" : "as it was")
            assert(answer, hasNot: "delete_test")
            // It isn't news that this start failed.
            await script.set("GET /api/live/screen", [.json(screen(element("Live")))])
            assert(try await text("get_screen"), has: "Live")
        }
        let deleted = Set(await script.asked.map(\.what).filter { $0.hasPrefix("DELETE") })
        XCTAssertEqual(deleted, ["DELETE /api/tests/\(Self.app)/t-new"])
    }

    /// An imported file can hold any name.
    func testNamesStayOnOneLine() async throws {
        let test = try saveTest("A\nB"), file = root.appendingPathComponent("home.scout").path
        assert(try await text("list_tests", ["app": Self.app]), has: "A B (\(test.id))")
        assert(try await text("get_test", of(test)), has: "“A B”")
        _ = try await text("export_test", of(test, ["file": file]))
        let refused = try await refusal("import_test", ["file": file])
        assert(refused, has: "“A B”")
        assert(refused, hasNot: "A\nB")
        assert(try await text("import_test", ["file": file, "mode": "copy"]), hasNot: "A\nB")
        assert(try await text("duplicate_test", of(test)), hasNot: "A\nB")
        let (script, _) = try await recorder()
        await script.set("POST /api/record/stop", [.json(test)])
        for steps in [0, 1] {
            await script.set("GET /api/live/screen", [.json(screen(element("Live"), steps: steps))])
            assert(try await text("stop_recording"), hasNot: "A\nB")
        }
    }

    /// add_check has used the screen since, so that the app opened is old news.
    func testAddCheckOnLiveScreenDropsTheOpening() async throws {
        let (script, test) = try await recorder()
        await script.set("POST /api/record/start", [.init(status: .noContent, delay: 0.3)])
        context.limit = .milliseconds(100)
        assert(try await text("start_recording", ["name": "New", "app": Self.app]), has: "Still opening")
        try await Task.sleep(for: .milliseconds(500))
        await script.set("GET /api/tests/\(Self.app)/\(test.id)/steps/s-00000001/screen", [.json(StepScreen())])
        _ = try await refusal("add_check", ["test": "Home", "step": 1, "kind": "visible", "element": "Nope"])
        assert(try await text("get_screen"), hasNot: "Recording “New”")
    }

    func testWhatAsksFirst() {
        XCTAssertEqual(MCPTool.tests(context).filter(\.asksFirst).map(\.name),
                       ["start_recording", "edit_test", "remove_check", "delete_test", "import_test"])
    }
}

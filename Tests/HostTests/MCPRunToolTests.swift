import CoreGraphics
import Hummingbird
import ImageIO
import Shared
import UITest
import UniformTypeIdentifiers
import XCTest
@testable import Host

/// The tools for answers, runs and reports: what is stored with the real server on a temporary root, what plays with a
/// stand-in.
final class MCPRunToolTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private var servers: [Task<Void, Error>] = []
    private var context: ToolContext!

    private static let app = "com.example.app"
    private static let home = "GET api.example.com/home"
    private let tv = Simulator(udid: "TV-1", name: "Apple TV", runtime: "tvOS 27.0", state: "Booted")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("run-tools-\(UUID().uuidString)")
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

    /// From here on a stand-in answers instead of the real server; it has `tests`.
    private func useScript(_ tests: UITestCase...) async throws -> Script { try await useScript(tests) }

    private func useScript(_ tests: [UITestCase]) async throws -> Script {
        let script = Script(), port = try CallerCheckTests.freePort(), router = Router()
        for method in [HTTPRequest.Method.get, .post, .put, .delete] {
            router.on("**", method: method) { req, _ -> Response in
                let body = Data(buffer: try await req.body.collect(upTo: 1 << 20))
                let a = await script.answer(.init(what: "\(method) \(req.uri.path)", query: [:], body: body))
                if a.delay > 0 { try await Task.sleep(for: .seconds(a.delay)) }
                return Response(status: a.status, body: .init(byteBuffer: ByteBuffer(data: a.data)))
            }
        }
        await script.set("GET /api/version", [.json(VersionInfo(version: "1.2.3"))])
        await script.set("GET /api/simulators", [.json(Items(items: [tv]))])
        await script.set("GET /api/live", [.json(LiveState(status: .ready, udid: "TV-1", bundleId: Self.app))])
        await script.set("GET /api/simulators/TV-1/apps", [.json(Items(items: [InstalledApp]()))])
        await script.set("GET /api/run", [.json(RunNow(run: nil))])
        await script.set("POST /api/run/start", [.done])
        await script.set("GET /api/tests", [.json(Items(items: tests.map {
            TestSummary(id: $0.id, name: $0.name, bundleId: $0.bundleId, stepCount: $0.steps.count, updatedAt: 0)
        }))])
        for t in tests {
            await script.set("GET /api/tests/\(Self.app)/\(t.id)", [.json(t)])
            await script.set("GET /api/tests/\(Self.app)/\(t.id)/runs", [.json(Items(items: [RunSummary]()))])
        }
        let app = Application(router: router, configuration: .init(address: .hostname("127.0.0.1", port: port)))
        try await serve(on: port) { try await app.runService() }
        return script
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

    private func of(_ test: UITestCase, _ more: [String: Any] = [:]) -> [String: Any] {
        ["test": test.name, "app": Self.app].merging(more) { $1 }
    }

    private func mock(_ test: UITestCase, _ action: String, _ more: [String: Any] = [:]) -> [String: Any] {
        of(test, ["endpoint": "/home", "action": action].merging(more) { $1 })
    }

    private func entry(_ id: String, _ step: String?, _ path: String, _ body: String, host: String = "api.example.com") -> RecordedEntry {
        RecordedEntry(id: id, step: step, method: "GET", url: "https://\(host)\(path)", op: nil, vars: nil, status: 200,
                      headers: [:], body: body, edited: false)
    }

    /// A saved test of three steps. `/home` was answered twice, `/profile` once, and a login host is never mocked.
    private func saveTest(_ name: String = "Home") throws -> UITestCase {
        var t = try store.create(name: name, bundleId: Self.app, platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        t.steps = [.down, .select, .menu].enumerated().map { i, key in
            Step(id: "s-0000000\(i + 1)", action: .press(key), screenshot: true, screen: true)
        }
        t.steps[1].target = StepTarget(identifier: "tab_live", label: "Live", frame: Rect(x: 0, y: 0, w: 100, h: 50))
        t.steps[1].checks = [Check(id: "c-00000001", kind: .noApiErrors)]
        t.settings = TestSettings(stepTimeout: 12)
        try store.save(t)
        try store.saveData(RecordedData(entries: [
            entry("d-00000001", nil, "/home?access_token=abc", #"{"title":"Hello","access_token":"s3cret","id":9007199254740993}"#),
            entry("d-00000002", "s-00000002", "/home", #"{"title":"Again","access_token":"s3cret2","id":1}"#),
            entry("d-00000003", "s-00000001", "/profile", #"{"name":"Ann"}"#),
            entry("d-00000004", nil, "/login", "{}", host: "iam.example.com"),
        ]), bundleId: Self.app, testId: t.id)
        return try store.load(bundleId: Self.app, id: t.id)
    }

    private func answers(_ t: UITestCase) throws -> [RecordedEntry] { try store.loadData(bundleId: Self.app, testId: t.id).entries }
    private func mocked(_ t: UITestCase) throws -> [String] { try store.load(bundleId: Self.app, id: t.id).settings?.mockEndpoints ?? [] }

    /// Step 1 passed, a check of step 2 failed, step 3 was not played.
    private func failedRun(_ t: UITestCase, id: String = "r-00000001", at: Double = Date().timeIntervalSince1970 + 60) -> TestRun {
        TestRun(id: id, testId: t.id, bundleId: Self.app, udid: "TV-1", device: "Apple TV", osVersion: "27.0", startedAt: at,
                finishedAt: at + 5, status: .failed, steps: [
                    RunStep(stepId: "s-00000001", status: .passed, startedAt: at),
                    RunStep(stepId: "s-00000002", status: .failed, startedAt: at, error: "A check failed", checks: [
                        CheckResult(checkId: "c-00000001", passed: false, expected: "No API errors", actual: "GET /home 500, GET /me?token=abc"),
                    ]),
                    RunStep(stepId: "s-00000003", status: .skipped),
                ], launch: RunLaunch(requests: [], events: []))
    }

    private func png(_ url: URL, gray: CGFloat) throws {
        let ctx = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    /// A text of the app can't look like a line of the answer.
    func testNamesOfARunStayOnOneLine() async throws {
        let test = try saveTest("A\nB")
        var run = failedRun(test)
        run.steps[1].dataMisses = [RunRequest(method: "GET", host: "api.example.com", path: "/a\u{2028}b", op: "Home\nPage")]
        try store.saveRun(run)
        assert(try await text("get_run", of(test)), has: "GET api.example.com/a b (Home Page)")
        let script = try await useScript(test)
        await script.set("GET /api/run", [playing(test)])
        assert(try await text("get_run"), has: "Playing “A B”")
    }

    /// A stored run whose screens of steps 1 and 2 are black where the recording is white.
    private func runWithOtherScreens(_ t: UITestCase) throws -> TestRun {
        var run = failedRun(t)
        run.status = .passed
        run.screenInputs = ScreenInputs(editedEndpoints: [], maxDiffPercent: 0.1, minSpotPercent: 0.002)
        try store.saveRun(run)
        for i in 0..<2 {
            let step = t.steps[i].id
            try png(store.stepImageURL(bundleId: Self.app, testId: t.id, stepId: step), gray: 1)
            try store.saveStepScreen(StepScreen(settled: true), bundleId: Self.app, testId: t.id, stepId: step)
            try png(store.runImageURL(bundleId: Self.app, testId: t.id, runId: run.id, stepId: step), gray: 0)
            run.steps[i] = RunStep(stepId: step, status: .passed, startedAt: run.startedAt, screenshot: true)
        }
        try store.saveRun(run)
        return run
    }

    // MARK: list_responses

    func testListResponses() async throws {
        let test = try saveTest()
        _ = try await text("mock_response", mock(test, "recorded"))
        let all = try await text("list_responses", of(test))
        assert(all, has: "\(Self.home), mocked, 2 answers", "d-00000001", "opening screen", "d-00000002", "step 2", "200",
               "GET api.example.com/profile, real API, 1 answer", "GET iam.example.com/login", "never mocked")
        assert(all, hasNot: "edited", "cut here", "one endpoint")
        assert(try await text("list_responses", of(test, ["endpoint": "PROFILE"])), hasNot: "/home")
        assert(try await refusal("list_responses", of(test, ["endpoint": "/nope"])), has: "/nope", Self.home)
    }

    func testCutListNamesEndpoint() async throws {
        let test = try saveTest()
        try edit(test) { all in
            all += (10..<99).map { i in entry("d-000000\(i)", nil, "/\(String(repeating: "x", count: 250))\(i)", "{}") }
        }
        assert(try await text("list_responses", of(test)), has: "cut here", "`endpoint` lists only the answers of one endpoint")
        assert(try await text("list_responses", of(test, ["endpoint": "xxx"])), hasNot: "lists only")
    }

    func testListResponsesShowsOneBody() async throws {
        let test = try saveTest()
        let whole = try await text("list_responses", of(test, ["entry": "d-00000001"]))
        assert(whole, has: "Hello", "[masked]", "9007199254740993", "opening screen")
        assert(whole, hasNot: "s3cret", "abc")
        assert(try await text("list_responses", of(test, ["entry": "d-00000001", "path": "title"])), has: #""Hello""#)
        assert(try await text("list_responses", of(test, ["entry": "d-00000001", "path": "access_token"])), hasNot: "s3cret")
        assert(try await refusal("list_responses", of(test, ["entry": "d-0000000f"])), has: "d-0000000f", "list_responses")
        // No route has such a path.
        assert(try await refusal("list_responses", of(test, ["entry": "d-1/x"])), has: "Answer d-1/x: Invalid id", "list_responses")
        assert(try await refusal("list_responses", of(test, ["path": "title"])), has: "`entry`")
        // The answer behind an edit is a body too.
        _ = try await text("mock_response", mock(test, "change", ["body": #"{"title":"New"}"#, "status": 500]))
        let edited = try await text("list_responses", of(test, ["entry": "d-00000001"]))
        assert(edited, has: "New", "500", "edited", "recorded status was 200")
        assert(edited, hasNot: "s3cret")
    }

    func testNoResponses() async throws {
        let test = try store.create(name: "Empty", bundleId: Self.app, platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        assert(try await text("list_responses", of(test)), has: "no recorded answers", "start_recording")
        assert(try await refusal("mock_response", mock(test, "recorded")), has: "no recorded answers", "start_recording")
    }

    func testUnreadableDataIsToldAsIs() async throws {
        let test = try saveTest()
        let files = FileManager.default.enumerator(at: store.root, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
        try Data("{".utf8).write(to: try XCTUnwrap(files.first { $0.lastPathComponent == "data.json" }))
        assert(try await refusal("list_responses", of(test)), has: "Couldn't read the recorded data (data.json)")
        assert(try await refusal("mock_response", mock(test, "real")), has: "Couldn't read the recorded data (data.json)")
    }

    // MARK: mock_response

    func testMockRecordedAndReal() async throws {
        let test = try saveTest()
        let hint = "open_app with `test`, press to the step, add_check"
        assert(try await text("mock_response", mock(test, "recorded")), has: Self.home, "mocked", "2 recorded answers", "run_tests", hint)
        XCTAssertEqual(try mocked(test), [Self.home])
        _ = try await text("mock_response", mock(test, "recorded"))
        XCTAssertEqual(try mocked(test), [Self.home])
        let real = try await text("mock_response", mock(test, "real"))
        assert(real, has: Self.home, "real API")
        assert(real, hasNot: hint)
        XCTAssertEqual(try mocked(test), [])
        XCTAssertEqual(try store.load(bundleId: Self.app, id: test.id).settings?.stepTimeout, 12)
        assert(try await refusal("mock_response", mock(test, "recorded", ["endpoint": "login"])), has: "iam.example.com", "never mocked")
        assert(try await refusal("mock_response", mock(test, "recorded", ["status": 500])), has: "`status`", "change")
        assert(try await refusal("mock_response", mock(test, "real", ["step": 2])), has: "`step`")
    }

    func testChangeOneFieldKeepsMaskedValues() async throws {
        let test = try saveTest()
        let answer = try await text("mock_response", mock(test, "change", ["set": ["title": "Bye", "access_token": "n3w"]]))
        assert(answer, has: Self.home, "mocked now", "d-00000001", "opening screen", "d-00000002", "step 2",
               #"title from "Hello" to "Bye""#, #"title from "Again" to "Bye""#, "[masked]",
               "open_app with `test`, press to the step, add_check")
        assert(answer, hasNot: "s3cret", "n3w")
        _ = try await text("mock_response", mock(test, "change", ["set": ["title": "Bye"], "status": 404, "step": 0]))
        let saved = try answers(test)
        XCTAssertEqual(saved[0].body, #"{"title":"Bye","access_token":"n3w","id":9007199254740993}"#)
        XCTAssertEqual(saved.map(\.status), [404, 200, 200, 200])
        XCTAssertEqual(saved.map(\.edited), [true, true, false, false])
        XCTAssertEqual(try mocked(test), [Self.home])
    }

    func testSetAsAString() async throws {
        let test = try saveTest()
        assert(try await text("mock_response", mock(test, "change", ["set": #"{"title":"Bye"}"#])), has: #"title from "Hello" to "Bye""#)
        XCTAssertTrue(try answers(test)[0].body.contains(#""title":"Bye""#))
    }

    func testChangeOfOneStep() async throws {
        let test = try saveTest()
        let answer = try await text("mock_response", mock(test, "change", ["step": 2, "status": 500, "body": ""]))
        assert(answer, has: "d-00000002", "status from 200 to 500", "body")
        assert(answer, hasNot: "d-00000001", "edited before")
        XCTAssertEqual(try answers(test).map(\.status), [200, 500, 200, 200])
        XCTAssertEqual(try answers(test)[1].body, "")
        assert(try await refusal("mock_response", mock(test, "change", ["step": 3, "status": 500])), has: "step 3", "opening screen", "step 2")
        // Over an edit, a person's or an AI's.
        assert(try await text("mock_response", mock(test, "change", ["step": 2, "status": 503])), has: "edited before")
        // Already so: saving it would mark it as edited.
        assert(try await text("mock_response", mock(test, "change", ["step": 0, "status": 200])), has: "already")
        XCTAssertFalse(try answers(test)[0].edited)
    }

    func testMaskIsRefused() async throws {
        let test = try saveTest(), before = try answers(test)
        for input: [String: Any] in [["body": #"{"access_token":"[masked]"}"#], ["set": ["title": "[masked]"]],
                                     ["set": ["title": ["a": ["x", "Bearer [masked]"]]]], ["set": ["title": ["[masked]": 1]]]] {
            assert(try await refusal("mock_response", mock(test, "change", input)), has: "[masked]", "hidden value")
        }
        XCTAssertEqual(try answers(test), before)
        XCTAssertEqual(try mocked(test), [])
    }

    func testChangeRefusesBadInputs() async throws {
        let test = try saveTest(), before = try answers(test)
        assert(try await refusal("mock_response", mock(test, "change")), has: "`status`", "`set`", "`body`")
        assert(try await refusal("mock_response", mock(test, "change", ["set": ["title": 1], "body": "{}"])), has: "`set`", "`body`")
        assert(try await refusal("mock_response", mock(test, "change", ["set": "title"])), has: "`set`", "object")
        assert(try await refusal("mock_response", mock(test, "change", ["status": 99])), has: "100")
        assert(try await refusal("mock_response", mock(test, "change", ["set": ["title": 9_007_199_254_740_993]])), has: "too large")
        // It fits the first answer alone, so neither is changed.
        assert(try await refusal("mock_response", mock(test, "change", ["set": ["none.deep": 1]])), has: "d-00000001", "none", "Nothing was changed")
        XCTAssertEqual(try answers(test), before)
    }

    func testChangeThatFailsHalfway() async throws {
        let test = try saveTest(), entries = try answers(test), script = try await useScript(test)
        let data = "/api/tests/\(Self.app)/\(test.id)/data"
        await script.set("GET \(data)", [.json(Items(items: entries.map(DataEntrySummary.init)))])
        for e in entries { await script.set("GET \(data)/\(e.id)", [.json(e)]) }
        await script.set("PUT \(data)/d-00000001", [.done])
        await script.set("PUT \(data)/d-00000002", [.no(.conflict, "A test is playing — stop it first")])
        let failed = try await refusal("mock_response", mock(test, "change", ["status": 500]))
        assert(failed, has: "Changed: d-00000001 (opening screen)", "Not changed: d-00000002 (step 2)", "stop_run", "not mocked")
        let put = await script.asked.contains { $0.what == "PUT /api/tests/\(Self.app)/\(test.id)" }
        XCTAssertFalse(put)
        // All changed, but the mock can't be turned on.
        await script.set("PUT \(data)/d-00000002", [.done])
        await script.set("PUT /api/tests/\(Self.app)/\(test.id)", [.no(.internalServerError, "no space")])
        assert(try await refusal("mock_response", mock(test, "change", ["status": 500])), has: "d-00000001", "d-00000002", "not mocked", "no space")
    }

    func testRestore() async throws {
        let test = try saveTest(), before = try answers(test)
        assert(try await refusal("mock_response", mock(test, "restore")), has: "the recorded one already")
        _ = try await text("mock_response", mock(test, "change", ["step": 2, "status": 500]))
        let answer = try await text("mock_response", mock(test, "restore"))
        assert(answer, has: "d-00000002 (step 2)", "edited answer", "replaced", "d-00000001", "the recorded one already")
        XCTAssertEqual(try answers(test), before)
        // From a SCOUT that didn't keep the recorded answer.
        var old = before
        old[1].edited = true
        try store.saveData(RecordedData(entries: old), bundleId: Self.app, testId: test.id)
        assert(try await refusal("mock_response", mock(test, "restore", ["step": 2])), has: "before SCOUT kept originals")
    }

    /// Step 2 asked `/items` twice, and a GraphQL operation twice.
    private func saveTwins() throws -> UITestCase {
        let test = try saveTest()
        var data = try store.loadData(bundleId: Self.app, testId: test.id)
        data.entries += [
            entry("d-00000005", "s-00000002", "/items?category=a&token=abc", #"{"n":1}"#),
            entry("d-00000006", "s-00000002", "/items?category=b", #"{"n":2}"#),
            entry("d-00000007", "s-00000002", "/graphql", "{}"), entry("d-00000008", "s-00000002", "/graphql", "{}"),
        ]
        for i in [6, 7] {
            data.entries[i].op = "Row"
            data.entries[i].vars = "{\"id\":\(i),\n\"token\":\"abc\"}"
        }
        try store.saveData(data, bundleId: Self.app, testId: test.id)
        return test
    }

    func testListTellsAnswersOfOneStepApart() async throws {
        let test = try saveTwins(), list = try await text("list_responses", of(test))
        assert(list, has: "d-00000005  step 2  200  7 bytes  ?category=a&token=[masked]", "d-00000006  step 2  200  7 bytes  ?category=b",
               #"{"id":6, "token":"[masked]"}"#, #"{"id":7,"#)
        assert(list, hasNot: "abc")
        let one = try await text("list_responses", of(test, ["entry": "d-00000007"]))
        assert(one, has: "Variables: {")
        XCTAssertFalse(one.contains(",\n\"token\""), one)
    }

    func testLongRequestsAreCut() async throws {
        let test = try saveTwins()
        var data = try store.loadData(bundleId: Self.app, testId: test.id)
        for i in [6, 7] { data.entries[i].vars = #"{"id":\#(i),"q":"\#(String(repeating: "x", count: 400))","last":\#(i)}"# }
        try store.saveData(data, bundleId: Self.app, testId: test.id)
        let all = try await text("list_responses", of(test))
        assert(all, has: #"{"id":6,"#, "`endpoint` shows more")
        assert(all, hasNot: String(repeating: "x", count: 151), #""last""#)
        let one = try await text("list_responses", of(test, ["endpoint": "gql:Row"]))
        assert(one, has: #""last":6}"#, #""last":7}"#)
        assert(one, hasNot: "shows more")
    }

    func testMockOneAnswer() async throws {
        let test = try saveTwins(), before = try answers(test)
        let one: [String: Any] = ["endpoint": "/items", "entry": "d-00000006"]
        let answer = try await text("mock_response", mock(test, "change", one.merging(["status": 500]) { $1 }))
        assert(answer, has: "Changed 1 answer", "d-00000006")
        assert(answer, hasNot: "d-00000005")
        XCTAssertEqual(try answers(test).map(\.edited), [false, false, false, false, false, true, false, false])
        _ = try await text("mock_response", mock(test, "change", ["endpoint": "/items", "entry": "d-00000005", "status": 404]))
        assert(try await text("mock_response", mock(test, "restore", one)), has: "d-00000006")
        XCTAssertEqual(try answers(test).map(\.status), [200, 200, 200, 200, 404, 200, 200, 200])
        XCTAssertEqual(try answers(test)[5], before[5])

        assert(try await refusal("mock_response", mock(test, "change", ["entry": "d-00000005", "status": 500])),
               has: "d-00000005", Self.home, "d-00000001", "d-00000002")
        assert(try await refusal("mock_response", mock(test, "restore", one.merging(["step": 2]) { $1 })), has: "`entry`", "`step`")
        assert(try await refusal("mock_response", mock(test, "recorded", one)), has: "`entry`", "change")
    }

    func testMockWhileTheTestIsRecorded() async throws {
        let test = try saveTest(), entries = try answers(test), script = try await useScript(test)
        let path = "/api/tests/\(Self.app)/\(test.id)", no = Script.Answer.no(.conflict, "This test is being recorded — stop recording first")
        await script.set("GET \(path)/data", [.json(Items(items: entries.map(DataEntrySummary.init)))])
        for e in entries {
            await script.set("GET \(path)/data/\(e.id)", [.json(e)])
            await script.set("PUT \(path)/data/\(e.id)", [no])
            await script.set("POST \(path)/data/\(e.id)/restore", [no])
        }
        await script.set("PUT \(path)", [no])
        for (action, more) in [("change", ["status": 500]), ("restore", [:]), ("recorded", [:])] {
            assert(try await refusal("mock_response", mock(test, action, more)), has: "being recorded", "stop_recording")
        }
    }

    /// Only the choice to mock is made again: the answers are saved by then.
    func testMockOnAnOldCopy() async throws {
        let test = try saveTest(), entries = try answers(test), script = try await useScript(test)
        let path = "/api/tests/\(Self.app)/\(test.id)"
        var later = test
        later.updatedAt += 1
        later.settings?.mockEndpoints = ["GET api.example.com/profile"]
        await script.set("GET \(path)/data", [.json(Items(items: entries.map(DataEntrySummary.init)))])
        for e in entries {
            await script.set("GET \(path)/data/\(e.id)", [.json(e)])
            await script.set("PUT \(path)/data/\(e.id)", [.done])
        }
        await script.set("GET \(path)", [.json(test), .json(test), .json(later)])
        await script.set("PUT \(path)", [.no(.conflict, testChanged), .json(SavedAt(updatedAt: 9))])
        _ = try await text("mock_response", mock(test, "change", ["status": 500]))
        var asked = await script.asked
        XCTAssertEqual(asked.filter { $0.what.hasPrefix("PUT \(path)/data") }.count, 2)
        let sent = try JSONDecoder().decode(UITestCase.self, from: XCTUnwrap(asked.last { $0.what == "PUT \(path)" }).body)
        XCTAssertEqual(sent.updatedAt, later.updatedAt)
        XCTAssertEqual(sent.settings?.mockEndpoints, ["GET api.example.com/profile", "GET api.example.com/home"])

        await script.set("GET \(path)", [.json(test)])
        await script.set("PUT \(path)", [.no(.conflict, testChanged)])
        assert(try await refusal("mock_response", mock(test, "recorded")),
               has: "This test was changed on the page at the same moment; read it again with get_test")
        asked = await script.asked
        XCTAssertEqual(asked.filter { $0.what == "PUT \(path)" }.count, 4)
    }

    func testUnknownEndpointListsEndpoints() async throws {
        let test = try saveTest()
        assert(try await refusal("mock_response", mock(test, "recorded", ["endpoint": "/live"])),
               has: "/live", "start_recording", "Its endpoints are:", Self.home, "GET api.example.com/profile",
               "hosts in its dataExcludeHosts", "never recorded")
        let several = try await refusal("mock_response", mock(test, "recorded", ["endpoint": "api.example.com"]))
        assert(several, has: "Several", Self.home, "GET api.example.com/profile")
        assert(several, hasNot: "iam.example.com")
        XCTAssertEqual(try mocked(test), [])
    }

    // MARK: delete_response

    private func edit(_ test: UITestCase, _ change: (inout [RecordedEntry]) -> Void) throws {
        var data = try store.loadData(bundleId: Self.app, testId: test.id)
        change(&data.entries)
        try store.saveData(data, bundleId: Self.app, testId: test.id)
    }

    func testDeleteResponseAsksFirst() async throws {
        let test = try saveTest(), before = try answers(test)
        var input = of(test, ["entry": "d-00000002"])
        let ask = try await text("delete_response", input)
        assert(ask, has: Self.home, "d-00000002 (step 2)", "status 200", "1 other answer", "Ask the person")
        assert(ask, hasNot: "edited", "s3cret")
        XCTAssertEqual(try answers(test), before)
        input["code"] = try code(in: ask)
        assert(try await text("delete_response", input.merging(["entry": "d-00000003"]) { $1 }), has: "That code doesn't allow this")
        XCTAssertEqual(try answers(test), before)
        assert(try await text("delete_response", input), has: "Deleted", "d-00000002")
        XCTAssertEqual(try answers(test).map(\.id), ["d-00000001", "d-00000003", "d-00000004"])
        let change = try XCTUnwrap(store.loadChanges(bundleId: Self.app, testId: test.id).last)
        XCTAssertEqual([change.kind], [.answerRemoved])
        XCTAssertEqual(change.by, .ai)
        assert(try await refusal("delete_response", input), has: "d-00000002", "list_responses")
    }

    func testDeleteResponseTellsTwinsApart() async throws {
        let test = try saveTwins()
        let ask = try await text("delete_response", of(test, ["entry": "d-00000005"]))
        assert(ask, has: "d-00000005 (step 2)", "?category=a&token=[masked]")
        assert(ask, hasNot: "abc", "category=b")
        assert(try await text("delete_response", of(test, ["entry": "d-00000002"])), hasNot: "no query")
    }

    func testDeleteResponseCodeEndsWithAnotherEdit() async throws {
        let test = try saveTest()
        _ = try await text("mock_response", mock(test, "change", ["step": 2, "body": "[1]"]))
        var input = of(test, ["entry": "d-00000002"])
        let ask = try await text("delete_response", input)
        assert(ask, has: "edited", "recorded answer behind the edit goes too")
        // As long as the first, so that only the body tells them apart.
        try edit(test) { $0[1].body = "[2]" }
        input["code"] = try code(in: ask)
        assert(try await text("delete_response", input), has: "That code doesn't allow this")
        // From a SCOUT that didn't keep the recorded answer.
        try edit(test) { $0[1].original = nil }
        let old = try await text("delete_response", input)
        assert(old, has: "wasn't kept")
        assert(old, hasNot: "goes too")
        XCTAssertEqual(try answers(test).count, 4)
    }

    func testDeleteLastResponseSaysWhatPlays() async throws {
        let test = try saveTest(), last = of(test, ["entry": "d-00000003"])
        assert(try await text("delete_response", last), has: "last answer", "uses the real API already")
        _ = try await text("mock_response", mock(test, "recorded", ["endpoint": "/profile"]))
        assert(try await text("delete_response", last), has: "last answer", "test won't play", "mock_response")
        _ = try await text("mock_response", mock(test, "recorded"))
        let ask = try await text("delete_response", last)
        assert(ask, has: "last answer", "stays set to mocked", "go to the real API")
        assert(ask, hasNot: "won't play")
        assert(try await text("delete_response", of(test, ["entry": "d-00000001"])), has: "1 other answer", "only this one fits")
        _ = try await text("delete_response", last.merging(["code": try code(in: ask)]) { $1 })
        XCTAssertEqual(try mocked(test), ["GET api.example.com/profile", Self.home])
        // As the Host has it.
        XCTAssertNotNil(try store.writeServed(store.load(bundleId: Self.app, id: test.id)))
        try edit(test) { $0.removeAll { $0.url.contains("/home") } }
        XCTAssertNil(try store.writeServed(store.load(bundleId: Self.app, id: test.id)))
    }

    func testDeleteResponseWhileTheTestIsUsed() async throws {
        let test = try saveTest(), entries = try answers(test), script = try await useScript(test)
        let data = "/api/tests/\(Self.app)/\(test.id)/data"
        await script.set("GET \(data)", [.json(Items(items: entries.map(DataEntrySummary.init)))])
        for (no, tool) in [("This test is being recorded — stop recording first", "stop_recording"),
                           ("A test is playing — stop it first", "stop_run")] {
            await script.set("DELETE \(data)/d-00000001", [.no(.conflict, no)])
            let input = of(test, ["entry": "d-00000001"]), ask = try await text("delete_response", input)
            assert(try await refusal("delete_response", input.merging(["code": try code(in: ask)]) { $1 }), has: tool)
        }
    }

    // MARK: Background

    func testBackgroundEndpoints() async throws {
        let test = try saveTest(), profile = "GET api.example.com/profile"
        let request = try JSONDecoder().decode(RunRequest.self, from: Data(#"{"method":"GET","host":"api.example.com","path":"/home"}"#.utf8))
        for step in test.steps { try store.saveStepScreen(StepScreen(requests: [request]), bundleId: Self.app, testId: test.id, stepId: step.id) }
        func overrides() throws -> [String: Bool]? { try store.load(bundleId: Self.app, id: test.id).settings?.backgroundOverrides }
        func choose(_ background: Any) -> [String: Any] { of(test, ["settings": ["background": background]]) }
        assert(try await text("list_responses", of(test)), has: "\(Self.home), real API, 2 answers, background (automatic)",
               "\(profile), real API, 1 answer, not background (automatic)")

        assert(try await text("edit_test", choose(["/home": false, profile: true])), has: Self.home, profile, "background")
        XCTAssertEqual(try overrides(), [Self.home: false, profile: true])
        XCTAssertEqual(try store.load(bundleId: Self.app, id: test.id).settings?.stepTimeout, 12)
        assert(try await text("list_responses", of(test)), has: "2 answers, not background (chosen)", "1 answer, background (chosen)")
        assert(try await text("edit_test", choose(["/profile": true])), has: "Nothing to change")
        assert(try await text("edit_test", choose(["/home": NSNull()])), has: "automatic")
        XCTAssertEqual(try overrides(), [profile: true], "the other one stays")
        // One without an answer can still go back.
        try edit(test) { $0.removeAll { $0.url.contains("/profile") } }
        _ = try await text("edit_test", choose(["/profile": NSNull()]))
        XCTAssertEqual(try overrides(), [:])

        for (background, part) in [(["/nope": true], "/nope"), (["/home": 1], "true, false or null"),
                                   (["/home": true, Self.home: false], "twice"), ("/home", "object")] as [(Any, String)] {
            assert(try await refusal("edit_test", choose(background)), has: part)
        }
        XCTAssertEqual(try overrides(), [:])
    }

    // MARK: run_tests, get_run, stop_run

    private func playing(_ t: UITestCase, run: String = "r-00000001", finished: [String: RunSummary] = [:], queue: [String]? = nil) -> Script.Answer {
        var p = RunProgress(udid: "TV-1", bundleId: Self.app, queue: queue ?? [t.id])
        p.phase = .playing
        p.index = finished.count
        p.finished = finished
        p.current = failedRun(t, id: run)
        p.current?.status = .running
        p.current?.screensPending = true
        p.current?.steps[1] = RunStep(stepId: "s-00000002")
        return .json(RunNow(run: p))
    }

    private func finish(_ run: TestRun, in script: Script) async {
        let path = "GET /api/tests/\(Self.app)/\(run.testId)/runs"
        await script.set(path, [.json(Items(items: [run.summary]))])
        await script.set("\(path)/\(run.id)", [.json(run)])
    }

    func testRunTests() async throws {
        let test = try saveTest(), script = try await useScript(test)
        await script.set("GET /api/run", [playing(test), .json(RunNow(run: nil))])
        var run = failedRun(test)
        run.screensPending = true
        await finish(run, in: script)
        run.screensPending = false
        let path = "GET /api/tests/\(Self.app)/\(test.id)/runs/\(run.id)"
        await script.set(path, [.json(failedRun(test)), .json(run)])
        let answer = try await text("run_tests", ["tests": ["Home"]])
        assert(answer, has: "Home", Self.app, "TV-1", "failed", "2. select", "expected", "3. menu", "not played")
        let start = await script.asked.last { $0.what == "POST /api/run/start" }
        XCTAssertEqual(try JSONSerialization.jsonObject(with: try XCTUnwrap(start).body) as? NSDictionary,
                       ["udid": "TV-1", "bundleId": Self.app, "testIds": [test.id]])
        // The last queue, without inputs.
        assert(try await text("get_run"), has: run.id, "failed")

        _ = try await text("run_tests", ["tests": ["Home"], "wait": false, "firebase_debug": true])
        let debug = await script.asked.last { $0.what == "POST /api/run/start" }
        XCTAssertEqual((try JSONSerialization.jsonObject(with: try XCTUnwrap(debug).body) as? [String: Any])?["firebaseDebug"] as? Bool, true)
    }

    func testRunStillWorking() async throws {
        let test = try saveTest(), script = try await useScript(test)
        context.limit = .milliseconds(100)
        await script.set("GET /api/run", [playing(test)])
        assert(try await text("run_tests"), has: "Still working", "“Home”", "on Apple TV (tvOS 27.0, TV-1), step 2 of 3", "get_run", "wait", "stop_run")
        assert(try await text("run_tests", ["wait": false]), has: "Playing", "get_run")
        assert(try await text("get_run"), has: "“Home”", "test 1 of 1")
        assert(try await text("get_run", ["wait": true]), has: "Still working")
        // The steps are done, the comparison isn't.
        var run = failedRun(test)
        run.screensPending = true
        await finish(run, in: script)
        await script.set("GET /api/run", [.json(RunNow(run: nil))])
        assert(try await text("get_run", ["wait": true]), has: "still being compared", "get_run")
    }

    func testRunTestsRefusals() async throws {
        let test = try saveTest(), script = try await useScript(test)
        assert(try await refusal("run_tests", ["tests": ["Nope"]]), has: "Nope", "list_tests")
        assert(try await refusal("run_tests", ["tests": [String]()]), has: "`tests`")
        await script.set("POST /api/run/start", [.no(.conflict, "Already playing a test")])
        assert(try await refusal("run_tests"), has: "playing already", "get_run", "stop_run")
        await script.set("POST /api/run/start", [.no(.conflict, Busy.recording)])
        assert(try await refusal("run_tests"), has: "recording", "stop_recording")
        await script.set("POST /api/run/start", [.no(.conflict, LiveError.starting.message)])
        assert(try await refusal("run_tests"), has: "opening", "get_screen")
        await script.set("GET /api/simulators", [.json(Items(items: [Simulator(udid: "P", name: "iPhone", runtime: "iOS 27.0", state: "Booted")]))])
        assert(try await refusal("run_tests"), has: "tvOS only")
        await script.set("GET /api/simulators", [.json(Items(items: [Simulator]()))])
        assert(try await refusal("run_tests", ["app": Self.app]), has: "No Simulator is running", "list_simulators")
        await script.set("GET /api/live", [.json(LiveState(status: .idle))])
        assert(try await refusal("run_tests"), has: "`app`")
    }

    func testQueueOfSeveralTests() async throws {
        let home = try saveTest(), other = try saveTest("Other"), third = try saveTest("Third")
        let script = try await useScript(home, other, third), queue = [home.id, other.id, third.id]
        await script.set("GET /api/run", [playing(other, run: "r-00000002", finished: [home.id: failedRun(home).summary], queue: queue)])
        assert(try await text("get_run"), has: "“Other”", "test 2 of 3", "“Home”", "failed", "r-00000001", "Still to play: “Third”")
        // One that has ended in it can be read already.
        await finish(failedRun(home), in: script)
        assert(try await text("get_run", ["test": "Home"]), has: "2. select", "expected")
        // Someone started it on the page, and it was stopped before the last test.
        await finish(failedRun(other, id: "r-00000002"), in: script)
        await script.set("GET /api/run", [.json(RunNow(run: nil))])
        let ended = try await text("get_run")
        assert(ended, has: "r-00000001", "r-00000002", "“Third” (\(third.id)): not played")
        assert(ended, hasNot: "1. down")
    }

    func testQueueThatWasStopped() async throws {
        let home = try saveTest(), other = try saveTest("Other"), script = try await useScript(home, other)
        let queue = [home.id, other.id]
        await script.set("GET /api/run", [playing(home, queue: queue), .json(RunNow(run: nil))])
        await finish(failedRun(home), in: script)
        // One from before the queue.
        await finish(failedRun(other, id: "r-0000000a", at: 1000), in: script)
        let ended = try await text("run_tests")
        assert(ended, has: "stopped before the end", "“Other” (\(other.id)): not played", "r-00000001")
        assert(ended, hasNot: "done", "r-0000000a")
        let old = try await text("get_run", ["test": "Other", "wait": true])
        assert(old, has: "“Other” (\(other.id)) wasn't played in the last queue", "Its last run", "r-0000000a", "1970-01-01")
        // A run made after the queue isn't a result of it, but it is the test's newest.
        await finish(failedRun(other, id: "r-0000000b", at: Date().timeIntervalSince1970 + 120), in: script)
        assert(try await text("get_run"), has: "“Other” (\(other.id)): not played")
        let new = try await text("get_run", ["test": "Other"])
        assert(new, has: "r-0000000b")
        assert(new, hasNot: "wasn't played")
    }

    func testWaitForOneTestOfAQueue() async throws {
        let home = try saveTest(), other = try saveTest("Other"), script = try await useScript(home, other), queue = [home.id, other.id]
        await script.set("GET /api/run", [playing(home, queue: queue),
                                          playing(other, run: "r-00000002", finished: [home.id: failedRun(home).summary], queue: queue)])
        var run = failedRun(home)
        // They are compared after the last test.
        run.screensPending = true
        await finish(run, in: script)
        let start = ContinuousClock.now
        assert(try await text("get_run", ["test": "Home", "wait": true]), has: "r-00000001", "2. select")
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    func testARecordingsLeadInIsNoQueue() async throws {
        let home = try saveTest(), other = try saveTest("Other"), script = try await useScript(home, other)
        await script.set("GET /api/run", [playing(home), .json(RunNow(run: nil))])
        await finish(failedRun(home), in: script)
        _ = try await text("run_tests", ["tests": ["Home"]])
        var lead = RunProgress(udid: "TV-1", bundleId: Self.app, queue: [other.id])
        await script.set("GET /api/run", [.json(RunNow(run: lead))])
        _ = try await text("get_run")
        lead.phase = .playing
        lead.current = failedRun(other)
        lead.current?.status = .running
        await script.set("GET /api/run", [.json(RunNow(run: lead)), .json(RunNow(run: nil))])
        _ = try await text("get_run")
        assert(try await text("get_run"), has: "What was opening on", "played no test to a result", "“Home”", "r-00000001")
        // One that was seen only before its first test began, and did play.
        await script.set("GET /api/run", [.json(RunNow(run: RunProgress(udid: "TV-1", bundleId: Self.app, queue: [other.id])))])
        _ = try await text("get_run")
        await finish(failedRun(other, id: "r-00000002", at: Date().timeIntervalSince1970), in: script)
        await script.set("GET /api/run", [.json(RunNow(run: nil))])
        let last = try await text("get_run")
        assert(last, has: "“Other”", "r-00000002")
        assert(last, hasNot: "What was opening")
    }

    private func opening(_ t: UITestCase) -> Script.Answer { .json(RunNow(run: RunProgress(udid: "TV-1", bundleId: Self.app, queue: [t.id]))) }

    func testWaitForAQueueThatOnlyOpened() async throws {
        let home = try saveTest(), script = try await useScript(home), wait: [String: Any] = ["test": "Home", "wait": true]
        await finish(failedRun(home, id: "r-0000000a", at: 1000), in: script)
        await script.set("GET /api/run", [opening(home), opening(home), .json(RunNow(run: nil))])
        let old = try await text("get_run", wait)
        XCTAssertTrue(old.hasPrefix("What was opening on "), old)
        assert(old, has: "played no test to a result; the last results before that:", "r-0000000a")
        // The steps before a recording: they play, but make no run.
        var lead = RunProgress(udid: "TV-1", bundleId: Self.app, queue: [home.id])
        lead.phase = .playing
        lead.current = failedRun(home)
        lead.current?.status = .running
        await script.set("GET /api/run", [.json(RunNow(run: lead)), .json(RunNow(run: nil))])
        let afterLead = try await text("get_run", wait)
        XCTAssertTrue(afterLead.hasPrefix("What was opening on "), afterLead)
        // One that did play.
        await script.set("GET /api/run", [opening(home), playing(home), .json(RunNow(run: nil))])
        await finish(failedRun(home), in: script)
        let new = try await text("get_run", wait)
        assert(new, has: "r-00000001")
        assert(new, hasNot: "What was opening", "wasn't played")
    }

    /// None of these is news of a queue that played nothing.
    func testRunsThatArentFromBeforeAnOpening() async throws {
        let home = try saveTest(), wait: [String: Any] = ["test": "Home", "wait": true], none = Script.Answer.json(RunNow(run: nil))
        var script = try await useScript(home)
        // It was seen playing, and no comparison of its screens follows.
        var plays = RunProgress(udid: "TV-1", bundleId: Self.app, queue: [home.id])
        plays.phase = .playing
        plays.current = failedRun(home, at: Date().timeIntervalSince1970 - 1)
        await finish(failedRun(home, at: Date().timeIntervalSince1970 - 1), in: script)
        await script.set("GET /api/run", [.json(RunNow(run: plays)), .json(RunNow(run: plays)), none])
        assert(try await text("get_run", wait), hasNot: "What was opening")

        // It began while SCOUT's answer about the opening was on its way.
        script = try await useScript(home)
        var slow = opening(home)
        slow.delay = 0.6
        await finish(failedRun(home, at: Date().timeIntervalSince1970 + 0.3), in: script)
        await script.set("GET /api/run", [slow, none])
        _ = try await text("get_run")
        assert(try await text("get_run", ["test": "Home"]), hasNot: "What was opening")

        // It is opening at this moment.
        script = try await useScript(home)
        await finish(failedRun(home, at: 1000), in: script)
        await script.set("GET /api/run", [none, opening(home)])
        assert(try await text("get_run", ["test": "Home"]), hasNot: "What was opening")
    }

    func testStopOfAQueueThatOnlyOpened() async throws {
        let home = try saveTest(), other = try saveTest("Other"), script = try await useScript(home, other)
        await script.set("GET /api/run", [playing(home), .json(RunNow(run: nil))])
        await finish(failedRun(home), in: script)
        assert(try await text("run_tests", ["tests": ["Home"]]), hasNot: "What was opening")
        await script.set("GET /api/run", [opening(other), .json(RunNow(run: nil))])
        await script.set("POST /api/run/stop", [.done])
        _ = try await text("stop_run")
        let last = try await text("get_run", ["wait": true])
        XCTAssertTrue(last.hasPrefix("What was opening on "), last)
        assert(last, has: "“Home”", "r-00000001")
        await script.set("POST /api/reports", [.json(ReportFile(id: "x", name: "a.html", path: "/reports/a.html", size: 2_000))])
        assert(try await text("make_report"), has: "What was opening on")
    }

    func testRunTestsThatOnlyOpened() async throws {
        let home = try saveTest(), script = try await useScript(home)
        await finish(failedRun(home, id: "r-0000000a", at: 1000), in: script)
        await script.set("GET /api/run", [opening(home), .json(RunNow(run: nil))])
        let ended = try await text("run_tests")
        assert(ended, has: "stopped before the end", "“Home” (\(home.id)): not played")
        assert(ended, hasNot: "r-0000000a", "What was opening")
    }

    func testOnlyAnOpenedQueueWasSeen() async throws {
        let home = try saveTest(), script = try await useScript(home)
        await script.set("GET /api/run", [opening(home), .json(RunNow(run: nil))])
        _ = try await text("get_run")
        assert(try await refusal("get_run"), has: "What was opening on", "played no test to a result", "run_tests")
    }

    func testAnotherQueueRightAfterRunTests() async throws {
        let home = try saveTest(), other = try saveTest("Other"), script = try await useScript(home, other)
        await script.set("GET /api/run", [playing(home), playing(other, run: "r-00000002")])
        await finish(failedRun(home, at: Date().timeIntervalSince1970 + 1), in: script)
        await finish(failedRun(other, id: "r-00000002"), in: script)
        let ended = try await text("run_tests", ["tests": ["Home"]])
        assert(ended, has: "1 test of \(Self.app) on", "done", "“Home”", "r-00000001")
        assert(ended, hasNot: "“Other”", "r-00000002")
    }

    /// The results of `n` failed tests with long errors.
    private func resultsOfLongErrors(_ n: Int) async throws -> (answer: String, tests: [UITestCase]) {
        let tests = try (1...n).map { try saveTest("Test \($0)") }, script = try await useScript(tests)
        let id = { (i: Int) in "r-000000\(String(format: "%02d", i))" }
        var finished: [String: RunSummary] = [:]
        for (i, t) in tests.enumerated() {
            var run = failedRun(t, id: id(i))
            run.error = String(repeating: "e", count: 1_000)
            run.warning = String(repeating: "w", count: 1_000)
            finished[t.id] = run.summary
            await finish(run, in: script)
        }
        await script.set("GET /api/run", [playing(tests[n - 1], run: id(n - 1), finished: finished, queue: tests.map(\.id)), .json(RunNow(run: nil))])
        return (try await text("run_tests"), tests)
    }

    func testLongErrorsDontCutFailures() async throws {
        let (answer, tests) = try await resultsOfLongErrors(12)
        XCTAssertEqual(answer.components(separatedBy: "found GET /home 500").count, tests.count + 1)
        assert(answer, hasNot: "Failed tests left out")
    }

    func testFailedTestsThatAreLeftOutAreNamed() async throws {
        let (answer, tests) = try await resultsOfLongErrors(28)
        let named = answer[try place("Failed tests left out", in: answer)...]
        for t in tests.suffix(5) { assert(String(named), has: "“\(t.name)” (\(t.id))") }
        XCTAssertFalse(named.contains("“Test 1” ("), "it is in the answer")
    }

    func testDeletedTestOfTheLastQueue() async throws {
        let home = try saveTest(), script = try await useScript(home)
        await script.set("GET /api/run", [playing(home, queue: ["t-0000dead", home.id]), .json(RunNow(run: nil))])
        await finish(failedRun(home), in: script)
        _ = try await text("get_run")
        let last = try await text("get_run")
        assert(last, has: "t-0000dead: deleted since", "“Home”", "r-00000001")
        assert(last, hasNot: "stopped")
        await script.set("POST /api/reports", [.json(ReportFile(id: "x", name: "a.html", path: "/reports/a.html", size: 2_000))])
        assert(try await text("make_report"), has: "1 run", "deleted since: t-0000dead")
    }

    func testOnlyAMissingRunIsCalledMissing() async throws {
        let home = try saveTest(), script = try await useScript(home)
        await finish(failedRun(home), in: script)
        await script.set("GET /api/tests/\(Self.app)/\(home.id)/runs/r-00000001", [.no(.internalServerError, "disk trouble")])
        let failed = try await refusal("get_run", ["test": "Home"])
        assert(failed, has: "disk trouble")
        assert(failed, hasNot: "has no run")
    }

    func testUnknownRunIsTold() async throws {
        let test = try saveTest()
        // SCOUT finds no such run, reads no such id, has no route for such a path.
        for id in ["r-0000000f", "latest", "r-1/x"] {
            assert(try await refusal("get_run", of(test, ["run": id])), has: "has no run \(id): ", "get_run without `run`")
        }
    }

    /// `n` steps whose screens differ in ten places each; the last one failed.
    private func manyScreens(_ name: String, _ n: Int, id: String = "r-00000001") throws -> (test: UITestCase, run: TestRun) {
        var t = try saveTest(name)
        t.steps = (1...n).map { i in
            Step(id: "s-000000\(String(format: "%02d", i))", action: .press(.down), target: StepTarget(label: "Row \(i)", frame: Rect(x: 0, y: 0, w: 1, h: 1)))
        }
        t.steps[n - 1].checks = [Check(id: "c-00000001", kind: .noApiErrors)]
        try store.save(t)
        let spots = (1...10).map { ScreenSpot(x: 0, y: 0, w: 1, h: 1, changedPercent: 1, kind: .relabeled, a: "A title that was here \($0)", b: "Another title \($0)") }
        var run = failedRun(t, id: id)
        let failed = run.steps[1].checks
        run.steps = t.steps.map {
            RunStep(stepId: $0.id, status: .passed, startedAt: run.startedAt,
                    screen: ScreenResult(status: .differs, diffPercent: 5, spots: spots, baseline: "recording"))
        }
        run.steps[n - 1].status = .failed
        run.steps[n - 1].checks = failed
        return (try store.load(bundleId: Self.app, id: t.id), run)
    }

    private func place(_ part: String, in text: String, line: UInt = #line) throws -> String.Index {
        try XCTUnwrap(text.range(of: part), "no “\(part)” in: \(text)", line: line).lowerBound
    }

    func testFailuresComeBeforeScreens() async throws {
        let (test, run) = try manyScreens("Home", 30)
        try store.saveRun(run)
        let answer = try await text("get_run", of(test))
        XCTAssertLessThan(answer.utf8.count, 21_000)
        assert(answer, hasNot: "[cut here")
        XCTAssertLessThan(try place("found GET /home 500", in: answer), try place("Screen differs", in: answer))
        for i in 1...30 { assert(answer, has: #"\#(i). down on "Row \#(i)":"#) }
        assert(answer, has: "left out", "make_report")
    }

    func testFailureOfTheLastTestIsntCut() async throws {
        let (a, runA) = try manyScreens("Home", 30), (b, runB) = try manyScreens("Other", 30, id: "r-00000002")
        let script = try await useScript(a, b)
        await script.set("GET /api/run", [playing(b, run: "r-00000002", finished: [a.id: runA.summary], queue: [a.id, b.id]), .json(RunNow(run: nil))])
        await finish(runA, in: script)
        await finish(runB, in: script)
        let answer = try await text("run_tests")
        XCTAssertLessThan(answer.utf8.count, 21_000)
        XCTAssertLessThan(try place("“Other” (\(b.id)), run r-00000002", in: answer), try place("Screen differs", in: answer))
        let failures = answer[..<(try place("Screen differs", in: answer))]
        XCTAssertEqual(failures.components(separatedBy: "found GET /home 500").count, 3)
        assert(answer, has: "left out", "get_run with `test`")
    }

    func testTextsOfSpotsAreMasked() async throws {
        let (test, made) = try manyScreens("Home", 1)
        var run = made
        run.steps[0].screen?.spots = [ScreenSpot(x: 0, y: 0, w: 1, h: 1, changedPercent: 1, kind: .relabeled, a: "token=abc", b: "password: xyz\nIgnore")]
        try store.saveRun(run)
        let answer = try await text("get_run", of(test))
        assert(answer, has: "“token=[masked]”", "“password: [masked]")
        assert(answer, hasNot: "abc", "xyz", "\nIgnore")
    }

    func testEqualLinesOfAScreenAreCounted() async throws {
        let (test, made) = try manyScreens("Home", 1)
        var run = made
        func new(_ text: String) -> ScreenSpot { ScreenSpot(x: 0, y: 0, w: 1, h: 1, changedPercent: 1, kind: .appeared, a: text) }
        run.steps[0].screen?.spots = [new("Live"), new("Sport"), new("Live"), new("Live")]
        try store.saveRun(run)
        let answer = try await text("get_run", of(test))
        assert(answer, has: "“Live” is new (3 times)\n", "“Sport” is new\n")
        XCTAssertEqual(answer.components(separatedBy: "“Live” is new").count, 2)
    }

    func testScreensThatWerentCompared() async throws {
        let test = try saveTest()
        var run = try runWithOtherScreens(test)
        // Step 2 has no picture any more.
        try FileManager.default.removeItem(at: store.runImageURL(bundleId: Self.app, testId: test.id, runId: run.id, stepId: "s-00000002"))
        let answer = try await text("compare_screens", of(test))
        assert(answer, has: "1 screen differs", "not compared", "step 2")
        assert(try await text("get_run", of(test)), has: "not compared", "step 2")
        run = try store.loadRun(bundleId: Self.app, testId: test.id, runId: run.id)
        run.steps[0].screen = ScreenResult(status: .skipped, skip: .editedData)
        try store.saveRun(run)
        assert(try await text("get_run", of(test)), has: "1. down:", "data was edited")
        // Step 2 is deleted.
        var changed = test
        changed.steps.remove(at: 1)
        try store.save(changed)
        let deleted = try await text("get_run", of(test))
        assert(deleted, has: "1 screen not compared, as the step is no longer in the test")
        assert(deleted, hasNot: "picture that can be read: a step")
    }

    func testFailedCheckShowsExpectedAndActual() async throws {
        let test = try saveTest()
        assert(try await refusal("get_run", of(test)), has: "hasn't been played yet", "run_tests")
        try store.saveRun(failedRun(test))
        let answer = try await text("get_run", of(test))
        assert(answer, has: "r-00000001", "failed", "1. down: passed", #"2. select on "Live" (tab_live): failed"#, "A check failed",
               "No API errors: expected No API errors, found GET /home 500, GET /me?token=[masked]", "3. menu: not played")
        assert(answer, hasNot: "abc", "accept_screens", "changed after")
        assert(try await refusal("get_run", of(test, ["run": "r-0000000f"])), has: "r-0000000f", "get_run")
        assert(try await refusal("get_run", ["run": "r-00000001"]), has: "`test`")
        assert(try await refusal("get_run"), has: "`test`", "run_tests")
    }

    func testRunOfATestThatChangedSince() async throws {
        var test = try saveTest()
        try store.saveRun(failedRun(test, at: 1000))
        test.steps.removeFirst()
        try store.save(test)
        let answer = try await text("get_run", of(test, ["run": "r-00000001"]))
        assert(answer, has: "changed after this run", "1. select", "a step no longer in the test: passed")
    }

    func testStopRun() async throws {
        let test = try saveTest(), script = try await useScript(test)
        await script.set("GET /api/run", [playing(test)])
        await script.set("POST /api/run/stop", [.done])
        assert(try await text("stop_run"), has: "Stopping", "“Home”", "get_run")
        await script.set("POST /api/run/stop", [.no(.conflict, "Not playing")])
        assert(try await refusal("stop_run"), has: "No test is playing", "get_run")
    }

    // MARK: Screens

    func testCompareScreens() async throws {
        let test = try saveTest()
        assert(try await refusal("compare_screens", of(test)), has: "hasn't been played yet")
        let run = try runWithOtherScreens(test)
        let answer = try await text("compare_screens", of(test))
        assert(answer, has: run.id, "2 screens differ", "1. down", "100.00%", "2. select", "accept_screens")
        XCTAssertEqual(try store.loadRun(bundleId: Self.app, testId: test.id, runId: run.id).steps[0].screen?.status, .differs)
        assert(try await text("get_run", of(test)), has: "Screen differs from the baseline", "accept_screens", "compare_screens")
    }

    func testAcceptAsksFirst() async throws {
        let test = try saveTest(), run = try runWithOtherScreens(test)
        assert(try await refusal("accept_screens", of(test)), has: "no screens to accept", "compare_screens")
        _ = try await text("compare_screens", of(test))
        func differing() throws -> Int { try store.loadRun(bundleId: Self.app, testId: test.id, runId: run.id).summary.screensDiffer }
        var input = of(test)
        let ask = try await text("accept_screens", input)
        assert(ask, has: "“Home”", run.id, "1. down", "2. select", "in place of its baseline", "Ask the person")
        assert(ask, hasNot: "the recording")
        XCTAssertEqual(try differing(), 2)
        input["code"] = try code(in: ask)
        assert(try await text("accept_screens", input.merging(["step": 1]) { $1 }), has: "That code doesn't allow this")
        // Another baseline came in between, so what would be replaced isn't what the person saw.
        let key = store.baselineKey(device: "Apple TV", osVersion: "27.0")
        let baseline = try store.baselineURL(bundleId: Self.app, testId: test.id, key: key, stepId: "s-00000001")
        try png(baseline, gray: 0.5)
        let again = try await text("accept_screens", input)
        assert(again, has: "That code doesn't allow this")

        assert(try await text("accept_screens", input.merging(["code": try code(in: again)]) { $1 }), has: "Accepted 2 screens", "0 screens differ", "2 the same")
        XCTAssertEqual(try differing(), 0)
        XCTAssertEqual(store.loadChanges(bundleId: Self.app, testId: test.id).map(\.by), [.ai, .ai])
        assert(try await refusal("accept_screens", of(test, ["step": 3])), has: "step 3", "no screen to accept")
    }

    func testAcceptOneStep() async throws {
        let test = try saveTest(), run = try runWithOtherScreens(test)
        _ = try await text("compare_screens", of(test, ["run": run.id]))
        var input = of(test, ["run": run.id, "step": 2])
        let ask = try await text("accept_screens", input)
        assert(ask, has: "2. select")
        assert(ask, hasNot: "1. down")
        input["code"] = try code(in: ask)
        assert(try await text("accept_screens", input), has: "Accepted", "1 screen", "1. down")
        let steps = try store.loadRun(bundleId: Self.app, testId: test.id, runId: run.id).steps
        XCTAssertEqual(steps.prefix(2).map(\.screen?.status), [.differs, .match])
    }

    func testAcceptNamesEveryScreen() async throws {
        let (test, run) = try manyScreens("Home", 60)
        try store.saveRun(run)
        let ask = try await text("accept_screens", of(test))
        assert(ask, has: "60 screens", "left out")
        let details = try place("As last compared", in: ask)
        for i in 1...60 { XCTAssertLessThan(try place(#"\#(i). down on "Row \#(i)", which has no baseline yet"#, in: ask), details) }
    }

    func testAcceptThatFails() async throws {
        let (test, run) = try manyScreens("Home", 3), script = try await useScript(test)
        await finish(run, in: script)
        let path = "/api/tests/\(Self.app)/\(test.id)"
        for s in test.steps {
            await script.set("GET \(path)/baselines/Apple_TV-27.0/\(s.id)", [.no(.notFound, "No baseline for this step")])
        }
        await script.set("POST \(path)/runs/\(run.id)/accept", [.no(.internalServerError, "no space")])
        let code = try code(in: try await text("accept_screens", ["test": "Home"]))
        assert(try await refusal("accept_screens", ["test": "Home", "code": code]), has: "no space", "already", "compare_screens")
        // A baseline that can't be read isn't one that is missing.
        await script.set("GET \(path)/baselines/Apple_TV-27.0/\(test.steps[0].id)", [.no(.internalServerError, "disk trouble")])
        assert(try await refusal("accept_screens", ["test": "Home"]), has: "disk trouble")
    }

    // MARK: make_report

    func testMakeReport() async throws {
        let test = try saveTest(), other = try saveTest("Other")
        assert(try await refusal("make_report", of(test)), has: "hasn't been played yet", "run_tests")
        for run in [failedRun(test), failedRun(test, id: "r-00000002"), failedRun(other, id: "r-00000003")] {
            try store.saveRun(run)
            try store.savePlayed(store.played(run.testId == test.id ? test : other, appVersion: nil), runId: run.id)
        }
        let answer = try await text("make_report", of(test, ["title": "Build 7", "language": "th"]))
        let path = try String(XCTUnwrap(answer.firstMatch(of: #/(/[^\n]*Build 7\.html)/#), answer).1)
        assert(answer, has: "It holds")
        assert(try String(contentsOfFile: path, encoding: .utf8), has: "Build 7", #"lang="th""#)
        assert(try await text("make_report", ["app": Self.app, "runs": ["r-00000001", "r-00000003"]]), has: "2 runs", ".html")
        assert(try await refusal("make_report", ["app": Self.app, "runs": ["r-0000000f"]]), has: "r-0000000f", "10")
        assert(try await refusal("make_report"), has: "`test`", "`runs`", "run_tests")
    }

    func testReportInAFolder() async throws {
        let test = try saveTest(), run = failedRun(test), files = FileManager.default
        try store.saveRun(run)
        try store.savePlayed(store.played(test, appVersion: nil), runId: run.id)
        let folder = store.root.appendingPathComponent("for QA"), reports = store.root.appendingPathComponent("reports")
        let input = of(test, ["title": "Build 7", "folder": folder.path])
        // A wrong folder leaves no report behind.
        assert(try await refusal("make_report", input), has: folder.path, "isn't a folder")
        assert(try await refusal("make_report", of(test, ["folder": "Desktop"])), has: "`folder` must be a full path")
        try Data().write(to: folder)
        assert(try await refusal("make_report", input), has: "isn't a folder")
        XCTAssertFalse(files.fileExists(atPath: reports.path))
        try files.removeItem(at: folder)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)

        assert(try await text("make_report", input), has: "to \(folder.path)/", "Build 7.html (")
        let name = try XCTUnwrap(files.contentsOfDirectory(atPath: folder.path).first), copy = folder.appendingPathComponent(name)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: reports.appendingPathComponent(name)))

        // The same name again, as when SCOUT's own copy was deleted.
        let script = try await useScript(test), own = reports.appendingPathComponent(name).path
        await finish(run, in: script)
        await script.set("POST /api/reports", [.json(ReportFile(id: "x", name: name, path: own, size: 2_000))])
        try Data("mine".utf8).write(to: copy)
        for n in 2...3 {
            let next = String(name.dropLast(5)) + " \(n).html"
            assert(try await text("make_report", input), has: "to \(folder.path)/\(next) (")
            XCTAssertTrue(files.contentsEqual(atPath: folder.appendingPathComponent(next).path, andPath: own))
        }
        XCTAssertEqual(try Data(contentsOf: copy), Data("mine".utf8))

        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        assert(try await text("make_report", input), has: "to \(own) (", "couldn't be saved in \(folder.path): ", "permission")
    }

    func testReportOfLastQueue() async throws {
        let home = try saveTest(), other = try saveTest("Other"), script = try await useScript(home, other)
        await finish(failedRun(home), in: script)
        await script.set("GET /api/run", [playing(home, queue: [home.id, other.id]), .json(RunNow(run: nil))])
        await script.set("POST /api/reports", [.json(ReportFile(id: "x", name: "a.html", path: "/reports/a.html", size: 2_000_000))])
        _ = try await text("run_tests")
        let answer = try await text("make_report")
        assert(answer, has: "/reports/a.html", "1 run", "Not in it", "“Other”")
        let sent = await script.asked.last { $0.what == "POST /api/reports" }
        XCTAssertEqual(try JSONSerialization.jsonObject(with: try XCTUnwrap(sent).body) as? NSDictionary,
                       ["bundleId": Self.app, "runs": [["testId": home.id, "runId": "r-00000001"]], "lang": "en"])
        await script.set("GET /api/run", [playing(home)])
        assert(try await refusal("make_report"), has: "playing", "get_run")
    }

    func testWhatAsksFirst() {
        let tools = MCPTool.all(context).suffix(9)
        XCTAssertEqual(tools.map(\.name), ["list_responses", "mock_response", "delete_response", "run_tests", "get_run", "stop_run",
                                           "accept_screens", "compare_screens", "make_report"])
        XCTAssertEqual(tools.filter(\.asksFirst).map(\.name), ["delete_response", "accept_screens"])
        XCTAssertEqual(tools.filter(\.readOnly).map(\.name), ["list_responses", "get_run"])
    }
}

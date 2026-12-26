import Hummingbird
import XCTest
@testable import Host

/// Every process the test started.
private final class Started: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [ScoutProcess] = []
    var all: [ScoutProcess] { lock.withLock { _all } }
    func add(_ p: ScoutProcess) -> ScoutProcess { lock.withLock { _all.append(p) }; return p }
}

/// The requests a stand-in server got.
private actor Asked {
    struct Item { var method, path, client: String; var query: String?; var body: String }
    private(set) var items: [Item] = []
    func add(_ i: Item) { items.append(i) }
}

/// Asked of real servers on free ports, in temporary folders.
final class ScoutClientTests: XCTestCase {
    private var root: URL!
    private var port = 0
    private let started = Started()
    private var servers: [Task<Void, Error>] = []
    private var log: URL { root.appendingPathComponent("logs/mcp.log") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("client-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("web"), withIntermediateDirectories: true)
        port = try CallerCheckTests.freePort()
    }

    override func tearDown() async throws {
        for p in started.all where p.isRunning { kill(p.pid, SIGKILL) }
        for s in servers { s.cancel(); _ = await s.result }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private static let version = #"{"name":"SCOUT","version":"1.2.3"}"#
    /// The built `scout`, next to the test bundle.
    private static let scout = Bundle(for: ScoutClientTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("scout")

    private func launcher(_ flags: [String] = ["--exit-with-stdin"]) -> @Sendable (Int) throws -> ScoutProcess {
        let folders = ["--test-root", root.appendingPathComponent("tests").path, "--web", root.appendingPathComponent("web").path]
        return { [started, log] port in
            started.add(try ScoutProcess(executable: Self.scout, arguments: ["run", "--no-open", "--port", "\(port)"] + folders + flags,
                                         log: log))
        }
    }

    private func makeClient(version: String = "1.2.3") -> ScoutClient {
        ScoutClient(port: port, version: version, launch: launcher(), log: log)
    }

    /// A SCOUT that no client started.
    private func runScout() async throws {
        var opt = ServerOptions()
        opt.port = port
        opt.version = "1.2.3"
        opt.webDir = root.appendingPathComponent("web").path
        opt.testRoot = root.appendingPathComponent("tests")
        servers.append(Task { [opt] in try await Server.run(opt) })
        try await waitForServer()
    }

    /// Answers `answers[path]`, else 404, and notes what it was asked.
    @discardableResult
    private func runStandIn(_ answers: [String: String]) async throws -> Asked {
        let asked = Asked()
        let router = Router()
        for method in [HTTPRequest.Method.get, .post, .put] {
            for path in ["/", "**"] { router.on(RouterPath(path), method: method) { req, _ -> String in
                let body = String(buffer: try await req.body.collect(upTo: 1 << 20))
                let client = HTTPFields.Element.Name("X-Scout-Client").flatMap { req.headers[$0] } ?? ""
                await asked.add(.init(method: method.rawValue, path: req.uri.path, client: client, query: req.uri.query, body: body))
                guard let answer = answers[req.uri.path] else { throw HTTPError(.notFound) }
                return answer
            } }
        }
        let app = Application(router: router, configuration: .init(address: .hostname("127.0.0.1", port: port)))
        servers.append(Task { try await app.runService() })
        try await waitForServer()
        return asked
    }

    private func isAnswered() async -> Bool {
        (try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/ready")!)) != nil
    }

    private func waitForServer() async throws { try await wait("the server didn't start") { await self.isAnswered() } }

    private func wait(_ problem: String, seconds: Double = 10, until done: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while await !done() {
            guard ContinuousClock.now < deadline else { return XCTFail(problem) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func ask(_ client: ScoutClient) async throws {
        let page = try await client.get("/api/net", ["udid": "SIM-1"], as: LogPage<Row>.self)
        XCTAssertEqual(page.items.count, 0)
    }

    private func errorText(_ call: () async throws -> Void) async -> String? {
        do { try await call(); return nil } catch { return (error as? MCPToolError)?.message ?? "not an MCPToolError: \(error)" }
    }

    // MARK: - Finding and starting

    func testUsesRunning() async throws {
        try await runScout()
        try await ask(makeClient())
        XCTAssertEqual(started.all.count, 0)
    }

    func testStartsAndEnds() async throws {
        let client = makeClient()
        try await ask(client)
        try await ask(client)
        XCTAssertEqual(started.all.count, 1)
        XCTAssertTrue(started.all[0].isRunning)
        XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).contains("[host] SCOUT at"))
        await client.shutdown()
        XCTAssertFalse(started.all[0].isRunning)
        let late = await errorText { try await self.ask(client) }
        XCTAssertEqual(late, "scout mcp is ending")
        XCTAssertEqual(started.all.count, 1)
    }

    func testLeavesRunningAlone() async throws {
        try await runScout()
        let client = makeClient()
        try await ask(client)
        await client.shutdown()
        let answered = await isAnswered()
        XCTAssertTrue(answered)
    }

    func testStartsAgainAfterItDied() async throws {
        let client = makeClient()
        try await ask(client)
        let first = try XCTUnwrap(started.all.first)
        kill(first.pid, SIGKILL)
        try await wait("it didn't die") { !first.isRunning }
        try await ask(client)
        XCTAssertEqual(started.all.count, 2)
    }

    func testStartsNothingWithoutACall() async {
        let client = makeClient()
        let notice = await client.takeNotice()
        XCTAssertNil(notice)
        await client.shutdown()
        XCTAssertEqual(started.all.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
    }

    func testTwoClientsStartOne() async throws {
        let clients = [makeClient(), makeClient()]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for client in clients + clients + clients { group.addTask { try await self.ask(client) } }
            try await group.waitForAll()
        }
        // One for each client at most, and the one that finds the port taken ends.
        XCTAssertLessThanOrEqual(started.all.count, 2)
        try await wait("not one SCOUT runs") { self.started.all.filter(\.isRunning).count == 1 }
        for client in clients { await client.shutdown() }
        XCTAssertEqual(started.all.filter(\.isRunning).count, 0)
    }

    func testPortTakenWhileStarting() async throws {
        let winner = launcher(), started = started, log = log
        let client = ScoutClient(port: port, version: "1.2.3", launch: { port in
            _ = try winner(port)
            let deadline = Date() + 10
            while (try? Data(contentsOf: URL(string: "http://127.0.0.1:\(port)/api/version")!)) == nil, Date() < deadline { usleep(20_000) }
            return started.add(try ScoutProcess(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], log: log))
        }, log: log)
        try await ask(client)
        await client.shutdown()
        XCTAssertEqual(self.started.all.map(\.isRunning), [true, false])
    }

    func testStartedButEnded() async {
        let client = ScoutClient(port: port, version: "1.2.3", launch: { [log] _ in
            try ScoutProcess(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], log: log)
        }, log: log)
        let error = await errorText { try await self.ask(client) }
        XCTAssertEqual(error, "SCOUT didn't start — see \(log.path)")
    }

    func testOtherProgramOnPort() async throws {
        try await runStandIn(["/api/version": #"{"version":"1.2.3"}"#])
        let error = await errorText { try await self.ask(self.makeClient()) }
        XCTAssertEqual(error, "Port \(port) is used by another program — start scout mcp with --port")
        XCTAssertEqual(started.all.count, 0)
    }

    func testTooOldScout() async throws {
        try await runStandIn(["/": "<html><head><title>SCOUT</title></head></html>"])
        let error = await errorText { try await self.ask(self.makeClient()) }
        XCTAssertEqual(error, "The SCOUT on port \(port) is too old for scout mcp — update it and start it again")
        XCTAssertEqual(started.all.count, 0)
    }

    func testOtherVersionNoticeOnce() async throws {
        try await runScout()
        let same = makeClient()
        try await ask(same)
        let none = await same.takeNotice()
        XCTAssertNil(none)

        let client = makeClient(version: "2.0.0")
        try await ask(client)
        try await ask(client)
        let notice = await client.takeNotice()
        XCTAssertEqual(notice, "SCOUT 1.2.3 is running, but this is scout mcp 2.0.0 — quit that SCOUT to use the same version for both")
        try await ask(client)
        let again = await client.takeNotice()
        XCTAssertNil(again)
    }

    // MARK: - The process

    /// Closing the pipe is what the system does when the parent is killed.
    func testChildEndsWithParent() async throws {
        let child = try launcher()(port)
        try await waitForServer()
        // Started while the pipe is open, by a call that passes on every descriptor not marked otherwise.
        var other: pid_t = 0
        var argv = [strdup("sleep"), strdup("30"), nil]
        defer { argv.forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&other, "/bin/sleep", nil, nil, &argv, environ), 0)
        defer { kill(other, SIGKILL); waitpid(other, nil, 0) }

        child.closeInput()
        try await wait("the child is still running", seconds: 2) { !child.isRunning }
    }

    func testNormalRunIgnoresStdin() async throws {
        let child = try launcher([])(port)
        try await waitForServer()
        child.closeInput()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(child.isRunning)
    }

    func testLogStartsAfreshWhenBig() throws {
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        for (size, left) in [(5 << 20, 5 << 20), ((5 << 20) + 1, 0)] {
            try Data(count: size).write(to: log)
            try ScoutProcess.openLog(log).close()
            XCTAssertEqual(try Data(contentsOf: log).count, left)
        }
    }

    // MARK: - Requests

    func testErrorTextIsPassedOn() async throws {
        try await runScout()
        let client = makeClient()
        let refused = await errorText { _ = try await client.data("GET", "/api/net") }
        XCTAssertEqual(refused, "A Simulator is required")
        let unknown = await errorText { _ = try await client.data("GET", "/api/none") }
        XCTAssertEqual(unknown, "SCOUT answered 404 to GET /api/none")
    }

    func testClientHeader() async throws {
        let asked = try await runStandIn(["/api/version": Self.version, "/api/x": Self.version])
        let client = makeClient()
        let file = root.appendingPathComponent("a.scout")
        try Data("file".utf8).write(to: file)
        _ = try await client.get("/api/x", ["q": "a b+c&d=é", "since": nil, "limit": ""], as: VersionInfo.self)
        _ = try await client.send("PUT", "/api/x", body: ["a": 1], as: VersionInfo.self)
        _ = try await client.upload("/api/x", file: file)
        let items = await asked.items.filter { $0.path.hasPrefix("/api/") }
        XCTAssertEqual(Set(items.map(\.client)), ["mcp"])
        let calls = items.filter { $0.path == "/api/x" }
        XCTAssertEqual(calls.map(\.method), ["GET", "PUT", "POST"])
        XCTAssertEqual(calls.first?.query, "q=a%20b%2Bc%26d%3D%C3%A9")
        XCTAssertEqual(calls.map(\.body), ["", #"{"a":1}"#, "file"])

        let missing = await errorText { _ = try await client.upload("/api/x", file: self.root.appendingPathComponent("none")) }
        XCTAssertEqual(missing, "Couldn't read \(root.path)/none")
    }
}

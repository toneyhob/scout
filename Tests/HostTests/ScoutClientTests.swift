import Hummingbird
import Network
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

/// A listener that closes its first `lost` connections unanswered, then answers with `answer`, or never when that is nil.
private final class RawServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "raw")
    private var lost: Int
    private var open: [NWConnection] = []

    init(port: Int, lost: Int = 0, answer: String?) throws {
        self.lost = lost
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: UInt16(port))!)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            open.append(c)
            c.start(queue: queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { _, _, _, _ in
                if self.lost > 0 { self.lost -= 1; return c.cancel() }
                guard let answer else { return }
                let text = "HTTP/1.1 200 OK\r\nContent-Length: \(answer.utf8.count)\r\nConnection: close\r\n\r\n\(answer)"
                c.send(content: Data(text.utf8), isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }

    func start() async {
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: queue)
        }
    }

    func stop() { queue.sync { open.forEach { $0.cancel() }; listener.cancel() } }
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

    /// Keeps a started SCOUT away from the user's own folders.
    private var folders: [String] {
        ["--test-root", root.appendingPathComponent("tests").path, "--web", root.appendingPathComponent("web").path]
    }

    private func launcher() -> @Sendable (Int) throws -> ScoutProcess {
        { [started, log, folders] port in
            started.add(try ScoutProcess.start(scout: Self.scout, port: port, log: log, options: folders))
        }
    }

    private func makeClient(version: String = "1.2.3", versionTimeout: Double = 5, requestTimeout: Double = 1800) -> ScoutClient {
        ScoutClient(port: port, version: version, launch: launcher(), log: log, versionTimeout: versionTimeout,
                    requestTimeout: requestTimeout)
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

    /// Answers `answers[path]`, after `delays[path]` seconds, else 404, and notes what it was asked.
    @discardableResult
    private func runStandIn(_ answers: [String: String], delays: [String: Double] = [:]) async throws -> Asked {
        let asked = Asked()
        let router = Router()
        for method in [HTTPRequest.Method.get, .post, .put] {
            for path in ["/", "**"] { router.on(RouterPath(path), method: method) { req, _ -> String in
                let body = String(buffer: try await req.body.collect(upTo: 1 << 20))
                let client = HTTPFields.Element.Name("X-Scout-Client").flatMap { req.headers[$0] } ?? ""
                await asked.add(.init(method: method.rawValue, path: req.uri.path, client: client, query: req.uri.query, body: body))
                guard let answer = answers[req.uri.path] else { throw HTTPError(.notFound) }
                if let delay = delays[req.uri.path] { try await Task.sleep(for: .seconds(delay)) }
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
        let winner = launcher(), started = started, log = log, folder = root!
        let client = ScoutClient(port: port, version: "1.2.3", launch: { port in
            _ = try winner(port)
            let deadline = Date() + 10
            while (try? Data(contentsOf: URL(string: "http://127.0.0.1:\(port)/api/version")!)) == nil, Date() < deadline { usleep(20_000) }
            return started.add(try ScoutProcess(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], folder: folder, log: log))
        }, log: log)
        try await ask(client)
        await client.shutdown()
        XCTAssertEqual(self.started.all.map(\.isRunning), [true, false])
    }

    func testStartedButEnded() async {
        let client = ScoutClient(port: port, version: "1.2.3", launch: { [log, folder = root!] _ in
            try ScoutProcess(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], folder: folder, log: log)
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

    /// URLSession itself tries three times.
    func testConnectionLost() async throws {
        let server = try RawServer(port: port, lost: 3, answer: Self.version)
        await server.start()
        defer { server.stop() }
        let info = try await makeClient().get("/api/version", as: VersionInfo.self)
        XCTAssertEqual(info.version, "1.2.3")
    }

    func testClosesEveryConnection() async throws {
        let server = try RawServer(port: port, lost: 100, answer: nil)
        await server.start()
        defer { server.stop() }
        let error = await errorText { try await self.ask(self.makeClient()) }
        XCTAssertEqual(error, "Port \(port) is used by another program — start scout mcp with --port")
    }

    func testSilentScout() async throws {
        let server = try RawServer(port: port, answer: nil)
        await server.start()
        defer { server.stop() }
        let error = await errorText { try await self.ask(self.makeClient(versionTimeout: 0.5)) }
        XCTAssertEqual(error, "SCOUT on port \(port) isn't answering — restart it")
        XCTAssertEqual(started.all.count, 0)
    }

    // MARK: - Its folder

    /// A project's own `build` and `driver` must never be taken for SCOUT's: they are injected and compiled.
    func testStartedFromAProjectWithDecoys() async throws {
        let fm = FileManager.default, before = fm.currentDirectoryPath
        let project = root.appendingPathComponent("project")
        for file in ["build/tvos/ScoutProbe.dylib", "driver/ScoutDriverUITests.swift"] {
            let url = project.appendingPathComponent(file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("decoy".utf8).write(to: url)
        }
        XCTAssertTrue(fm.changeCurrentDirectoryPath(project.path))
        defer { _ = fm.changeCurrentDirectoryPath(before) }
        try await ask(makeClient())
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(text.contains("(probes: \(checkout.appendingPathComponent("build").standardizedFileURL.path)/{"), text)
        let cwd = try await Simctl.run("/usr/sbin/lsof", ["-a", "-p", "\(started.all[0].pid)", "-d", "cwd", "-Fn"])
        let folder = String(decoding: cwd.out, as: UTF8.self).split(separator: "\n").last { $0.hasPrefix("n") }?.dropFirst()
        XCTAssertEqual(folder.map { URL(fileURLWithPath: String($0)).standardizedFileURL.path }, checkout.standardizedFileURL.path)
    }

    func testFolder() throws {
        let fm = FileManager.default
        func program(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            return url
        }
        let installed = try program("package/bin/scout")
        try fm.createDirectory(at: root.appendingPathComponent("package/share/scout"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent("scout")
        try fm.createSymbolicLink(at: link, withDestinationURL: installed)
        XCTAssertEqual(try ScoutProcess.folder(for: link).path, NSHomeDirectory())

        let built = try program("checkout/.build/debug/scout")
        _ = try program("checkout/driver/ScoutDriverUITests.swift")
        XCTAssertEqual(try ScoutProcess.folder(for: built).lastPathComponent, "checkout")
    }

    func testScoutWithoutItsFiles() async throws {
        let alone = root.appendingPathComponent("alone/scout")
        try FileManager.default.createDirectory(at: alone.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.scout, to: alone)
        let client = ScoutClient(port: port, version: "1.2.3", launch: { [started, log, folders] port in
            started.add(try ScoutProcess.start(scout: alone, port: port, log: log, options: folders))
        }, log: log)
        let error = await errorText { try await self.ask(client) }
        XCTAssertEqual(error, "Couldn't find SCOUT's own files for \(alone.resolvingSymlinksInPath().path) — install SCOUT again")
        XCTAssertEqual(started.all.count, 0)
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
        let child = try ScoutProcess(executable: Self.scout, arguments: ["run", "--no-open", "--port", "\(port)"] + folders,
                                     folder: root, log: log)
        _ = started.add(child)
        try await waitForServer()
        child.closeInput()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(child.isRunning)
    }

    /// The pipe's settings are shared with every process that ever got it as stdin.
    func testNonBlockingStdinIsNotItsEnd() async throws {
        let pipe = Pipe(), child = Process()
        let shared = dup(pipe.fileHandleForReading.fileDescriptor)
        defer { close(shared) }
        child.executableURL = Self.scout
        child.arguments = ["run", "--no-open", "--port", "\(port)", "--exit-with-stdin"] + folders
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
        try await waitForServer()
        XCTAssertEqual(fcntl(shared, F_SETFL, O_NONBLOCK), 0)
        try pipe.fileHandleForWriting.write(contentsOf: Data([1]))
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(child.isRunning)
        try pipe.fileHandleForWriting.close()
        try await wait("the child is still running", seconds: 2) { !child.isRunning }
    }

    /// Starts a SCOUT whose `xcrun` is a script, the one in `DEVELOPER_DIR`, so that no Simulator is asked. The script
    /// writes the id and the stdin of the log stream to `note`.
    private func clientWithoutSimulators(note: URL) throws -> ScoutClient {
        let fm = FileManager.default
        let xcrun = root.appendingPathComponent("dev/usr/bin/xcrun")
        let probe = root.appendingPathComponent("probes/tvos/ScoutProbe.dylib")
        for url in [xcrun, probe] { try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        try Data().write(to: probe)
        try Data("""
        #!/bin/sh
        case "$*" in
        "simctl list"*) echo '{"devices":{"com.apple.CoreSimulator.SimRuntime.tvOS-27-0":[{"udid":"SIM-1","name":"Apple TV","state":"Booted"}]}}' ;;
        "simctl launch"*) echo "com.example.app: 1234" ;;
        "simctl io SIM-1 screenshot"*) for file; do :; done; echo image > "$file" ;;
        "simctl spawn SIM-1 log"*) [ /dev/fd/0 -ef /dev/null ] && in=null; echo "$$ ${in:-other}" > '\(note.path)'; exec sleep 120 ;;
        esac
        """.utf8).write(to: xcrun)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: xcrun.path)
        let arguments = ["DEVELOPER_DIR=\(root.path)/dev", Self.scout.path, "run", "--no-open", "--port", "\(port)", "--exit-with-stdin",
                         "--probe-dir", root.appendingPathComponent("probes").path] + folders
        return ScoutClient(port: port, version: "1.2.3", launch: { [started, log, folder = root!] _ in
            started.add(try ScoutProcess(executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: arguments, folder: folder, log: log))
        }, log: log)
    }

    /// An AI app that quits ends the SCOUT it started, but not what was recorded there.
    func testRecordingIsSavedAtTheEnd() async throws {
        let client = try clientWithoutSimulators(note: root.appendingPathComponent("log-stream"))
        let store = TestStore(root: root.appendingPathComponent("tests")), app = "com.example.app"
        let test = try store.create(name: "Home", bundleId: app, platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        async let began: Data = client.data("POST", "/api/record/start",
                                              body: Data(#"{"udid":"SIM-1","bundleId":"\#(app)","testId":"\#(test.id)"}"#.utf8))
        try await wait("SCOUT didn't start") { self.started.all.count == 1 }
        try await waitForServer()

        // The app, as its probe speaks.
        let probe = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws/probe")!)
        probe.resume()
        defer { probe.cancel() }
        func say(_ type: String, _ data: String) async throws {
            try await probe.send(.string(#"{"v":1,"udid":"SIM-1","type":"\#(type)","ts":\#(Date().timeIntervalSince1970),"data":\#(data)}"#))
        }
        try await Task.sleep(for: .milliseconds(500))
        try await say("hello", #"{"bundleId":"\#(app)","ax":true}"#)
        _ = try await began
        for key in ["down", "select"] { try await say("input.press", #"{"key":"\#(key)"}"#) }
        try await Task.sleep(for: .milliseconds(300))

        await client.shutdown()
        try await wait("the child is still running", seconds: 15) { !self.started.all[0].isRunning }
        let saved = try store.load(bundleId: app, id: test.id)
        XCTAssertEqual(saved.steps.map(\.action), [.press(.down), .press(.select)])
        XCTAssertEqual(saved.steps.map(\.screenshot), [true, true])
    }

    /// With a request held open, SCOUT still ends what it started.
    func testCleansUpWithARequestOpen() async throws {
        let note = root.appendingPathComponent("log-stream"), client = try clientWithoutSimulators(note: note)
        _ = try await client.data("POST", "/api/launch",
                                  body: Data(#"{"udid":"SIM-1","bundleId":"com.example.app","firebaseDebug":true}"#.utf8))
        func noted() -> [Substring] { ((try? String(contentsOf: note, encoding: .utf8)) ?? "").split(whereSeparator: \.isWhitespace) }
        try await wait("no log stream was started") { noted().count == 2 }
        let stream = try XCTUnwrap(noted().first.flatMap { pid_t($0) })
        defer { kill(stream, SIGKILL) }
        XCTAssertEqual(noted().last, "null")

        let held = NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(port))!, using: .tcp)
        held.start(queue: .global())
        defer { held.cancel() }
        let part = "POST /api/har HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: 10\r\n\r\n{"
        await withCheckedContinuation { sent in
            held.send(content: Data(part.utf8), completion: .contentProcessed { _ in sent.resume() })
        }
        try await Task.sleep(for: .milliseconds(200))

        let start = ContinuousClock.now
        await client.shutdown()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(7))
        XCTAssertTrue(started.all[0].isRunning, "it was killed before it could clean up")
        try await wait("the child is still running", seconds: 10) { !self.started.all[0].isRunning }
        XCTAssertEqual(kill(stream, 0), -1, "the log stream was left behind")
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
        XCTAssertTrue(unknown?.hasPrefix("SCOUT answered 404 to GET /api/none. The SCOUT that is running may be older than scout mcp") ?? false, "\(unknown ?? "")")
        XCTAssertTrue(unknown?.contains("quit it") ?? false)
    }

    func testPathWithoutSlash() async throws {
        try await runScout()
        let error = await errorText { _ = try await self.makeClient().data("GET", "api/net") }
        XCTAssertEqual(error, "SCOUT has no path api/net")
    }

    func testManyLongCallsLeaveRoom() async throws {
        let asked = try await runStandIn(["/api/version": Self.version, "/api/slow": "", "/api/x": Self.version], delays: ["/api/slow": 4])
        let client = makeClient(versionTimeout: 1)
        let slow = (0..<8).map { _ in Task { try await client.data("GET", "/api/slow") } }
        defer { slow.forEach { $0.cancel() } }
        try await wait("the slow calls didn't start", seconds: 3) { await asked.items.filter { $0.path == "/api/slow" }.count >= 6 }
        let start = ContinuousClock.now
        _ = try await client.data("GET", "/api/x")
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    func testRequestTimeout() async throws {
        try await runStandIn(["/api/version": Self.version, "/api/slow": "done"], delays: ["/api/slow": 1.5])
        let answer = try await makeClient(versionTimeout: 0.5, requestTimeout: 10).data("GET", "/api/slow")
        XCTAssertEqual(String(decoding: answer, as: UTF8.self), "done")
        let cut = await errorText { _ = try await self.makeClient(requestTimeout: 0.5).data("GET", "/api/slow") }
        XCTAssertTrue(cut?.hasPrefix("SCOUT didn't answer GET /api/slow: ") == true, cut ?? "nil")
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

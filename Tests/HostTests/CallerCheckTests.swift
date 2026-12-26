import Network
import UITest
import XCTest
@testable import Host

/// Who may call SCOUT, asked of the real server on a free port. Requests are written by hand, as
/// URLSession doesn't let a test choose the Host header.
final class CallerCheckTests: XCTestCase {
    private var root: URL!
    private var port = 0
    private var server: Task<Void, Error>!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("caller-\(UUID().uuidString)")
        let web = root.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
        try Data("page".utf8).write(to: web.appendingPathComponent("index.html"))
        port = try Self.freePort()
        var opt = ServerOptions()
        opt.port = port
        opt.version = "1.2.3"
        opt.webDir = web.path
        opt.testRoot = root.appendingPathComponent("tests")
        server = Task { [opt] in try await Server.run(opt) }
        let deadline = ContinuousClock.now + .seconds(10)
        while (try? status("GET", "/", host: "127.0.0.1:\(port)")) == nil {
            guard ContinuousClock.now < deadline else { return XCTFail("the server didn't start") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    override func tearDown() async throws {
        server.cancel()
        _ = await server.result
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private struct SocketError: Error { var code = errno }

    private static func address(_ port: Int) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(port).bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return a
    }

    static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var a = address(0), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0 }
        }
        guard ok else { throw SocketError() }
        return Int(in_port_t(bigEndian: a.sin_port))
    }

    /// The status SCOUT answers a request with these headers.
    private func status(_ method: String, _ path: String, host: String?, origin: String? = nil,
                        webSocket: Bool = false, body: String = "") throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var on: Int32 = 1, wait = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var a = Self.address(port)
        let connected = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { throw SocketError() }
        var lines = ["\(method) \(path) HTTP/1.1"]
        if let host { lines.append("Host: \(host)") }
        if let origin { lines.append("Origin: \(origin)") }
        if webSocket {
            lines += ["Connection: Upgrade", "Upgrade: websocket", "Sec-WebSocket-Version: 13",
                      "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=="]
        } else {
            lines += ["Content-Length: \(body.utf8.count)"]
        }
        let request = Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
        guard request.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == request.count else { throw SocketError() }
        var answer = [UInt8](repeating: 0, count: 1024)
        let n = read(fd, &answer, answer.count)
        guard n > 0 else { throw SocketError() }
        let words = String(decoding: answer[..<n], as: UTF8.self).split(separator: " ")
        return try XCTUnwrap(words.count > 1 ? Int(words[1]) : nil)
    }

    private func har(host: String?, origin: String?) throws -> Int {
        try status("POST", "/api/har", host: host, origin: origin, body: #"{"ids":[]}"#)
    }

    // MARK: - Origin and Host

    func testAllowsItsOwnPageAndCallersWithoutOrigin() throws {
        let own = "127.0.0.1:\(port)", name = "localhost:\(port)"
        let allowed: [(origin: String?, host: String)] = [
            (nil, own), (nil, name), ("http://\(own)", own), ("http://\(name)", name), ("http://LOCALHOST:\(port)", name),
            // The probe's WebSocket (Network.framework) names no port.
            (nil, "127.0.0.1"),
            // The Vite dev server's proxy sends its own page's origin and SCOUT's host.
            ("http://localhost:5173", own),
        ]
        for (origin, host) in allowed {
            XCTAssertEqual(try har(host: host, origin: origin), 200, "\(origin ?? "-") to \(host)")
        }
    }

    func testRefusesForeignOrigin() throws {
        let own = "127.0.0.1:\(port)"
        let refused = [
            "https://example.com", "null", "", "http://127.0.0.1", "http://127.0.0.1:\(port + 1)", "https://\(own)",
            "http://localhost:\(port)", "http://localhost:5174", "http://localhost:5173.example.com", "http://\(own).example.com",
        ]
        for origin in refused {
            XCTAssertEqual(try har(host: own, origin: origin), 403, origin)
        }
    }

    /// DNS rebinding: the page's own name points to 127.0.0.1, so its origin and host agree, or it sends no origin.
    func testRefusesForeignHost() throws {
        for host in ["example.com:\(port)", "example.com", "127.0.0.1:\(port + 1)", "127.0.0.1.example.com:\(port)",
                     "localhost.example.com:\(port)", "localhost:5173"] {
            XCTAssertEqual(try har(host: host, origin: nil), 403, host)
            XCTAssertEqual(try har(host: host, origin: "http://\(host)"), 403, host)
        }
    }

    // MARK: - Every route

    func testRefusesOnEveryKindOfRoute() throws {
        let own = "127.0.0.1:\(port)"
        for (method, path) in [("GET", "/"), ("GET", "/index.html"), ("GET", "/api/builds"), ("POST", "/api/tests/import"),
                               ("PUT", "/api/prefs"), ("DELETE", "/api/tests/com.example.app/t-00000001"), ("GET", "/api/none"),
                               ("POST", "/api/reports"), ("GET", "/api/reports/rp-000000000000"),
                               ("GET", "/api/live"), ("POST", "/api/live/start"), ("POST", "/api/live/press"),
                               ("GET", "/api/live/screen"), ("GET", "/api/live/screenshot"), ("POST", "/api/live/stop"),
                               ("GET", "/player/none/1/master.m3u8")] {
            XCTAssertEqual(try status(method, path, host: own, origin: "https://example.com"), 403, "\(method) \(path)")
            XCTAssertEqual(try status(method, path, host: "example.com:\(port)"), 403, "\(method) \(path)")
        }
        XCTAssertEqual(try status("GET", "/", host: own), 200)
        XCTAssertEqual(try status("GET", "/api/builds", host: own), 200)
    }

    // MARK: - What the routes answer

    private func call(_ method: String, _ path: String, _ body: String? = nil) async throws -> (status: Int?, json: [String: Any]?) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/\(path)")!)
        request.httpMethod = method
        request.httpBody = body.map { Data($0.utf8) }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode, try? JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testListsRunAndVersion() async throws {
        for path in ["net", "analytics"] {
            let page = try await call("GET", "\(path)?udid=SIM-1")
            XCTAssertEqual(page.status, 200, path)
            XCTAssertEqual((page.json?["items"] as? [Any])?.count, 0, path)
            XCTAssertEqual(page.json?["more"] as? Bool, false, path)
            let noSimulator = try await call("GET", path)
            XCTAssertEqual(noSimulator.status, 400, path)
        }
        let run = try await call("GET", "run")
        XCTAssertEqual(run.status, 200)
        XCTAssertTrue(run.json?["run"] is NSNull)
        let info = try await call("GET", "version")
        XCTAssertEqual(info.status, 200)
        XCTAssertEqual(info.json?["name"] as? String, "SCOUT")
        XCTAssertEqual(info.json?["version"] as? String, "1.2.3")
    }

    func testLiveRoutesWithNothingOpen() async throws {
        let state = try await call("GET", "live")
        XCTAssertEqual(state.status, 200)
        XCTAssertEqual(state.json?["status"] as? String, "idle")
        for (method, path, body, status) in [("POST", "live/press", #"{"key":"home"}"#, 400), ("POST", "live/press", #"{"key":"up"}"#, 409),
                                             ("GET", "live/screen", nil, 409), ("GET", "live/screenshot", nil, 409),
                                             ("POST", "live/stop", nil, 204)] {
            let answer = try await call(method, path, body)
            XCTAssertEqual(answer.status, status, path)
        }
    }

    /// There is no such Simulator, so simctl fails.
    func testTerminateSaysWhyItFailed() async throws {
        let answer = try await call("POST", "terminate", #"{"udid":"SIM-1","bundleId":"com.example.app"}"#)
        XCTAssertEqual(answer.status, 502)
        let message = (answer.json?["error"] as? [String: Any])?["message"] as? String ?? ""
        XCTAssertTrue(message.contains("simctl terminate failed") && message.contains("SIM-1"), message)
    }

    /// Refused before anything is asked of a Simulator, from the start and from a step.
    func testRecordWithMocksButNoData() async throws {
        let store = TestStore(root: root.appendingPathComponent("tests"))
        var test = try store.create(name: "Home", bundleId: "com.example.app", platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        test.steps = [Step(id: "s-00000001", action: .press(.down), target: nil)]
        test.settings = TestSettings(mockEndpoints: ["GET example.com/x"])
        try store.save(test)
        for from in ["", #","fromStepId":"s-00000001""#] {
            let answer = try await call("POST", "record/start", """
            {"udid":"SIM-1","bundleId":"com.example.app","testId":"\(test.id)","keepMocks":true\(from)}
            """)
            XCTAssertEqual(answer.status, 409, from)
            XCTAssertEqual((answer.json?["error"] as? [String: Any])?["message"] as? String, Runner.noMockData, from)
        }
    }

    func testRestoreAnswer() async throws {
        let store = TestStore(root: root.appendingPathComponent("tests")), bundle = "com.example.app"
        let test = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        let entry = RecordedEntry(id: "d-00000001", step: nil, method: "GET", url: "https://example.com/x", op: nil, vars: nil,
                                  status: 200, headers: [:], body: "old", edited: false)
        try store.saveData(RecordedData(entries: [entry]), bundleId: bundle, testId: test.id)
        let data = "tests/\(bundle)/\(test.id)/data"
        func canRestore() async throws -> Bool? {
            (try await call("GET", data).json?["items"] as? [[String: Any]])?.first?["canRestore"] as? Bool
        }
        let saved = try await call("PUT", "\(data)/d-00000001", #"{"status":500,"body":"new"}"#)
        XCTAssertEqual(saved.status, 204)
        var restorable = try await canRestore()
        XCTAssertEqual(restorable, true)
        let restored = try await call("POST", "\(data)/d-00000001/restore")
        XCTAssertEqual(restored.status, 204)
        restorable = try await canRestore()
        XCTAssertEqual(restorable, false)
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: test.id).entries, [entry])
        let again = try await call("POST", "\(data)/d-00000001/restore")
        XCTAssertEqual(again.status, 409)
        XCTAssertEqual((again.json?["error"] as? [String: Any])?["message"] as? String,
                       "This answer is the recorded one already")
    }

    func testDataThatCannotBeReadSaysSo() async throws {
        let store = TestStore(root: root.appendingPathComponent("tests")), bundle = "com.example.app"
        let test = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        try Data("{".utf8).write(to: store.testDir(bundle, test.id).appendingPathComponent("data.json"))
        let data = "tests/\(bundle)/\(test.id)/data"
        for (method, path, body) in [("GET", data, nil), ("GET", "\(data)/d-00000001", nil), ("DELETE", "\(data)/d-00000001", nil),
                                     ("PUT", "\(data)/d-00000001", #"{"status":500,"body":"new"}"#),
                                     ("POST", "\(data)/d-00000001/restore", nil)] {
            let answer = try await call(method, path, body)
            XCTAssertEqual(answer.status, 500, "\(method) \(path)")
            XCTAssertEqual((answer.json?["error"] as? [String: Any])?["message"] as? String,
                           "Couldn't read the recorded data (data.json)", "\(method) \(path)")
        }
    }

    /// A refused upgrade is answered 400: the WebSocket library drops the status SCOUT refused it with.
    func testWebSockets() throws {
        let own = "127.0.0.1:\(port)"
        for path in ["/ws/ui", "/ws/probe", "/ws/driver?token=x"] {
            XCTAssertEqual(try status("GET", path, host: own, origin: "https://example.com", webSocket: true), 400, path)
            XCTAssertEqual(try status("GET", path, host: own, origin: "null", webSocket: true), 400, path)
            XCTAssertEqual(try status("GET", path, host: "example.com:\(port)", webSocket: true), 400, path)
            XCTAssertEqual(try status("GET", path, host: own, webSocket: true), 101, path)
        }
        XCTAssertEqual(try status("GET", "/ws/ui", host: own, origin: "http://\(own)", webSocket: true), 101)
    }

    /// The probe's kind of connection, made by the framework it uses.
    func testProbeConnects() async {
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        let probe = NWConnection(to: .url(URL(string: "ws://127.0.0.1:\(port)/ws/probe")!), using: params)
        let ready = expectation(description: "connected")
        probe.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        probe.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        probe.cancel()
    }

    /// The driver's kind of connection; SCOUT's answer to the upgrade is enough, as no driver holds the token.
    func testDriverConnects() async throws {
        let socket = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws/driver?token=x")!)
        socket.resume()
        _ = try? await socket.receive()
        XCTAssertEqual((socket.response as? HTTPURLResponse)?.statusCode, 101)
    }
}

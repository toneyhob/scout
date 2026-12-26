import Shared
import XCTest
@testable import Host

/// What the server wrote, one entry a write.
private final class Written: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [Data] = []
    var lines: [Data] { lock.withLock { _lines } }
    func add(_ d: Data) { lock.withLock { _lines.append(d) } }
}

/// Lets go once `needed` calls have arrived.
private actor Meeting {
    private var arrived = 0
    func arrive() { arrived += 1 }
    func wait(for needed: Int) async throws {
        while arrived < needed { try await Task.sleep(for: .milliseconds(1)) }
    }
}

final class MCPServerTests: XCTestCase {
    private let written = Written()
    private let meeting = Meeting()
    private var server: MCPServer!

    private struct Odd: LocalizedError { var errorDescription: String? { "the disk is full" } }

    override func setUp() {
        let meeting = meeting
        func tool(_ name: String, _ input: [MCPField] = [], readOnly: Bool = false, asksFirst: Bool = false,
                  run: @escaping @Sendable (MCPArguments, MCPCall) async throws -> MCPResult) -> MCPTool {
            MCPTool(name: name, title: name.capitalized, group: "Test", description: "The \(name) tool", input: input,
                    readOnly: readOnly, asksFirst: asksFirst, run: run)
        }
        let step = [MCPField(name: "key", type: .oneOf(["up", "down"]), description: "Key", required: true),
                    MCPField(name: "times", type: .integer, description: "How often")]
        server = MCPServer(tools: [
            tool("echo", [MCPField(name: "text", type: .string, description: "Text", required: true),
                          MCPField(name: "count", type: .integer, description: "Count"),
                          MCPField(name: "steps", type: .list(of: step), description: "Steps"),
                          MCPField(name: "names", type: .strings, description: "Names"),
                          MCPField(name: "set", type: .map, description: "Values by key"),
                          MCPField(name: "value", type: .values(of: "values"), description: "Any values")], readOnly: true) { args, _ in
                let times = try (try? args.list("steps"))?.map { "\(try args.string("text")) \(try $0.string("key"))" }
                return MCPResult(text: try times?.joined(separator: ",") ?? args.string("text"))
            },
            tool("picture") { _, _ in MCPResult(text: "a picture", image: (Data([1, 2, 3]), "image/png")) },
            tool("refuse", asksFirst: true) { _, _ in throw MCPToolError(message: "Open the app first") },
            tool("break") { _, _ in throw Odd() },
            tool("wait") { _, call in
                await meeting.arrive()
                do { try await Task.sleep(for: .seconds(60)) } catch {
                    await call.progress("too late")
                    throw URLError(.cancelled)
                }
                return MCPResult(text: "waited")
            },
            tool("meet") { _, _ in
                await meeting.arrive()
                try await meeting.wait(for: 2)
                return MCPResult(text: "met")
            },
            tool("report") { _, call in
                await call.progress("one")
                await call.progress("two")
                Task { try? await Task.sleep(for: .milliseconds(30)); await call.progress("late") }
                return MCPResult(text: "done")
            },
        ], instructions: "How to use it", version: "1.2.3", write: { [written] in written.add($0) })
    }

    // MARK: Sending and reading

    private static let modern: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                                "io.modelcontextprotocol/clientCapabilities": [String: Any]()]

    private func request(_ id: Any?, _ method: String, _ params: [String: Any]? = nil, meta: [String: Any]? = nil) -> [String: Any] {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        var params = params
        if let meta { params = (params ?? [:]).merging(["_meta": meta]) { $1 } }
        message["id"] = id
        message["params"] = params
        return message
    }

    private func call(_ id: Any, _ tool: String, _ arguments: [String: Any] = [:], meta: [String: Any]? = nil) -> [String: Any] {
        request(id, "tools/call", ["name": tool, "arguments": arguments], meta: meta)
    }

    private func send(_ message: Any) async throws {
        await server.receive(line: try JSONSerialization.data(withJSONObject: message))
    }

    /// Every line written so far, once there are at least `count`.
    private func lines(_ count: Int, line: UInt = #line) async throws -> [Any] {
        let deadline = ContinuousClock.now + .seconds(5)
        while written.lines.count < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertGreaterThanOrEqual(written.lines.count, count, "too few lines", line: line)
        return try written.lines.map { try JSONSerialization.jsonObject(with: $0) }
    }

    /// Sends one message and reads the next line.
    private func ask(_ message: Any, line: UInt = #line) async throws -> [String: Any] {
        let before = written.lines.count
        try await send(message)
        let last = try await lines(before + 1, line: line).last
        return try XCTUnwrap(last as? [String: Any], line: line)
    }

    private func result(_ message: Any, line: UInt = #line) async throws -> [String: Any] {
        let answer = try await ask(message, line: line)
        return try XCTUnwrap(answer["result"] as? [String: Any], "\(answer)", line: line)
    }

    private func error(_ message: Any, line: UInt = #line) async throws -> (code: Int?, data: [String: Any]?) {
        let answer = try await ask(message, line: line)
        let e = try XCTUnwrap(answer["error"] as? [String: Any], "\(answer)", line: line)
        return (e["code"] as? Int, e["data"] as? [String: Any])
    }

    private func text(_ result: [String: Any]) -> String? { (result["content"] as? [[String: Any]])?.first?["text"] as? String }

    private func initialize(_ version: String = "2025-11-25") async throws -> [String: Any] {
        try await result(request(0, "initialize", ["protocolVersion": version, "capabilities": [String: Any](),
                                                   "clientInfo": ["name": "test", "version": "1"]]))
    }

    // MARK: 2026-07-28

    func testDiscover() async throws {
        let r = try await result(request(1, "server/discover", meta: Self.modern))
        XCTAssertEqual(r["resultType"] as? String, "complete")
        XCTAssertEqual(r["supportedVersions"] as? [String], ["2026-07-28"])
        XCTAssertNotNil((r["capabilities"] as? [String: Any])?["tools"] as? [String: Any])
        XCTAssertNotNil(r["ttlMs"] as? Int)
        XCTAssertEqual(r["cacheScope"] as? String, "public")
        XCTAssertEqual(r["instructions"] as? String, "How to use it")
        let info = (r["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: String]
        XCTAssertEqual(info, ["name": "scout", "version": "1.2.3"])
    }

    func testModernListAndCall() async throws {
        let list = try await result(request("a", "tools/list", meta: Self.modern))
        XCTAssertEqual(list["resultType"] as? String, "complete")
        XCTAssertNotNil(list["ttlMs"] as? Int)
        XCTAssertNotNil(list["cacheScope"] as? String)
        let tools = try XCTUnwrap(list["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.map { $0["name"] as? String }, ["echo", "picture", "refuse", "break", "wait", "meet", "report"])
        XCTAssertEqual(tools[0]["title"] as? String, "Echo")
        XCTAssertEqual(tools[0]["description"] as? String, "The echo tool")
        XCTAssertEqual(tools[0]["annotations"] as? [String: Bool],
                       ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false])
        XCTAssertEqual(tools[2]["annotations"] as? [String: Bool],
                       ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": false])

        let schema = try XCTUnwrap(tools[0]["inputSchema"] as? [String: Any])
        XCTAssertEqual(schema["type"] as? String, "object")
        XCTAssertEqual(schema["required"] as? [String], ["text"])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let fields = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        XCTAssertEqual(fields["text"] as? [String: String], ["type": "string", "description": "Text"])
        XCTAssertEqual(fields["count"]?["type"] as? String, "integer")
        XCTAssertEqual(fields["names"]?["items"] as? [String: String], ["type": "string"])
        XCTAssertEqual(fields["set"]?["additionalProperties"] as? [String: String], ["type": "string"])
        XCTAssertEqual(fields["value"]?["type"] as? String, "object")
        XCTAssertEqual(fields["value"]?["additionalProperties"] as? Bool, true)
        let item = try XCTUnwrap(fields["steps"]?["items"] as? [String: Any])
        XCTAssertEqual(item["required"] as? [String], ["key"])
        XCTAssertEqual((item["properties"] as? [String: [String: Any]])?["key"]?["enum"] as? [String], ["up", "down"])
        XCTAssertEqual((tools[1]["inputSchema"] as? [String: Any])?["additionalProperties"] as? Bool, false)

        let called = try await result(call("b", "echo", ["text": "hello"], meta: Self.modern))
        XCTAssertEqual(called["resultType"] as? String, "complete")
        XCTAssertEqual(called["isError"] as? Bool, false)
        XCTAssertNil(called["ttlMs"])
        XCTAssertEqual(text(called), "hello")

        let picture = try await result(call("c", "picture", meta: Self.modern))
        XCTAssertEqual((picture["content"] as? [[String: String]])?.last, ["type": "image", "data": "AQID", "mimeType": "image/png"])
    }

    func testModernMissingMeta() async throws {
        for key in Self.modern.keys {
            var meta = Self.modern
            meta[key] = nil
            for method in ["server/discover", "tools/list", "tools/call"] {
                let e = try await error(request(1, method, ["name": "echo"], meta: meta))
                XCTAssertEqual(e.code, -32602, "\(method) without \(key)")
            }
        }
    }

    func testUnsupportedVersion() async throws {
        var meta = Self.modern
        meta["io.modelcontextprotocol/protocolVersion"] = "2099-01-01"
        let e = try await error(request(1, "server/discover", meta: meta))
        XCTAssertEqual(e.code, -32022)
        XCTAssertEqual(e.data?["supported"] as? [String], ["2026-07-28"])
        XCTAssertEqual(e.data?["requested"] as? String, "2099-01-01")
    }

    func testModernHasNoPingOrInitialize() async throws {
        for method in ["ping", "initialize"] {
            let e = try await error(request(1, method, meta: Self.modern))
            XCTAssertEqual(e.code, -32601, method)
        }
    }

    // MARK: Older revisions

    func testLegacyInitialize() async throws {
        for version in ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"] {
            let r = try await initialize(version)
            XCTAssertEqual(r["protocolVersion"] as? String, version)
            XCTAssertNotNil((r["capabilities"] as? [String: Any])?["tools"])
            XCTAssertEqual(r["serverInfo"] as? [String: String], ["name": "scout", "version": "1.2.3"])
            XCTAssertEqual(r["instructions"] as? String, "How to use it")
            XCTAssertNil(r["resultType"])
        }
        for version in ["1999-01-01", "2026-07-28"] {
            let r = try await initialize(version)
            XCTAssertEqual(r["protocolVersion"] as? String, "2025-11-25")
        }
        let list = try await result(request(1, "tools/list"))
        XCTAssertEqual((list["tools"] as? [Any])?.count, 7)
        XCTAssertNil(list["resultType"])
        let called = try await result(call(2, "echo", ["text": "hello"]))
        XCTAssertEqual(text(called), "hello")
        XCTAssertNil(called["resultType"])
        let ping = try await result(request(3, "ping"))
        XCTAssertTrue(ping.isEmpty)
    }

    func testUnknownMethodBeforeInitialize() async throws {
        let e = try await error(request(1, "resources/list"))
        XCTAssertEqual(e.code, -32601)
    }

    func testCallBeforeInitializeWithoutMeta() async throws {
        let e = try await error(call(1, "echo", ["text": "hello"]))
        XCTAssertEqual(e.code, -32602)
    }

    func testBatch() async throws {
        _ = try await initialize("2025-03-26")
        try await send([call(1, "echo", ["text": "a"]), request(nil, "notifications/initialized"),
                        request(2, "ping"), request(3, "nope"), request(4, "initialize")])
        let batch = try await lines(2).last
        let answers = try XCTUnwrap(batch as? [[String: Any]])
        XCTAssertEqual(answers.map { $0["id"] as? Int }, [1, 2, 3, 4])
        XCTAssertEqual(text(try XCTUnwrap(answers[0]["result"] as? [String: Any])), "a")
        XCTAssertEqual((answers[2]["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertEqual((answers[3]["error"] as? [String: Any])?["code"] as? Int, -32600)

        try await send([request(nil, "notifications/initialized")])
        let empty = try await error([Any]())
        XCTAssertEqual(empty.code, -32600)
        XCTAssertEqual(written.lines.count, 3)
    }

    // MARK: Messages

    func testUnknownTool() async throws {
        let e = try await error(call(1, "nope", meta: Self.modern))
        XCTAssertEqual(e.code, -32602)
    }

    func testBadJSON() async throws {
        await server.receive(line: Data("{\"jsonrpc\":".utf8))
        let last = try await lines(1).last
        let answer = try XCTUnwrap(last as? [String: Any])
        XCTAssertTrue(answer["id"] is NSNull)
        XCTAssertEqual((answer["error"] as? [String: Any])?["code"] as? Int, -32700)
    }

    func testBadMessage() async throws {
        for bad in [["jsonrpc": "2.0", "id": 1], ["jsonrpc": "2.0", "id": true, "method": "ping"], ["id": 1, "method": "ping"]] {
            let e = try await error(bad)
            XCTAssertEqual(e.code, -32600, "\(bad)")
        }
        // Read as infinity, which can't be written back.
        await server.receive(line: Data(#"{"jsonrpc":"2.0","id":-1e400,"method":"ping"}"#.utf8))
        let last = try await lines(4).last as? [String: Any]
        XCTAssertTrue(last?["id"] is NSNull)
        XCTAssertEqual((last?["error"] as? [String: Any])?["code"] as? Int, -32600)
    }

    func testUnusableProgressToken() async throws {
        _ = try await initialize()
        await server.receive(line: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"report","_meta":{"progressToken":-1e400}}}"#.utf8))
        let last = try await lines(2).last as? [String: Any]
        XCTAssertNotNil(last?["result"])
    }

    func testNotificationGetsNoAnswer() async throws {
        try await send(request(nil, "notifications/initialized"))
        try await send(request(nil, "notifications/unheard-of"))
        try await send(["jsonrpc": "2.0", "id": 7, "result": [String: Any]()])
        await server.receive(line: Data("\r".utf8))
        _ = try await result(request("after", "ping"))
        XCTAssertEqual(written.lines.count, 1)
    }

    func testOneLinePerMessage() async throws {
        let said = "บรรทัดแรก\nline \"two\"\r\n\u{2028}จบ"
        let r = try await result(call("ก", "echo", ["text": said], meta: Self.modern))
        XCTAssertEqual(text(r), said)
        XCTAssertEqual(written.lines[0].last, 0x0A)
        XCTAssertEqual(written.lines[0].filter { $0 == 0x0A }.count, 1)
    }

    // MARK: Calls

    func testBadArgumentsAreIsError() async throws {
        let bad: [([String: Any], String)] = [
            ([:], "text"), (["text": NSNull()], "text"), (["text": 5], "text"),
            (["text": "a", "count": "5"], "count"), (["text": "a", "count": 1.5], "count"), (["text": "a", "count": true], "count"),
            (["text": "a", "colour": "red"], "colour"),
            (["text": "a", "names": ["b", 1]], "names"), (["text": "a", "set": ["b": 1]], "set"),
            (["text": "a", "steps": ["up"]], "steps[0]"),
            (["text": "a", "steps": [["key": "up"], ["key": "left"]]], "steps[1].key"),
            (["text": "a", "steps": [["times": 1]]], "steps[0].key"),
            (["text": "a", "steps": [["key": "up", "speed": 1]]], "steps[0].speed"),
        ]
        for (arguments, field) in bad {
            let r = try await result(call(1, "echo", arguments, meta: Self.modern))
            XCTAssertEqual(r["isError"] as? Bool, true, field)
            XCTAssertTrue(text(r)?.contains("`\(field)`") == true, "\(field): \(text(r) ?? "")")
        }
        let good = try await result(call(1, "echo", ["text": "a", "count": NSNull(), "value": ["b": 1], "names": ["c"],
                                                     "set": ["d": "e"], "steps": [["key": "up", "times": 2], ["key": "down"]]],
                                         meta: Self.modern))
        XCTAssertEqual(text(good), "a up,a down")
    }

    func testArguments() throws {
        let fields: [(String, MCPField.Kind)] = [("n", .integer), ("x", .number), ("b", .bool), ("l", .strings), ("m", .map),
                                                 ("a", .values(of: "values, like {}")), ("s", .object(of: [MCPField(name: "a", type: .values(of: "values"), description: "")])),
                                                 ("o", .string)]
        let args = try MCPArguments(
            ["n": .number(2), "x": .number(2.5), "b": .bool(true), "l": .array([.string("s")]), "m": .object(["k": .string("v")]),
             "a": .object(["k": .null]), "s": .object(["a": .null])],
            for: fields.map { MCPField(name: $0.0, type: $0.1, description: "") })
        XCTAssertEqual(try args.int("n"), 2)
        XCTAssertEqual(try args.number("x"), 2.5)
        XCTAssertEqual(try args.bool("b"), true)
        XCTAssertEqual(try args.strings("l"), ["s"])
        XCTAssertEqual(try args.map("m"), ["k": "v"])
        guard case .null? = try args.values("a")["k"] else { return XCTFail("null is a value here") }
        XCTAssertFalse(try args.object("s").has("a"))
        XCTAssertThrowsError(try args.string("o")) { XCTAssertEqual(($0 as? MCPToolError)?.message, "`o` is missing") }
        XCTAssertThrowsError(try args.string("n")) { XCTAssertEqual(($0 as? MCPToolError)?.message, "`n` must be a string") }
    }

    /// Some clients send an object as a string of JSON.
    func testObjectsAsStrings() throws {
        let fields = [MCPField(name: "a", type: .values(of: "values, like {}"), description: ""),
                      MCPField(name: "s", type: .object(of: [MCPField(name: "n", type: .integer, description: ""),
                                                             MCPField(name: "a", type: .values(of: "values"), description: "")]), description: "")]
        let args = try MCPArguments(["a": .string(#"{"x":1}"#), "s": .string(#"{"n":2,"a":"{\"y\":null}"}"#)], for: fields)
        guard case .number(1)? = try args.values("a")["x"] else { return XCTFail("no x") }
        XCTAssertEqual(try args.object("s").int("n"), 2)
        guard case .null? = try args.object("s").values("a")["y"] else { return XCTFail("no y") }
        for (given, message) in [(["a": "[1]"], "`a` must be an object of values, like {}"), (["s": "x"], "`s` must be an object"),
                                 (["s": #"{"n":"x"}"#], "`s.n` must be a whole number"), (["s": #"{"m":1}"#], "`s.m` is not an input here; known: n, a")] {
            XCTAssertThrowsError(try MCPArguments(given.mapValues { .string($0) }, for: fields)) {
                XCTAssertEqual(($0 as? MCPToolError)?.message, message)
            }
        }
    }

    func testToolErrorIsIsError() async throws {
        let r = try await result(call(1, "refuse", meta: Self.modern))
        XCTAssertEqual(r["isError"] as? Bool, true)
        XCTAssertEqual(text(r), "Open the app first")
    }

    func testUnexpectedErrorIsIsError() async throws {
        let r = try await result(call(1, "break", meta: Self.modern))
        XCTAssertEqual(r["isError"] as? Bool, true)
        XCTAssertEqual(text(r), "the disk is full")
    }

    func testCancel() async throws {
        var meta = Self.modern
        meta["progressToken"] = "p"
        try await send(call(1, "wait", meta: meta))
        try await meeting.wait(for: 1)
        try await send(request(nil, "notifications/cancelled", ["requestId": 1, "reason": "changed my mind"]))
        let next = try await result(call(1, "echo", ["text": "next"], meta: Self.modern))
        XCTAssertEqual(text(next), "next")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(written.lines.count, 1)
    }

    func testIdInUse() async throws {
        try await send(call(1, "wait", meta: Self.modern))
        let e = try await error(call(1, "echo", ["text": "a"], meta: Self.modern))
        XCTAssertEqual(e.code, -32600)

        // A cancelled call that ends late must not free the id of the one that took it over.
        try await send(request(nil, "notifications/cancelled", ["requestId": 1]))
        try await send(call(1, "wait", meta: Self.modern))
        try await Task.sleep(for: .milliseconds(50))
        let again = try await error(call(1, "echo", ["text": "a"], meta: Self.modern))
        XCTAssertEqual(again.code, -32600)
        try await send(request(nil, "notifications/cancelled", ["requestId": 1]))
    }

    func testCallsRunSideBySide() async throws {
        try await send(call(1, "meet", meta: Self.modern))
        try await send(call("1", "meet", meta: Self.modern))
        let answers = try await lines(2).compactMap { $0 as? [String: Any] }
        XCTAssertEqual(Set(answers.map { "\($0["id"] is String)" }), ["true", "false"])
        XCTAssertEqual(answers.compactMap { text($0["result"] as? [String: Any] ?? [:]) }, ["met", "met"])
    }

    func testProgressOnlyWithToken() async throws {
        var meta = Self.modern
        meta["progressToken"] = "p"
        try await send(call(1, "report", meta: meta))
        let sent = try await lines(3).compactMap { $0 as? [String: Any] }
        let steps = sent.prefix(2).compactMap { $0["params"] as? [String: Any] }
        XCTAssertEqual(sent.prefix(2).map { $0["method"] as? String }, ["notifications/progress", "notifications/progress"])
        XCTAssertEqual(steps.map { $0["progressToken"] as? String }, ["p", "p"])
        XCTAssertEqual(steps.map { $0["progress"] as? Int }, [1, 2])
        XCTAssertEqual(steps.map { $0["message"] as? String }, ["one", "two"])
        XCTAssertNotNil(sent[2]["result"])

        _ = try await result(call(2, "report", meta: Self.modern))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(written.lines.count, 4)
    }

    func testLegacyProgress() async throws {
        _ = try await initialize()
        try await send(call(1, "report", meta: ["progressToken": 5]))
        let sent = try await lines(4).dropFirst().compactMap { $0 as? [String: Any] }
        XCTAssertEqual(sent.prefix(2).compactMap { ($0["params"] as? [String: Any])?["progressToken"] as? Int }, [5, 5])
        let result = try XCTUnwrap(sent[2]["result"] as? [String: Any])
        XCTAssertEqual(text(result), "done")
        XCTAssertNil(result["resultType"])
    }

    // MARK: Input

    func testRunUntilEndOfInput() async throws {
        let pipe = Pipe()
        let first = try JSONSerialization.data(withJSONObject: call(1, "wait", meta: Self.modern))
        let last = try JSONSerialization.data(withJSONObject: request(2, "ping"))
        let server = server!
        let run = Task { await server.run(input: pipe.fileHandleForReading) }
        try pipe.fileHandleForWriting.write(contentsOf: first.prefix(10))
        try pipe.fileHandleForWriting.write(contentsOf: first.dropFirst(10) + Data("\n\n".utf8) + last)
        try await meeting.wait(for: 1)
        let start = ContinuousClock.now
        try pipe.fileHandleForWriting.close()
        await run.value
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1.5))
        let answers = try await lines(1).compactMap { $0 as? [String: Any] }
        XCTAssertEqual(answers.map { $0["id"] as? Int }, [2])
    }
}

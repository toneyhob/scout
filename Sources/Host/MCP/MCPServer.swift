import Foundation
import Shared

/// The Model Context Protocol for `scout mcp`: one JSON-RPC message a line. Revision 2026-07-28 keeps no state between
/// requests and describes itself in each one's `_meta`; the older ones start with `initialize`. Both are answered.
actor MCPServer {
    private static let modern = "2026-07-28"
    private static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let metaPrefix = "io.modelcontextprotocol/"
    /// The tools never change while this process lives, and are the same for everyone.
    private static let caching: [String: Any] = ["ttlMs": 300_000, "cacheScope": "public"]

    private struct RPCError: Error {
        var code: Int
        var message: String
        var data: [String: Any]?
    }

    private enum Reply { case none, now(Data), later(Task<Data?, Never>) }

    private struct Running {
        var serial: Int
        var task: Task<Data?, Never>
        var progressToken: Any?
        var progress = 0
    }

    private let tools: [MCPTool]
    private let instructions: String
    private let info: [String: String]
    private let write: @Sendable (Data) -> Void
    private var initialized = false
    /// Calls by request id. One that is gone from here, answered or cancelled, writes nothing more.
    private var running: [AnyHashable: Running] = [:]
    private var lastSerial = 0
    /// Lines that are answered later and not written yet.
    private var unwritten = 0

    /// `write` gets one whole line at a time, newline included.
    init(tools: [MCPTool], instructions: String, version: String, write: @escaping @Sendable (Data) -> Void) {
        self.tools = tools
        self.instructions = instructions
        self.write = write
        info = ["name": "scout", "version": version]
    }

    /// Reads until the end of input, then cancels what still runs.
    func run(input: FileHandle) async {
        for await line in Self.lines(of: input) { receive(line: line) }
        running.values.forEach { $0.task.cancel() }
        // A tool that doesn't notice must not keep the process alive.
        let deadline = ContinuousClock.now + .seconds(2)
        while unwritten > 0, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Not `FileHandle.bytes.lines`: that also splits at U+2028 and others, which JSON may hold unescaped.
    private static func lines(of input: FileHandle) -> AsyncStream<Data> {
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        Thread.detachNewThread {
            var rest = Data()
            while case let chunk = autoreleasepool(invoking: { input.availableData }), !chunk.isEmpty {
                rest.append(chunk)
                while let end = rest.firstIndex(of: 0x0A) {
                    continuation.yield(Data(rest[..<end]))
                    rest = Data(rest[(end + 1)...])
                }
            }
            continuation.yield(rest)
            continuation.finish()
        }
        return stream
    }

    /// Returns once the message is taken; tool calls run on their own tasks.
    func receive(line: Data) {
        guard line.contains(where: { ![0x20, 0x09, 0x0D].contains($0) }) else { return }
        guard let json = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else {
            return send(failure(nil, RPCError(code: -32700, message: "This line is not valid JSON")))
        }
        guard let batch = json as? [Any] else {
            switch take(json) {
            case .none: return
            case .now(let answer): return send(answer)
            case .later(let task): return sendLater { await task.value }
            }
        }
        guard !batch.isEmpty else { return send(failure(nil, RPCError(code: -32600, message: "The batch is empty"))) }
        let replies = batch.map { take($0, inBatch: true) }
        sendLater {
            var answers: [Data] = []
            for reply in replies {
                switch reply {
                case .none: break
                case .now(let answer): answers.append(answer)
                case .later(let task): if let answer = await task.value { answers.append(answer) }
                }
            }
            return answers.isEmpty ? nil : Data("[".utf8) + answers.joined(separator: Data(",".utf8)) + Data("]".utf8)
        }
    }

    private func send(_ message: Data) { write(message + Data([0x0A])) }

    private func sendLater(_ answer: @escaping () async -> Data?) {
        unwritten += 1
        Task {
            if let answer = await answer() { send(answer) }
            unwritten -= 1
        }
    }

    // MARK: Messages

    private func take(_ item: Any, inBatch: Bool = false) -> Reply {
        let message = item as? [String: Any] ?? [:]
        let id = message["id"].flatMap(Self.id)
        guard message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String,
              id != nil || message["id"] == nil else {
            // An answer. This server asks nothing, so there is nothing to do with it.
            if message["method"] == nil, message["result"] != nil || message["error"] != nil { return .none }
            return .now(failure(id, RPCError(code: -32600, message: "This is not a JSON-RPC 2.0 request")))
        }
        let params = message["params"] as? [String: Any] ?? [:]
        guard let id else {
            if method == "notifications/cancelled", let cancelled = params["requestId"].flatMap(Self.id) {
                running.removeValue(forKey: cancelled)?.task.cancel()
            }
            return .none
        }
        do {
            if inBatch, method == "initialize" { throw RPCError(code: -32600, message: "initialize can't be in a batch") }
            return try answer(method, params, id: id)
        } catch {
            return .now(failure(id, error as? RPCError ?? RPCError(code: -32603, message: "\(error)")))
        }
    }

    /// A request id or progress token: a string or a number. True and false are numbers to Foundation, and so is a
    /// number too big for a Double: infinity, which `encode` can't write.
    private static func id(_ value: Any) -> AnyHashable? {
        if let s = value as? String { return s }
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n
    }

    private func answer(_ method: String, _ params: [String: Any], id: AnyHashable) throws -> Reply {
        let meta = params["_meta"] as? [String: Any] ?? [:]
        let modern = try isModern(meta, method: method)
        switch method {
        case "server/discover" where modern:
            return .now(success(id, Self.caching.merging(["supportedVersions": [Self.modern], "capabilities": ["tools": [String: Any]()],
                                                          "instructions": instructions]) { $1 }, modern: true))
        case "initialize" where !modern:
            initialized = true
            let asked = params["protocolVersion"] as? String ?? ""
            return .now(success(id, ["protocolVersion": Self.legacy.contains(asked) ? asked : Self.legacy[0],
                                     "capabilities": ["tools": [String: Any]()], "serverInfo": info,
                                     "instructions": instructions], modern: false))
        case "ping" where !modern:
            return .now(success(id, [:], modern: false))
        case "tools/list":
            let list: [String: Any] = ["tools": tools.map(\.listed)]
            return .now(success(id, modern ? list.merging(Self.caching) { $1 } : list, modern: modern))
        case "tools/call":
            return .later(try call(params, id: id, progressToken: meta["progressToken"].flatMap(Self.id), modern: modern))
        default:
            throw RPCError(code: -32601, message: "Unknown method: \(method)")
        }
    }

    private func isModern(_ meta: [String: Any], method: String) throws -> Bool {
        guard let version = meta[Self.metaPrefix + "protocolVersion"] else {
            if !initialized, ["server/discover", "tools/list", "tools/call"].contains(method) {
                throw RPCError(code: -32602, message: "_meta has no \(Self.metaPrefix)protocolVersion, and there was no initialize")
            }
            return false
        }
        guard let version = version as? String else {
            throw RPCError(code: -32602, message: "\(Self.metaPrefix)protocolVersion must be a string")
        }
        guard version == Self.modern else {
            throw RPCError(code: -32022, message: "Unsupported protocol version",
                           data: ["supported": [Self.modern], "requested": version])
        }
        guard meta[Self.metaPrefix + "clientCapabilities"] is [String: Any] else {
            throw RPCError(code: -32602, message: "_meta has no \(Self.metaPrefix)clientCapabilities")
        }
        return true
    }

    // MARK: Calls

    private func call(_ params: [String: Any], id: AnyHashable, progressToken: Any?, modern: Bool) throws -> Task<Data?, Never> {
        guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
            throw RPCError(code: -32602, message: "Unknown tool: \(params["name"] ?? "no name given")")
        }
        guard let arguments = (params["arguments"] ?? [String: Any]()) as? [String: Any] else {
            throw RPCError(code: -32602, message: "arguments must be an object")
        }
        guard running[id] == nil else { throw RPCError(code: -32600, message: "This id belongs to a call that still runs") }
        lastSerial += 1
        let serial = lastSerial
        let values = arguments.mapValues { JSONValue(any: $0) }
        let context = MCPCall { [weak self] in await self?.progress($0, serial: serial) }
        let task = Task { () -> Data? in
            let result = await Self.result(of: tool, values, context)
            guard running[id]?.serial == serial else { return nil }
            running[id] = nil
            return result.map { success(id, $0, modern: modern) }
        }
        running[id] = Running(serial: serial, task: task, progressToken: progressToken)
        return task
    }

    /// Nil when the call was cancelled and stopped for that.
    private nonisolated static func result(of tool: MCPTool, _ values: [String: JSONValue], _ call: MCPCall) async -> [String: Any]? {
        do {
            let result = try await tool.run(MCPArguments(values, for: tool.input), call)
            var content: [[String: Any]] = [["type": "text", "text": result.text]]
            if let image = result.image {
                content.append(["type": "image", "data": image.data.base64EncodedString(), "mimeType": image.mime])
            }
            return ["content": content, "isError": false]
        } catch {
            if Task.isCancelled { return nil }
            let text = (error as? MCPToolError)?.message ?? error.localizedDescription
            return ["content": [["type": "text", "text": text]], "isError": true]
        }
    }

    private func progress(_ message: String, serial: Int) {
        guard let (id, call) = running.first(where: { $0.value.serial == serial }), let token = call.progressToken else { return }
        running[id]?.progress += 1
        send(Self.encode(["jsonrpc": "2.0", "method": "notifications/progress",
                          "params": ["progressToken": token, "progress": call.progress + 1, "message": message]]))
    }

    // MARK: Answers

    private func success(_ id: AnyHashable, _ result: [String: Any], modern: Bool) -> Data {
        var result = result
        if modern {
            result["resultType"] = "complete"
            result["_meta"] = [Self.metaPrefix + "serverInfo": info]
        }
        return Self.encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func failure(_ id: AnyHashable?, _ e: RPCError) -> Data {
        var error: [String: Any] = ["code": e.code, "message": e.message]
        error["data"] = e.data
        return Self.encode(["jsonrpc": "2.0", "id": id ?? AnyHashable(NSNull()), "error": error])
    }

    /// Without line breaks, which JSON writes as \n inside strings.
    private static func encode(_ message: [String: Any]) -> Data {
        // Only strings, finite numbers, lists and objects are put in, so this can't fail.
        try! JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

extension MCPTool {
    /// Every tool, in the order an AI client lists them.
    static func all(_ c: ToolContext) -> [MCPTool] {
        (device(c) + logs(c) + tests(c) + responses(c) + runs(c)).map { $0.telling(newsOf: c) }
    }

    /// The same tool; before its next answer it says, once, that a SCOUT of another version is running, or that an app
    /// didn't open which no answer has told yet.
    private func telling(newsOf c: ToolContext) -> MCPTool {
        var tool = self
        tool.run = { [run] arguments, call in
            @Sendable func told(_ text: String) async -> String {
                // Nobody reads the answer of a cancelled call.
                guard !Task.isCancelled else { return text }
                return [await c.scout.takeNotice(), await c.opening.takeUntold(), text].compactMap { $0 }.joined(separator: "\n\n")
            }
            do {
                var result = try await run(arguments, call)
                result.text = await told(result.text)
                return result
            } catch let error as MCPToolError {
                throw MCPToolError(message: await told(error.message))
            }
        }
        return tool
    }
}

extension MCPServer {
    /// `scout mcp`: serves the process's own stdin and stdout until the client closes them, with the SCOUT on `port`.
    static func serve(port: Int, version: String) async {
        // Only this server gets the real stdout; a stray print goes to stderr instead of between the messages.
        let out = FileHandle(fileDescriptor: dup(STDOUT_FILENO))
        dup2(STDERR_FILENO, STDOUT_FILENO)
        _ = fcntl(out.fileDescriptor, F_SETNOSIGPIPE, 1)
        let scout = ScoutClient(port: port, version: version)
        let server = MCPServer(tools: MCPTool.all(ToolContext(scout: scout)),
                               instructions: "SCOUT inspects and tests tvOS and iOS apps in the Simulator.",
                               version: version) { line in
            // The client is gone, so there is nobody left to work for.
            do { try out.write(contentsOf: line) } catch { exit(0) }
        }
        await server.run(input: .standardInput)
        await scout.shutdown()
    }
}

import Foundation

/// SCOUT's HTTP API for `scout mcp`: asks the SCOUT that runs on the port, or starts one at the first call.
/// Paths are whole, like `/api/net`. What fails is an `MCPToolError`.
actor ScoutClient {
    private enum Listener { case none, scout(version: String), tooOld, other }

    /// The version is asked before every request, so a SCOUT that hangs is noticed here.
    private static let versionTimeout = 5.0
    /// A re-record plays the test first, which takes minutes. A SCOUT that ends breaks the connection at once.
    private static let requestTimeout = 1800.0
    private static let startTimeout = Duration.seconds(20)

    private let port: Int
    private let version: String
    private let launch: @Sendable (Int) throws -> ScoutProcess
    private let log: URL
    private let session: URLSession
    /// The SCOUT this client started last.
    private var process: ScoutProcess?
    /// Shared by the calls that arrive while it runs, so that they start one SCOUT.
    private var connecting: Task<Void, Error>?
    private var notice: String?
    private var noticedVersion: String?
    private var ended = false

    /// `version` is this program's own. `log` is where a SCOUT made by `launch` writes.
    init(port: Int, version: String, launch: @escaping @Sendable (Int) throws -> ScoutProcess, log: URL) {
        self.port = port; self.version = version; self.launch = launch; self.log = log
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        // A debugging proxy set for the whole Mac must not get these.
        config.connectionProxyDictionary = [:]
        session = URLSession(configuration: config)
    }

    func get<T: Decodable>(_ path: String, _ query: [String: String?] = [:], as: T.Type) async throws -> T {
        try decode(try await data("GET", path, query: query), from: path)
    }

    func send<T: Decodable>(_ method: String, _ path: String, body: (any Encodable & Sendable)?, as: T.Type) async throws -> T {
        try decode(try await data(method, path, body: try body.map { try JSONEncoder().encode($0) }), from: path)
    }

    func data(_ method: String, _ path: String, query: [String: String?] = [:], body: Data? = nil) async throws -> Data {
        var request = request(method, path, query)
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await answer(to: request) { [request] in try await $0.data(for: request) }
    }

    func upload(_ path: String, file: URL) async throws -> Data {
        guard FileManager.default.isReadableFile(atPath: file.path) else {
            throw MCPToolError(message: "Couldn't read \(file.path)")
        }
        let request = request("POST", path)
        return try await answer(to: request) { try await $0.upload(for: request, fromFile: file) }
    }

    /// Says once that the SCOUT found on the port is of another version.
    func takeNotice() -> String? {
        defer { notice = nil }
        return notice
    }

    /// Ends the SCOUT this client started, if any. No call is answered after it.
    func shutdown() async {
        ended = true
        await process?.end()
    }

    // MARK: - Requests

    private func request(_ method: String, _ path: String, _ query: [String: String?] = [:],
                         timeout: Double = requestTimeout) -> URLRequest {
        var c = URLComponents()
        c.scheme = "http"; c.host = "127.0.0.1"; c.port = port; c.path = path
        // SCOUT reads an empty value as a wrong one, and a plus only as itself.
        let given = query.compactMapValues { $0 }.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
        if !given.isEmpty { c.percentEncodedQuery = given.map { "\($0.key)=\(Self.encoded($0.value))" }.joined(separator: "&") }
        var r = URLRequest(url: c.url!, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("mcp", forHTTPHeaderField: "X-Scout-Client")
        return r
    }

    private static func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&=;")))!
    }

    private func answer(to request: URLRequest, _ load: (URLSession) async throws -> (Data, URLResponse)) async throws -> Data {
        try await connect()
        let what = "\(request.httpMethod!) \(request.url!.path)"
        let data: Data, response: URLResponse
        do { (data, response) = try await load(session) } catch {
            throw MCPToolError(message: "SCOUT didn't answer \(what): \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct Refusal: Decodable { struct Detail: Decodable { var message: String }; var error: Detail }
            let said = try? JSONDecoder().decode(Refusal.self, from: data).error.message
            throw MCPToolError(message: said ?? "SCOUT answered \(status) to \(what)")
        }
        return data
    }

    private func decode<T: Decodable>(_ data: Data, from path: String) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw MCPToolError(message: "Couldn't read SCOUT's answer from \(path): it may be another version than \(version)")
        }
    }

    // MARK: - Finding SCOUT

    private func connect() async throws {
        if let connecting { return try await connecting.value }
        let task = Task { try await findOrStart() }
        connecting = task
        defer { connecting = nil }
        try await task.value
    }

    private func findOrStart() async throws {
        if try await isFound() { return }
        // One that still runs but no longer listens would keep its log and its Simulator work.
        await process?.end()
        guard !ended else { throw MCPToolError(message: "scout mcp is ending") }
        let started: ScoutProcess
        do { started = try launch(port) } catch {
            throw MCPToolError(message: "Couldn't start SCOUT: \(error.localizedDescription)")
        }
        process = started
        let deadline = ContinuousClock.now + Self.startTimeout
        while ContinuousClock.now < deadline {
            // Read before asking: one that ended as the port was taken meanwhile leaves a SCOUT that answers.
            let running = started.isRunning
            if try await isFound() { return }
            guard running else { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        await started.end()
        throw MCPToolError(message: "SCOUT didn't start — see \(log.path)")
    }

    /// False when nothing listens on the port.
    private func isFound() async throws -> Bool {
        guard !ended else { throw MCPToolError(message: "scout mcp is ending") }
        switch await listener() {
        case .none: return false
        case .scout(let found):
            if found != version, found != noticedVersion {
                noticedVersion = found
                notice = "SCOUT \(found) is running, but this is scout mcp \(version) — quit that SCOUT to use the same version for both"
            }
            return true
        case .tooOld:
            throw MCPToolError(message: "The SCOUT on port \(port) is too old for scout mcp — update it and start it again")
        case .other:
            throw MCPToolError(message: "Port \(port) is used by another program — start scout mcp with --port")
        }
    }

    private func listener() async -> Listener {
        do {
            let (data, _) = try await session.data(for: request("GET", "/api/version", timeout: Self.versionTimeout))
            if let info = try? JSONDecoder().decode(VersionInfo.self, from: data), info.name == "SCOUT" {
                return .scout(version: info.version)
            }
            // Up to 0.5.0 only the page tells that this is SCOUT.
            let (page, _) = try await session.data(for: request("GET", "/", timeout: Self.versionTimeout))
            return String(decoding: page, as: UTF8.self).contains("<title>SCOUT</title>") ? .tooOld : .other
        } catch {
            return (error as? URLError)?.code == .cannotConnectToHost ? .none : .other
        }
    }
}

extension ScoutClient {
    /// The one for real use: starts this same program.
    init(port: Int, version: String) {
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SCOUT/mcp.log")
        self.init(port: port, version: version, launch: { port in
            guard let scout = Bundle.main.executableURL else { throw CocoaError(.executableNotLoadable) }
            return try ScoutProcess(executable: scout, arguments: ["run", "--no-open", "--port", "\(port)", "--exit-with-stdin"], log: log)
        }, log: log)
    }
}

/// A SCOUT started with `--exit-with-stdin`. Its stdin is a pipe that only this process holds open, so it ends with
/// this process, however that ends.
final class ScoutProcess: @unchecked Sendable {
    private static let maxLog: UInt64 = 5 << 20
    /// Longer than a SCOUT takes that `exitWithStdin` has to stop.
    private static let endTimeout = Duration.seconds(12)

    private let process = Process()
    private let input = Pipe()

    var isRunning: Bool { process.isRunning }
    var pid: pid_t { process.processIdentifier }

    init(executable: URL, arguments: [String], log: URL) throws {
        // A child that got the write end too would keep SCOUT running.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        let out = try Self.openLog(log)
        defer { try? out.close() }
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = out
        process.standardError = out
        try process.run()
    }

    /// Appends, so that several SCOUTs can share the log and one that starts it afresh doesn't disturb the others.
    static func openLog(_ url: URL) throws -> FileHandle {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if try handle.seekToEnd() > maxLog { try handle.truncate(atOffset: 0) }
        return handle
    }

    func closeInput() { try? input.fileHandleForWriting.close() }

    /// Returns once it has ended.
    func end() async {
        closeInput()
        let deadline = ContinuousClock.now + Self.endTimeout
        while isRunning {
            if ContinuousClock.now > deadline { kill(pid, SIGKILL) }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The other side, in the SCOUT that was started: ends it like Ctrl-C once stdin is closed.
    static func exitWithStdin() {
        Thread.detachNewThread {
            var byte: UInt8 = 0
            while case let n = read(STDIN_FILENO, &byte, 1), n > 0 || (n < 0 && errno == EINTR) {}
            kill(getpid(), SIGTERM)
            // A request that is still being answered would hold it up for minutes.
            sleep(10)
            _exit(1)
        }
    }
}

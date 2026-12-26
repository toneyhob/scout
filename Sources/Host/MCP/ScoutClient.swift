import Foundation

/// SCOUT's HTTP API for `scout mcp`: asks the SCOUT that runs on the port, or starts one at the first call.
/// Paths are whole, like `/api/net`. What fails is an `MCPToolError`.
actor ScoutClient {
    private enum Listener { case none, scout(version: String), tooOld, silent, other }

    /// The version is asked before every request, so a SCOUT that hangs is noticed here.
    private let versionTimeout: Double
    /// A re-record plays the test first, which takes minutes. A SCOUT that ends breaks the connection at once.
    private let requestTimeout: Double
    private static let startTimeout = Duration.seconds(20)

    nonisolated let port: Int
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
    init(port: Int, version: String, launch: @escaping @Sendable (Int) throws -> ScoutProcess, log: URL,
         versionTimeout: Double = 5, requestTimeout: Double = 1800) {
        self.port = port; self.version = version; self.launch = launch; self.log = log
        self.versionTimeout = versionTimeout; self.requestTimeout = requestTimeout
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        // The default is 60 s, for a request that names none.
        config.timeoutIntervalForRequest = requestTimeout
        // With the default of 6, long calls would leave none for the version to be asked on.
        config.httpMaximumConnectionsPerHost = 100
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
        var request = try request(method, path, query)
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
        let request = try request("POST", path)
        return try await answer(to: request) { try await $0.upload(for: request, fromFile: file) }
    }

    /// Says once that the SCOUT found on the port is of another version.
    func takeNotice() -> String? {
        defer { notice = nil }
        return notice
    }

    /// Ends the SCOUT this client started, if any; one that is still cleaning up is left to finish. No call is
    /// answered after it.
    func shutdown() async {
        ended = true
        await process?.end()
    }

    // MARK: - Requests

    private func request(_ method: String, _ path: String, _ query: [String: String?] = [:],
                         timeout: Double? = nil) throws -> URLRequest {
        var c = URLComponents()
        c.scheme = "http"; c.host = "127.0.0.1"; c.port = port; c.path = path
        // SCOUT reads an empty value as a wrong one, and a plus only as itself.
        let given = query.compactMapValues { $0 }.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
        if !given.isEmpty { c.percentEncodedQuery = given.map { "\($0.key)=\(Self.encoded($0.value))" }.joined(separator: "&") }
        guard let url = c.url else { throw MCPToolError(message: "SCOUT has no path \(path)") }
        var r = URLRequest(url: url, timeoutInterval: timeout ?? requestTimeout)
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
            // Every route that these tools use says why it finds nothing, so this one is missing.
            let old = status == 404 ? ". The SCOUT that is running may be older than scout mcp \(version): quit it, and the next call starts this version" : ""
            throw MCPToolError(message: said ?? "SCOUT answered \(status) to \(what)\(old)")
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
        // One that still runs but no longer listens is of no more use.
        await process?.end()
        guard !ended else { throw MCPToolError(message: "scout mcp is ending") }
        let started: ScoutProcess
        do { started = try launch(port) } catch let error as MCPToolError { throw error } catch {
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
        case .silent:
            throw MCPToolError(message: "SCOUT on port \(port) isn't answering — restart it")
        case .other:
            throw MCPToolError(message: "Port \(port) is used by another program — start scout mcp with --port")
        }
    }

    private func listener(again: Bool = true) async -> Listener {
        do {
            let (data, _) = try await session.data(for: try request("GET", "/api/version", timeout: versionTimeout))
            if let info = try? JSONDecoder().decode(VersionInfo.self, from: data), info.name == "SCOUT" {
                return .scout(version: info.version)
            }
            // Up to 0.5.0 only the page tells that this is SCOUT.
            let (page, _) = try await session.data(for: try request("GET", "/", timeout: versionTimeout))
            return String(decoding: page, as: UTF8.self).contains("<title>SCOUT</title>") ? .tooOld : .other
        } catch {
            switch (error as? URLError)?.code {
            case .cannotConnectToHost: return .none
            case .timedOut: return .silent
            // A SCOUT that is just ending: the next question finds nothing on the port.
            case .networkConnectionLost where again: return await listener(again: false)
            default: return .other
            }
        }
    }
}

extension ScoutClient {
    /// The one for real use: starts this same program.
    init(port: Int, version: String) {
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SCOUT/mcp.log")
        self.init(port: port, version: version, launch: { port in
            guard let scout = Bundle.main.executableURL else { throw CocoaError(.executableNotLoadable) }
            return try ScoutProcess.start(scout: scout, port: port, log: log)
        }, log: log)
    }
}

/// A SCOUT started with `--exit-with-stdin`. Its stdin is a pipe that only this process holds open, so it ends with
/// this process, however that ends.
final class ScoutProcess: @unchecked Sendable {
    private static let maxLog: UInt64 = 5 << 20

    private let process = Process()
    private let input = Pipe()

    var isRunning: Bool { process.isRunning }
    var pid: pid_t { process.processIdentifier }

    /// Starts the program `scout`. Without its own folder, a SCOUT from a checkout would take the probe and the driver,
    /// code that it injects and compiles, from whatever project the AI client was opened in.
    static func start(scout: URL, port: Int, log: URL, options: [String] = []) throws -> ScoutProcess {
        try ScoutProcess(executable: scout, arguments: ["run", "--no-open", "--port", "\(port)", "--exit-with-stdin"] + options,
                         folder: folder(for: scout), log: log)
    }

    /// The checkout, where SCOUT finds its files by relative paths. The installed one doesn't use them, so any folder
    /// that isn't a project will do.
    static func folder(for scout: URL) throws -> URL {
        if installedShare(of: scout) != nil { return FileManager.default.homeDirectoryForCurrentUser }
        let program = scout.resolvingSymlinksInPath()
        var folder = program.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: folder.appendingPathComponent("driver/ScoutDriverUITests.swift").path) {
            guard folder.path != "/" else {
                throw MCPToolError(message: "Couldn't find SCOUT's own files for \(program.path) — install SCOUT again")
            }
            folder.deleteLastPathComponent()
        }
        return folder
    }

    /// The installed layout (npm package): bin/scout next to share/scout/{web,probes,driver,player}.
    static func installedShare(of scout: URL) -> URL? {
        let share = scout.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("share/scout")
        return FileManager.default.fileExists(atPath: share.path) ? share : nil
    }

    init(executable: URL, arguments: [String], folder: URL, log: URL) throws {
        // A child that got the write end too would keep SCOUT running.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        let out = try Self.openLog(log)
        defer { try? out.close() }
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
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

    /// Tells it to end and waits up to 5 s. It is never killed: it may have to end what it started in the Simulator
    /// first, which takes up to a minute, and then ends by itself.
    func end() async {
        closeInput()
        let deadline = ContinuousClock.now + .seconds(5)
        while isRunning, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// The other side, in the SCOUT that was started: runs `service` until stdin is closed, which ends it like Ctrl-C.
    /// Before that it waits up to 10 s for `first`, which still has the service.
    /// Returns when it has ended, or 10 s later when a request is still open, so that the caller can clean up.
    static func untilStdinCloses(first: @escaping @Sendable () async -> Void,
                                 _ service: @escaping @Sendable () async throws -> Void) async throws {
        // Processes that SCOUT starts get its stdin, and one could change how the pipe is read.
        let input = fcntl(STDIN_FILENO, F_DUPFD_CLOEXEC, 3), null = open("/dev/null", O_RDONLY | O_CLOEXEC)
        dup2(null, STDIN_FILENO)
        let (ended, end) = AsyncThrowingStream<Void, Error>.makeStream()
        Task {
            do { try await service(); end.finish() } catch { end.finish(throwing: error) }
        }
        Thread.detachNewThread {
            waitForEnd(of: input)
            let isDone = DispatchSemaphore(value: 0)
            Task { await first(); isDone.signal() }
            _ = isDone.wait(timeout: .now() + 10)
            kill(getpid(), SIGTERM)
            sleep(10)
            end.finish()
            // Stopping the driver takes up to 35 s; a cleanup that hangs must not keep SCOUT alive.
            sleep(40)
            _exit(1)
        }
        for try await _ in ended {}
    }

    private static func waitForEnd(of fd: Int32) {
        var byte: UInt8 = 0
        while true {
            let n = read(fd, &byte, 1)
            if n > 0 || (n < 0 && errno == EINTR) { continue }
            guard n < 0, errno == EAGAIN else { return }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            poll(&p, 1, -1)
        }
    }
}

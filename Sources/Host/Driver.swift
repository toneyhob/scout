import Foundation
import UITest

protocol DriverProcess: Sendable {
    func terminate()
    var exited: Bool { get async }
    /// The last 20 lines of the driver log.
    func logTail() -> String
}

protocol DriverSpawner: Sendable {
    func spawn(xctestrun: URL, udid: String, log: URL) throws -> DriverProcess
}

/// The driver answered a press with `ok:false`.
struct DriverPressFailed: Error {
    var reason: String
    var message: String { "Couldn't press the button: \(reason)" }
}

/// Runs `xcodebuild test-without-building` with stdout and stderr appended to the log.
struct XcodebuildSpawner: DriverSpawner {
    func spawn(xctestrun: URL, udid: String, log: URL) throws -> DriverProcess {
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        try? FileManager.default.removeItem(at: Self.results(log: log))
        p.arguments = Self.arguments(xctestrun: xctestrun, udid: udid, log: log)
        p.standardOutput = handle
        p.standardError = handle
        p.terminationHandler = { _ in try? handle.close() }
        do { try p.run() } catch { try? handle.close(); throw error }
        return XcodebuildProcess(process: p, log: log)
    }

    static func arguments(xctestrun: URL, udid: String, log: URL) -> [String] {
        ["xcodebuild", "test-without-building", "-xctestrun", xctestrun.path, "-destination", "id=\(udid)",
         "-derivedDataPath", results(log: log).path]
    }

    /// Where xcodebuild leaves its results: next to the log, for the last start only.
    static func results(log: URL) -> URL { log.deletingPathExtension() }
}

private final class XcodebuildProcess: DriverProcess, @unchecked Sendable {
    let process: Process
    let log: URL

    init(process: Process, log: URL) {
        self.process = process
        self.log = log
    }

    var exited: Bool { get async { !process.isRunning } }

    /// SIGTERM, then SIGKILL if xcodebuild is still running after 3 s.
    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        let p = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }

    func logTail() -> String {
        guard let data = try? Data(contentsOf: log) else { return "" }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(20).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Starts the XCUITest runner for one simulator and sends it remote presses over `/ws/driver`.
actor Driver {
    private final class Session {
        let token: String
        let process: DriverProcess
        let stream: AsyncStream<String>
        let outbound: AsyncStream<String>.Continuation
        var connected = false
        var closed = false
        var stopping: Task<Void, Never>?
        var nextId = 1
        var pending: [Int: CheckedContinuation<Int, Error>] = [:]

        init(token: String, process: DriverProcess) {
            self.token = token
            self.process = process
            (stream, outbound) = AsyncStream<String>.makeStream()
        }
    }

    private var builder: DriverBuilder
    private let spawner: DriverSpawner
    private let port: Int
    private let exitWait: Duration
    private var session: Session?

    /// A builder with an empty `developerDir` resolves it from `xcode-select -p` at the first start,
    /// so the Host still launches on a Mac without Xcode. `exitWait` is how long `stop` lets xcodebuild
    /// finish by itself after the link closes.
    init(builder: DriverBuilder, spawner: DriverSpawner, port: Int, exitWait: Duration = .seconds(30)) {
        self.builder = builder
        self.spawner = spawner
        self.port = port
        self.exitWait = exitWait
    }

    func start(udid: String, bundleId: String, platform: DriverPlatform, targetApp: String,
               connectTimeout: Duration = .seconds(180)) async throws {
        if session != nil { await stop() }
        if builder.developerDir.isEmpty {
            let dir: String
            do { dir = try await builder.runner.run("/usr/bin/xcode-select", ["-p"]) } catch { throw DriverError.xcodeMissing }
            let trimmed = dir.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw DriverError.xcodeMissing }
            builder = DriverBuilder(sourceDir: builder.sourceDir, cacheRoot: builder.cacheRoot,
                                    developerDir: trimmed, runner: builder.runner)
        }
        let runnerApp = try await builder.build(platform: platform)

        let fm = FileManager.default
        let runs = builder.cacheRoot.appendingPathComponent("runs")
        let logs = builder.cacheRoot.appendingPathComponent("logs")
        try fm.createDirectory(at: runs, withIntermediateDirectories: true)
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        let token = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        let xctestrun = runs.appendingPathComponent("\(udid).xctestrun")
        try builder.writeXCTestRun(runnerApp: runnerApp, targetApp: targetApp, bundleId: bundleId,
                                   port: port, token: token, to: xctestrun)
        let log = logs.appendingPathComponent("\(udid).log")
        try Data().write(to: log)

        let s = Session(token: token, process: try spawner.spawn(xctestrun: xctestrun, udid: udid, log: log))
        session = s
        let deadline = ContinuousClock.now + connectTimeout
        while !s.connected {
            if await s.process.exited {
                end(s)
                throw DriverError.exited(s.process.logTail())
            }
            if ContinuousClock.now >= deadline {
                s.process.terminate()
                end(s)
                throw DriverError.didNotConnect(s.process.logTail())
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A session is open, connected, and its process has not ended.
    var isConnected: Bool {
        get async {
            guard let s = session, s.connected, !s.closed, s.stopping == nil else { return false }
            let exited = await s.process.exited
            return !exited && !s.closed && s.stopping == nil
        }
    }

    /// Presses one remote key and returns the driver's reported duration in ms.
    func press(_ key: RemoteKey, timeout: Duration = .seconds(15)) async throws -> Int {
        guard let s = session, s.connected, !s.closed else {
            throw DriverError.exited(session?.process.logTail() ?? "")
        }
        let id = s.nextId
        s.nextId += 1
        return try await withCheckedThrowingContinuation { cont in
            s.pending[id] = cont
            s.outbound.yield(Self.frame(["id": id, "cmd": "press", "key": key.rawValue]))
            Task {
                try? await Task.sleep(for: timeout)
                self.replyTimedOut(s, id: id)
            }
        }
    }

    /// Sends `bye`, gives the runner 5 s to close the link and xcodebuild `exitWait` to finish, then
    /// terminates it. Interrupting xcodebuild during test teardown shuts the simulator down.
    /// A second caller waits for the stop under way.
    func stop() async {
        guard let s = session else { return }
        let stopping = s.stopping ?? Task { await finish(s) }
        s.stopping = stopping
        await stopping.value
    }

    private func finish(_ s: Session) async {
        if s.connected && !s.closed {
            s.outbound.yield(Self.frame(["id": s.nextId, "cmd": "bye"]))
            s.nextId += 1
            let deadline = ContinuousClock.now + .seconds(5)
            while !s.closed, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        if s.closed {
            let deadline = ContinuousClock.now + exitWait
            while ContinuousClock.now < deadline, !(await s.process.exited) {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        if !(await s.process.exited) { s.process.terminate() }
        end(s)
    }

    /// The outbound frames for the runner holding `token`; nil rejects the connection.
    func connected(token: String) -> AsyncStream<String>? {
        guard let s = session, s.token == token, !s.connected else { return nil }
        s.connected = true
        return s.stream
    }

    func received(_ text: String) {
        guard let s = session,
              let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let id = obj["id"] as? Int, let cont = s.pending.removeValue(forKey: id) else { return }
        if obj["ok"] as? Bool == true {
            cont.resume(returning: obj["ms"] as? Int ?? 0)
        } else {
            cont.resume(throwing: DriverPressFailed(reason: obj["error"] as? String ?? ""))
        }
    }

    func disconnected() {
        // A late close from an old socket must not touch a session that has not connected yet.
        guard let s = session, s.connected, !s.closed else { return }
        s.closed = true
        failPending(s)
    }

    private func replyTimedOut(_ s: Session, id: Int) {
        s.pending.removeValue(forKey: id)?.resume(throwing: DriverError.noReply)
    }

    private func failPending(_ s: Session) {
        let tail = s.process.logTail()
        for cont in s.pending.values { cont.resume(throwing: DriverError.exited(tail)) }
        s.pending.removeAll()
    }

    private func end(_ s: Session) {
        s.closed = true
        failPending(s)
        s.outbound.finish()
        if session === s { session = nil }
    }

    private static func frame(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

import XCTest
import UITest
@testable import Host

private final class FakeProcess: DriverProcess, @unchecked Sendable {
    private let lock = NSLock()
    private var isExited: Bool
    private var isTerminated = false
    let tail: String

    init(exited: Bool = false, tail: String = "") {
        isExited = exited
        self.tail = tail
    }

    var terminated: Bool { lock.withLock { isTerminated } }
    var exited: Bool { get async { lock.withLock { isExited } } }
    func terminate() { lock.withLock { isTerminated = true; isExited = true } }
    /// xcodebuild finishing on its own after the test returns.
    func exitNaturally() { lock.withLock { isExited = true } }
    func logTail() -> String { tail }
}

private final class FakeSpawner: DriverSpawner, @unchecked Sendable {
    let process: FakeProcess
    private let lock = NSLock()
    private var spawnedXCTestRun: URL?

    init(_ process: FakeProcess) { self.process = process }

    var xctestrun: URL? { lock.withLock { spawnedXCTestRun } }

    func spawn(xctestrun: URL, udid: String, log: URL) throws -> DriverProcess {
        lock.withLock { spawnedXCTestRun = xctestrun }
        return process
    }
}

/// Answers `xcodebuild -version`; the runner is never built because the cache is pre-marked complete.
private struct VersionRunner: CommandRunner {
    func run(_ exe: String, _ args: [String]) async throws -> String { "Xcode 27.0\nBuild version 27A123\n" }
}

private struct NeverSpawned: Error {}

final class DriverTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default
    let udid = "SIM-1"

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("driver")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("// driver".utf8).write(to: source.appendingPathComponent("ScoutDriverUITests.swift"))
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func makeDriver(_ process: FakeProcess, exitWait: Duration = .seconds(5)) async throws -> (Driver, FakeSpawner) {
        let builder = DriverBuilder(sourceDir: root.appendingPathComponent("driver"),
                                    cacheRoot: root.appendingPathComponent("cache"),
                                    developerDir: "/Developer", runner: VersionRunner())
        let key = try await builder.cacheKey(platform: .tvOS)
        let cached = builder.cacheRoot.appendingPathComponent(key)
        try fm.createDirectory(at: cached, withIntermediateDirectories: true)
        try Data().write(to: cached.appendingPathComponent(".complete"))
        let spawner = FakeSpawner(process)
        return (Driver(builder: builder, spawner: spawner, port: 7420, exitWait: exitWait), spawner)
    }

    private func start(_ driver: Driver, timeout: Duration = .seconds(5)) async throws {
        try await driver.start(udid: udid, bundleId: "com.example", platform: .tvOS,
                               targetApp: "/apps/Example.app", connectTimeout: timeout)
    }

    /// Plays the runner: waits for the spawn, reads the token from the written .xctestrun and connects.
    private func connect(_ driver: Driver, _ spawner: FakeSpawner) async throws -> AsyncStream<String> {
        for _ in 0..<200 {
            if let url = spawner.xctestrun {
                let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
                let entry = try XCTUnwrap(plist["ScoutDriverUITests"] as? [String: Any])
                let env = try XCTUnwrap(entry["EnvironmentVariables"] as? [String: String])
                let token = try XCTUnwrap(env["SCOUT_DRIVER_TOKEN"])
                let stream = await driver.connected(token: token)
                return try XCTUnwrap(stream)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NeverSpawned()
    }

    private func startConnected(_ driver: Driver, _ spawner: FakeSpawner) async throws -> AsyncStream<String> {
        async let started: Void = start(driver)
        let stream = try await connect(driver, spawner)
        try await started
        return stream
    }

    private func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
    }

    /// SCOUT quits only when this returns: a stop under way must have ended the process by then.
    func testSecondStopWaitsForTheFirst() async throws {
        let process = FakeProcess()
        let (driver, spawner) = try await makeDriver(process, exitWait: .milliseconds(300))
        let stream = try await startConnected(driver, spawner)
        let first = Task { await driver.stop() }
        for await frame in stream where json(frame)["cmd"] as? String == "bye" { break }
        await driver.disconnected()
        await driver.stop()
        XCTAssertTrue(process.terminated)
        await first.value
    }

    func testStartReturnsWhenDriverConnects() async throws {
        let (driver, spawner) = try await makeDriver(FakeProcess())
        _ = try await startConnected(driver, spawner)
        let url = try XCTUnwrap(spawner.xctestrun)
        XCTAssertEqual(url.path, root.appendingPathComponent("cache/runs/\(udid).xctestrun").path)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let entry = try XCTUnwrap(plist["ScoutDriverUITests"] as? [String: Any])
        let token = try XCTUnwrap((entry["EnvironmentVariables"] as? [String: String])?["SCOUT_DRIVER_TOKEN"])
        XCTAssertNotNil(token.range(of: "^[0-9a-f]{32}$", options: .regularExpression))
        XCTAssertEqual(entry["UITargetAppPath"] as? String, "/apps/Example.app")
    }

    func testStartFailsWhenProcessExitsBeforeConnecting() async throws {
        let (driver, _) = try await makeDriver(FakeProcess(exited: true, tail: "boom"))
        do {
            try await start(driver)
            XCTFail("expected exited")
        } catch DriverError.exited(let tail) {
            XCTAssertEqual(tail, "boom")
        }
    }

    func testStartTimesOut() async throws {
        let process = FakeProcess()
        let (driver, _) = try await makeDriver(process)
        do {
            try await start(driver, timeout: .milliseconds(100))
            XCTFail("expected didNotConnect")
        } catch DriverError.didNotConnect {
            XCTAssertTrue(process.terminated)
        }
    }

    func testWrongTokenIsRejected() async throws {
        let (driver, spawner) = try await makeDriver(FakeProcess())
        _ = try await startConnected(driver, spawner)
        let stream = await driver.connected(token: "nope")
        XCTAssertNil(stream)
    }

    func testPressRoundTrip() async throws {
        let (driver, spawner) = try await makeDriver(FakeProcess())
        let stream = try await startConnected(driver, spawner)
        async let ms = driver.press(.down)
        var it = stream.makeAsyncIterator()
        let frame = await it.next()
        let sent = json(try XCTUnwrap(frame))
        XCTAssertEqual(sent["id"] as? Int, 1)
        XCTAssertEqual(sent["cmd"] as? String, "press")
        XCTAssertEqual(sent["key"] as? String, "down")
        await driver.received(#"{"id":1,"ok":true,"ms":220}"#)
        let result = try await ms
        XCTAssertEqual(result, 220)
    }

    func testPressFailureAndTimeout() async throws {
        let (driver, spawner) = try await makeDriver(FakeProcess())
        let stream = try await startConnected(driver, spawner)
        var it = stream.makeAsyncIterator()

        async let failed = driver.press(.select)
        _ = await it.next()
        await driver.received(#"{"id":1,"ok":false,"error":"x"}"#)
        do {
            _ = try await failed
            XCTFail("expected a press failure")
        } catch let e as DriverPressFailed {
            XCTAssertEqual(e.reason, "x")
        }

        do {
            _ = try await driver.press(.up, timeout: .milliseconds(50))
            XCTFail("expected noReply")
        } catch DriverError.noReply {}
    }

    /// Plays the runner after start: on `bye` it closes the link and, if asked, xcodebuild exits by itself.
    private func answerBye(_ driver: Driver, _ stream: AsyncStream<String>, _ process: FakeProcess,
                           exits: Bool) -> Task<[String], Never> {
        Task {
            var frames: [String] = []
            for await text in stream {
                frames.append(text)
                if self.json(text)["cmd"] as? String == "bye" {
                    await driver.disconnected()
                    if exits { process.exitNaturally() }
                }
            }
            return frames
        }
    }

    func testStopSendsByeAndTerminates() async throws {
        let process = FakeProcess()
        let (driver, spawner) = try await makeDriver(process, exitWait: .milliseconds(100))
        let stream = try await startConnected(driver, spawner)
        let reader = answerBye(driver, stream, process, exits: false)
        await driver.stop()
        let frames = await reader.value
        XCTAssertEqual(frames.map { json($0)["cmd"] as? String }, ["bye"])
        XCTAssertTrue(process.terminated)
        await driver.stop()
    }

    func testStopLetsXcodebuildExitByItself() async throws {
        let process = FakeProcess()
        let (driver, spawner) = try await makeDriver(process)
        let stream = try await startConnected(driver, spawner)
        let reader = answerBye(driver, stream, process, exits: true)
        await driver.stop()
        _ = await reader.value
        XCTAssertFalse(process.terminated)
        await driver.stop()
        XCTAssertFalse(process.terminated)
    }

    func testConnectedUntilTheLinkOrTheProcessEnds() async throws {
        let process = FakeProcess()
        let (driver, spawner) = try await makeDriver(process)
        var connected = await driver.isConnected
        XCTAssertFalse(connected)
        _ = try await startConnected(driver, spawner)
        connected = await driver.isConnected
        XCTAssertTrue(connected)
        process.exitNaturally()
        connected = await driver.isConnected
        XCTAssertFalse(connected)

        let (other, otherSpawner) = try await makeDriver(FakeProcess())
        _ = try await startConnected(other, otherSpawner)
        await other.disconnected()
        connected = await other.isConnected
        XCTAssertFalse(connected)
    }
}

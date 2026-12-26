import XCTest
import UITest
@testable import Host

final class PlayedTestTests: XCTestCase {
    var root: URL!
    var store: TestStore!
    var signals: FakeSignals!
    let bundle = "com.example.app"
    let udid = "SIM-1"
    let small = TestSettings(stepTimeout: 0.3, quiet: 0.02, selectGap: 0.05, launchTimeout: 0.3, focusRecheck: 0.1, stableFor: 0.02, idleHorizon: 0.5)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
        signals = FakeSignals()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeTest(name: String = "A", settings: TestSettings? = nil) throws -> UITestCase {
        var t = try store.create(name: name, bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        let check = Check(id: "c-00000001", kind: .textIs, element: StepTarget(label: "x", frame: Rect(x: 0, y: 0, w: 10, h: 10)),
                          text: "Watch Now")
        t.steps = [Step(id: "a", action: .press(.down), checks: [check])]
        t.settings = settings ?? small
        try store.save(t)
        return t
    }

    private func makeRunner(launcher: FakeLauncher = FakeLauncher()) -> Runner {
        Runner(store: store, signals: signals, launcher: launcher, shots: FakeShots(), now: testClock, match: RunnerTests.sameBytes)
    }

    private func play(_ test: UITestCase, launcher: FakeLauncher = FakeLauncher(), leadSteps: Int? = nil) async -> TestRun {
        await makeRunner(launcher: launcher).play(test: test, udid: udid, device: "Apple TV", osVersion: "27.0", firebaseDebug: false,
                                                  driver: FakeDriver(), isStopped: { false }, onUpdate: { _ in },
                                                  leadSteps: leadSteps)
    }

    private func played(_ run: TestRun) -> PlayedTest? {
        store.loadPlayed(bundleId: run.bundleId, testId: run.testId, runId: run.id)
    }

    private func entry(_ id: String, _ url: String, _ status: Int) -> RecordedEntry {
        RecordedEntry(id: id, step: nil, method: "GET", url: url, op: nil, vars: nil, status: status, headers: [:], body: "{}", edited: false)
    }

    func testRunKeepsThePlayedTest() async throws {
        var test = try makeTest()
        let steps = test.steps
        let run = await play(test)

        test.name = "B"
        test.steps = []
        try store.save(test)

        XCTAssertEqual(played(run)?.test.name, "A")
        XCTAssertEqual(played(run)?.test.steps, steps)
    }

    func testMockedStatuses() async throws {
        var s = small
        s.mockEndpoints = ["GET api.example.com/channels"]
        let test = try makeTest(settings: s)
        try store.saveData(RecordedData(entries: [
            entry("1", "https://api.example.com/channels", 200),
            entry("2", "https://api.example.com/other", 404),
            entry("3", "https://api.example.com/channels", 500),
            entry("4", "https://api.example.com/channels", 200),
        ]), bundleId: bundle, testId: test.id)
        let run = await play(test)

        XCTAssertEqual(played(run)?.mocked, [MockedAnswer(endpoint: "GET api.example.com/channels", statuses: [200, 500])])
    }

    func testAppVersion() async throws {
        let test = try makeTest()
        signals.version = "4.2 (118)"
        let run = await play(test)
        XCTAssertEqual(played(run)?.appVersion, "4.2 (118)")

        signals.version = nil
        let unknown = await play(test)
        XCTAssertNotNil(played(unknown))
        XCTAssertNil(played(unknown)?.appVersion)
        XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: test.id, runId: unknown.id), unknown)
    }

    func testRunThatCouldNotLaunchKeepsThePlayedTest() async throws {
        let test = try makeTest()
        let run = await play(test, launcher: FakeLauncher(error: RunnerError.appDidNotConnect))

        XCTAssertEqual(run.status, .error)
        XCTAssertEqual(played(run)?.test.name, "A")
    }

    func testDriverFailureKeepsThePlayedTest() async throws {
        let tests = [try makeTest(), try makeTest(name: "C")]
        let log = RunProgressLog()
        try await makeRunner().start(udid: udid, bundleId: bundle, tests: tests, device: "Apple TV", osVersion: "27.0",
                                     firebaseDebug: false, drivers: FakeDriverFactory(error: DriverError.didNotConnect("log")),
                                     onProgress: { log.add($0) })
        let deadline = testClock() + 5
        while !log.ended, testClock() < deadline { try await Task.sleep(for: .milliseconds(10)) }

        for t in tests {
            let runs = try store.listRuns(bundleId: bundle, testId: t.id)
            XCTAssertEqual(runs.map(\.status), [.error])
            let id = try XCTUnwrap(runs.first?.id)
            XCTAssertEqual(store.loadPlayed(bundleId: bundle, testId: t.id, runId: id)?.test.name, t.name)
        }
    }

    func testLeadInSavesNothing() async throws {
        let test = try makeTest()
        let run = await play(test, leadSteps: 1)

        XCTAssertNil(played(run))
        let runs = root.appendingPathComponent("tests/\(bundle)/\(test.id)/runs")
        XCTAssertFalse(FileManager.default.fileExists(atPath: runs.path))
    }

    func testOldRunHasNone() throws {
        let test = try makeTest()
        let run = TestRun(id: store.newRunId(), testId: test.id, bundleId: bundle, udid: udid, device: "Apple TV",
                          osVersion: "27.0", startedAt: 1, status: .passed, steps: [])
        try store.saveRun(run)

        XCTAssertNil(played(run))
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: test.id), [run.summary])
    }

    func testHubReportsTheProbesAppVersion() async throws {
        let hub = Hub(logPath: nil)
        let signals: ReplaySignals = hub
        func hello(_ conn: Int, _ version: String, _ build: String) async {
            await hub.probeMessage(conn, text: """
                {"v":1,"udid":"\(udid)","type":"hello","ts":1,"data":{"bundleId":"\(bundle)",\
                "appVersion":"\(version)","appBuild":"\(build)","replay":1}}
                """)
        }
        let none = await signals.appVersion(udid: udid, bundleId: bundle)
        XCTAssertNil(none)
        for (conn, version, build, expected) in [(1, "4.2", "118", "4.2 (118)"), (2, "4.2", "", "4.2"), (3, "", "118", nil)] {
            await hello(conn, version, build)
            let answer = await signals.appVersion(udid: udid, bundleId: bundle)
            XCTAssertEqual(answer, expected)
        }
    }
}

import XCTest
import UITest
import HTTPTypes
import Hummingbird
@testable import Host

final class TestStoreTests: XCTestCase {
    var root: URL!
    var store: TestStore!
    let bundle = "com.example.app"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func make(_ name: String = "Home") throws -> UITestCase {
        try store.create(name: name, bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
    }

    func testCreateThenLoad() throws {
        let t = try make()
        let loaded = try store.load(bundleId: bundle, id: t.id)
        XCTAssertEqual(loaded, t)
        XCTAssertTrue(loaded.steps.isEmpty)
        XCTAssertEqual(loaded.schema, 1)
    }

    func testNameIsNotUsedInPath() throws {
        let t = try make("หน้า/Home ทดสอบ")
        XCTAssertNotNil(t.id.range(of: "^t-[0-9a-f]{8}$", options: .regularExpression))
        XCTAssertEqual(try store.load(bundleId: t.bundleId, id: t.id).name, "หน้า/Home ทดสอบ")
    }

    func testListNewestFirst() throws {
        var first = try make("first")
        let second = try make("second")
        first.steps = [Step(id: "a", action: .press(.select))]
        Thread.sleep(forTimeInterval: 0.01)
        try store.save(first)
        let list = try store.list(bundleId: bundle)
        XCTAssertEqual(list.map(\.id), [first.id, second.id])
        XCTAssertEqual(list.map(\.stepCount), [1, 0])
        XCTAssertEqual(try store.list(bundleId: "com.unknown"), [])
    }

    private func entry(_ id: String, url: String, op: String? = nil) -> RecordedEntry {
        RecordedEntry(id: id, step: nil, method: op == nil ? "GET" : "POST", url: url, op: op, vars: op == nil ? nil : "{}",
                      status: 200, headers: [:], body: "{}", edited: false)
    }

    /// Writes a test.json the way an older version did: `"dataMode":"recorded"` and no mockEndpoints.
    private func makeLegacyRecorded(_ entries: [RecordedEntry]) throws -> UITestCase {
        let t = try make()
        let file = root.appendingPathComponent("tests/\(bundle)/\(t.id)/test.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        json["settings"] = ["stepTimeout": 10, "quiet": 0.3, "selectGap": 0.3, "launchTimeout": 30, "focusRecheck": 15,
                            "waitIgnore": [String](), "dataMode": "recorded"] as [String: Any]
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        try store.saveData(RecordedData(entries: entries), bundleId: bundle, testId: t.id)
        return t
    }

    private func rawTestJSON(_ id: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("tests/\(bundle)/\(id)/test.json"), encoding: .utf8)
    }

    func testLegacyRecordedTestMigratesToAllEndpoints() throws {
        let t = try makeLegacyRecorded([
            entry("d-1", url: "https://api.example.com/a?p=1"), entry("d-2", url: "https://api.example.com/a?p=2"),
            entry("d-3", url: "https://gql.example.com/graphql", op: "getContent"),
            entry("d-4", url: "https://iam.example.com/token"),
        ])
        let loaded = try store.load(bundleId: bundle, id: t.id)
        XCTAssertEqual(loaded.settings?.mockEndpoints, ["GET api.example.com/a", "gql:getContent"])
        XCTAssertEqual(loaded.settings?.legacyRecorded, false)
        let raw = try rawTestJSON(t.id)
        XCTAssertFalse(raw.contains("dataMode"))
        XCTAssertTrue(raw.contains("mockEndpoints"))
        XCTAssertEqual(loaded.updatedAt, t.updatedAt)
        XCTAssertEqual(try store.load(bundleId: bundle, id: t.id), loaded)
    }

    func testLegacyRecordedWithOnlyExcludedDataMigratesToNone() throws {
        let t = try makeLegacyRecorded([entry("d-1", url: "https://iam.example.com/token")])
        XCTAssertEqual(try store.load(bundleId: bundle, id: t.id).settings?.mockEndpoints, [])
    }

    /// Counted like the data panel: only mocked endpoints that still have data and are not on an excluded host.
    func testListSummaryCarriesMockCount() throws {
        var t = try make()
        try store.saveData(RecordedData(entries: [entry("d-1", url: "https://api.example.com/a"),
                                                  entry("d-2", url: "https://api.example.com/b"),
                                                  entry("d-3", url: "https://iam.example.com/token")]),
                           bundleId: bundle, testId: t.id)
        t.settings = TestSettings(mockEndpoints: ["gql:getContent", "GET api.example.com/a", "GET iam.example.com/token"])
        try store.save(t)
        _ = try make("plain")
        let counts = Dictionary(uniqueKeysWithValues: try store.list(bundleId: bundle).map { ($0.id, $0.mockCount) })
        XCTAssertEqual(counts[t.id], 1)
        XCTAssertEqual(counts.values.filter { $0 == nil }.count, 1)
    }

    func testLegacyRecordedWithCorruptDataMigratesToNone() throws {
        let t = try makeLegacyRecorded([entry("d-1", url: "https://api.example.com/a")])
        try Data("not json".utf8).write(to: root.appendingPathComponent("tests/\(bundle)/\(t.id)/data.json"))
        XCTAssertEqual(try store.load(bundleId: bundle, id: t.id).settings?.mockEndpoints, [])
        XCTAssertEqual(try store.list(bundleId: bundle).map(\.id), [t.id])
    }

    func testServedFileHoldsOnlyMockedEndpoints() throws {
        var t = try make()
        try store.saveData(RecordedData(entries: [entry("d-1", url: "https://api.example.com/a"),
                                                  entry("d-2", url: "https://api.example.com/b")]),
                           bundleId: bundle, testId: t.id)
        t.settings = TestSettings(mockEndpoints: ["GET api.example.com/a"])
        let url = try XCTUnwrap(store.writeServed(t))
        let served = try JSONDecoder().decode(ServedData.self, from: Data(contentsOf: url))
        XCTAssertEqual(served.entries.count, 1)

        t.settings = TestSettings(mockEndpoints: ["GET api.example.com/gone"])
        XCTAssertNil(try store.writeServed(t))
    }

    func testSaveRemovesImagesOfDeletedSteps() throws {
        var t = try make()
        t.steps = [Step(id: "a", action: .press(.up), screenshot: true), Step(id: "b", action: .press(.down), screenshot: true)]
        try store.save(t)
        let a = try store.stepImageURL(bundleId: bundle, testId: t.id, stepId: "a")
        let b = try store.stepImageURL(bundleId: bundle, testId: t.id, stepId: "b")
        try FileManager.default.createDirectory(at: a.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: a)
        try Data([2]).write(to: b)
        t.steps = [t.steps[1]]
        try store.save(t)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
    }

    private func entry(_ id: String, step: String?, url: String = "https://a.com/x") -> RecordedEntry {
        RecordedEntry(id: id, step: step, method: "GET", url: url, op: nil, vars: nil, status: 200, headers: [:], body: "{}", edited: false)
    }

    func testDataRoundTripAndMissingIsEmpty() throws {
        let t = try make()
        XCTAssertTrue(try store.loadData(bundleId: bundle, testId: t.id).entries.isEmpty)
        try store.saveData(RecordedData(entries: [entry("d-00000001", step: nil)]), bundleId: bundle, testId: t.id)
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: t.id).entries.map(\.id), ["d-00000001"])
    }

    /// Only a missing file is empty: a write after it would replace the answers. The test itself stays usable.
    func testDataThatCannotBeReadThrows() throws {
        var t = try make()
        t.steps = [Step(id: "s1", action: .press(.up), screenshot: false)]
        t.settings = TestSettings(mockEndpoints: ["GET a.com/x"])
        t.updatedAt = try store.save(t)
        let data = RecordedData(entries: [entry("d-00000001", step: nil), entry("d-00000002", step: "s1")])
        try store.saveData(data, bundleId: bundle, testId: t.id)
        let path = root.appendingPathComponent("tests/\(bundle)/\(t.id)/data.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        XCTAssertThrowsError(try store.loadData(bundleId: bundle, testId: t.id))
        XCTAssertThrowsError(try store.writeServed(t))
        XCTAssertEqual(try store.list(bundleId: bundle).map(\.id), [t.id])
        t.name = "Renamed"
        t.steps = []
        try saveTest(t, store: store, by: .page)
        XCTAssertEqual(try store.load(bundleId: bundle, id: t.id).name, "Renamed")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: t.id), data)
        // Not served meanwhile; the next save removes them.
        let served = try JSONDecoder().decode(ServedData.self, from: Data(contentsOf: XCTUnwrap(store.writeServed(t))))
        XCTAssertEqual(served.entries.count, 1)
        try store.save(t)
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: t.id).entries.map(\.id), ["d-00000001"])
    }

    func testSavePrunesEntriesOfDeletedSteps() throws {
        var t = try make()
        t.steps = [Step(id: "s1", action: .press(.up), screenshot: false), Step(id: "s2", action: .press(.down), screenshot: false)]
        try store.save(t)
        try store.saveData(RecordedData(entries: [entry("d-00000001", step: nil), entry("d-00000002", step: "s1"),
                                                   entry("d-00000003", step: "s2")]), bundleId: bundle, testId: t.id)
        t.steps = [t.steps[0]]
        try store.save(t)
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: t.id).entries.map(\.id), ["d-00000001", "d-00000002"])
    }

    func testWriteServedSkipsEmptyAndExcluded() throws {
        var t = try make()
        t.settings = TestSettings(mockEndpoints: ["GET iam.example.com/x", "GET a.com/x"])
        XCTAssertNil(try store.writeServed(t))
        try store.saveData(RecordedData(entries: [entry("d-00000001", step: nil, url: "https://iam.example.com/x"),
                                                   entry("d-00000002", step: nil)]), bundleId: bundle, testId: t.id)
        let url = try XCTUnwrap(try store.writeServed(t))
        let served = try JSONDecoder().decode(ServedData.self, from: Data(contentsOf: url))
        XCTAssertEqual(served.entries.count, 1)
    }

    func testDuplicateCopiesDataNotRuns() throws {
        var t = try make()
        t.steps = [Step(id: "s1", action: .press(.up), screenshot: true)]
        try store.save(t)
        let img = try store.stepImageURL(bundleId: bundle, testId: t.id, stepId: "s1")
        try FileManager.default.createDirectory(at: img.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: img)
        var data = RecordedData(entries: [entry("d-00000001", step: "s1")])
        data.entries[0].original = .init(status: 404, body: "recorded")
        try store.saveData(data, bundleId: bundle, testId: t.id)
        try store.saveRun(TestRun(id: store.newRunId(), testId: t.id, bundleId: bundle, udid: "U", device: "d", osVersion: "1",
                                  startedAt: 1, status: .passed, steps: []))
        let copy = try store.duplicate(bundleId: bundle, id: t.id)
        XCTAssertNotEqual(copy.id, t.id)
        XCTAssertEqual(copy.name, "Home (copy)")
        XCTAssertEqual(copy.steps.map(\.id), ["s1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: try store.stepImageURL(bundleId: bundle, testId: copy.id, stepId: "s1").path))
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: copy.id), data)
        XCTAssertTrue(try store.listRuns(bundleId: bundle, testId: copy.id).isEmpty)
        XCTAssertEqual(try store.duplicate(bundleId: bundle, id: t.id).name, "Home (copy 2)")
    }

    func testRejectsPathLikeIds() {
        XCTAssertThrowsError(try store.load(bundleId: "../x", id: "t-00000000")) {
            XCTAssertEqual($0 as? TestStoreError, .invalidId)
        }
        XCTAssertThrowsError(try store.load(bundleId: bundle, id: "../../etc")) {
            XCTAssertEqual($0 as? TestStoreError, .invalidId)
        }
    }

    private func assertInvalid(_ body: @autoclosure () throws -> Any, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? TestStoreError, .invalidId, line: line) }
    }

    func testRejectsPathLikeIdsOnOtherOperations() throws {
        var t = try make()
        t.id = "../x"
        assertInvalid(try store.save(t))
        t.id = "t-00000000"
        t.bundleId = "../x"
        assertInvalid(try store.save(t))
        assertInvalid(try store.delete(bundleId: "../x", id: "t-00000000"))
        assertInvalid(try store.delete(bundleId: bundle, id: "../../etc"))
        assertInvalid(try store.create(name: "n", bundleId: "../x", platform: "tvOS", device: "d", osVersion: "1"))
        assertInvalid(try store.stepImageURL(bundleId: bundle, testId: "../../x", stepId: "a"))
        assertInvalid(try store.stepImageURL(bundleId: "../x", testId: "t-00000000", stepId: "a"))
        assertInvalid(try store.stepImageURL(bundleId: bundle, testId: "t-00000000", stepId: "../../foo"))
    }

    func testDeleteRemovesFolder() throws {
        let t = try make()
        let dir = root.appendingPathComponent("tests/\(bundle)/\(t.id)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
        try store.delete(bundleId: bundle, id: t.id)
        XCTAssertThrowsError(try store.load(bundleId: bundle, id: t.id)) {
            XCTAssertEqual($0 as? TestStoreError, .notFound)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    // MARK: runs

    private func makeRun(_ t: UITestCase, id: String? = nil, startedAt: Double = 1, status: RunStatus = .passed) -> TestRun {
        TestRun(id: id ?? store.newRunId(), testId: t.id, bundleId: t.bundleId, udid: "U", device: "AppleTV14,1",
                osVersion: "27.0", startedAt: startedAt, finishedAt: startedAt + 1, status: status,
                steps: [RunStep(stepId: "a", status: .passed)])
    }

    func testSaveAndLoadRun() throws {
        let t = try make()
        let run = makeRun(t)
        XCTAssertNotNil(run.id.range(of: "^r-[0-9a-f]{8}$", options: .regularExpression))
        try store.saveRun(run)
        XCTAssertEqual(try store.loadRun(bundleId: bundle, testId: t.id, runId: run.id), run)
    }

    func testListRunsNewestFirstAndLastRunInSummary() throws {
        let t = try make()
        XCTAssertEqual(try store.list(bundleId: bundle).first?.lastRun, nil)
        let old = makeRun(t, startedAt: 10, status: .failed)
        let new = makeRun(t, startedAt: 20)
        try store.saveRun(new)
        try store.saveRun(old)
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t.id).map(\.id), [new.id, old.id])
        XCTAssertEqual(try store.list(bundleId: bundle).first?.lastRun, new.summary)
    }

    func testListRunsWithoutRunsFolderIsEmpty() throws {
        let t = try make()
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t.id), [])
    }

    func testKeepsNewestTenRuns() throws {
        let t = try make()
        let runs = (1...12).map { makeRun(t, startedAt: Double($0)) }
        for r in runs { try store.saveRun(r) }
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t.id).map(\.id), runs.suffix(10).reversed().map(\.id))
        let runsDir = root.appendingPathComponent("tests/\(bundle)/\(t.id)/runs")
        XCTAssertFalse(FileManager.default.fileExists(atPath: runsDir.appendingPathComponent(runs[0].id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: runsDir.appendingPathComponent(runs[1].id).path))
    }

    func testRunIdsAreValidated() throws {
        let t = try make()
        XCTAssertThrowsError(try store.loadRun(bundleId: bundle, testId: t.id, runId: "../x")) {
            XCTAssertEqual($0 as? TestStoreError, .invalidId)
        }
        XCTAssertThrowsError(try store.runImageURL(bundleId: bundle, testId: t.id, runId: "r-00000001", stepId: "../x")) {
            XCTAssertEqual($0 as? TestStoreError, .invalidId)
        }
        XCTAssertThrowsError(try store.runImageURL(bundleId: bundle, testId: t.id, runId: "../x", stepId: "a")) {
            XCTAssertEqual($0 as? TestStoreError, .invalidId)
        }
        XCTAssertEqual(try store.runImageURL(bundleId: bundle, testId: t.id, runId: "r-00000001", stepId: "a").lastPathComponent, "a.png")
    }

    func testDeleteTestRemovesRuns() throws {
        let t = try make()
        try store.saveRun(makeRun(t))
        try store.delete(bundleId: bundle, id: t.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("tests/\(bundle)/\(t.id)").path))
        XCTAssertEqual(try store.listRuns(bundleId: bundle, testId: t.id), [])
    }

    func testSavePrunesScreenFiles() throws {
        var t = try make()
        t.steps = [Step(id: "a", action: .press(.up)), Step(id: "b", action: .press(.down))]
        try store.save(t)
        for id in ["a", "b"] { try store.saveStepScreen(StepScreen(), bundleId: bundle, testId: t.id, stepId: id) }
        t.steps = [t.steps[1]]
        try store.save(t)
        XCTAssertThrowsError(try store.stepScreen(bundleId: bundle, testId: t.id, stepId: "a")) {
            XCTAssertEqual($0 as? TestStoreError, .notFound)
        }
        XCTAssertNoThrow(try store.stepScreen(bundleId: bundle, testId: t.id, stepId: "b"))
    }

    func testLaunchScreenRoundTripAndMissingIsNil() throws {
        let t = try make()
        XCTAssertNil(store.launchScreen(bundleId: bundle, testId: t.id))
        let s = StepScreen(requests: [RunRequest(method: "GET", host: "api.example.com", path: "/home", ts: 1)])
        try store.saveLaunchScreen(s, bundleId: bundle, testId: t.id)
        XCTAssertEqual(store.launchScreen(bundleId: bundle, testId: t.id)?.requests, s.requests)
    }

    private func backgroundFixture() throws -> UITestCase {
        var t = try make()
        t.steps = ["s-1", "s-2", "s-3"].map { Step(id: $0, action: .press(.down)) }
        try store.save(t)
        let ping = RunRequest(method: "GET", host: "api.example.com", path: "/ping", ts: 1)
        let home = RunRequest(method: "GET", host: "api.example.com", path: "/home", ts: 1)
        for (i, id) in ["s-1", "s-2", "s-3"].enumerated() {
            let s = StepScreen(requests: i == 0 ? [ping, home] : [ping], settledAt: 2)
            try store.saveStepScreen(s, bundleId: bundle, testId: t.id, stepId: id)
        }
        return t
    }

    func testApiBaselineUsesScreensAndOverrides() throws {
        var t = try backgroundFixture()
        t.settings = TestSettings(backgroundOverrides: ["GET api.example.com/home": true])
        let b = store.apiBaseline(t)
        XCTAssertEqual(b.background, ["GET api.example.com/ping", "GET api.example.com/home"])
        XCTAssertEqual(b.steps.count, 3)
        XCTAssertNil(b.launch)
    }

    func testAutoBackgroundIgnoresOverrides() throws {
        var t = try backgroundFixture()
        t.settings = TestSettings(backgroundOverrides: ["GET api.example.com/home": true])
        XCTAssertEqual(store.autoBackground(t), ["GET api.example.com/ping"])
    }

    func testPutAssignsCheckIds() throws {
        var t = try make()
        t.steps = [Step(id: "a", action: .press(.up), checks: [
            Check(id: "", kind: .noApiErrors), Check(id: "c-00000001", kind: .noApiErrors)])]
        try prepareChecks(&t)
        let ids = t.steps[0].checks.map(\.id)
        XCTAssertNotNil(ids[0].range(of: "^c-[0-9a-f]{8}$", options: .regularExpression))
        XCTAssertEqual(ids[1], "c-00000001")
    }

    func testPutRejectsBlankApiCheck() throws {
        var t = try make()
        t.steps = [Step(id: "a", action: .press(.up), checks: [Check(id: "c-00000001", kind: .apiCalled, api: "  ")])]
        XCTAssertThrowsError(try prepareChecks(&t)) {
            XCTAssertEqual(($0 as? HTTPError)?.status, .badRequest)
        }
    }

    func testLaunchScreenIsServedAsAStepScreen() throws {
        let t = try make()
        let s = StepScreen(requests: [RunRequest(method: "GET", host: "api.example.com", path: "/home", ts: 1)])
        try store.saveLaunchScreen(s, bundleId: bundle, testId: t.id)
        XCTAssertEqual(try store.stepScreen(bundleId: bundle, testId: t.id, stepId: LaunchScreen.id), s)
    }

    func testLaunchScreenMissingIsNotFound() throws {
        let t = try make()
        XCTAssertThrowsError(try store.stepScreen(bundleId: bundle, testId: t.id, stepId: LaunchScreen.id)) {
            XCTAssertEqual($0 as? TestStoreError, .notFound)
        }
    }

    func testPrepareChecksGivesLaunchChecksIds() throws {
        var t = try make()
        t.launchChecks = [Check(id: "", kind: .noApiErrors)]
        try prepareChecks(&t)
        XCTAssertNotNil(t.launchChecks[0].id.range(of: "^c-[0-9a-f]{8}$", options: .regularExpression))
        t.launchChecks = [Check(id: "c-00000001", kind: .apiCalled)]
        XCTAssertThrowsError(try prepareChecks(&t)) {
            XCTAssertEqual(($0 as? HTTPError)?.status, .badRequest)
        }
    }

    func testBaselineKeySanitises() {
        XCTAssertEqual(store.baselineKey(device: "Apple TV 4K (3rd generation)", osVersion: "27.0"), "Apple_TV_4K__3rd_generation_-27.0")
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)
    }

    func testSavePrunesBaselinesOfRemovedSteps() throws {
        var t = try make()
        t.steps = [Step(id: "a", action: .press(.up)), Step(id: "b", action: .press(.down))]
        try store.save(t)
        let key = "dev-27.0"
        func urls(_ id: String) throws -> [URL] {
            [try store.baselineURL(bundleId: bundle, testId: t.id, key: key, stepId: id),
             try store.baselinePrevURL(bundleId: bundle, testId: t.id, key: key, stepId: id),
             try store.baselineSnapshotURL(bundleId: bundle, testId: t.id, key: key, stepId: id)]
        }
        for id in ["a", "b", "launch"] { for u in try urls(id) { try touch(u) } }
        let prev = try store.stepPrevURL(bundleId: bundle, testId: t.id, stepId: "a")
        try touch(prev)
        try store.saveBaselineIndex(["a": BaselineInfo(source: "recording", at: 1), "b": BaselineInfo(source: "r-00000001", at: 2),
                                     "launch": BaselineInfo(source: "recording", at: 3)],
                                    bundleId: bundle, testId: t.id, key: key)
        t.steps = [t.steps[1]]
        try store.save(t)
        for u in try urls("a") { XCTAssertFalse(FileManager.default.fileExists(atPath: u.path)) }
        for u in try urls("b") + urls("launch") { XCTAssertTrue(FileManager.default.fileExists(atPath: u.path)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: prev.path))
        XCTAssertEqual(Set(store.baselineIndex(bundleId: bundle, testId: t.id, key: key).keys), ["b", "launch"])
    }

    func testSaveKeepsPrevFrameOfKeptStep() throws {
        var t = try make()
        t.steps = [Step(id: "a", action: .press(.up))]
        try store.save(t)
        let prev = try store.stepPrevURL(bundleId: bundle, testId: t.id, stepId: "a")
        try touch(prev)
        try store.save(t)
        XCTAssertTrue(FileManager.default.fileExists(atPath: prev.path))
    }

    func testDropBaselinesRemovesEveryDevice() throws {
        let t = try make()
        for key in ["k1", "k2"] {
            try touch(try store.baselineURL(bundleId: bundle, testId: t.id, key: key, stepId: "a"))
            try touch(try store.baselinePrevURL(bundleId: bundle, testId: t.id, key: key, stepId: "a"))
            try touch(try store.baselineURL(bundleId: bundle, testId: t.id, key: key, stepId: "b"))
            try store.saveBaselineIndex(["a": BaselineInfo(source: "recording", at: 1), "b": BaselineInfo(source: "recording", at: 1)],
                                        bundleId: bundle, testId: t.id, key: key)
        }
        try store.dropBaselines(bundleId: bundle, testId: t.id, stepId: "a")
        for key in ["k1", "k2"] {
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: try store.baselineURL(bundleId: bundle, testId: t.id, key: key, stepId: "a").path))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: try store.baselinePrevURL(bundleId: bundle, testId: t.id, key: key, stepId: "a").path))
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: try store.baselineURL(bundleId: bundle, testId: t.id, key: key, stepId: "b").path))
            XCTAssertEqual(Set(store.baselineIndex(bundleId: bundle, testId: t.id, key: key).keys), ["b"])
        }
    }

    func testBaselineIndexRoundTrip() throws {
        let t = try make()
        XCTAssertEqual(store.baselineIndex(bundleId: bundle, testId: t.id, key: "k"), [:])
        let idx = ["a": BaselineInfo(source: "recording", at: 5), "b": BaselineInfo(source: "r-0000000a", at: 6)]
        try store.saveBaselineIndex(idx, bundleId: bundle, testId: t.id, key: "k")
        XCTAssertEqual(store.baselineIndex(bundleId: bundle, testId: t.id, key: "k"), idx)
        XCTAssertThrowsError(try store.baselineURL(bundleId: bundle, testId: t.id, key: "../x", stepId: "a"))
        XCTAssertThrowsError(try store.baselineURL(bundleId: bundle, testId: t.id, key: "k", stepId: "../a"))
    }

    func testRunPathsAreInsideRunDir() throws {
        let t = try make()
        let run = "r-0000000a"
        let dir = root.appendingPathComponent("tests/\(bundle)/\(t.id)/runs/\(run)").standardizedFileURL.path
        let urls = [try store.runPrevURL(bundleId: bundle, testId: t.id, runId: run, stepId: "a"),
                    try store.runSnapshotURL(bundleId: bundle, testId: t.id, runId: run, stepId: "a"),
                    try store.runOverlayURL(bundleId: bundle, testId: t.id, runId: run, stepId: "a")]
        XCTAssertEqual(urls.map(\.lastPathComponent), ["a.prev.png", "a.json", "a.overlay.png"])
        for u in urls { XCTAssertTrue(u.standardizedFileURL.path.hasPrefix(dir + "/")) }
        XCTAssertThrowsError(try store.runOverlayURL(bundleId: bundle, testId: t.id, runId: run, stepId: "../a"))
        XCTAssertThrowsError(try store.runPrevURL(bundleId: bundle, testId: t.id, runId: "../x", stepId: "a"))
    }
}

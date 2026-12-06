import XCTest
import UITest
import HTTPTypes
import Hummingbird
@testable import Host

final class TestStoreTests: XCTestCase {
    var root: URL!
    var store: TestStore!
    let bundle = "com.tvs.truevisionsnow.stg"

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

    func testListSummaryCarriesDataMode() throws {
        var t = try make()
        t.settings = TestSettings(dataMode: .recorded)
        try store.save(t)
        _ = try make("plain")
        let modes = Dictionary(uniqueKeysWithValues: try store.list(bundleId: bundle).map { ($0.id, $0.dataMode) })
        XCTAssertEqual(modes[t.id], .recorded)
        XCTAssertEqual(modes.values.filter { $0 == .real }.count, 1)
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
        let t = try make()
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
        try store.saveData(RecordedData(entries: [entry("d-00000001", step: "s1")]), bundleId: bundle, testId: t.id)
        try store.saveRun(TestRun(id: store.newRunId(), testId: t.id, bundleId: bundle, udid: "U", device: "d", osVersion: "1",
                                  startedAt: 1, status: .passed, steps: []))
        let copy = try store.duplicate(bundleId: bundle, id: t.id)
        XCTAssertNotEqual(copy.id, t.id)
        XCTAssertEqual(copy.name, "Home (สำเนา)")
        XCTAssertEqual(copy.steps.map(\.id), ["s1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: try store.stepImageURL(bundleId: bundle, testId: copy.id, stepId: "s1").path))
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: copy.id).entries.count, 1)
        XCTAssertTrue(try store.listRuns(bundleId: bundle, testId: copy.id).isEmpty)
        XCTAssertEqual(try store.duplicate(bundleId: bundle, id: t.id).name, "Home (สำเนา 2)")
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
}

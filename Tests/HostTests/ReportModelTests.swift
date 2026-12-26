import XCTest
import UITest
@testable import Host

final class ReportModelTests: XCTestCase {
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

    private func check(_ id: String, _ text: String) -> Check {
        Check(id: id, kind: .textIs, element: StepTarget(label: "Title", frame: Rect(x: 0, y: 0, w: 10, h: 10)), text: text)
    }

    /// Two steps: a check on the opening screen and one on step 1.
    private func makeTest() throws -> UITestCase {
        var t = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        t.launchChecks = [check("c-00000001", "Welcome")]
        t.steps = [Step(id: "a", action: .press(.down), checks: [check("c-00000002", "Watch Now")]),
                   Step(id: "b", action: .press(.select))]
        t.updatedAt = try store.save(t)
        return t
    }

    private func makeRun(_ t: UITestCase, id: String = "r-00000001", status: RunStatus = .passed,
                         steps: [RunStep] = [], launch: RunLaunch? = nil) -> TestRun {
        TestRun(id: id, testId: t.id, bundleId: bundle, udid: "SIM-1", device: "Apple TV", osVersion: "27.0",
                startedAt: 1, status: status, steps: steps, launch: launch)
    }

    /// Stores the run as `Runner` does, with the test as it is now.
    private func play(_ t: UITestCase, _ run: TestRun) throws {
        try store.saveRun(run)
        try store.savePlayed(store.played(t, appVersion: "4.2 (118)"), runId: run.id)
    }

    private func report(_ run: TestRun) throws -> ReportTest {
        try ReportModel.test(store: store, run: run)
    }

    private func change(_ subject: String, _ kind: TestChange.Kind = .mockOn, run: String? = nil, weakens: Bool = false) -> TestChange {
        TestChange(at: 1, by: .page, kind: kind, subject: subject, run: run, weakens: weakens)
    }

    private func accepted(_ stepId: String, step: Int, run: String) -> TestChange {
        TestChange(at: 1, by: .page, kind: .screenAccepted, step: step, stepId: stepId, run: run, weakens: true)
    }

    private func log(_ changes: [TestChange], _ t: UITestCase) throws {
        try store.addChanges(changes, bundleId: bundle, testId: t.id)
    }

    func testShowsWhatWasPlayed() throws {
        let t = try makeTest()
        let run = makeRun(t, status: .failed, steps: [
            RunStep(stepId: "a", status: .passed, screen: ScreenResult(status: .differs)),
            RunStep(stepId: "b", status: .failed),
        ])
        try play(t, run)
        var edited = t
        edited.name = "Renamed"
        edited.steps = [t.steps[0]]
        edited.steps[0].checks[0].text = "Buy Now"
        try store.save(edited)

        let r = try report(run)
        XCTAssertFalse(r.mayHaveChanged)
        XCTAssertEqual(r.run, run)
        XCTAssertEqual(r.played.test.name, "Home")
        XCTAssertEqual(r.played.appVersion, "4.2 (118)")
        XCTAssertEqual(r.rows.map(\.number), [1, 2])
        XCTAssertEqual(r.rows.map(\.step), t.steps)
        XCTAssertEqual(r.rows.map(\.result), run.steps.map(Optional.some))
        XCTAssertEqual(r.checkCount, 2)
        XCTAssertEqual(r.failedStep, 2)
        XCTAssertEqual(r.screensDiffer, 1)
    }

    func testLaterChangesAreLeftOut() throws {
        let t = try makeTest()
        var before = t
        before.launchChecks = []
        before.updatedAt = try saveTest(before, store: store, by: .page)
        let run = makeRun(before)
        try play(before, run)
        var after = before
        after.steps[0].checks = []
        try saveTest(after, store: store, by: .page)

        let r = try report(run)
        XCTAssertEqual(r.changes.map(\.kind), [.checkRemoved])
        XCTAssertEqual(r.changes.map(\.step), [0])
        XCTAssertEqual(r.weakened, 1)
    }

    func testChangesOfThisRunAreAdded() throws {
        let t = try makeTest()
        let result = { (id: String) in RunStep(stepId: id, screen: ScreenResult(status: .match, baseline: "r-00000001")) }
        let run = makeRun(t, steps: [result("a"), result("b")])
        let before = change("before")
        // Already in the played list, and of this run.
        let listed = accepted("a", step: 1, run: run.id)
        try log([before, listed], t)
        try play(t, run)
        let later = accepted("b", step: 2, run: run.id)
        try log([accepted("b", step: 2, run: "r-00000002"), later, change("later")], t)

        let r = try report(run)
        XCTAssertEqual(r.changes, [before, listed, later])
        XCTAssertEqual(r.weakened, 2)
    }

    func testReRecordedLater() throws {
        let t = try makeTest()
        let deleted = change("deleted", .stepDeleted, weakens: true)
        try log([deleted], t)
        let run = makeRun(t)
        try play(t, run)
        try store.removeUndoneChanges(bundleId: bundle, testId: t.id, keepAnswers: false)

        XCTAssertEqual(try report(run).changes, [deleted])
    }

    func testOldRun() throws {
        var t = try makeTest()
        let run = makeRun(t)
        try store.saveRun(run)
        t.name = "Renamed"
        try store.save(t)
        let changes = [change("one"), change("accepted", .screenAccepted, run: run.id, weakens: true)]
        try log(changes, t)

        let r = try report(run)
        XCTAssertTrue(r.mayHaveChanged)
        XCTAssertEqual(r.played.test.name, "Renamed")
        XCTAssertEqual(r.changes, changes)
        XCTAssertEqual(r.weakened, 1)
    }

    func testStepGoneFromAnOldRun() throws {
        let t = try makeTest()
        let run = makeRun(t, status: .failed, steps: [RunStep(stepId: "gone", status: .failed),
                                                      RunStep(stepId: "b", status: .passed)])
        try store.saveRun(run)

        let r = try report(run)
        XCTAssertEqual(r.rows.map(\.step.id), ["a", "b"])
        XCTAssertEqual(r.rows.map(\.result), [nil, run.steps[1]])
        XCTAssertNil(r.failedStep)
    }

    /// A played run needs nothing of today's `test.json`.
    func testTodaysTestUnreadable() throws {
        let t = try makeTest()
        let run = makeRun(t)
        try play(t, run)
        try FileManager.default.removeItem(at: store.testDir(bundle, t.id).appendingPathComponent("test.json"))

        XCTAssertEqual(try report(run).played.test.name, "Home")
    }

    func testCountsAndOrder() throws {
        let t = try makeTest()
        let statuses: [RunStatus] = [.passed, .failed, .error, .stopped, .failed]
        let tests = try statuses.enumerated().map { i, status in
            let run = makeRun(t, id: "r-0000000\(i)", status: status)
            try play(t, run)
            return try report(run)
        }

        XCTAssertEqual(ReportModel.counts(tests), ReportCounts(total: 5, passed: 1, failed: 2, errors: 1, stopped: 1))
        XCTAssertEqual(ReportModel.sorted(tests).map(\.run.id),
                       ["r-00000001", "r-00000004", "r-00000002", "r-00000003", "r-00000000"])
    }

    func testFailedOpeningScreen() throws {
        let t = try makeTest()
        let failed = CheckResult(checkId: "c-00000001", passed: false, expected: "\"Welcome\"", actual: "\"Hello\"")
        let run = makeRun(t, status: .failed, steps: [RunStep(stepId: "a", status: .failed)],
                          launch: RunLaunch(checks: [failed], screen: ScreenResult(status: .differs)))
        try play(t, run)

        let r = try report(run)
        XCTAssertEqual(r.failedStep, 0)
        XCTAssertEqual(r.screensDiffer, 1)
    }

    func testNoChecks() throws {
        var t = try makeTest()
        t.launchChecks = []
        t.steps[0].checks = []
        try store.save(t)
        let run = makeRun(t)
        try play(t, run)

        let r = try report(run)
        XCTAssertEqual(r.checkCount, 0)
        XCTAssertNil(r.failedStep)
    }
}

import UITest

/// What a report says about one run.
struct ReportTest: Sendable {
    var run: TestRun
    /// From today's test when the run has none.
    var played: PlayedTest
    /// True in that case.
    var mayHaveChanged: Bool
    /// Oldest first.
    var changes: [TestChange]
    var weakened: Int
    /// Opening screen + steps.
    var checkCount: Int
    /// 1-based; 0 = opening screen.
    var failedStep: Int?
    var screensDiffer: Int
    /// Every step of the played test, in order.
    var rows: [Row]

    struct Row: Sendable {
        var number: Int
        var step: Step
        var result: RunStep?
    }
}

struct ReportCounts: Equatable {
    var total, passed, failed, errors, stopped: Int
}

enum ReportModel {
    static func test(store: TestStore, run: TestRun) throws -> ReportTest {
        let kept = store.loadPlayed(bundleId: run.bundleId, testId: run.testId, runId: run.id)
        let played = try kept ?? store.played(store.load(bundleId: run.bundleId, id: run.testId), appVersion: nil)
        // A screen of this run accepted after it was played is in today's list only.
        let accepted = store.loadChanges(bundleId: run.bundleId, testId: run.testId).filter {
            $0.kind == .screenAccepted && $0.run == run.id && !played.changes.contains($0)
        }
        let changes = played.changes + accepted
        let rows = played.test.steps.enumerated().map { i, step in
            ReportTest.Row(number: i + 1, step: step, result: run.steps.first { $0.stepId == step.id })
        }
        let launchFailed = run.launch?.checks.contains { !$0.passed } ?? false
        return ReportTest(
            run: run, played: played, mayHaveChanged: kept == nil,
            changes: changes, weakened: changes.filter(\.weakens).count,
            checkCount: played.test.launchChecks.count + played.test.steps.reduce(0) { $0 + $1.checks.count },
            failedStep: launchFailed ? 0 : rows.first { $0.result?.status == .failed }?.number,
            screensDiffer: run.summary.screensDiffer, rows: rows)
    }

    static func counts(_ tests: [ReportTest]) -> ReportCounts {
        func count(_ status: RunStatus) -> Int { tests.filter { $0.run.status == status }.count }
        return ReportCounts(total: tests.count, passed: count(.passed), failed: count(.failed),
                            errors: count(.error), stopped: count(.stopped))
    }

    /// failed, error, stopped, passed; the given order within each.
    static func sorted(_ tests: [ReportTest]) -> [ReportTest] {
        let order: [RunStatus] = [.failed, .error, .stopped, .passed, .running]
        return order.flatMap { status in tests.filter { $0.run.status == status } }
    }
}

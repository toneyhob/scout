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
        // The run keeps these itself; today's list is for one logged only after the run was compared.
        let today = store.loadChanges(bundleId: run.bundleId, testId: run.testId)
        let accepted = run.screenResults.compactMap { screen -> TestChange? in
            guard var change = acceptance(of: screen, in: played.changes + played.accepted) ?? acceptance(of: screen, in: today),
                  !played.changes.contains(change) else { return nil }
            // Its number when it was accepted may be another one than in this run.
            if let i = played.test.steps.firstIndex(where: { $0.id == screen.stepId }) { change.step = i + 1 }
            return change
        }
        let changes = played.changes + accepted.sorted { $0.at < $1.at }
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

    /// The change that made the baseline `screen` was compared with, the newest when there are several. Nil when that
    /// baseline is the recording or was not accepted by anyone.
    static func acceptance(of screen: (stepId: String, result: ScreenResult), in changes: [TestChange]) -> TestChange? {
        guard let run = screen.result.baseline, screen.result.status != .newBaseline else { return nil }
        return changes.filter { $0.kind == .screenAccepted && $0.run == run && $0.stepId == screen.stepId }.max { $0.at < $1.at }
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

extension TestRun {
    /// The opening screen and the steps that have a result, in order.
    var screenResults: [(stepId: String, result: ScreenResult)] {
        ([(LaunchScreen.id, launch?.screen)] + steps.map { ($0.stepId, $0.screen) }).compactMap { id, screen in
            screen.map { (id, $0) }
        }
    }
}

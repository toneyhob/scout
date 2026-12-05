import XCTest
@testable import UITest

final class ModelTests: XCTestCase {
    func testOldTestJSONDecodesWithoutSettings() throws {
        let json = """
        {"schema":1,"id":"t-1","name":"n","bundleId":"b","platform":"tvos","device":"d","osVersion":"26",
         "createdAt":1,"updatedAt":2,"steps":[]}
        """
        let test = try JSONDecoder().decode(UITestCase.self, from: Data(json.utf8))
        XCTAssertNil(test.settings)
    }

    func testRunSummaryCounts() {
        let run = TestRun(id: "r-00000000", testId: "t", bundleId: "b", udid: "u", device: "d", osVersion: "26",
                          startedAt: 1, finishedAt: 2, status: .failed, error: nil, steps: [
            RunStep(stepId: "s-1", status: .passed),
            RunStep(stepId: "s-2", status: .passed, settled: false),
            RunStep(stepId: "s-3", status: .failed),
            RunStep(stepId: "s-4", status: .skipped),
        ])
        let s = run.summary
        XCTAssertEqual(s.passed, 2)
        XCTAssertEqual(s.failed, 1)
        XCTAssertEqual(s.unsettled, 1)
        XCTAssertEqual(s.id, "r-00000000")
        XCTAssertEqual(s.status, .failed)
    }
}

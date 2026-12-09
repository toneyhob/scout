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

    // MARK: sameElement with changing time text

    private func same(_ a: String, _ b: String) -> Bool {
        let f = Rect(x: 0, y: 0, w: 10, h: 10)
        return StepTarget(label: a, frame: f).sameElement(as: StepTarget(label: b, frame: f))
    }

    func testCountdownLabelsAreSameElement() {
        XCTAssertTrue(same("เหลืออีก 1 ชม. 28 น.", "เหลืออีก 1 ชม. 27 น."))
        XCTAssertTrue(same("2h 5m left", "2h 4m left"))
    }

    func testClockTimesAreSameElement() {
        XCTAssertTrue(same("20:00 - 21:00 ข่าว", "20:05 - 21:00 ข่าว"))
    }

    func testNumbersWithoutTimeUnitStayDifferent() {
        XCTAssertFalse(same("EP 1", "EP 2"))
        XCTAssertFalse(same("ช่อง 3", "ช่อง 7"))
        XCTAssertFalse(same("เหลืออีก 1 ชม. ข่าว", "เหลืออีก 1 ชม. กีฬา"))
    }

    func testOldSettingsDecodeWithDataDefaults() throws {
        let json = #"{"stepTimeout":10,"quiet":0.3,"selectGap":0.3,"launchTimeout":30,"focusRecheck":15,"waitIgnore":[]}"#
        let s = try JSONDecoder().decode(TestSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.mockEndpoints, [])
        XCTAssertTrue(s.dataExcludeHosts.isEmpty)
        XCTAssertTrue(s.volatileParams.isEmpty)
    }

    func testLegacyRecordedDecodesAndIsNotWritten() throws {
        let json = #"{"stepTimeout":10,"quiet":0.3,"selectGap":0.3,"launchTimeout":30,"focusRecheck":15,"waitIgnore":[],"dataMode":"recorded"}"#
        let s = try JSONDecoder().decode(TestSettings.self, from: Data(json.utf8))
        XCTAssertTrue(s.legacyRecorded)
        XCTAssertEqual(s.mockEndpoints, [])
        let out = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        XCTAssertFalse(out.contains("dataMode"))
        XCTAssertFalse(out.contains("legacyRecorded"))
    }

    func testMockEndpointsRoundTrip() throws {
        var s = TestSettings(); s.mockEndpoints = ["gql:getContent"]
        let back = try JSONDecoder().decode(TestSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.mockEndpoints, ["gql:getContent"])
        XCTAssertFalse(back.legacyRecorded)
    }
}

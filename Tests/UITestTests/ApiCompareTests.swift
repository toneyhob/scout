import XCTest
@testable import UITest

final class ApiCompareTests: XCTestCase {
    func r(_ path: String, ts: Double? = nil, op: String? = nil) -> RunRequest {
        RunRequest(method: "GET", host: "api.example.com", path: path, op: op, ts: ts)
    }

    func testEndpointsCutAtSettledAt() {
        let reqs = [r("/a", ts: 1), r("/b", ts: 3), r("/c", ts: 5), r("/d")]
        XCTAssertEqual(ApiCompare.endpoints(reqs, until: 3), ["GET api.example.com/a", "GET api.example.com/b", "GET api.example.com/d"])
        XCTAssertEqual(ApiCompare.endpoints(reqs, until: nil).count, 4)
    }

    func testRequestEndpointUsesOpThenMethodHostPath() {
        XCTAssertEqual(r("/graphql", op: "Home").endpoint, "gql:Home")
        XCTAssertEqual(RunRequest(method: "post", host: "API.example.com", path: "/v1/x").endpoint, "POST api.example.com/v1/x")
    }

    func testAutoBackgroundNeedsMoreThanHalf() {
        let ping = r("/ping"), home = r("/home")
        let steps = [[ping, home], [ping], [ping], [ping], [home], [home]]
        XCTAssertEqual(ApiCompare.autoBackground(steps), ["GET api.example.com/ping"])
    }

    func testAutoBackgroundNeedsThreeSteps() {
        XCTAssertEqual(ApiCompare.autoBackground([[r("/ping")], [r("/ping")]]), [])
    }

    func testOverridesWinBothWays() {
        let bg = ApiCompare.background(auto: ["GET api.example.com/ping"],
                                       overrides: ["GET api.example.com/ping": false, "gql:Token": true])
        XCTAssertEqual(bg, ["gql:Token"])
    }

    func testDiffIsSortedSetsWithoutBackground() {
        let base = StepBaseline(endpoints: ["GET api.example.com/home", "GET api.example.com/old", "GET api.example.com/ping"], cut: true)
        let d = ApiCompare.diff([r("/home", ts: 1), r("/home", ts: 1.5), r("/z", ts: 2), r("/b", ts: 2), r("/ping", ts: 2), r("/late", ts: 9)],
                                until: 5, baseline: base, background: ["GET api.example.com/ping"])
        XCTAssertEqual(d, ApiDiff(extra: ["GET api.example.com/b", "GET api.example.com/z"], missing: ["GET api.example.com/old"],
                                  background: ["GET api.example.com/ping"], cut: true))
    }

    func testDiffWithoutBaselineIsNil() {
        XCTAssertNil(ApiCompare.diff([r("/a")], until: nil, baseline: nil, background: []))
    }

    func testBaselineMarksOldRecordingsUncut() {
        let old = StepScreen(requests: [r("/a", ts: 1), r("/late", ts: 9)])
        let new = StepScreen(requests: [r("/a", ts: 1), r("/late", ts: 9)], settledAt: 2)
        let b = ApiCompare.baseline(launch: nil, steps: [("s-1", old), ("s-2", new)], overrides: [:])
        XCTAssertEqual(b.steps["s-1"], StepBaseline(endpoints: ["GET api.example.com/a", "GET api.example.com/late"], cut: false))
        XCTAssertEqual(b.steps["s-2"], StepBaseline(endpoints: ["GET api.example.com/a"], cut: true))
        XCTAssertNil(b.launch)
    }
}

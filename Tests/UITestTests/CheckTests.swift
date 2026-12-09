import XCTest
@testable import UITest

final class CheckTests: XCTestCase {
    let f = Rect(x: 100, y: 200, w: 300, h: 68)

    func node(_ label: String?, _ frame: Rect, id: String? = nil) -> AXNode {
        AXNode(label: label, value: nil, identifier: id, traits: 1, frame: frame)
    }
    func snap(_ nodes: [AXNode], focus: Rect? = nil) -> AXSnapshot { AXSnapshot(nodes: nodes, focus: focus) }
    func check(_ kind: CheckKind, element: StepTarget? = nil, onFocus: Bool = false, text: String? = nil,
               api: String? = nil, event: String? = nil, params: [String: String]? = nil) -> Check {
        Check(id: "c-00000001", kind: kind, element: element, onFocus: onFocus, text: text, api: api,
              event: event, params: params)
    }
    func eval(_ c: Check, _ s: AXSnapshot? = nil, requests: [RunRequest] = [], events: [RunEvent] = []) -> CheckResult {
        CheckEval.evaluate(c, snapshot: s, requests: requests, events: events)
    }

    func testTextCheckReportsChangedText() {
        let r = eval(check(.textIs, element: StepTarget(frame: f), text: "Watch Now"), snap([node("Play", f)]))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.expected, "\"Watch Now\"")
        XCTAssertEqual(r.actual, "\"Play\"")
    }

    func testTextCheckIgnoresFarNodes() {
        let far = Rect(x: f.x + 40, y: f.y, w: f.w, h: f.h)
        let r = eval(check(.textIs, element: StepTarget(frame: f), text: "Play"), snap([node("Play", far)]))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.actual, "Couldn't find this element on screen")
    }

    func testTextCheckNoSnapshot() {
        let r = eval(check(.visible, element: StepTarget(frame: f)))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.actual, "Couldn't read the screen")
    }

    func testTextCheckOnFocusReadsFocusedNode() {
        let moved = Rect(x: 600, y: 400, w: 200, h: 200)
        let s = snap([node("Movies", moved), node("Other", f)], focus: moved)
        let r = eval(check(.textIs, element: StepTarget(frame: f), onFocus: true, text: "Movies"), s)
        XCTAssertTrue(r.passed)
        XCTAssertEqual(r.actual, "\"Movies\"")
    }

    func testTextCheckByIdentifier() {
        let s = snap([node("A", f), node("B", Rect(x: 0, y: 0, w: 10, h: 10), id: "title")])
        let r = eval(check(.textIs, element: StepTarget(identifier: "title", frame: f), text: "B"), s)
        XCTAssertTrue(r.passed)
    }

    func testTextContains() {
        let s = snap([node("Watch Now", f)])
        XCTAssertTrue(eval(check(.textContains, element: StepTarget(frame: f), text: "Now"), s).passed)
        XCTAssertFalse(eval(check(.textContains, element: StepTarget(frame: f), text: "Later"), s).passed)
    }

    func testVisibleNeedsNonEmptyFrame() {
        let flat = Rect(x: 100, y: 200, w: 0, h: 68)
        let r = eval(check(.visible, element: StepTarget(label: "Play", frame: f)), snap([node("Play", flat)]))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.expected, "Shows \"Play\"")
        XCTAssertEqual(r.actual, "Not visible")
        XCTAssertTrue(eval(check(.visible, element: StepTarget(label: "Play", frame: f)), snap([node("Play", f)])).passed)
    }

    func testFocusIsMismatch() {
        let r = eval(check(.focusIs, element: StepTarget(label: "Watch Now", frame: f)),
                     snap([node("Play", f)], focus: f))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.expected, "\"Watch Now\"")
        XCTAssertEqual(r.actual, "\"Play\"")
        let none = eval(check(.focusIs, element: StepTarget(label: "Watch Now", frame: f)), snap([node("Play", f)]))
        XCTAssertEqual(none.actual, "Nothing is focused")
    }

    func testApiCalledMatchesOpOrPath() {
        let reqs = [RunRequest(method: "POST", path: "/graphql", op: "GetHome"),
                    RunRequest(method: "GET", path: "/v2/home/rails")]
        XCTAssertTrue(eval(check(.apiCalled, api: "GetHome"), requests: reqs).passed)
        XCTAssertTrue(eval(check(.apiCalled, api: "home/rails"), requests: reqs).passed)
        let miss = eval(check(.apiCalled, api: "nope"), requests: [RunRequest(method: "GET", path: "/v2/x")])
        XCTAssertFalse(miss.passed)
        XCTAssertEqual(miss.expected, "nope")
        XCTAssertEqual(miss.actual, "GET /v2/x")
        XCTAssertEqual(eval(check(.apiCalled, api: "nope")).actual, "No requests")
    }

    func testNoApiErrors() {
        let r500 = eval(check(.noApiErrors), requests: [RunRequest(method: "GET", path: "/v2/x", status: 500)])
        XCTAssertFalse(r500.passed)
        XCTAssertEqual(r500.actual, "GET /v2/x 500")
        let timeout = eval(check(.noApiErrors), requests: [RunRequest(method: "GET", path: "/v2/x", error: "timeout")])
        XCTAssertFalse(timeout.passed)
        XCTAssertEqual(timeout.actual, "GET /v2/x timeout")
        let ok = eval(check(.noApiErrors), requests: [RunRequest(method: "GET", path: "/v2/x", status: 200)])
        XCTAssertTrue(ok.passed)
        XCTAssertEqual(ok.actual, "None")
    }

    func testEventSentParamsSubset() {
        let ev = [RunEvent(name: "select_content", params: ["type": "movie", "id": "7"])]
        XCTAssertTrue(eval(check(.eventSent, event: "select_content", params: ["type": "movie"]), events: ev).passed)
        let r = eval(check(.eventSent, event: "select_content", params: ["type": "series"]), events: ev)
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.expected, "select_content (type=series)")
        XCTAssertEqual(r.actual, "select_content (id=7, type=movie)")
        XCTAssertEqual(eval(check(.eventSent, event: "other"), events: ev).actual, "No such event")
    }

    func testDescribe() {
        let el = StepTarget(label: "Play", frame: f)
        XCTAssertEqual(check(.textIs, text: "X").describe, "Text is \"X\"")
        XCTAssertEqual(check(.textContains, text: "X").describe, "Text contains \"X\"")
        XCTAssertEqual(check(.visible, element: el).describe, "Shows \"Play\"")
        XCTAssertEqual(check(.focusIs, element: el).describe, "Focus is on \"Play\"")
        XCTAssertEqual(check(.apiCalled, api: "GetHome").describe, "Calls API GetHome")
        XCTAssertEqual(check(.noApiErrors).describe, "No API errors")
        XCTAssertEqual(check(.eventSent, event: "e", params: ["b": "2", "a": "1"]).describe, "Sends event e (a=1, b=2)")
        XCTAssertEqual(check(.eventSent, event: "e").describe, "Sends event e")
        XCTAssertEqual(check(.apiMatchesRecording).describe, "APIs match the recording")
    }

    func testCheckRoundTrip() throws {
        let c = check(.textIs, element: StepTarget(label: "Play", frame: f), onFocus: true, text: "X")
        XCTAssertEqual(try JSONDecoder().decode(Check.self, from: JSONEncoder().encode(c)), c)
    }

    func testDecodesStepWithoutChecks() throws {
        let json = #"{"id":"s1","action":{"press":"select"},"screenshot":false,"ts":1}"#
        XCTAssertEqual(try JSONDecoder().decode(Step.self, from: Data(json.utf8)).checks, [])
    }

    func testDecodesStepWithoutScreen() throws {
        let json = #"{"id":"s-1","action":{"press":"select"},"screenshot":true,"ts":1}"#
        let step = try JSONDecoder().decode(Step.self, from: Data(json.utf8))
        XCTAssertFalse(step.screen)
    }

    func testStepScreenEncodesMissingSnapshotAsNull() throws {
        let data = try JSONEncoder().encode(StepScreen(requests: [RunRequest(path: "/a")]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(json["snapshot"] is NSNull)
        XCTAssertTrue(json["focused"] is NSNull)
        XCTAssertEqual(try JSONDecoder().decode(StepScreen.self, from: data).requests.first?.path, "/a")
    }

    func testDecodesRunStepWithoutChecks() throws {
        let json = #"{"stepId":"s1","status":"passed","settled":true,"screenshot":false,"requests":[],"events":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(RunStep.self, from: Data(json.utf8)).checks, [])
    }

    func testSettingsValidation() {
        XCTAssertNil(TestSettings().validationError)
        XCTAssertEqual(TestSettings(stepTimeout: 0).validationError, "Wait for the screen to settle per step must be between 1–120 seconds")
        XCTAssertEqual(TestSettings(quiet: 9).validationError, "Stillness needed to count as settled must be between 0.1–5 seconds")
        XCTAssertNotNil(TestSettings(quiet: .nan).validationError)
    }

    func testSettleSettingsValidation() {
        XCTAssertEqual(TestSettings(stableFor: 0.05).validationError, "Time the screen must stay unchanged must be between 0.1–2 seconds")
        XCTAssertEqual(TestSettings(idleHorizon: 6).validationError, "Look-ahead for app timers must be between 0.5–5 seconds")
        XCTAssertNotNil(TestSettings(stableFor: .nan).validationError)
        XCTAssertNil(TestSettings(stableFor: 2, idleHorizon: 0.5).validationError)
    }

    func testOldStepScreenDecodesWithoutSettledAt() throws {
        let old = try JSONDecoder().decode(StepScreen.self, from: Data(#"{"snapshot":null,"focused":null,"requests":[],"events":[]}"#.utf8))
        XCTAssertNil(old.settledAt)
        let screen = StepScreen(settledAt: 3.5)
        XCTAssertEqual(try JSONDecoder().decode(StepScreen.self, from: JSONEncoder().encode(screen)), screen)
    }

    private func api(_ path: String) -> RunRequest { RunRequest(method: "GET", host: "api.example.com", path: path) }

    func testApiMatchesRecordingPassesOnSameSet() {
        let r = CheckEval.evaluate(check(.apiMatchesRecording), snapshot: nil,
                                   requests: [api("/home"), api("/home"), api("/ping")], events: [],
                                   baseline: StepBaseline(endpoints: ["GET api.example.com/home"], cut: true),
                                   background: ["GET api.example.com/ping"])
        XCTAssertTrue(r.passed)
        XCTAssertEqual(r.expected, "Same APIs as the recording")
        XCTAssertEqual(r.actual, "Same APIs")
    }

    func testApiMatchesRecordingListsExtraAndMissing() {
        let r = CheckEval.evaluate(check(.apiMatchesRecording), snapshot: nil, requests: [api("/home"), api("/new")], events: [],
                                   baseline: StepBaseline(endpoints: ["GET api.example.com/home", "GET api.example.com/old"], cut: true))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.actual, "Extra: GET api.example.com/new · Missing: GET api.example.com/old")
    }

    func testApiMatchesRecordingWithoutBaselineFails() {
        let r = CheckEval.evaluate(check(.apiMatchesRecording), snapshot: nil, requests: [api("/home")], events: [], baseline: nil)
        XCTAssertFalse(r.passed)
        XCTAssertTrue(r.actual.hasPrefix("No recording of this step"))
    }
}

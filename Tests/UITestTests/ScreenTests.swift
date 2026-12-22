import XCTest
@testable import UITest

final class ScreenTests: XCTestCase {
    private let frame = Rect(x: 0, y: 0, w: 100, h: 40)

    private func textCheck(_ label: String, _ text: String) -> Check {
        Check(id: "c-00000001", kind: .textIs, element: StepTarget(label: label, frame: frame), text: text)
    }

    private func node(_ label: String, _ r: Rect, id: String? = nil, value: String? = nil) -> AXNode {
        AXNode(label: label, value: value, identifier: id, traits: 0, frame: r)
    }

    private func reason(requests: [RunRequest] = [], edited: Set<String> = [], before: [Check] = [], own: [Check] = [],
                        previous: AXSnapshot? = nil, recorded: AXSnapshot? = nil, frame f: Bool = true,
                        copied: Bool = false) -> ScreenSkipReason? {
        ScreenSkip.reason(stepRequests: requests, editedEndpoints: edited, checksBefore: before, ownChecks: own,
                          previous: previous, recorded: recorded, frame: f, copied: copied)
    }

    func testEditedEndpointSkips() {
        let r = RunRequest(method: "GET", host: "example.com", path: "/home")
        let key = Endpoint.key(method: "GET", host: "example.com", path: "/home", op: nil)
        XCTAssertEqual(reason(requests: [r], edited: [key]), .editedData)
    }

    func testEditedEndpointWithoutMethodSkips() {
        // A request with no method is a GET, as the edited endpoint keys count it.
        let r = RunRequest(method: nil, host: "example.com", path: "/home")
        let key = Endpoint.key(method: "GET", host: "example.com", path: "/home", op: nil)
        XCTAssertEqual(reason(requests: [r], edited: [key]), .editedData)
    }

    func testRenameCheckBeforePressSkips() {
        XCTAssertEqual(reason(before: [textCheck("Profile1", "Profile2")]), .renamed)
        XCTAssertNil(reason(before: [textCheck("Profile1", "Profile1")]))
    }

    func testValuedCheckBeforePressIsNotARename() {
        // The check reads the value of "Price"; the previous screen recorded that same value.
        let prev = AXSnapshot(nodes: [node("Price", frame, value: "100 THB")], focus: nil)
        XCTAssertNil(reason(before: [textCheck("Price", "100 THB")], previous: prev))
    }

    func testCheckBeforePressDifferentFromPreviousScreenSkips() {
        let prev = AXSnapshot(nodes: [node("Price", frame, value: "100 THB")], focus: nil)
        XCTAssertEqual(reason(before: [textCheck("Price", "200 THB")], previous: prev), .renamed)
        let named = AXSnapshot(nodes: [node("Profile1", frame)], focus: nil)
        XCTAssertEqual(reason(before: [textCheck("Profile1", "Profile2")], previous: named), .renamed)
    }

    func testRenameBeforePressSkipsOnlyWhenThisScreenShowedTheOldText() {
        let prev = AXSnapshot(nodes: [node("Profile1", frame)], focus: nil)
        let check = [textCheck("Profile1", "Profile2")]
        // The next screen never showed "Profile1": the rename cannot change it, so it is compared.
        let home = AXSnapshot(nodes: [node("Watch Now", frame)], focus: nil)
        XCTAssertNil(reason(before: check, previous: prev, recorded: home))
        // The next screen showed it (as a label or a value): the rename may change it.
        let header = AXSnapshot(nodes: [node("Profile1", frame)], focus: nil)
        XCTAssertEqual(reason(before: check, previous: prev, recorded: header), .renamed)
        let valued = AXSnapshot(nodes: [node("Account", frame, value: "Profile1")], focus: nil)
        XCTAssertEqual(reason(before: check, previous: prev, recorded: valued), .renamed)
    }

    func testOwnTextCheckDifferentFromRecordingSkips() {
        let snap = AXSnapshot(nodes: [node("Title", frame, value: "Old")], focus: nil)
        XCTAssertEqual(reason(own: [textCheck("Title", "New")], recorded: snap), .renamed)
        XCTAssertNil(reason(own: [textCheck("Title", "Old")], recorded: snap))
    }

    func testNoFrameOrCopiedFrameIsNotPlayed() {
        XCTAssertEqual(reason(frame: false), .notPlayed)
        XCTAssertEqual(reason(copied: true), .notPlayed)
    }

    func testRealApiIsNotASkip() {
        XCTAssertNil(reason(requests: [RunRequest(method: "GET", host: "example.com", path: "/home", served: false)]))
    }

    func testExplainFocusMoved() {
        let poster = Rect(x: 0, y: 0, w: 100, h: 100)
        let watch = Rect(x: 120, y: 0, w: 100, h: 100)
        let before = AXSnapshot(nodes: [node("Poster 1", poster), node("Watch Now", watch)], focus: poster)
        let after = AXSnapshot(nodes: [node("Poster 1", poster), node("Watch Now", watch)], focus: watch)
        let s = ScreenExplain.spot(box: Rect(x: 0, y: 0, w: 220, h: 100), before: before, after: after)
        XCTAssertEqual(s.kind, .focusMoved)
        XCTAssertEqual(s.a, "Poster 1")
        XCTAssertEqual(s.b, "Watch Now")
        XCTAssertNil(s.dx)
    }

    func testExplainMoved() {
        let before = AXSnapshot(nodes: [node("Watch Now", Rect(x: 10, y: 100, w: 80, h: 30))], focus: nil)
        let after = AXSnapshot(nodes: [node("Watch Now", Rect(x: 10, y: 112, w: 80, h: 30))], focus: nil)
        let s = ScreenExplain.spot(box: Rect(x: 0, y: 90, w: 100, h: 60), before: before, after: after)
        XCTAssertEqual(s.kind, .moved)
        XCTAssertEqual(s.a, "Watch Now")
        XCTAssertNil(s.b)
        XCTAssertEqual(s.dx, 0)
        XCTAssertEqual(s.dy, 12)
    }

    func testExplainMissingAndAppeared() {
        let box = Rect(x: 0, y: 0, w: 200, h: 200)
        let with = { (l: String) in AXSnapshot(nodes: [self.node(l, Rect(x: 10, y: 10, w: 80, h: 30))], focus: nil) }
        let none = AXSnapshot(nodes: [], focus: nil)
        let gone = ScreenExplain.spot(box: box, before: with("Profile1"), after: none)
        XCTAssertEqual(gone.kind, .missing)
        XCTAssertEqual(gone.a, "Profile1")
        let new = ScreenExplain.spot(box: box, before: none, after: with("New"))
        XCTAssertEqual(new.kind, .appeared)
        XCTAssertEqual(new.a, "New")
    }

    func testExplainRelabeled() {
        let r = Rect(x: 10, y: 10, w: 80, h: 30)
        let s = ScreenExplain.spot(box: Rect(x: 0, y: 0, w: 200, h: 200),
                                   before: AXSnapshot(nodes: [node("Profile1", r)], focus: nil),
                                   after: AXSnapshot(nodes: [node("Profile2", r)], focus: nil))
        XCTAssertEqual(s.kind, .relabeled)
        XCTAssertEqual(s.a, "Profile1")
        XCTAssertEqual(s.b, "Profile2")
    }

    func testExplainLeavesOutElementsInsideTheVideo() {
        let box = Rect(x: 0, y: 0, w: 400, h: 400), video = Rect(x: 0, y: 0, w: 200, h: 200)
        let snap = { (nodes: [AXNode]) in AXSnapshot(nodes: nodes, focus: nil) }
        let kind = { (before: [AXNode], after: [AXNode]) in
            ScreenExplain.spot(box: box, before: snap(before), after: snap(after), leaveOut: [video]).kind
        }
        let subtitle = node("Hello", Rect(x: 10, y: 150, w: 80, h: 30)), next = node("Goodbye", Rect(x: 10, y: 150, w: 80, h: 30))
        let knob = node("Hello", Rect(x: 60, y: 150, w: 80, h: 30))
        XCTAssertEqual(kind([subtitle], [next]), .changed)
        XCTAssertEqual(kind([subtitle], [knob]), .changed)
        XCTAssertEqual(kind([subtitle], []), .changed)
        XCTAssertEqual(kind([], [subtitle]), .changed)

        // One that reaches out of the video, or leaves it, still counts.
        let menu = node("Menu", Rect(x: 100, y: 100, w: 200, h: 50))
        XCTAssertEqual(kind([menu], []), .missing)
        XCTAssertEqual(kind([subtitle], [node("Hello", Rect(x: 10, y: 250, w: 80, h: 30))]), .moved)
    }

    func testExplainFocusAndTheVideo() {
        let a = node("Back 10 seconds", Rect(x: 10, y: 10, w: 50, h: 50)), b = node("Forward 10 seconds", Rect(x: 100, y: 10, w: 50, h: 50))
        let out = node("Episodes", Rect(x: 250, y: 250, w: 50, h: 50))
        let box = Rect(x: 0, y: 0, w: 400, h: 400), video = Rect(x: 0, y: 0, w: 200, h: 200)
        let kind = { (from: AXNode, to: AXNode) in
            ScreenExplain.spot(box: box, before: AXSnapshot(nodes: [a, b, out], focus: from.frame),
                               after: AXSnapshot(nodes: [a, b, out], focus: to.frame), leaveOut: [video])
        }
        XCTAssertEqual(kind(a, b).kind, .changed)
        let left = kind(a, out)
        XCTAssertEqual(left.kind, .focusMoved)
        XCTAssertEqual(left.a, "Back 10 seconds")
        XCTAssertEqual(left.b, "Episodes")
    }

    func testExplainNoNamedElement() {
        let box = Rect(x: 500, y: 500, w: 10, h: 10)
        let snap = AXSnapshot(nodes: [node("Far", Rect(x: 0, y: 0, w: 50, h: 50))], focus: nil)
        XCTAssertEqual(ScreenExplain.spot(box: box, before: snap, after: snap).kind, .changed)
        XCTAssertEqual(ScreenExplain.spot(box: box, before: nil, after: nil).kind, .changed)
    }
}

import XCTest
import UITest

final class ElementSettleTests: XCTestCase {
    private let bar = Rect(x: 0, y: 900, w: 1000, h: 20)

    private func node(_ label: String?, id: String? = nil, value: String? = nil, x: Double = 0, y: Double = 0) -> AXNode {
        AXNode(label: label, value: value, identifier: id, traits: 0, frame: Rect(x: x, y: y, w: 100, h: 50))
    }

    private func screen(_ nodes: [AXNode], focus: Rect? = nil) -> AXSnapshot { AXSnapshot(nodes: nodes, focus: focus) }

    func testPositionsAndTimesDoNotCount() {
        let a = screen([node("Pause", id: "pause"), node("0:12", value: "1%", x: 100), node("3 min left", x: 300)])
        let b = screen([node("Pause", id: "pause"), node("0:13", value: "2%", x: 140), node("2 min left", x: 300)])
        XCTAssertTrue(ElementSettle.same(a, a))
        XCTAssertTrue(ElementSettle.same(a, b))
        XCTAssertTrue(ElementSettle.same(screen([]), screen([])))
    }

    func testAnotherElementCounts() {
        let a = screen([node("Pause", id: "pause"), node("Episode 1")])
        for (what, nodes) in [("label", [node("Play", id: "pause"), node("Episode 1")]),
                              ("number in a label", [node("Pause", id: "pause"), node("Episode 2")]),
                              ("label gone", [node(nil, id: "pause"), node("Episode 1")]),
                              ("identifier", [node("Pause", id: "stop"), node("Episode 1")]),
                              ("fewer", [node("Pause", id: "pause")]),
                              ("more", a.nodes + [node("Skip intro")])] {
            XCTAssertFalse(ElementSettle.same(a, screen(nodes)), what)
            XCTAssertFalse(ElementSettle.same(screen(nodes), a), what)
        }
    }

    func testAnotherFocusCounts() {
        let nodes = [node("Play", x: 0), node("Play", x: 200), node(nil, x: 400), node(nil, x: 600)]
        for (from, to) in [(0, 1), (0, 2), (2, 3)] {
            XCTAssertFalse(ElementSettle.same(screen(nodes, focus: nodes[from].frame), screen(nodes, focus: nodes[to].frame)),
                           "\(from) to \(to)")
        }
        XCTAssertFalse(ElementSettle.same(screen(nodes), screen(nodes, focus: nodes[0].frame)))
        XCTAssertFalse(ElementSettle.same(screen(nodes, focus: nodes[0].frame), screen(nodes)))
    }

    /// The focused knob of a progress bar moves while the video plays, with the time beside it or without any text.
    func testAFocusedElementMayMove() {
        for label in ["0:12", nil] {
            let a = node(label, x: 100), b = node(label == nil ? nil : "0:13", x: 140)
            XCTAssertTrue(ElementSettle.same(screen([node("Pause"), a], focus: a.frame), screen([node("Pause"), b], focus: b.frame)))
        }
        // A focus frame no element has.
        XCTAssertTrue(ElementSettle.same(screen([], focus: bar), screen([], focus: Rect(x: 40, y: 900, w: 1000, h: 20))))
    }
}

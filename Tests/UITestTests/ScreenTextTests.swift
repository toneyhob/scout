import XCTest
@testable import UITest

final class ScreenTextTests: XCTestCase {
    func node(_ label: String?, value: String? = nil, id: String? = nil, traits: UInt64 = 64,
              x: Double = 100, y: Double = 100, w: Double = 200, h: Double = 40) -> AXNode {
        AXNode(label: label, value: value, identifier: id, traits: traits, frame: Rect(x: x, y: y, w: w, h: h))
    }

    func list(_ nodes: [AXNode], focus: Rect? = nil) -> [ScreenElement] {
        ScreenText.elements(AXSnapshot(nodes: nodes, focus: focus)).items
    }

    func testReadingOrderByRowsThenColumns() {
        let nodes = [node("Below", x: 0, y: 300), node("Right", x: 500, y: 100), node("Left", x: 100, y: 108)]
        XCTAssertEqual(list(nodes).map(\.text), ["Left", "Right", "Below"])
    }

    /// SwiftUI labels `Image("name")`: a picture behind everything is no row.
    func testFullScreenImageDoesNotTakeInTheRows() {
        let image = node("Background", traits: 4, x: 0, y: 0, w: 1920, h: 1080)
        let title = node("Title", x: 900, y: 60, h: 60)
        let cards = [node("A2", x: 600, y: 200, h: 340), node("A1", x: 100, y: 200, h: 340),
                     node("B2", x: 500, y: 600, h: 340), node("B1", x: 50, y: 600, h: 340)]
        XCTAssertEqual(list([image, title] + cards).map(\.text), ["Background", "Title", "A1", "A2", "B1", "B2"])
        XCTAssertEqual(list([image, image, node("Shade", x: 0, y: 0, w: 1920, h: 1080)] + cards).map(\.text),
                       ["Background", "Shade", "A1", "A2", "B1", "B2"])
    }

    func testSkipsEmptyAndOffScreen() {
        let nodes = [node(nil), node("  ", value: "\n"), node(nil, id: "unfocused", y: 200),
                     node("No width", w: 0), node("No height", h: 0),
                     node("Left of", x: -200), node("Right of", x: 1920),
                     node("Above", y: -40), node("Under", y: 1080),
                     node("Partly", x: -100)]
        XCTAssertEqual(list(nodes).map(\.text), ["Partly"])
        let small = ScreenText.elements(AXSnapshot(nodes: [node("Out", x: 800)], focus: nil), width: 640, height: 480)
        XCTAssertEqual(small.items, [])
    }

    func testFocusedWithoutTextNeedsIdentifier() {
        let frame = Rect(x: 100, y: 100, w: 200, h: 40)
        let shown = list([node(nil, id: "card")], focus: frame)
        XCTAssertEqual(shown.map(\.text), [""])
        XCTAssertEqual(shown.map(\.focused), [true])
        XCTAssertEqual(list([node(nil)], focus: frame), [])
    }

    func testFocusedIsTheOneTheFocusResolvesTo() {
        let frame = Rect(x: 100, y: 100, w: 200, h: 40)
        let nodes = [node("Open", id: "first"), node("Open", id: "second", x: 400), node("Open ", id: "first")]
        XCTAssertEqual(list(nodes, focus: frame).map(\.focused), [true, false, false])
        let snapshot = AXSnapshot(nodes: nodes, focus: frame)
        XCTAssertEqual(ScreenText.focus(snapshot), StepTarget(identifier: "first", label: "Open", frame: frame))
    }

    func testKindsAndSelected() {
        let traits: [UInt64] = [0x10000 | 1, 1 | 4, 4 | 64, 64, 0, 1 | 8]
        let shown = list(traits.enumerated().map { node("n\($0.offset)", traits: $0.element, y: Double($0.offset) * 100) })
        XCTAssertEqual(shown.map(\.kind), ["header", "button", "image", "text", "other", "button"])
        XCTAssertEqual(shown.map(\.selected), [false, false, false, false, false, true])
    }

    func testLabelAndValue() {
        let shown = list([node("Volume", value: "50", id: "volume", y: 0), node("Same", value: "Same", y: 100),
                          node(nil, value: "Only value", id: "", y: 200), node("Plain", value: " ", y: 300)])
        XCTAssertEqual(shown.map(\.text), ["Volume", "Same", "Only value", "Plain"])
        XCTAssertEqual(shown.map(\.value), ["50", nil, nil, nil])
        XCTAssertEqual(shown.map(\.identifier), ["volume", nil, nil, nil])
        XCTAssertEqual(shown[0].element,
                       StepTarget(identifier: "volume", label: "Volume", frame: Rect(x: 100, y: 0, w: 200, h: 40)))
        XCTAssertEqual(shown[2].element, StepTarget(frame: Rect(x: 100, y: 200, w: 200, h: 40)))
    }

    func testDuplicateOnce() {
        let nodes = [node("Title"), node("Title"), node("Title", id: "other"), node("Title", x: 400)]
        XCTAssertEqual(list(nodes).count, 3)
    }

    func testLimitKeepsFocused() {
        let nodes = (0..<250).map { node("Item \($0)", x: Double($0 % 10) * 150, y: Double($0 / 10) * 40, w: 140, h: 30) }
        let out = ScreenText.elements(AXSnapshot(nodes: nodes, focus: nodes[249].frame))
        XCTAssertEqual(out.items.count, 200)
        XCTAssertEqual(out.left, 50)
        XCTAssertEqual(out.items.filter(\.focused).map(\.text), ["Item 249"])
        XCTAssertEqual(out.items.last?.text, "Item 249")
        XCTAssertEqual(out.items[198].text, "Item 198")
    }

    let card = Rect(x: 600, y: 400, w: 200, h: 340)
    let poster = Rect(x: 600, y: 400, w: 200, h: 200)

    func testFocusedCardWithLabelInside() {
        let nodes = [node("Caption", id: "caption", traits: 64, x: 650, y: 616, w: 99), node("Next", x: 900, y: 616)]
        let shown = list(nodes, focus: card)
        XCTAssertEqual(shown.map(\.focused), [true, false])
        XCTAssertEqual(shown[0].kind, "text")
        XCTAssertEqual(shown[0].element, StepTarget(identifier: "caption", label: "Caption", frame: card))
    }

    func testFocusedCardWithLabelBelow() {
        let caption = node("Caption", x: 650, y: 616, w: 99)
        let shown = list([caption, caption], focus: poster)
        XCTAssertEqual(shown.map(\.focused), [true])
        XCTAssertEqual(shown.map(\.element), [StepTarget(label: "Caption", frame: poster)])
    }

    func testTwoCardsWithSameLabelMarksTheFocusedOne() {
        let nodes = [node("Caption", x: 350, y: 616, w: 99), node("Caption", x: 650, y: 616, w: 99)]
        let shown = list(nodes, focus: poster)
        XCTAssertEqual(shown.map(\.focused), [false, true])
        XCTAssertEqual(shown[0].element.frame, nodes[0].frame)
        XCTAssertEqual(shown[1].element.frame, poster)
    }

    func testFocusWithoutListedSourceIsAdded() {
        let low = Rect(x: 600, y: 870, w: 200, h: 200)
        let nodes = [node("Left", x: 100, y: 880), node("Off screen", x: 650, y: 1090, w: 99),
                     node("Right", x: 900, y: 880), node("Top", y: 0)]
        let shown = list(nodes, focus: low)
        XCTAssertEqual(shown.map(\.text), ["Top", "Left", "Off screen", "Right"])
        XCTAssertEqual(shown.map(\.focused), [false, false, true, false])
        XCTAssertEqual(shown[2].kind, "other")
        XCTAssertEqual(shown[2].element, StepTarget(label: "Off screen", frame: low))
    }

    func testNoFocus() {
        let snapshot = AXSnapshot(nodes: [node("Title")], focus: nil)
        XCTAssertNil(ScreenText.focus(snapshot))
        let out = ScreenText.elements(snapshot)
        XCTAssertEqual(out.items.map(\.focused), [false])
        XCTAssertEqual(out.left, 0)
    }
}

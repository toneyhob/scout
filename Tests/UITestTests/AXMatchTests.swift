import XCTest
@testable import UITest

final class AXMatchTests: XCTestCase {
    let home = [AXNode(label: "Watch Now", value: nil, identifier: nil, traits: 1, frame: Rect(x: 140, y: 680, w: 300, h: 68)),
                AXNode(label: "ic_add", value: nil, identifier: nil, traits: 1, frame: Rect(x: 452, y: 680, w: 68, h: 68))]
    let profiles = [AXNode(label: nil, value: nil, identifier: nil, traits: 1, frame: Rect(x: 606, y: 396, w: 204, h: 204)),
                    AXNode(label: "Profile1", value: nil, identifier: nil, traits: 64, frame: Rect(x: 658, y: 616, w: 99, h: 46)),
                    AXNode(label: "ic_edit", value: nil, identifier: nil, traits: 1, frame: Rect(x: 696, y: 694, w: 24, h: 24)),
                    AXNode(label: "abc", value: nil, identifier: nil, traits: 64, frame: Rect(x: 936, y: 612, w: 50, h: 46))]

    func step(_ key: RemoteKey, label: String?, target: Bool = true) -> Step {
        Step(id: "s1", action: .press(key),
             target: target ? StepTarget(label: label, frame: Rect(x: 606, y: 396, w: 204, h: 338)) : nil)
    }

    func testExactFrameMatchUsesThatLabel() {
        XCTAssertEqual(AXMatch.target(forFocus: Rect(x: 140, y: 680, w: 300, h: 68), in: home).label, "Watch Now")
    }

    func testContainedLabelTopMostWins() {
        XCTAssertEqual(AXMatch.target(forFocus: Rect(x: 606, y: 396, w: 204, h: 338), in: profiles).label, "Profile1")
    }

    /// A menu button drawn a little larger than its focus frame, over a banner whose text sits higher inside that frame.
    private let menu = [AXNode(label: "Home", value: nil, identifier: nil, traits: 1, frame: Rect(x: 0, y: 339.5, w: 268, h: 65)),
                        AXNode(label: "Romance", value: nil, identifier: nil, traits: 64, frame: Rect(x: 140, y: 332, w: 63.5, h: 33))]
    private let menuFocus = Rect(x: 12, y: 340, w: 256, h: 64)

    func testElementThatFillsTheFrameBeatsTextBehindIt() {
        XCTAssertEqual(AXMatch.target(forFocus: menuFocus, in: menu).label, "Home")
        XCTAssertEqual(AXMatch.target(forFocus: menuFocus, in: menu.reversed()).label, "Home")
    }

    func testRecordedNameFromBehindTheElementIsCorrected() {
        let old = StepTarget(label: "Romance", frame: menuFocus)
        XCTAssertEqual(old.corrected(by: AXSnapshot(nodes: menu, focus: menuFocus)), StepTarget(label: "Home", frame: menuFocus))
    }

    func testOtherRecordedNamesAreKept() {
        let screen = AXSnapshot(nodes: menu, focus: menuFocus)
        for t in [StepTarget(label: "Home", frame: menuFocus),
                  // Not on the recorded screen: it changed between the press and the snapshot.
                  StepTarget(label: "Start", frame: menuFocus),
                  StepTarget(identifier: "home", label: "Romance", frame: menuFocus),
                  StepTarget(frame: menuFocus),
                  // Another place on the screen.
                  StepTarget(label: "Romance", frame: Rect(x: 140, y: 332, w: 63.5, h: 33))] {
            XCTAssertEqual(t.corrected(by: screen), t)
        }
        let old = StepTarget(label: "Romance", frame: menuFocus)
        XCTAssertEqual(old.corrected(by: nil), old)
    }

    func testLabelJustBelowFrame() {
        XCTAssertEqual(AXMatch.target(forFocus: Rect(x: 606, y: 396, w: 204, h: 204), in: profiles).label, "Profile1")
    }

    func testLabelBeyondReachIsIgnored() {
        let far = [AXNode(label: "Far", value: nil, identifier: nil, traits: 1, frame: Rect(x: 606, y: 700, w: 99, h: 46))]
        XCTAssertNil(AXMatch.target(forFocus: Rect(x: 606, y: 396, w: 204, h: 204), in: far).label)
    }

    func testNoLabelKeepsFrameOnly() {
        let t = AXMatch.target(forFocus: Rect(x: 1500, y: 900, w: 200, h: 300), in: profiles)
        XCTAssertNil(t.label)
        XCTAssertEqual(t.frame, Rect(x: 1500, y: 900, w: 200, h: 300))
    }

    func testVisibleTextBeatsAssetNameOnAvatarCard() {
        let nodes = [AXNode(label: "img_avatar_placeholder", value: nil, identifier: nil, traits: 1, frame: Rect(x: 860, y: 395.5, w: 200, h: 200)),
                     AXNode(label: "abc", value: nil, identifier: nil, traits: 64, frame: Rect(x: 935.5, y: 611.5, w: 49.5, h: 46))]
        let t = AXMatch.target(forFocus: Rect(x: 860, y: 395.5, w: 200, h: 200), in: nodes)
        XCTAssertEqual(t.label, "abc")
        XCTAssertEqual(t.frame, Rect(x: 860, y: 395.5, w: 200, h: 200))
    }

    func testAddProfileCardUsesVisibleLabel() {
        let nodes = [AXNode(label: "ic_add", value: nil, identifier: nil, traits: 1, frame: Rect(x: 1110, y: 395.5, w: 204, h: 204)),
                     AXNode(label: "Add Profile", value: nil, identifier: nil, traits: 64, frame: Rect(x: 1139.5, y: 615.5, w: 145, h: 46))]
        XCTAssertEqual(AXMatch.target(forFocus: Rect(x: 1110, y: 395.5, w: 204, h: 204), in: nodes).label, "Add Profile")
    }

    func testAssetLabelIsTheFallback() {
        let nodes = [AXNode(label: "ic_add", value: nil, identifier: nil, traits: 1, frame: Rect(x: 1110, y: 395.5, w: 204, h: 204))]
        XCTAssertEqual(AXMatch.target(forFocus: Rect(x: 1110, y: 395.5, w: 204, h: 204), in: nodes).label, "ic_add")
    }

    func testIdentifierIsCarried() {
        let f = Rect(x: 10, y: 10, w: 100, h: 50)
        let nodes = [AXNode(label: nil, value: nil, identifier: "home.watch", traits: 1, frame: f)]
        XCTAssertEqual(AXMatch.target(forFocus: f, in: nodes).identifier, "home.watch")
    }

    func testStepJSONShape() throws {
        let s = Step(id: "s1", action: .press(.select))
        let data = try JSONEncoder().encode(s)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"press\":\"select\""))
        XCTAssertEqual(try JSONDecoder().decode(Step.self, from: data), s)
    }

    func testSameElementByIdentifierThenLabelThenFrame() {
        let f = Rect(x: 0, y: 0, w: 100, h: 50)
        XCTAssertTrue(StepTarget(identifier: "a", label: "X", frame: f).sameElement(as: StepTarget(identifier: "a", label: "Y", frame: f)))
        XCTAssertFalse(StepTarget(identifier: "a", frame: f).sameElement(as: StepTarget(identifier: "b", frame: f)))
        XCTAssertTrue(StepTarget(label: "Watch Now", frame: f).sameElement(as: StepTarget(label: "Watch Now", frame: Rect(x: 500, y: 0, w: 100, h: 50))))
        XCTAssertFalse(StepTarget(label: "Watch Now", frame: f).sameElement(as: StepTarget(label: "Play", frame: f)))
        XCTAssertTrue(StepTarget(frame: f).sameElement(as: StepTarget(frame: Rect(x: 3, y: 3, w: 100, h: 50))))
        XCTAssertFalse(StepTarget(frame: f).sameElement(as: StepTarget(frame: Rect(x: 10, y: 0, w: 100, h: 50))))
    }

    func testDescribeFormats() {
        let f = Rect(x: 362.4, y: 594, w: 244, h: 360)
        XCTAssertEqual(AXMatch.describe(Step(id: "s", action: .press(.down), target: StepTarget(label: "เตือนฉัน", frame: f))), "\"เตือนฉัน\" → down")
        XCTAssertEqual(AXMatch.describe(Step(id: "s", action: .press(.select), target: StepTarget(identifier: "play", frame: f))), "#play → select")
        XCTAssertEqual(AXMatch.describe(Step(id: "s", action: .press(.left), target: StepTarget(frame: f))), "(362, 594) → left")
        XCTAssertEqual(AXMatch.describe(Step(id: "s", action: .press(.menu))), "menu")
    }
}

import XCTest
@testable import Host

final class XcodebuildSpawnerTests: XCTestCase {
    /// Without a path xcodebuild leaves a new folder in the Mac's temporary folder on every start.
    func testResultsStayNextToTheLog() {
        let args = XcodebuildSpawner.arguments(xctestrun: URL(fileURLWithPath: "/d/runs/U.xctestrun"), udid: "U",
                                               log: URL(fileURLWithPath: "/d/logs/U.log"))
        XCTAssertEqual(args, ["xcodebuild", "test-without-building", "-xctestrun", "/d/runs/U.xctestrun",
                              "-destination", "id=U", "-derivedDataPath", "/d/logs/U"])
    }
}

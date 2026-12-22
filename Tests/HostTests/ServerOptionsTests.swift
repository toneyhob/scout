import XCTest
@testable import Host

final class ServerOptionsTests: XCTestCase {
    func testTheDriverIsKeptWithTheTests() {
        var opt = ServerOptions()
        XCTAssertEqual(opt.driverCache, TestStore.defaultRoot.appendingPathComponent("driver"))
        opt.testRoot = URL(fileURLWithPath: "/tmp/elsewhere")
        XCTAssertEqual(opt.driverCache.path, "/tmp/elsewhere/driver")
    }

    func testTestRootTakesTheFolderAfterIt() {
        var opt = ServerOptions()
        XCTAssertTrue(opt.readTestRoot(["run", "--test-root", "/tmp/elsewhere", "--no-open"]))
        XCTAssertEqual(opt.testRoot.path, "/tmp/elsewhere")
    }

    func testWithoutTheOptionTheUsersOwnFolderIsUsed() {
        var opt = ServerOptions()
        XCTAssertTrue(opt.readTestRoot(["run", "--no-open"]))
        XCTAssertEqual(opt.testRoot, TestStore.defaultRoot)
    }

    /// Going on would use the user's own tests.
    func testTestRootWithoutAFolderAfterItIsRefused() {
        for args in [["--test-root"], ["--test-root", "--no-open"], ["--test-root", ""], ["--test-root=/tmp/elsewhere"], ["--test-root="]] {
            var opt = ServerOptions()
            XCTAssertFalse(opt.readTestRoot(["run"] + args), "\(args)")
            XCTAssertEqual(opt.testRoot, TestStore.defaultRoot)
        }
    }
}

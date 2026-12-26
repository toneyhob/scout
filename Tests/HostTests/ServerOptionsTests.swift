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

    /// Going on would use another port than the one asked for.
    func testInvalidPortIsRefused() {
        XCTAssertEqual(ServerOptions.port(["mcp"]), ServerOptions.defaultPort)
        XCTAssertEqual(ServerOptions.port(["run", "--port", "7421", "--no-open"]), 7421)
        for args in [["--port"], ["--port", "abc"], ["--port", "0"], ["--port", "65536"], ["--port", "-1"], ["--port", "--no-open"], ["--port=7421"]] {
            XCTAssertNil(ServerOptions.port(["run"] + args), "\(args)")
        }
    }
}

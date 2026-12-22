import XCTest
@testable import Host

final class ServerOptionsTests: XCTestCase {
    func testTheDriverIsKeptWithTheTests() {
        var opt = ServerOptions()
        XCTAssertEqual(opt.driverCache, TestStore.defaultRoot.appendingPathComponent("driver"))
        opt.testRoot = URL(fileURLWithPath: "/tmp/elsewhere")
        XCTAssertEqual(opt.driverCache.path, "/tmp/elsewhere/driver")
    }
}

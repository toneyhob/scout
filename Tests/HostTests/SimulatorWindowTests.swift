import XCTest
@testable import Host

final class SimulatorWindowTests: XCTestCase {
    private let udid = "2B149A8F-E40D-4559-AB0E-B087D083E4EA"

    func testXcodeWithDeviceHubOpensTheDeviceThere() {
        let dev = "/Applications/Xcode.app/Contents/Developer"
        let hub = "/Applications/Xcode.app/Contents/Applications/DeviceHub.app"
        let args = Simctl.windowOpenArgs(udid, developerDir: dev, exists: { $0 == hub })
        XCTAssertEqual(args, ["-a", hub, "devices://device/open?id=\(udid)"])
    }

    func testOlderXcodeOpensItsOwnSimulatorApp() {
        let dev = "/Applications/Xcode-26.app/Contents/Developer"
        let sim = dev + "/Applications/Simulator.app"
        let args = Simctl.windowOpenArgs(udid, developerDir: dev, exists: { $0 == sim })
        XCTAssertEqual(args, ["-a", sim, "--args", "-CurrentDeviceUDID", udid])
    }

    func testDeviceHubWinsWhenBothExist() {
        let dev = "/Applications/Xcode.app/Contents/Developer"
        let args = Simctl.windowOpenArgs(udid, developerDir: dev, exists: { _ in true })
        XCTAssertEqual(args.first(where: { $0.hasSuffix(".app") }),
                       "/Applications/Xcode.app/Contents/Applications/DeviceHub.app")
    }

    func testUnknownDeveloperDirFallsBackToSimulatorByName() {
        let args = Simctl.windowOpenArgs(udid, developerDir: nil, exists: { _ in false })
        XCTAssertEqual(args, ["-a", "Simulator", "--args", "-CurrentDeviceUDID", udid])
    }
}

import XCTest
@testable import Host

final class HubTests: XCTestCase {
    private func hello(_ hub: Hub, conn: Int, udid: String, bundleId: String) async {
        let text = #"{"v":1,"udid":"\#(udid)","type":"hello","ts":1,"data":{"bundleId":"\#(bundleId)"}}"#
        await hub.probeMessage(conn, text: text)
    }

    func testSendTargetsNewestConnection() async {
        let hub = Hub(logPath: nil)
        let (old, oldStream) = await hub.probeConnected()
        await hello(hub, conn: old, udid: "U", bundleId: "b")
        let (new, newStream) = await hub.probeConnected()
        await hello(hub, conn: new, udid: "U", bundleId: "b")

        let ok = await hub.send(udid: "U", bundleId: "b", type: "cmd.ping")
        XCTAssertTrue(ok)
        await hub.probeDisconnected(old)
        await hub.probeDisconnected(new)

        var oldGot: [String] = [], newGot: [String] = []
        for await m in oldStream { oldGot.append(m) }
        for await m in newStream { newGot.append(m) }
        XCTAssertTrue(oldGot.isEmpty)
        XCTAssertEqual(newGot.count, 1)
    }

    func testSendFalseWithoutConnectionOrWhenDropped() async {
        let hub = Hub(logPath: nil)
        let none = await hub.send(udid: "U", bundleId: "b", type: "cmd.ping")
        XCTAssertFalse(none)

        let (conn, stream) = await hub.probeConnected()
        await hello(hub, conn: conn, udid: "U", bundleId: "b")
        // The stream keeps the newest 64 commands; filling it makes the next yield report a drop.
        var results: [Bool] = []
        for _ in 0..<70 { results.append(await hub.send(udid: "U", bundleId: "b", type: "cmd.ping")) }
        XCTAssertTrue(results.contains(false))
        _ = stream
    }
}

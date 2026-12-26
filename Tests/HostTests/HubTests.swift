import XCTest
import UITest
import Shared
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

    // MARK: replay signals

    private func msg(_ hub: Hub, _ conn: Int, _ type: String, ts: Double = 1, _ data: String = "{}", udid: String = "U") async {
        await hub.probeMessage(conn, text: #"{"v":1,"udid":"\#(udid)","type":"\#(type)","ts":\#(ts),"data":\#(data)}"#)
    }

    private func connect(_ hub: Hub, extra: String = "") async -> (Int, AsyncStream<String>) {
        let (conn, stream) = await hub.probeConnected()
        await hub.probeMessage(conn, text: #"{"v":1,"udid":"U","type":"hello","ts":1,"data":{"bundleId":"b"\#(extra)}}"#)
        return (conn, stream)
    }

    func testInFlightCountsApiStartsUntilResponse() async {
        let hub = Hub(logPath: nil)
        let (conn, _) = await connect(hub)
        await msg(hub, conn, "net.start", #"{"reqId":"1","url":"https://api.x.com/graphql","host":"api.x.com","path":"/graphql"}"#)
        var n = await hub.inFlight(udid: "U", ignoring: [])
        XCTAssertEqual(n, 1)
        await msg(hub, conn, "net.start", #"{"reqId":"2","url":"https://cdn.x.com/a.jpg","host":"cdn.x.com","path":"/a.jpg"}"#)
        n = await hub.inFlight(udid: "U", ignoring: [])
        XCTAssertEqual(n, 1)
        await msg(hub, conn, "net.response", #"{"reqId":"1","host":"api.x.com","path":"/graphql"}"#)
        n = await hub.inFlight(udid: "U", ignoring: [])
        XCTAssertEqual(n, 0)
    }

    func testInFlightIgnoresPatterns() async {
        let hub = Hub(logPath: nil)
        let (conn, _) = await connect(hub)
        await msg(hub, conn, "net.start", #"{"reqId":"1","url":"https://api.x.com/poll?x=1","host":"api.x.com","path":"/poll"}"#)
        let n = await hub.inFlight(udid: "U", ignoring: ["/poll"])
        XCTAssertEqual(n, 0)
    }

    func testInFlightDroppedWhenProbeDisconnects() async {
        let hub = Hub(logPath: nil)
        let (conn, _) = await connect(hub)
        await msg(hub, conn, "net.start", #"{"reqId":"1","url":"https://api.x.com/g","host":"api.x.com","path":"/g"}"#)
        await hub.probeDisconnected(conn)
        let n = await hub.inFlight(udid: "U", ignoring: [])
        XCTAssertEqual(n, 0)
    }

    func testLastFocusChangeTracksNewest() async {
        let hub = Hub(logPath: nil)
        let (conn, _) = await connect(hub)
        await msg(hub, conn, "focus.changed", ts: 5)
        await msg(hub, conn, "focus.changed", ts: 7)
        let a = await hub.lastFocusChange(udid: "U")
        let b = await hub.lastFocusChange(udid: "other")
        XCTAssertEqual(a, 7)
        XCTAssertNil(b)
    }

    func testAxSnapshotMatchesReqId() async throws {
        let hub = Hub(logPath: nil)
        let (conn, stream) = await connect(hub)
        let task = Task { await hub.axSnapshot(udid: "U", bundleId: "b", timeout: .seconds(5)) }
        var cmd: ScoutMessage?
        for await text in stream {
            cmd = try JSONDecoder().decode(ScoutMessage.self, from: Data(text.utf8))
            break
        }
        XCTAssertEqual(cmd?.type, "cmd.ax.snapshot")
        let reqId = try XCTUnwrap(cmd?.data["reqId"]?.string)
        await msg(hub, conn, "ax.snapshot", #"{"reqId":"wrong","nodes":[],"focus":null}"#)
        await msg(hub, conn, "ax.snapshot", """
            {"reqId":"\(reqId)","nodes":[{"label":"Play","traits":0,"frame":{"x":1,"y":2,"w":3,"h":4}}],"focus":{"x":1,"y":2,"w":3,"h":4}}
            """)
        let snap = await task.value
        XCTAssertEqual(snap?.nodes.first?.label, "Play")
        XCTAssertEqual(snap?.focus, Rect(x: 1, y: 2, w: 3, h: 4))
    }

    func testAxSnapshotTimesOut() async {
        let hub = Hub(logPath: nil)
        let (_, _) = await connect(hub)
        let snap = await hub.axSnapshot(udid: "U", bundleId: "b", timeout: .milliseconds(50))
        XCTAssertNil(snap)
    }

    func testHelloIdleFlag() async {
        let hub = Hub(logPath: nil)
        _ = await connect(hub, extra: #","replay":1,"idle":1"#)
        let p = await hub.replayProbe(udid: "U", bundleId: "b")
        XCTAssertEqual(p?.idle, true)
    }

    func testIdleReportMatchesReqId() async throws {
        let hub = Hub(logPath: nil)
        let (conn, stream) = await connect(hub, extra: #","idle":1"#)
        let task = Task { await hub.idleReport(udid: "U", bundleId: "b", horizon: 1.5, ignoring: ["/poll"], timeout: .seconds(5)) }
        var cmd: ScoutMessage?
        for await text in stream {
            cmd = try JSONDecoder().decode(ScoutMessage.self, from: Data(text.utf8))
            break
        }
        XCTAssertEqual(cmd?.type, "cmd.idle")
        XCTAssertEqual(cmd?.data["horizon"]?.number, 1.5)
        guard case .array(let ignore)? = cmd?.data["ignore"] else { return XCTFail("no ignore list") }
        XCTAssertEqual(ignore.compactMap(\.string), ["/poll"])
        let reqId = try XCTUnwrap(cmd?.data["reqId"]?.string)
        await msg(hub, conn, "idle.report", #"{"reqId":"wrong","timers":9,"animations":0,"loads":0}"#)
        await msg(hub, conn, "idle.report", #"{"reqId":"\#(reqId)","timers":1,"animations":2,"loads":3}"#)
        let r = await task.value
        XCTAssertEqual(r, IdleReport(timers: 1, animations: 2, loads: 3))
    }

    func testIdleReportNilForProbeWithoutIdle() async {
        let hub = Hub(logPath: nil)
        _ = await connect(hub)
        let r = await hub.idleReport(udid: "U", bundleId: "b", horizon: 1.5, ignoring: [], timeout: .seconds(5))
        XCTAssertNil(r)
    }

    func testIdleReportSendFailureIsNoAnswerNotOldProbe() async {
        let hub = Hub(logPath: nil)
        _ = await connect(hub, extra: #","idle":1"#)   // the command stream is gone, so send fails
        let r = await hub.idleReport(udid: "U", bundleId: "b", horizon: 1.5, ignoring: [], timeout: .seconds(5))
        XCTAssertEqual(r, .noAnswer)
    }

    func testIdleReportClampsHugeCounts() async throws {
        let hub = Hub(logPath: nil)
        let (conn, stream) = await connect(hub, extra: #","idle":1"#)
        let task = Task { await hub.idleReport(udid: "U", bundleId: "b", horizon: 1.5, ignoring: [], timeout: .seconds(5)) }
        var cmd: ScoutMessage?
        for await text in stream {
            cmd = try JSONDecoder().decode(ScoutMessage.self, from: Data(text.utf8))
            break
        }
        let reqId = try XCTUnwrap(cmd?.data["reqId"]?.string)
        await msg(hub, conn, "idle.report", #"{"reqId":"\#(reqId)","timers":1e300,"animations":-4,"loads":2}"#)
        let r = await task.value
        XCTAssertEqual(r, IdleReport(timers: Int(Int32.max), animations: 0, loads: 2))
    }

    func testIdleReportTimeoutIsBusy() async {
        let hub = Hub(logPath: nil)
        _ = await connect(hub, extra: #","idle":1"#)
        let r = await hub.idleReport(udid: "U", bundleId: "b", horizon: 1.5, ignoring: [], timeout: .milliseconds(50))
        XCTAssertEqual(r, .noAnswer)
        XCTAssertEqual(r?.isIdle, false)
    }

    func testStepActivityWindow() async {
        let hub = Hub(logPath: nil)
        let (conn, _) = await connect(hub)
        for ts in [1, 2, 3] {
            await msg(hub, conn, "net.response", #"{"method":"POST","host":"api.x.com","path":"/graphql","status":200,"startTs":\#(ts)}"#)
        }
        await msg(hub, conn, "net.response", #"{"method":"GET","host":"cdn.x.com","path":"/a.jpg","status":200,"startTs":2}"#)
        await msg(hub, conn, "analytics.event", ts: 2, #"{"name":"play"}"#)
        await msg(hub, conn, "analytics.event", ts: 3, #"{"name":"later"}"#)
        let a = await hub.stepActivity(udid: "U", from: 2, to: 3)
        XCTAssertEqual(a.requests.count, 1)
        XCTAssertEqual(a.requests.first?.path, "/graphql")
        XCTAssertEqual(a.events, [RunEvent(name: "play")])
    }

    func testStepActivityCarriesStartTs() async {
        let hub = Hub(logPath: nil)
        let (conn, _) = await connect(hub)
        await msg(hub, conn, "net.response", #"{"method":"GET","host":"api.example.com","path":"/a","mime":"application/json","status":200,"startTs":12.5}"#)
        let a = await hub.stepActivity(udid: "U", from: 12, to: 13)
        XCTAssertEqual(a.requests.first?.ts, 12.5)
    }

    func testStepActivityCarriesServed() async {
        let hub = Hub(logPath: nil)
        let (conn, _) = await connect(hub)
        await msg(hub, conn, "net.response", #"{"method":"GET","host":"api.x.com","path":"/a","mime":"application/json","status":200,"startTs":2,"served":true}"#)
        let a = await hub.stepActivity(udid: "U", from: 1, to: 3)
        XCTAssertEqual(a.requests.first?.served, true)
    }

    func testStepActivityEventParams() async {
        let hub = Hub(logPath: nil)
        let (conn, _) = await connect(hub)
        await msg(hub, conn, "analytics.event", ts: 2, #"{"name":"select_content","params":{"id":7,"kind":"movie"}}"#)
        let a = await hub.stepActivity(udid: "U", from: 1, to: 3)
        XCTAssertEqual(a.events, [RunEvent(name: "select_content", params: ["id": "7", "kind": "movie"])])
    }

    func testParamTextFormats() {
        XCTAssertEqual(Hub.paramText(.number(1.0)), "1")
        XCTAssertEqual(Hub.paramText(.number(1.5)), "1.5")
        XCTAssertEqual(Hub.paramText(.number(1234567.0)), "1234567")
        XCTAssertEqual(Hub.paramText(.number(12.3456789)), "12.3456789")
        XCTAssertEqual(Hub.paramText(.bool(true)), "true")
        XCTAssertEqual(Hub.paramText(.null), "null")
        XCTAssertEqual(Hub.paramText(.string("abc")), "abc")
        XCTAssertEqual(Hub.paramText(.array([.number(1), .number(2)])), "[1,2]")
    }

    func testHelloReplayFlag() async {
        let hub = Hub(logPath: nil)
        let (_, _) = await connect(hub, extra: #","replay":1"#)
        let p = await hub.replayProbe(udid: "U", bundleId: "b")
        XCTAssertEqual(p?.replay, true)
        let hub2 = Hub(logPath: nil)
        let (_, _) = await connect(hub2)
        let q = await hub2.replayProbe(udid: "U", bundleId: "b")
        XCTAssertEqual(q?.replay, false)
    }

    func testRunScreensEventEncodesIds() async throws {
        let hub = Hub(logPath: nil)
        let (id, stream) = await hub.addClient()
        var it = stream.makeAsyncIterator()
        _ = await it.next() // the snapshot
        let run = TestRun(id: "r-00000001", testId: "t-00000002", bundleId: "com.example.app", udid: "U", device: "d",
                          osVersion: "1", startedAt: 1, status: .passed, steps: [])
        await hub.runScreens(run)
        let next = await it.next()
        let text = try XCTUnwrap(next)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(json["t"] as? String, "runScreens")
        let screens = try XCTUnwrap(json["screens"] as? [String: String])
        XCTAssertEqual(screens, ["testId": "t-00000002", "bundleId": "com.example.app", "runId": "r-00000001"])
        XCTAssertNil(json["run"])
        await hub.removeClient(id)
    }

    func testHubPushesLive() async throws {
        func json(_ text: String?) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8)) as? [String: Any])
        }
        let hub = Hub(logPath: nil)
        let (id, stream) = await hub.addClient()
        var it = stream.makeAsyncIterator()
        let snapshot = try json(await it.next())
        XCTAssertEqual((snapshot["live"] as? [String: Any])?["status"] as? String, "idle")
        await hub.liveChanged(LiveState(status: .ready, udid: "U", bundleId: "com.example.app", needsOpen: true))
        let push = try json(await it.next())
        XCTAssertEqual(push["t"] as? String, "live")
        let live = try XCTUnwrap(push["live"] as? [String: Any])
        XCTAssertEqual(live["status"] as? String, "ready")
        XCTAssertEqual(live["bundleId"] as? String, "com.example.app")
        XCTAssertEqual(live["needsOpen"] as? Bool, true)
        await hub.removeClient(id)
        // A page opened later learns it from its snapshot; other pushes leave it out.
        let (late, lateStream) = await hub.addClient()
        var lateIt = lateStream.makeAsyncIterator()
        let second = try json(await lateIt.next())
        XCTAssertEqual((second["live"] as? [String: Any])?["status"] as? String, "ready")
        await hub.runChanged(nil)
        let run = try json(await lateIt.next())
        XCTAssertNil(run["live"])
        await hub.removeClient(late)
    }

    // MARK: player

    /// Runs one `playerReading`, answering its command with `samples`.
    private func read(_ hub: Hub, _ conn: Int, _ commands: inout AsyncStream<String>.Iterator,
                      from: Double = 0, to: Double = 100, samples: String = "[]") async throws -> (PlayerWindow, ScoutMessage) {
        let task = Task { await hub.playerReading(udid: "U", bundleId: "b", from: from, to: to) }
        let next = await commands.next()
        let cmd = try JSONDecoder().decode(ScoutMessage.self, from: Data(try XCTUnwrap(next).utf8))
        let reqId = try XCTUnwrap(cmd.data["reqId"]?.string)
        await msg(hub, conn, "player.state", #"{"reqId":"\#(reqId)","samples":\#(samples)}"#)
        var window: PlayerWindow?
        if case .window(let w) = await task.value { window = w }
        return (try XCTUnwrap(window), cmd)
    }

    private func load(_ hub: Hub, _ conn: Int, ts: Double) async {
        await msg(hub, conn, "player.event", ts: ts, #"{"ts":\#(ts),"player":1,"main":true,"kind":"load"}"#)
    }

    private let oneSample = #"[{"ts":10,"player":1,"state":{"status":"playing","position":4,"rate":1,"muted":false,"audioOptions":[],"subtitleOptions":[],"stalls":0,"droppedFrames":0,"players":1}}]"#

    func testReadingAsksAndWaits() async throws {
        let hub = Hub(logPath: nil, playerTimeout: .seconds(5))
        let (conn, stream) = await connect(hub, extra: #","player":1,"pid":7"#)
        var commands = stream.makeAsyncIterator()
        await load(hub, conn, ts: 9)

        let (window, first) = try await read(hub, conn, &commands, from: 8, to: 11, samples: oneSample)
        XCTAssertEqual(first.type, "cmd.player.state")
        XCTAssertNil(first.data["after"])
        XCTAssertEqual(window.samples.map(\.ts), [10])
        XCTAssertEqual(window.state?.position, 4)
        XCTAssertEqual(window.events.map(\.kind), [.load])

        let (_, second) = try await read(hub, conn, &commands, from: 8, to: 11)
        XCTAssertEqual(second.data["after"]?.number, 10)
    }

    func testReadingFailures() async {
        let hub = Hub(logPath: nil, playerTimeout: .milliseconds(50))
        func reading() async -> PlayerReading { await hub.playerReading(udid: "U", bundleId: "b", from: 0, to: 1) }
        guard case .unreadable = await reading() else { return XCTFail("no probe") }
        _ = await connect(hub)
        guard case .outOfDate = await reading() else { return XCTFail("old probe") }
        let (_, stream) = await connect(hub, extra: #","player":1"#)
        guard case .unreadable = await reading() else { return XCTFail("no reply") }
        _ = stream
    }

    private func known(_ hub: Hub, from: Double = 0, to: Double = 100) async -> PlayerWindow? {
        guard case .unreadable(let known) = await hub.playerReading(udid: "U", bundleId: "b", from: from, to: to) else {
            XCTFail("readable")
            return nil
        }
        return known
    }

    /// The app hangs, then is gone: what it had said before is kept.
    func testAnUnansweredReadingHasWhatWasHeard() async throws {
        let hub = Hub(logPath: nil, playerTimeout: .milliseconds(100))
        let (conn, stream) = await connect(hub, extra: #","player":1,"pid":7"#)
        var commands = stream.makeAsyncIterator()
        await load(hub, conn, ts: 9)
        _ = try await read(hub, conn, &commands, samples: oneSample)
        await hub.playerAnswer(udid: "U", name: "example.com/a.m3u8", status: 200, ts: 9.5)

        for gone in [false, true] {
            if gone { await hub.probeDisconnected(conn) }
            let heard = await known(hub, from: 8, to: 11)
            XCTAssertEqual(heard?.events.map(\.kind), [.load, .answer])
            XCTAssertEqual(heard?.state?.position, 4)
            // Only what falls inside the time asked about.
            let later = await known(hub, from: 10.5, to: 11)
            XCTAssertEqual(later?.events, [])
            XCTAssertNil(later?.state)
        }
        _ = stream
    }

    /// The probe only knows the app's stream; the tester's own video is what failed.
    func testAnErrorNamesTheTestersVideo() async throws {
        let hub = Hub(logPath: nil, playerTimeout: .seconds(5))
        let (conn, stream) = await connect(hub, extra: #","player":1,"pid":7"#)
        var commands = stream.makeAsyncIterator()
        await hub.playerAnswer(udid: "U", name: "example.com/a.m3u8", status: 302, other: "example.org/mine.m3u8", ts: 2)
        await hub.playerAnswer(udid: "U", name: "example.com/b.m3u8", status: 404, ts: 3)
        for (ts, name) in [(1, "a"), (20, "a"), (21, "b"), (22, "c")] {
            await msg(hub, conn, "player.event",
                      #"{"ts":\#(ts),"player":1,"main":true,"kind":"error","name":"example.com/\#(name).m3u8"}"#)
        }
        let (window, _) = try await read(hub, conn, &commands)
        XCTAssertEqual(window.events.filter { $0.kind == .error }.map(\.name),
                       ["example.com/a.m3u8", "example.org/mine.m3u8", "example.com/b.m3u8", "example.com/c.m3u8"])
    }

    func testAnUnansweredReadingHasNothingOfAnEarlierProcess() async {
        let hub = Hub(logPath: nil, playerTimeout: .milliseconds(50))
        let nothing = await known(hub)
        XCTAssertNil(nothing)
        let (old, _) = await connect(hub, extra: #","player":1,"pid":7"#)
        await load(hub, old, ts: 2)
        await hub.playerAnswer(udid: "U", name: "example.com/old.m3u8", status: 200, ts: 1)
        let (new, stream) = await connect(hub, extra: #","player":1,"pid":8"#)
        await load(hub, new, ts: 4)
        await load(hub, old, ts: 5)
        var heard = await known(hub)
        XCTAssertEqual(heard?.events.map(\.ts), [4])
        await hub.probeDisconnected(new)
        await hub.probeDisconnected(old)
        heard = await known(hub)
        XCTAssertEqual(heard?.events.map(\.ts), [4])
        _ = stream
    }

    func testNewProcessClearsTheLog() async throws {
        let hub = Hub(logPath: nil, playerTimeout: .seconds(5))
        // With no earlier process, every answer is kept.
        await hub.playerAnswer(udid: "U", name: "example.com/first.m3u8", status: 200, ts: 0.5)
        let (old, oldStream) = await connect(hub, extra: #","player":1,"pid":7"#)
        var commands = oldStream.makeAsyncIterator()
        await load(hub, old, ts: 2)
        var (window, _) = try await read(hub, old, &commands, samples: oneSample)
        XCTAssertEqual(window.events.map(\.ts), [0.5, 2])

        // The same pid again: nothing is lost.
        let (again, againStream) = await connect(hub, extra: #","player":1,"pid":7"#)
        commands = againStream.makeAsyncIterator()
        (window, _) = try await read(hub, again, &commands)
        XCTAssertEqual(window.events.map(\.ts), [0.5, 2])
        XCTAssertEqual(window.samples.map(\.ts), [10])

        // Given to the next launch before its hello. The old process was last heard at 1 (hello and state).
        await hub.playerAnswer(udid: "U", name: "example.com/second.m3u8", status: 404, ts: 3)
        await hub.playerAnswer(udid: "other", name: "example.com/other.m3u8", status: 404, ts: 3)
        let (new, newStream) = await connect(hub, extra: #","player":1,"pid":8"#)
        commands = newStream.makeAsyncIterator()
        await load(hub, new, ts: 4)
        await load(hub, again, ts: 5)   // the old process is no longer listened to
        let cmd: ScoutMessage
        (window, cmd) = try await read(hub, new, &commands)
        XCTAssertEqual(window.events.map(\.ts), [3, 4])
        XCTAssertEqual(window.events.first?.name, "example.com/second.m3u8")
        XCTAssertEqual(window.events.first?.http, 404)
        XCTAssertEqual(window.events.first?.player, 0)
        XCTAssertEqual(window.events.first?.main, false)
        XCTAssertEqual(window.samples, [])
        XCTAssertNil(cmd.data["after"])
    }

    func testAnswersBeforeADisconnectBelongToTheOldProcess() async throws {
        let hub = Hub(logPath: nil, playerTimeout: .seconds(5))
        let (old, _) = await connect(hub, extra: #","player":1,"pid":7"#)
        await hub.playerAnswer(udid: "U", name: "example.com/old.m3u8", status: 200, ts: 3)
        await hub.probeDisconnected(old)
        let later = Date().timeIntervalSince1970 + 1
        await hub.playerAnswer(udid: "U", name: "example.com/new.m3u8", status: 200, ts: later)
        let (new, stream) = await connect(hub, extra: #","player":1,"pid":8"#)
        var commands = stream.makeAsyncIterator()
        let (window, _) = try await read(hub, new, &commands, to: later + 10)
        XCTAssertEqual(window.events.map(\.name), ["example.com/new.m3u8"])
    }
}

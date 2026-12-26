import Foundation
import Shared
import UITest

struct ProbeInfo: Codable, Sendable {
    var conn: Int
    var udid: String
    var bundleId: String
    var appVersion: String
    var appBuild: String
    var osVersion: String
    var pid: Int
    var connectedAt: Double
    var hooks: [String: String]
    /// SIMULATOR_MODEL_IDENTIFIER of the simulator the app runs on, e.g. "AppleTV14,1".
    var device: String = ""
    /// Rows the probe threw away because it could not send fast enough (F-NET-08).
    var dropped: Int = 0
    /// The probe reports in-flight requests and focus changes for replay (hello.replay).
    var replay: Bool = false
    /// The probe answers `cmd.idle` with its pending timers, animations and loads (hello.idle).
    var idle: Bool = false
    /// The probe reports what the app's players do (hello.player == 1).
    var player: Bool = false
}

/// Which run just got its screen results; the Web fetches the run itself.
struct ScreenPush: Encodable, Sendable {
    var testId: String
    var bundleId: String
    var runId: String
}

/// Host → Web push message. Only row metadata is pushed; details are fetched on demand.
struct UIEvent: Encodable {
    var t: String
    var rows: [Row]? = nil
    var probes: [ProbeInfo]? = nil
    var udid: String? = nil
    var events: [AnaEvent]? = nil
    var states: [AnaState]? = nil
    var recording: RecordingState? = nil
    var run: RunProgress? = nil
    var screens: ScreenPush? = nil
    var live: LiveState? = nil

    private enum CodingKeys: String, CodingKey { case t, rows, probes, udid, events, states, recording, run, screens, live }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(t, forKey: .t)
        try c.encodeIfPresent(rows, forKey: .rows)
        try c.encodeIfPresent(probes, forKey: .probes)
        try c.encodeIfPresent(udid, forKey: .udid)
        try c.encodeIfPresent(events, forKey: .events)
        try c.encodeIfPresent(states, forKey: .states)
        // An ended recording is sent as an explicit null.
        if t == "recording" || t == "snapshot" { try c.encode(recording, forKey: .recording) }
        // So is an ended run queue.
        if t == "run" || t == "snapshot" { try c.encode(run, forKey: .run) }
        if t == "runScreens" { try c.encode(screens, forKey: .screens) }
        try c.encodeIfPresent(live, forKey: .live)
    }
}

protocol PlayerSource: Sendable {
    func playerReading(udid: String, bundleId: String, from: Double, to: Double) async -> PlayerReading
}

/// Central state: connected Probes, the network ring buffer, the Firebase timeline and Web clients.
/// Rows and events are pushed to the Web in batches every 100 ms.
actor Hub {
    private var probes: [Int: ProbeInfo] = [:]
    /// Dropped-row counts per app run (udid|bundleId|pid), kept across reconnects.
    private var droppedByRun: [String: Int] = [:]
    private var store = NetStore()
    private var ana = AnaStore()
    private var clients: [Int: AsyncStream<String>.Continuation] = [:]
    /// Outbound command streams of connected probes, by connection.
    private var probeOut: [Int: AsyncStream<String>.Continuation] = [:]
    private var nextConn = 1
    private var pending: [Row] = []
    private var pendingEvents: [AnaEvent] = []
    private var flushScheduled = false
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let log: FileHandle?
    private var recorder: Recorder?
    private var recording: RecordingState?
    private var run: RunProgress?
    private var live = LiveState(status: .idle)
    /// Requests that started but have no response yet, by connection and reqId.
    private var inFlightByConn: [Int: [String: (udid: String, url: String, host: String, path: String)]] = [:]
    private var lastFocus: [String: Double] = [:]
    private var axWaiters: [String: CheckedContinuation<AXSnapshot?, Never>] = [:]
    private var idleWaiters: [String: CheckedContinuation<IdleReport?, Never>] = [:]
    /// What the players of each app did, by udid|bundleId. It belongs to one process of the app.
    private var playerApps: [String: PlayerApp] = [:]
    /// The test server's answers, by udid: it does not know which app asked.
    private var playerAnswers: [String: [PlayerEvent]] = [:]
    /// True when the samples arrived.
    private var playerWaiters: [String: CheckedContinuation<Bool, Never>] = [:]
    private let playerTimeout: Duration

    private struct PlayerApp {
        var pid: Int
        /// When the process last sent anything, or disconnected.
        var heard: Double = -.infinity
        /// Answers up to this time were given to an earlier process.
        var answersAfter: Double = -.infinity
        var log = PlayerLog()
    }

    init(logPath: String?, playerTimeout: Duration = .seconds(1)) {
        self.playerTimeout = playerTimeout
        if let logPath {
            FileManager.default.createFile(atPath: logPath, contents: nil)
            log = FileHandle(forWritingAtPath: logPath)
        } else {
            log = nil
        }
    }

    // MARK: Probe side

    func probeConnected() -> (Int, AsyncStream<String>) {
        let (stream, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let id = nextConn
        nextConn += 1
        probeOut[id] = cont
        return (id, stream)
    }

    /// Sends a command to the newest connection of an app (a reconnecting app briefly has two).
    /// False when the app has no connected probe, or the queue was full and its oldest command was dropped.
    func send(udid: String, bundleId: String, type: String, data: JSONValue = .object([:])) -> Bool {
        guard let conn = probes.filter({ $0.value.udid == udid && $0.value.bundleId == bundleId }).keys.max(),
              let cont = probeOut[conn],
              let json = try? encoder.encode(ScoutMessage(udid: udid, type: type, data: data))
        else { return false }
        if case .enqueued = cont.yield(String(decoding: json, as: UTF8.self)) { return true }
        return false
    }

    func attach(_ r: Recorder) { recorder = r }

    func recordingChanged(_ s: RecordingState?) {
        recording = s
        broadcast(UIEvent(t: "recording", recording: s))
    }

    /// Tells the Web that a run's screen results were written.
    func runScreens(_ run: TestRun) {
        broadcast(UIEvent(t: "runScreens", screens: ScreenPush(testId: run.testId, bundleId: run.bundleId, runId: run.id)))
    }

    func runChanged(_ p: RunProgress?) {
        run = p
        broadcast(UIEvent(t: "run", run: p))
    }

    func liveChanged(_ s: LiveState) {
        live = s
        broadcast(UIEvent(t: "live", live: s))
    }

    func probeDisconnected(_ conn: Int) {
        probeOut.removeValue(forKey: conn)?.finish()
        inFlightByConn.removeValue(forKey: conn)
        guard let info = probes.removeValue(forKey: conn) else { return }
        print("[host] probe disconnected \(info.bundleId) \(info.udid)")
        playerHeard(info, at: Date().timeIntervalSince1970)
        broadcastProbes()
    }

    func probeMessage(_ conn: Int, text: String) async {
        log?.write(Data(text.utf8) + Data("\n".utf8))
        guard let m = try? decoder.decode(ScoutMessage.self, from: Data(text.utf8)) else { return }
        let d = m.data
        if m.type != "hello", let info = probes[conn] { playerHeard(info, at: m.ts) }
        switch m.type {
        case "hello":
            let hooks = d["hooks"]?.stringMap ?? [:]
            var info = ProbeInfo(
                conn: conn, udid: m.udid, bundleId: d["bundleId"]?.string ?? "?",
                appVersion: d["appVersion"]?.string ?? "", appBuild: d["appBuild"]?.string ?? "",
                osVersion: d["osVersion"]?.string ?? "", pid: Int(d["pid"]?.number ?? 0),
                connectedAt: m.ts, hooks: hooks, device: d["device"]?.string ?? "")
            info.replay = d["replay"] != nil
            info.idle = d["idle"] != nil
            info.player = d["player"]?.number == 1
            // A reconnect of the same app run keeps its count.
            info.dropped = droppedByRun[Self.runKey(info)] ?? 0
            probes[conn] = info
            playerHello(info, at: m.ts)
            print("[host] probe hello \(probes[conn]!.bundleId) \(m.udid) pid \(probes[conn]!.pid)")
            broadcastProbes()
            if let recorder { await recorder.probeHello(udid: m.udid, bundleId: info.bundleId, supportsCommands: d["ax"] != nil) }
        case "input.press":
            // Unknown keys or malformed data are ignored; the target is optional.
            guard let recorder, let key = d["key"]?.string.flatMap(RemoteKey.init(rawValue:)) else { break }
            let target = d["target"].flatMap { try? decoder.decode(StepTarget.self, from: encoder.encode($0)) }
            await recorder.press(udid: m.udid, key: key, target: target, ts: m.ts)
        case "net.start":
            guard let reqId = d["reqId"]?.string else { break }
            inFlightByConn[conn, default: [:]][reqId] = (
                m.udid, d["url"]?.string ?? "", d["host"]?.string ?? "", d["path"]?.string ?? "")
        case "ax.snapshot":
            guard let reqId = d["reqId"]?.string, let waiter = axWaiters.removeValue(forKey: reqId) else { break }
            let nodes = d["nodes"].flatMap { try? decoder.decode([AXNode].self, from: encoder.encode($0)) } ?? []
            let focus = d["focus"].flatMap { try? decoder.decode(Rect.self, from: encoder.encode($0)) }
            waiter.resume(returning: AXSnapshot(nodes: nodes, focus: focus))
        case "player.event":
            guard let key = playerKey(of: conn),
                  let event = try? decoder.decode(PlayerEvent.self, from: encoder.encode(d)) else { break }
            playerApps[key]?.log.add(event: event)
        case "player.state":
            guard let reqId = d["reqId"]?.string, let waiter = playerWaiters.removeValue(forKey: reqId) else { break }
            let samples = d["samples"].flatMap { try? decoder.decode([PlayerSample].self, from: encoder.encode($0)) }
            if let samples, let key = playerKey(of: conn) { playerApps[key]?.log.add(samples: samples) }
            waiter.resume(returning: samples != nil)
        case "idle.report":
            guard let reqId = d["reqId"]?.string, let waiter = idleWaiters.removeValue(forKey: reqId) else { break }
            func count(_ key: String) -> Int {
                let n = d[key]?.number ?? 0
                return n.isFinite ? Int(min(max(n, 0), Double(Int32.max))) : 0
            }
            waiter.resume(returning: IdleReport(timers: count("timers"), animations: count("animations"), loads: count("loads")))
        case "focus.changed":
            lastFocus[m.udid] = m.ts
            if let recorder { await recorder.focusChanged(udid: m.udid) }
        case "probe.pong":
            print("[host] probe pong \(probes[conn]?.bundleId ?? "?")")
        case "net.response":
            if let reqId = d["reqId"]?.string { inFlightByConn[conn]?.removeValue(forKey: reqId) }
            // The recorder gets the whole message, before NetStore's caps can drop anything.
            if let recorder {
                await recorder.response(udid: m.udid, CapturedResponse(
                    ts: d["startTs"]?.number ?? m.ts, method: d["method"]?.string ?? "GET", url: d["url"]?.string ?? "",
                    host: d["host"]?.string ?? "", path: d["path"]?.string ?? "", mime: d["mime"]?.string,
                    status: d["status"]?.number.map { Int($0) }, reqBody: d["reqBody"]?.string,
                    respHeaders: d["respHeaders"]?.stringMap ?? [:], respBody: d["respBody"]?.string,
                    served: d["served"].flatMap { if case .bool(let b) = $0 { return b } else { return nil } } ?? false))
            }
            addNet(m, bundleId: probes[conn]?.bundleId)
        case "probe.dropped":
            guard var info = probes[conn] else { break }
            info.dropped += Int(d["count"]?.number ?? 0)
            probes[conn] = info
            droppedByRun[Self.runKey(info)] = info.dropped
            print("[host] probe dropped \(info.dropped) rows so far \(info.bundleId) \(info.udid)")
            broadcastProbes()
        case "analytics.event":
            let bundleId = probes[conn]?.bundleId
            if d["name"]?.string == "screen_view" {
                let params = d["params"]
                let name = params?["screen_name"]?.string ?? params?["screen_class"]?.string ?? "screen_view"
                let row = Row(id: store.makeId(), kind: "screen", udid: m.udid, bundleId: bundleId,
                              ts: m.ts, screen: name)
                store.append(row)
                enqueue(row)
            }
            addEvent(AnaEvent(id: ana.makeId(), udid: m.udid, bundleId: bundleId, ts: m.ts, kind: "event",
                              name: d["name"]?.string, params: d["params"].flatMap { if case .null = $0 { nil } else { $0 } },
                              source: "hook"))
        case "ui.willAppear":
            // A screen started to appear: the boundary for the Network separators (F-NET-13).
            // The Web names it from the screen_view that follows, if the app sends one.
            let row = Row(id: store.makeId(), kind: "nav", udid: m.udid, bundleId: probes[conn]?.bundleId,
                          ts: m.ts, screen: d["route"]?.string ?? d["cls"]?.string, vc: d["vc"]?.string)
            store.append(row)
            enqueue(row)
        case "analytics.reset":
            addEvent(AnaEvent(id: ana.makeId(), udid: m.udid, bundleId: probes[conn]?.bundleId, ts: m.ts,
                              kind: "reset", source: "hook"))
            // The SDK drops the user ID and user properties on reset; default event
            // parameters are kept in memory by the app and stay.
            updateState(conn, m) { s in
                s.userId = nil
                s.userProps = [:]
            }
        case "analytics.userId":
            updateState(conn, m) { $0.userId = d["value"]?.string }
        case "analytics.userProperty":
            guard let name = d["name"]?.string else { break }
            // A nil value removes the property, as in the SDK.
            updateState(conn, m) { $0.userProps[name] = d["value"]?.string }
        case "analytics.defaultParams":
            updateState(conn, m) { s in s.defaultParams = d["params"].flatMap { if case .null = $0 { nil } else { $0 } } }
        default:
            break
        }
    }

    private func addNet(_ m: ScoutMessage, bundleId: String?) {
        let d = m.data
        let host = d["host"]?.string ?? ""
        let path = d["path"]?.string ?? ""
        let mime = d["mime"]?.string
        let reqBody = d["reqBody"]?.string
        let row = Row(
            id: store.makeId(), kind: "net", udid: m.udid, bundleId: bundleId,
            ts: d["startTs"]?.number ?? m.ts,
            method: d["method"]?.string, url: d["url"]?.string, host: host, path: path,
            status: d["status"]?.number.map { Int($0) }, mime: mime,
            durationMs: d["durationMs"]?.number.map { Int($0) },
            bytesIn: d["bytesIn"]?.number.map { Int($0) }, bytesOut: d["bytesOut"]?.number.map { Int($0) },
            error: d["error"]?.string, op: Classifier.graphQLOperation(reqBody),
            cat: Classifier.category(host: host, path: path, mime: mime),
            truncated: d["respTruncated"].flatMap { if case .bool(let b) = $0 { return b } else { return nil } },
            served: d["served"].flatMap { if case .bool(let b) = $0 { return b } else { return nil } })
        let detail = Detail(row: row, reqHeaders: d["reqHeaders"]?.stringMap ?? [:],
                            respHeaders: d["respHeaders"]?.stringMap ?? [:],
                            reqBody: reqBody, respBody: d["respBody"]?.string)
        store.append(row, detail: detail)
        enqueue(row)
    }

    /// An automatic event read from the SDK's debug log (see FirebaseLog).
    func addDebugLogEvent(udid: String, bundleId: String, ts: Double, name: String, params: JSONValue) {
        addEvent(AnaEvent(id: ana.makeId(), udid: udid, bundleId: bundleId, ts: ts, kind: "event",
                          name: name, params: params, source: "debug-log"))
    }

    private func addEvent(_ e: AnaEvent) {
        ana.append(e)
        pendingEvents.append(e)
        scheduleFlush()
    }

    private func updateState(_ conn: Int, _ m: ScoutMessage, _ change: (inout AnaState) -> Void) {
        let s = ana.update(udid: m.udid, bundleId: probes[conn]?.bundleId ?? "?", ts: m.ts, change)
        broadcast(UIEvent(t: "anaState", states: [s]))
    }

    // MARK: Replay signals

    private static let quietCategories: Set<String> = ["image", "media", "analytics", "ads"]

    /// Requests of the udid's probes that started and have no response yet. Images, media,
    /// analytics, ads and URLs containing an `ignoring` substring do not count.
    func inFlight(udid: String, ignoring: [String]) -> Int {
        inFlightByConn.values.reduce(0) { total, reqs in
            total + reqs.values.filter { r in
                guard r.udid == udid else { return false }
                if Self.quietCategories.contains(Classifier.category(host: r.host, path: r.path, mime: nil)) { return false }
                return !ignoring.contains { r.url.contains($0) }
            }.count
        }
    }

    func lastFocusChange(udid: String) -> Double? { lastFocus[udid] }

    /// Asks the app for its accessibility tree and focus; nil on timeout or without a probe.
    func axSnapshot(udid: String, bundleId: String, timeout: Duration) async -> AXSnapshot? {
        let reqId = UUID().uuidString
        return await withCheckedContinuation { cont in
            axWaiters[reqId] = cont
            guard send(udid: udid, bundleId: bundleId, type: "cmd.ax.snapshot", data: .object(["reqId": .string(reqId)])) else {
                axWaiters.removeValue(forKey: reqId)?.resume(returning: nil)
                return
            }
            Task {
                try? await Task.sleep(for: timeout)
                self.axTimedOut(reqId)
            }
        }
    }

    private func axTimedOut(_ reqId: String) {
        axWaiters.removeValue(forKey: reqId)?.resume(returning: nil)
    }

    /// Asks the app what it still has pending within `horizon` seconds. nil when the app's newest
    /// probe cannot answer (old probe, or none); `.noAnswer` when it does not answer in time.
    /// `ignoring` goes along as `ignore`; a probe that predates it ignores the field and counts every load.
    func idleReport(udid: String, bundleId: String, horizon: Double, ignoring: [String], timeout: Duration) async -> IdleReport? {
        guard replayProbe(udid: udid, bundleId: bundleId)?.idle == true else { return nil }
        let reqId = UUID().uuidString
        return await withCheckedContinuation { cont in
            idleWaiters[reqId] = cont
            guard send(udid: udid, bundleId: bundleId, type: "cmd.idle",
                       data: .object(["reqId": .string(reqId), "horizon": .number(horizon),
                                      "ignore": .array(ignoring.map(JSONValue.string))])) else {
                idleWaiters.removeValue(forKey: reqId)?.resume(returning: .noAnswer)
                return
            }
            Task {
                try? await Task.sleep(for: timeout)
                self.idleTimedOut(reqId)
            }
        }
    }

    private func idleTimedOut(_ reqId: String) {
        idleWaiters.removeValue(forKey: reqId)?.resume(returning: .noAnswer)
    }

    // MARK: Player

    /// A request the video server answered, which may be before the app that asked has said hello.
    func playerAnswer(udid: String, name: String, status: Int, other: String? = nil, ts: Double) {
        playerAnswers[udid, default: []].append(
            PlayerEvent(ts: ts, player: 0, main: false, kind: .answer, name: name, http: status, message: other))
        let extra = playerAnswers[udid]!.count - PlayerLog.eventCap
        if extra > 0 { playerAnswers[udid]!.removeFirst(extra) }
    }

    /// Asks the app for its samples, then returns what the log holds for the time asked about. An app that is gone or
    /// does not answer is `.unreadable`, with what its process had sent before.
    func playerReading(udid: String, bundleId: String, from: Double, to: Double) async -> PlayerReading {
        guard let probe = replayProbe(udid: udid, bundleId: bundleId) else {
            return .unreadable(known: playerKnown(udid: udid, key: "\(udid)|\(bundleId)", from: from, to: to))
        }
        guard probe.player else { return .outOfDate }
        let key = Self.appKey(probe)
        let reqId = UUID().uuidString
        var data: [String: JSONValue] = ["reqId": .string(reqId)]
        if let after = playerApps[key]?.log.lastSample { data["after"] = .number(after) }
        let answered = await withCheckedContinuation { cont in
            playerWaiters[reqId] = cont
            guard send(udid: udid, bundleId: bundleId, type: "cmd.player.state", data: .object(data)) else {
                playerWaiters.removeValue(forKey: reqId)?.resume(returning: false)
                return
            }
            Task {
                try? await Task.sleep(for: playerTimeout)
                self.playerTimedOut(reqId)
            }
        }
        guard answered, let app = playerApps[key] else {
            return .unreadable(known: playerKnown(udid: udid, key: key, from: from, to: to))
        }
        return .window(playerWindow(app, udid: udid, from: from, to: to))
    }

    private func playerWindow(_ app: PlayerApp, udid: String, from: Double, to: Double) -> PlayerWindow {
        var log = app.log
        for answer in playerAnswers[udid] ?? [] where answer.ts > app.answersAfter { log.add(event: answer) }
        return log.window(from: from, to: to)
    }

    /// What the app's newest process had sent about the time asked. A sample from before it says nothing here:
    /// the app may have gone since.
    private func playerKnown(udid: String, key: String, from: Double, to: Double) -> PlayerWindow? {
        guard let app = playerApps[key] else { return nil }
        var window = playerWindow(app, udid: udid, from: from, to: to)
        window.samples.removeAll { $0.ts < from }
        return window
    }

    private func playerTimedOut(_ reqId: String) {
        playerWaiters.removeValue(forKey: reqId)?.resume(returning: false)
    }

    private func playerHello(_ info: ProbeInfo, at ts: Double) {
        let key = Self.appKey(info)
        var app = playerApps[key] ?? PlayerApp(pid: info.pid)
        if app.pid != info.pid { app = PlayerApp(pid: info.pid, answersAfter: app.heard) }
        app.heard = max(app.heard, ts)
        playerApps[key] = app
    }

    private func playerHeard(_ info: ProbeInfo, at ts: Double) {
        let key = Self.appKey(info)
        guard let app = playerApps[key], app.pid == info.pid else { return }
        playerApps[key]?.heard = max(app.heard, ts)
    }

    /// The log a connection may write to: none once a newer process of its app has said hello.
    private func playerKey(of conn: Int) -> String? {
        guard let info = probes[conn] else { return nil }
        let key = Self.appKey(info)
        return playerApps[key]?.pid == info.pid ? key : nil
    }

    /// API and other requests, and Firebase events, with `from <= ts < to`.
    func stepActivity(udid: String, from: Double, to: Double) -> (requests: [RunRequest], events: [RunEvent]) {
        let requests = store.rows.compactMap { r -> RunRequest? in
            guard r.kind == "net", r.udid == udid, r.ts >= from, r.ts < to, r.cat == "api" || r.cat == "other"
            else { return nil }
            return RunRequest(method: r.method, host: r.host, path: r.path, status: r.status,
                              op: r.op, error: r.error, durationMs: r.durationMs, served: r.served, ts: r.ts)
        }
        let events = ana.events.compactMap { e -> RunEvent? in
            guard e.udid == udid, e.kind == "event", e.ts >= from, e.ts < to, let name = e.name else { return nil }
            var params: [String: String] = [:]
            if case .object(let o)? = e.params { params = o.mapValues(Self.paramText) }
            return RunEvent(name: name, params: params)
        }
        return (requests, events)
    }

    /// A Firebase param as text, the way checks compare it: whole numbers without `.0`, arrays and objects as JSON.
    static func paramText(_ v: JSONValue) -> String {
        switch v {
        case .string(let s): return s
        case .number(let n):
            // %g would cut ids and prices to 6 significant digits.
            return n == n.rounded() && abs(n) < 9_007_199_254_740_992 ? String(Int64(n)) : "\(n)"
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array, .object:
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? enc.encode(v)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }

    func replayProbe(udid: String, bundleId: String) -> ProbeInfo? {
        probes.filter { $0.value.udid == udid && $0.value.bundleId == bundleId }.max { $0.key < $1.key }?.value
    }

    // MARK: Web side

    func addClient() -> (Int, AsyncStream<String>) {
        let (stream, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let id = nextConn
        nextConn += 1
        clients[id] = cont
        cont.yield(encode(UIEvent(t: "snapshot", rows: store.rows, probes: Array(probes.values),
                                  events: ana.events, states: Array(ana.states.values),
                                  recording: recording, run: run, live: live)))
        return (id, stream)
    }

    func removeClient(_ id: Int) {
        clients.removeValue(forKey: id)?.finish()
    }

    var rows: [Row] { store.rows }

    var events: [AnaEvent] { ana.events }

    func detail(_ id: Int) -> Detail? { store.detail(id) }

    func details(_ ids: [Int]) -> [Detail] { ids.compactMap { store.detail($0) } }

    func clear(udid: String?) {
        store.clear(udid: udid)
        pending.removeAll { udid == nil || $0.udid == udid }
        // Clearing the list starts the skipped count over too.
        for (k, p) in probes where udid == nil || p.udid == udid { probes[k]?.dropped = 0 }
        droppedByRun = droppedByRun.filter { k, _ in udid != nil && !k.hasPrefix("\(udid!)|") }
        broadcast(UIEvent(t: "cleared", udid: udid))
        broadcastProbes()
    }

    /// Empties the Firebase timeline; user ID and properties stay, as they do in the SDK.
    func clearAnalytics(udid: String?) {
        ana.clear(udid: udid)
        pendingEvents.removeAll { udid == nil || $0.udid == udid }
        broadcast(UIEvent(t: "anaCleared", udid: udid))
    }

    func isConnected(udid: String, bundleId: String?) -> ProbeInfo? {
        probes.values.first { $0.udid == udid && (bundleId == nil || $0.bundleId == bundleId) }
    }

    // MARK: push

    private func enqueue(_ row: Row) {
        pending.append(row)
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            self.flush()
        }
    }

    private func flush() {
        flushScheduled = false
        if !pending.isEmpty {
            broadcast(UIEvent(t: "rows", rows: pending))
            pending.removeAll(keepingCapacity: true)
        }
        if !pendingEvents.isEmpty {
            broadcast(UIEvent(t: "events", events: pendingEvents))
            pendingEvents.removeAll(keepingCapacity: true)
        }
    }

    private static func appKey(_ p: ProbeInfo) -> String { "\(p.udid)|\(p.bundleId)" }

    private static func runKey(_ p: ProbeInfo) -> String { "\(appKey(p))|\(p.pid)" }

    private func broadcastProbes() {
        broadcast(UIEvent(t: "probes", probes: Array(probes.values)))
    }

    private func broadcast(_ event: UIEvent) {
        guard !clients.isEmpty else { return }
        let text = encode(event)
        for c in clients.values { c.yield(text) }
    }

    private func encode(_ e: UIEvent) -> String {
        (try? String(decoding: encoder.encode(e), as: UTF8.self)) ?? "{}"
    }
}

extension Hub: PlayerSource {}

extension Hub: ProbeLink {
    func send(udid: String, bundleId: String, type: String) async -> Bool {
        send(udid: udid, bundleId: bundleId, type: type, data: .object([:]))
    }
}

extension JSONValue {
    var stringMap: [String: String]? {
        guard case .object(let o) = self else { return nil }
        return o.mapValues { v in
            switch v {
            case .string(let s): return s
            case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
            case .bool(let b): return String(b)
            default: return ""
            }
        }
    }
}

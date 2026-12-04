import Foundation
import Shared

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
    /// Rows the probe threw away because it could not send fast enough (F-NET-08).
    var dropped: Int = 0
}

/// Host → Web push message. Only row metadata is pushed; details are fetched on demand.
struct UIEvent: Encodable {
    var t: String
    var rows: [Row]? = nil
    var probes: [ProbeInfo]? = nil
    var udid: String? = nil
}

/// Central state: connected Probes, the network ring buffer and Web clients.
/// Rows are pushed to the Web in batches every 100 ms.
actor Hub {
    private var probes: [Int: ProbeInfo] = [:]
    /// Dropped-row counts per app run (udid|bundleId|pid), kept across reconnects.
    private var droppedByRun: [String: Int] = [:]
    private var store = NetStore()
    private var clients: [Int: AsyncStream<String>.Continuation] = [:]
    private var nextConn = 1
    private var pending: [Row] = []
    private var flushScheduled = false
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let log: FileHandle?

    init(logPath: String?) {
        if let logPath {
            FileManager.default.createFile(atPath: logPath, contents: nil)
            log = FileHandle(forWritingAtPath: logPath)
        } else {
            log = nil
        }
    }

    // MARK: Probe side

    func probeConnected() -> Int {
        defer { nextConn += 1 }
        return nextConn
    }

    func probeDisconnected(_ conn: Int) {
        guard let info = probes.removeValue(forKey: conn) else { return }
        print("[host] probe disconnected \(info.bundleId) \(info.udid)")
        broadcastProbes()
    }

    func probeMessage(_ conn: Int, text: String) {
        log?.write(Data(text.utf8) + Data("\n".utf8))
        guard let m = try? decoder.decode(ScoutMessage.self, from: Data(text.utf8)) else { return }
        let d = m.data
        switch m.type {
        case "hello":
            let hooks = d["hooks"]?.stringMap ?? [:]
            var info = ProbeInfo(
                conn: conn, udid: m.udid, bundleId: d["bundleId"]?.string ?? "?",
                appVersion: d["appVersion"]?.string ?? "", appBuild: d["appBuild"]?.string ?? "",
                osVersion: d["osVersion"]?.string ?? "", pid: Int(d["pid"]?.number ?? 0),
                connectedAt: m.ts, hooks: hooks)
            // A reconnect of the same app run keeps its count.
            info.dropped = droppedByRun[Self.runKey(info)] ?? 0
            probes[conn] = info
            print("[host] probe hello \(probes[conn]!.bundleId) \(m.udid) pid \(probes[conn]!.pid)")
            broadcastProbes()
        case "net.response":
            addNet(m, bundleId: probes[conn]?.bundleId)
        case "probe.dropped":
            guard var info = probes[conn] else { break }
            info.dropped += Int(d["count"]?.number ?? 0)
            probes[conn] = info
            droppedByRun[Self.runKey(info)] = info.dropped
            print("[host] probe dropped \(info.dropped) rows so far \(info.bundleId) \(info.udid)")
            broadcastProbes()
        case "analytics.event" where d["name"]?.string == "screen_view":
            let params = d["params"]
            let name = params?["screen_name"]?.string ?? params?["screen_class"]?.string ?? "screen_view"
            let row = Row(id: store.makeId(), kind: "screen", udid: m.udid, bundleId: probes[conn]?.bundleId,
                          ts: m.ts, screen: name)
            store.append(row)
            enqueue(row)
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
            truncated: d["respTruncated"].flatMap { if case .bool(let b) = $0 { return b } else { return nil } })
        let detail = Detail(row: row, reqHeaders: d["reqHeaders"]?.stringMap ?? [:],
                            respHeaders: d["respHeaders"]?.stringMap ?? [:],
                            reqBody: reqBody, respBody: d["respBody"]?.string)
        store.append(row, detail: detail)
        enqueue(row)
    }

    // MARK: Web side

    func addClient() -> (Int, AsyncStream<String>) {
        let (stream, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let id = nextConn
        nextConn += 1
        clients[id] = cont
        cont.yield(encode(UIEvent(t: "snapshot", rows: store.rows, probes: Array(probes.values))))
        return (id, stream)
    }

    func removeClient(_ id: Int) {
        clients.removeValue(forKey: id)?.finish()
    }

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

    func isConnected(udid: String, bundleId: String?) -> ProbeInfo? {
        probes.values.first { $0.udid == udid && (bundleId == nil || $0.bundleId == bundleId) }
    }

    // MARK: push

    private func enqueue(_ row: Row) {
        pending.append(row)
        guard !flushScheduled else { return }
        flushScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            self.flush()
        }
    }

    private func flush() {
        flushScheduled = false
        guard !pending.isEmpty else { return }
        broadcast(UIEvent(t: "rows", rows: pending))
        pending.removeAll(keepingCapacity: true)
    }

    private static func runKey(_ p: ProbeInfo) -> String { "\(p.udid)|\(p.bundleId)|\(p.pid)" }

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

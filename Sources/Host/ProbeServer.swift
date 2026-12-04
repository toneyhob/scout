import Foundation
import Network
import Shared

/// Minimal WebSocket server on 127.0.0.1 that logs what Probe sends.
final class ProbeServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "scout.host")
    private let decoder = JSONDecoder()
    private let logHandle: FileHandle?

    init(port: UInt16, logPath: String?) throws {
        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        if let logPath {
            FileManager.default.createFile(atPath: logPath, contents: nil)
            logHandle = FileHandle(forWritingAtPath: logPath)
        } else {
            logHandle = nil
        }
    }

    func start() {
        listener.stateUpdateHandler = { state in print("[host] listener \(state)") }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            print("[host] probe connected from \(conn.endpoint)")
            conn.stateUpdateHandler = { state in
                if case .cancelled = state { print("[host] probe disconnected") }
                if case .failed(let e) = state { print("[host] probe connection failed: \(e)") }
            }
            conn.start(queue: self.queue)
            self.receive(conn)
        }
        listener.start(queue: queue)
    }

    private func receive(_ conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.handle(data) }
            if error == nil { self.receive(conn) } else { conn.cancel() }
        }
    }

    private func handle(_ data: Data) {
        logHandle?.write(data + Data("\n".utf8))
        guard let msg = try? decoder.decode(ScoutMessage.self, from: data) else {
            print("[host] undecodable frame (\(data.count) bytes)")
            return
        }
        print(Self.describe(msg))
    }

    static func describe(_ m: ScoutMessage) -> String {
        let d = m.data
        switch m.type {
        case "hello":
            let json = (try? String(decoding: JSONEncoder.pretty.encode(m), as: UTF8.self)) ?? ""
            return "[hello] \(json)"
        case "net.response":
            let status = d["status"]?.number.map { String(Int($0)) } ?? "ERR"
            let kb = (d["bytesIn"]?.number ?? 0) / 1024
            let ms = Int(d["durationMs"]?.number ?? 0)
            return String(format: "[net] %@ %@ %@%@ %dms %.1fKB %@", status, d["method"]?.string ?? "",
                          d["host"]?.string ?? "", d["path"]?.string ?? "", ms, kb, d["mime"]?.string ?? "")
        case let t where t.hasPrefix("analytics."):
            let json = (try? String(decoding: JSONEncoder().encode(d), as: UTF8.self)) ?? ""
            return "[\(t)] \(json)"
        default:
            return "[\(m.type)] \(m.udid)"
        }
    }
}

extension JSONEncoder {
    static let pretty: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
}

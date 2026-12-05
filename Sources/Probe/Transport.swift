import Foundation
import Network
import Shared

/// Outgoing WebSocket to the Host. Uses Network.framework (not URLSession) so it
/// is not affected by our own URLSession hooks or the app's ATS settings.
/// Messages are queued off the main thread and flushed every 200 ms; while
/// disconnected the queue is capped and the oldest entries are dropped (F-NET-08).
final class Transport {
    var onConnect: (() -> ScoutMessage)?
    /// Called on the transport queue for every message the Host sends.
    var onMessage: ((ScoutMessage) -> Void)?

    private let port: UInt16
    private let queue = DispatchQueue(label: "scout.probe.transport", qos: .utility)
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var conn: NWConnection?
    private var ready = false
    private var pending: [Data] = []
    private var dropped = 0
    private let cap = 2000
    private var timer: DispatchSourceTimer?

    init(port: UInt16) { self.port = port }

    func start() {
        queue.async {
            self.connect()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.flush() }
            t.resume()
            self.timer = t
        }
    }

    func send(_ message: ScoutMessage) {
        queue.async {
            guard let data = try? self.encoder.encode(message) else { return }
            self.pending.append(data)
            if self.pending.count > self.cap {
                let over = self.pending.count - self.cap
                self.pending.removeFirst(over)
                self.dropped += over
            }
        }
    }

    private func connect() {
        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let url = URL(string: "ws://127.0.0.1:\(port)/ws/probe")!
        let c = NWConnection(to: .url(url), using: params)
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .ready:
                self.ready = true
                self.receive(on: c)
                if let hello = self.onConnect?(), let data = try? self.encoder.encode(hello) {
                    self.pending.insert(data, at: 0)
                }
                self.flush()
            case .failed, .waiting:
                self.reconnect(c)
            case .cancelled:
                self.ready = false
            default:
                break
            }
        }
        conn = c
        c.start(queue: queue)
    }

    /// Keeps reading the socket. Without a pending receive, Network.framework never processes
    /// the Host's pings (autoReplyPing only answers what it reads), so the Host closes the
    /// connection as dead about every 90 s. Reading also reveals a close or error at once
    /// instead of at the next failed send.
    private func receive(on c: NWConnection) {
        c.receiveMessage { [weak self, weak c] content, context, _, error in
            guard let self, let c, c === self.conn else { return }
            let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if error != nil || meta?.opcode == .close {
                self.reconnect(c)
            } else {
                if meta?.opcode == .text, let content, let m = try? self.decoder.decode(ScoutMessage.self, from: content) {
                    self.onMessage?(m)
                }
                self.receive(on: c)
            }
        }
    }

    private func reconnect(_ c: NWConnection) {
        // The state handler and the receive loop can both report the same failure.
        guard conn === c else { return }
        conn = nil
        ready = false
        c.stateUpdateHandler = nil
        c.cancel()
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
    }

    private func flush() {
        guard ready, let conn, !pending.isEmpty else { return }
        // Appended, not prepended: right after a reconnect `hello` must arrive first so the
        // Host knows which app the count belongs to.
        if dropped > 0, let note = try? encoder.encode(ScoutMessage(udid: Probe.shared.udid, type: "probe.dropped", data: .object(["count": .number(Double(dropped))]))) {
            pending.append(note)
            dropped = 0
        }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        for data in batch {
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "scout", metadata: [meta])
            conn.send(content: data, contentContext: ctx, isComplete: true, completion: .idempotent)
        }
    }
}

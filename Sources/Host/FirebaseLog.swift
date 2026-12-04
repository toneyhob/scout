import Foundation
import Shared

/// Streams the Firebase SDK's debug log of one app run (`log stream` inside the simulator)
/// and hands automatic events to the Hub. Events the app logs itself already arrive through
/// the probe hook, so only origin "auto" is kept. One stream per simulator; a new launch
/// replaces it.
actor FirebaseLog {
    private var streams: [String: Process] = [:]
    private let hub: Hub

    init(hub: Hub) { self.hub = hub }

    func start(udid: String, bundleId: String, pid: Int) {
        stop(udid: udid)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["simctl", "spawn", udid, "log", "stream", "--style", "ndjson", "--level", "debug",
                       "--predicate", "processID == \(pid) AND eventMessage CONTAINS \"Logging event: origin\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            print("[host] firebase debug log not started: \(error)")
            return
        }
        streams[udid] = p
        print("[host] firebase debug log on \(udid) pid \(pid)")
        let hub = hub
        Task.detached {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
            do {
                for try await line in out.fileHandleForReading.bytes.lines {
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          let message = obj["eventMessage"] as? String,
                          let event = FirebaseLogParser.parse(message), event.origin != "app" else { continue }
                    let ts = (obj["timestamp"] as? String).flatMap { formatter.date(from: $0) }?.timeIntervalSince1970
                        ?? Date().timeIntervalSince1970
                    await hub.addDebugLogEvent(udid: udid, bundleId: bundleId, ts: ts, name: event.name,
                                               params: .object(event.params))
                }
            } catch {}
        }
    }

    func stop(udid: String) {
        guard let p = streams.removeValue(forKey: udid) else { return }
        if p.isRunning { p.terminate() }
    }

    func stopAll() {
        for udid in streams.keys { stop(udid: udid) }
    }
}

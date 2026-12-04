import Foundation
import Shared

/// Summarises net.response messages from a host JSONL log (PoC item 5).
enum Stats {
    static func run(path: String, from: Double?, to: Double?) throws {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let decoder = JSONDecoder()
        var nets: [JSONValue] = []
        var events = 0
        for line in text.split(separator: "\n") {
            guard let m = try? decoder.decode(ScoutMessage.self, from: Data(line.utf8)) else { continue }
            let ts = m.data["startTs"]?.number ?? m.ts
            if let from, ts < from { continue }
            if let to, ts > to { continue }
            if m.type == "net.response" { nets.append(m.data) }
            if m.type == "analytics.event" { events += 1 }
        }
        guard !nets.isEmpty else { print("no net.response messages"); return }

        func isImage(_ d: JSONValue) -> Bool {
            if d["mime"]?.string?.hasPrefix("image/") == true { return true }
            let p = (d["path"]?.string ?? "").lowercased()
            return [".jpg", ".jpeg", ".png", ".webp", ".gif", ".heic"].contains { p.hasSuffix($0) }
        }
        let images = nets.filter(isImage)
        let bytes = nets.reduce(0.0) { $0 + ($1["bytesIn"]?.number ?? 0) }
        let imageBytes = images.reduce(0.0) { $0 + ($1["bytesIn"]?.number ?? 0) }
        let starts = nets.compactMap { $0["startTs"]?.number }.sorted()
        var perSecond: [Int: Int] = [:]
        for s in starts { perSecond[Int(s), default: 0] += 1 }
        // Peak over a sliding 1 s window.
        var peak = 0, j = 0
        for i in starts.indices {
            while starts[i] - starts[j] > 1 { j += 1 }
            peak = max(peak, i - j + 1)
        }
        let errors = nets.filter { ($0["status"]?.number ?? 0) >= 400 || $0["error"]?.string != nil }
        let bodies = nets.reduce(0) { $0 + ($1["respBody"]?.string?.utf8.count ?? 0) + ($1["reqBody"]?.string?.utf8.count ?? 0) }

        print("requests: \(nets.count) over \(String(format: "%.1f", (starts.last ?? 0) - (starts.first ?? 0)))s")
        print(String(format: "images: %d (%.1f%%), image bytes %.1f MB of %.1f MB", images.count,
                     Double(images.count) / Double(nets.count) * 100, imageBytes / 1e6, bytes / 1e6))
        print("peak req/s (sliding 1s): \(peak); busiest wall-clock second: \(perSecond.values.max() ?? 0)")
        print("errors (>=400 or failed): \(errors.count)")
        print(String(format: "captured JSON bodies: %.2f MB", Double(bodies) / 1e6))
        print("analytics.event count: \(events)")
        var hosts: [String: Int] = [:]
        for n in nets { hosts[n["host"]?.string ?? "?", default: 0] += 1 }
        print("by host:")
        for (h, c) in hosts.sorted(by: { $0.value > $1.value }) { print("  \(c)\t\(h)") }
    }
}

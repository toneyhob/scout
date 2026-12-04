import Foundation
import Shared

/// One row of the Firebase timeline (Goal 2): an event the app logged, or a reset marker.
struct AnaEvent: Codable, Sendable {
    var id: Int
    var udid: String
    var bundleId: String?
    var ts: Double
    var kind: String            // "event" | "reset"
    var name: String?
    var params: JSONValue?
    /// "hook": the app called +[FIRAnalytics logEventWithName:parameters:].
    /// "debug-log": an automatic event (user_engagement, session_start…) read from the
    /// SDK's own log, which only exists when the app runs with -FIRAnalyticsDebugEnabled.
    var source: String
}

/// What the app last set on the SDK, per simulator + app. Firebase keeps these across
/// launches, so SCOUT keeps them too; Clear only empties the timeline.
struct AnaState: Codable, Sendable {
    var udid: String
    var bundleId: String
    var userId: String?
    var userProps: [String: String] = [:]
    var defaultParams: JSONValue?
    var updatedAt: Double
}

struct AnaStore {
    static let capacity = 2000

    private(set) var events: [AnaEvent] = []
    private(set) var states: [String: AnaState] = [:]
    private var nextId = 1

    mutating func makeId() -> Int {
        defer { nextId += 1 }
        return nextId
    }

    mutating func append(_ e: AnaEvent) {
        events.append(e)
        if events.count > Self.capacity { events.removeFirst(events.count - Self.capacity) }
    }

    /// Applies a setter call and returns the updated state.
    mutating func update(udid: String, bundleId: String, ts: Double, _ change: (inout AnaState) -> Void) -> AnaState {
        let key = "\(udid)|\(bundleId)"
        var s = states[key] ?? AnaState(udid: udid, bundleId: bundleId, updatedAt: ts)
        change(&s)
        s.updatedAt = ts
        states[key] = s
        return s
    }

    mutating func clear(udid: String?) {
        events.removeAll { udid == nil || $0.udid == udid }
    }
}

/// Parses the SDK's own debug log: `[I-ACS023051] Logging event: origin, name, params: auto, user_engagement (_e), {…}`.
enum FirebaseLogParser {
    struct Event { var origin: String; var name: String; var params: [String: JSONValue] }

    static func parse(_ message: String) -> Event? {
        guard let m = message.firstMatch(of: #/Logging event: origin, name, params: (\w+), ([^\s,]+)(?: \(\w+\))?, \{/#) else { return nil }
        var params: [String: JSONValue] = [:]
        // One "    key (_k) = value;" per line; values with spaces are quoted.
        for line in message[m.range.upperBound...].split(separator: "\n") {
            guard let p = line.firstMatch(of: #/^\s*([^\s=]+)(?: \(\w+\))? = (.*);\s*$/#) else { continue }
            var value = String(p.2)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            // Large ids (ga_screen_id) stay text: a Double would round them.
            if let n = Double(value), abs(n) < 9e15 { params[String(p.1)] = .number(n) } else { params[String(p.1)] = .string(value) }
        }
        return Event(origin: String(m.1), name: String(m.2), params: params)
    }
}

import Foundation
import Hummingbird

/// One page of a list, newest first. `more`: ask again with `before` = the last item's id.
struct LogPage<T: Codable & Sendable>: Codable, Sendable, ResponseEncodable {
    var items: [T]
    var more: Bool
}

/// The query of `GET /api/net` and `GET /api/analytics`.
struct LogQuery {
    var udid: String
    var bundleId, text, category, status: String?
    /// Seconds before now.
    var since: Double?
    /// An id: only items older than it.
    var before: Int?
    var limit: Int

    private static let maxLimit = 100

    init(_ q: Parameters) throws {
        func refused(_ name: String) -> HTTPError { HTTPError(.badRequest, message: "Invalid \(name)") }
        func value(_ name: String) -> String? { q.get(name).flatMap { $0.isEmpty ? nil : $0 } }
        func number<T: LosslessStringConvertible>(_ name: String, _ type: T.Type) throws -> T? {
            guard let s = q.get(name) else { return nil }
            guard let n = T(s) else { throw refused(name) }
            return n
        }
        guard let udid = value("udid") else { throw HTTPError(.badRequest, message: "A Simulator is required") }
        self.udid = udid
        bundleId = value("bundleId")
        text = value("q")
        category = value("category")
        status = value("status")
        if let status, !["4xx", "5xx", "error"].contains(status), Int(status) == nil { throw refused("status") }
        since = try number("since", Double.self)
        if let since, !(since >= 0) { throw refused("since") }
        before = try number("before", Int.self)
        limit = try number("limit", Int.self) ?? Self.maxLimit
        guard (1...Self.maxLimit).contains(limit) else { throw refused("limit") }
    }

    func rows(_ all: [Row]) -> LogPage<Row> {
        let oldest = oldestTs
        return page(all.filter { r in
            r.kind == "net" && keeps(udid: r.udid, bundleId: r.bundleId, id: r.id, ts: r.ts, oldest: oldest)
                && (category == nil || r.cat == category) && hasStatus(r) && hasText([r.url, r.op, r.error])
        }, id: \.id)
    }

    /// `category` and `status` say nothing about an event.
    func events(_ all: [AnaEvent]) -> LogPage<AnaEvent> {
        let oldest = oldestTs
        return page(all.filter { e in
            e.kind == "event" && keeps(udid: e.udid, bundleId: e.bundleId, id: e.id, ts: e.ts, oldest: oldest)
                && hasText([e.name, e.params.map(Hub.paramText)])
        }, id: \.id)
    }

    private var oldestTs: Double? { since.map { Date().timeIntervalSince1970 - $0 } }

    private func keeps(udid: String, bundleId: String?, id: Int, ts: Double, oldest: Double?) -> Bool {
        udid == self.udid && (self.bundleId == nil || bundleId == self.bundleId)
            && (before.map { id < $0 } ?? true) && (oldest.map { ts >= $0 } ?? true)
    }

    private func hasText(_ fields: [String?]) -> Bool {
        guard let text else { return true }
        return fields.contains { $0?.range(of: text, options: .caseInsensitive) != nil }
    }

    private func hasStatus(_ r: Row) -> Bool {
        let code = r.status ?? 0
        switch status {
        case nil: return true
        case "4xx": return (400..<500).contains(code)
        case "5xx": return (500..<600).contains(code)
        case "error": return r.error != nil || code >= 400
        default: return r.status == status.flatMap { Int($0) }
        }
    }

    private func page<T>(_ found: [T], id: KeyPath<T, Int>) -> LogPage<T> {
        let newest = found.sorted { $0[keyPath: id] > $1[keyPath: id] }
        return LogPage(items: Array(newest.prefix(limit)), more: newest.count > limit)
    }
}

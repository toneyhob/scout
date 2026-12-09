import Foundation
import Shared

/// One line in the Network list. Net rows come from Probe's `net.response`;
/// screen rows are separators built from Firebase `screen_view` (F-NET-13).
struct Row: Codable, Sendable {
    var id: Int
    var kind: String            // "net" | "screen" (Firebase screen_view) | "nav" (viewWillAppear)
    var udid: String
    var bundleId: String?
    var ts: Double
    var method: String?
    var url: String?
    var host: String?
    var path: String?
    var status: Int?
    var mime: String?
    var durationMs: Int?
    var bytesIn: Int?
    var bytesOut: Int?
    var error: String?
    var op: String?             // GraphQL operationName (F-NET-17)
    var cat: String?            // api | image | analytics | ads | media | other (F-NET-11)
    var truncated: Bool?
    var served: Bool?           // answered by the probe from a test's recorded data
    var screen: String?
    var vc: String?             // view controller instance of a "nav" row
}

/// Full record, sent to the Web only when QA opens a row (F-NET-10).
struct Detail: Codable, Sendable {
    var row: Row
    var reqHeaders: [String: String]
    var respHeaders: [String: String]
    var reqBody: String?
    var respBody: String?
}

/// Ring buffer of rows (F-NET-09): keeps the newest `capacity` rows; when the
/// total body size exceeds `bodyBudget`, bodies of the oldest rows are dropped
/// first while their rows and headers stay.
///
/// Bulk categories also have their own ceiling (`categoryCaps`): a playing video
/// fetches a segment every few seconds and a shelf loads posters by the dozen, and
/// without a ceiling they push the API rows QA is looking for out of the buffer.
/// With these caps API / other rows always keep at least 300 of the 1,000 slots.
/// The Web UI applies the same rule to its copy (web/src/lib/net.svelte.ts).
struct NetStore {
    static let categoryCaps = ["media": 200, "image": 200, "analytics": 200, "ads": 100]

    let capacity: Int
    let bodyBudget: Int
    private(set) var rows: [Row] = []
    private var catCounts: [String: Int] = [:]
    private var details: [Int: Detail] = [:]
    private var bodyBytes = 0
    private var nextId = 1

    init(capacity: Int = 1000, bodyBudget: Int = 200 << 20) {
        self.capacity = capacity
        self.bodyBudget = bodyBudget
    }

    mutating func makeId() -> Int {
        defer { nextId += 1 }
        return nextId
    }

    mutating func append(_ row: Row, detail: Detail? = nil) {
        rows.append(row)
        if let cat = row.cat { catCounts[cat, default: 0] += 1 }
        if let detail {
            details[row.id] = detail
            bodyBytes += Self.bodySize(detail)
        }
        if let cat = row.cat, let cap = Self.categoryCaps[cat], catCounts[cat, default: 0] > cap,
           let oldest = rows.firstIndex(where: { $0.cat == cat }) {
            remove(at: oldest)
        }
        while rows.count > capacity { remove(at: 0) }
        trimBodies()
    }

    private mutating func remove(at index: Int) {
        let r = rows.remove(at: index)
        if let cat = r.cat { catCounts[cat, default: 1] -= 1 }
        drop(r.id)
    }

    func detail(_ id: Int) -> Detail? { details[id] }

    mutating func clear(udid: String?) {
        guard let udid else {
            rows.removeAll(); details.removeAll(); catCounts.removeAll(); bodyBytes = 0
            return
        }
        for r in rows where r.udid == udid {
            drop(r.id)
            if let cat = r.cat { catCounts[cat, default: 1] -= 1 }
        }
        rows.removeAll { $0.udid == udid }
    }

    private mutating func drop(_ id: Int) {
        if let d = details.removeValue(forKey: id) { bodyBytes -= Self.bodySize(d) }
    }

    private mutating func trimBodies() {
        guard bodyBytes > bodyBudget else { return }
        for r in rows {
            guard bodyBytes > bodyBudget else { break }
            guard var d = details[r.id], d.reqBody != nil || d.respBody != nil else { continue }
            bodyBytes -= Self.bodySize(d)
            d.reqBody = nil
            d.respBody = nil
            details[r.id] = d
        }
    }

    private static func bodySize(_ d: Detail) -> Int {
        (d.reqBody?.utf8.count ?? 0) + (d.respBody?.utf8.count ?? 0)
    }
}

enum Masking {
    static let sensitive: Set<String> = [
        "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "x-auth-token", "x-access-token",
    ]
    static func headers(_ h: [String: String], mask: Bool) -> [String: String] {
        guard mask else { return h }
        var out = h
        for k in h.keys where sensitive.contains(k.lowercased()) { out[k] = "•••• (masked)" }
        return out
    }
}

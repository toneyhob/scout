import XCTest
import Hummingbird
import Shared
@testable import Host

final class LogQueryTests: XCTestCase {
    private func query(_ s: String) throws -> LogQuery {
        let head = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1", path: "/api/net?\(s)")
        return try LogQuery(Request(head: head, body: RequestBody(buffer: ByteBuffer())).uri.queryParameters)
    }

    private func row(_ id: Int, kind: String = "net", udid: String = "SIM-1", bundleId: String = "com.example.app",
                     ts: Double = Date().timeIntervalSince1970, url: String = "https://example.com/a", status: Int? = 200,
                     error: String? = nil, op: String? = nil, cat: String? = "api") -> Row {
        Row(id: id, kind: kind, udid: udid, bundleId: bundleId, ts: ts, url: url, status: status, error: error, op: op, cat: cat)
    }

    private func event(_ id: Int, name: String? = "select_item", kind: String = "event", udid: String = "SIM-1",
                       bundleId: String = "com.example.app", ts: Double = Date().timeIntervalSince1970,
                       params: JSONValue? = nil) -> AnaEvent {
        AnaEvent(id: id, udid: udid, bundleId: bundleId, ts: ts, kind: kind, name: name, params: params, source: "hook")
    }

    func testNewestFirstAndPages() throws {
        let all = (1...250).map { row($0) }
        var before = "", seen: [Int] = [], sizes: [Int] = [], more: [Bool] = []
        for _ in 0..<3 {
            let page = try query("udid=SIM-1\(before)").rows(all)
            seen += page.items.map(\.id)
            sizes.append(page.items.count)
            more.append(page.more)
            before = "&before=\(page.items.last!.id)"
        }
        XCTAssertEqual(sizes, [100, 100, 50])
        XCTAssertEqual(more, [true, true, false])
        XCTAssertEqual(seen, (1...250).reversed())
        let small = try query("udid=SIM-1&limit=2").rows(all)
        XCTAssertEqual(small.items.map(\.id), [250, 249])
        XCTAssertTrue(small.more)
    }

    func testRowFilters() throws {
        let now = Date().timeIntervalSince1970
        let all = [row(1, ts: now - 100), row(2, udid: "SIM-2"), row(3, bundleId: "com.example.other"),
                   row(4, url: "https://example.com/Search"), row(5, op: "GetShelf"), row(6, error: "Timed Out"),
                   row(7, cat: "image"), row(8, kind: "screen"), row(9, kind: "nav")]
        func ids(_ s: String) throws -> [Int] { try query("udid=SIM-1\(s)").rows(all).items.map(\.id) }
        XCTAssertEqual(try ids(""), [7, 6, 5, 4, 3, 1])
        XCTAssertEqual(try ids("&bundleId=com.example.other"), [3])
        XCTAssertEqual(try ids("&q=SEARCH"), [4])
        XCTAssertEqual(try ids("&q=getshelf"), [5])
        XCTAssertEqual(try ids("&q=timed%20out"), [6])
        XCTAssertEqual(try ids("&q="), [7, 6, 5, 4, 3, 1])
        XCTAssertEqual(try ids("&category=image"), [7])
        XCTAssertEqual(try ids("&since=60"), [7, 6, 5, 4, 3])
    }

    func testStatusFilter() throws {
        let all = [row(1), row(2, status: 404), row(3, status: 500), row(4, status: nil, error: "offline"),
                   row(5, status: nil), row(6, status: 400), row(7, error: "cut off")]
        func ids(_ s: String) throws -> [Int] { try query("udid=SIM-1&status=\(s)").rows(all).items.map(\.id) }
        XCTAssertEqual(try ids("200"), [7, 1])
        XCTAssertEqual(try ids("4xx"), [6, 2])
        XCTAssertEqual(try ids("5xx"), [3])
        XCTAssertEqual(try ids("error"), [7, 6, 4, 3, 2])
    }

    func testEventFilters() throws {
        let now = Date().timeIntervalSince1970
        let all = [event(1, ts: now - 100), event(2, udid: "SIM-2"), event(3, bundleId: "com.example.other"),
                   event(4, name: "Screen_View"), event(5, params: .object(["item_name": .string("Drama Shelf")])),
                   event(6, name: nil, kind: "reset"), event(7, params: .object(["index": .number(42)]))]
        func ids(_ s: String) throws -> [Int] { try query("udid=SIM-1\(s)").events(all).items.map(\.id) }
        XCTAssertEqual(try ids(""), [7, 5, 4, 3, 1])
        XCTAssertEqual(try ids("&bundleId=com.example.other"), [3])
        XCTAssertEqual(try ids("&q=screen_view"), [4])
        XCTAssertEqual(try ids("&q=drama"), [5])
        XCTAssertEqual(try ids("&q=42"), [7])
        XCTAssertEqual(try ids("&since=60"), [7, 5, 4, 3])
        XCTAssertEqual(try ids("&before=4"), [3, 1])
        XCTAssertEqual(try ids("&category=image&status=500"), [7, 5, 4, 3, 1])
        XCTAssertTrue(try query("udid=SIM-1&limit=4").events(all).more)
    }

    func testBadQueryIsRefused() {
        for s in ["", "udid=", "udid=SIM-1&limit=0", "udid=SIM-1&limit=101", "udid=SIM-1&limit=x", "udid=SIM-1&status=abc",
                  "udid=SIM-1&since=x", "udid=SIM-1&since=-1", "udid=SIM-1&since=nan", "udid=SIM-1&before=x"] {
            XCTAssertThrowsError(try query(s), s) { XCTAssertEqual(($0 as? HTTPError)?.status, .badRequest, s) }
        }
    }
}

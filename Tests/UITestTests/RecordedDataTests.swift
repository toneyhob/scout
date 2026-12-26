import XCTest
@testable import UITest

final class RecordedDataTests: XCTestCase {
    private func entry(_ id: String, step: String?, url: String = "https://a.com/x", status: Int = 200,
                       op: String? = nil, vars: String? = nil) -> RecordedEntry {
        RecordedEntry(id: id, step: step, method: op == nil ? "GET" : "POST", url: url, op: op, vars: vars,
                      status: status, headers: [:], body: "", edited: false)
    }

    func testURLKeyDropsVolatileAndSortsQuery() {
        let a = DataMatch.key(method: "get", url: "https://a.com/x?b=2&ts=9&a=1", graphQL: nil, volatile: DataRules.defaultVolatileParams)
        let b = DataMatch.key(method: "GET", url: "https://a.com/x?a=1&b=2&ts=10", graphQL: nil, volatile: DataRules.defaultVolatileParams)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a, "GET https://a.com/x?a=1&b=2")
    }

    func testGraphQLKeyUsesOperationAndVariables() {
        let body = #"{"operationName":"Home","query":"query Home { x }","variables":{"b":1,"a":"z"}}"#.data(using: .utf8)
        XCTAssertEqual(DataMatch.key(method: "POST", url: "https://g.com/graphql", body: body, volatile: []),
                       #"POST https://g.com/graphql gql:Home {"a":"z","b":1}"#)
    }

    func testGraphQLOperationFromDocumentWhenNameMissing() {
        let body = #"{"query":"query Shelf($id: ID) { x }"}"#.data(using: .utf8)
        let gql = DataMatch.graphQL(body: body)
        XCTAssertEqual(gql?.op, "Shelf")
        XCTAssertEqual(gql?.vars, "{}")
    }

    func testGraphQLKeyIgnoresSecretValues() {
        let live = #"{"operationName":"Login","variables":{"password":"hunter2","user":"u"}}"#.data(using: .utf8)
        let gql = DataMatch.graphQL(body: live)!
        XCTAssertEqual(gql.vars, #"{"password":"<removed>","user":"u"}"#)
        XCTAssertEqual(DataMatch.key(method: "POST", url: "https://g.com/q", body: live, volatile: []),
                       DataMatch.key(method: "POST", url: "https://g.com/q", graphQL: gql, volatile: []))
    }

    func testGraphQLBatchHasNoKey() {
        XCTAssertNil(DataMatch.key(method: "POST", url: "https://g.com/q", body: #"[{"query":"{x}"}]"#.data(using: .utf8), volatile: []))
    }

    func testNonGraphQLBodyIsNotPartOfKey() {
        XCTAssertEqual(DataMatch.key(method: "POST", url: "https://a.com/x", body: Data(#"{"a":1}"#.utf8), volatile: []),
                       "POST https://a.com/x")
    }

    func testScrubJSONAtAnyDepthNotGenericToken() {
        let out = Scrub.json(#"{"a":{"access_token":"s","token":"keep"},"list":[{"otp":"1"}]}"#)
        XCTAssertTrue(out.contains(#""access_token":"<removed>""#))
        XCTAssertTrue(out.contains(#""otp":"<removed>""#))
        XCTAssertTrue(out.contains(#""token":"keep""#))
        XCTAssertEqual(Scrub.json("not json"), "not json")
    }

    func testScrubURLAndHeaders() {
        XCTAssertEqual(Scrub.url("https://a.com/x?refresh_token=abc&q=1"), "https://a.com/x?refresh_token=%3Cremoved%3E&q=1")
        XCTAssertEqual(Scrub.headers(["authorization": "x", "Content-Type": "application/json", "Content-Length": "9", "Set-Cookie": "c"]),
                       ["Content-Type": "application/json"])
    }

    func testScrubbedQueryStillMatchesLiveRequest() {
        let recorded = Scrub.url("https://a.com/x?otp=123&q=1")
        XCTAssertEqual(DataMatch.key(method: "GET", url: recorded, graphQL: nil, volatile: []),
                       DataMatch.key(method: "GET", url: "https://a.com/x?otp=999&q=1", graphQL: nil, volatile: []))
    }

    func testExcludedHostsUseDefaultsWhenEmpty() {
        XCTAssertTrue(DataRules.isExcluded(host: "IAM.example.com", list: []))
        XCTAssertTrue(DataRules.isExcluded(host: "identity-api.example.com", list: []))
        XCTAssertFalse(DataRules.isExcluded(host: "iam.example.com", list: ["auth."]))
        XCTAssertFalse(DataRules.isExcluded(host: "graph.example.com", list: []))
    }

    func testServerRepeatsLastAndStopsWhenOff() {
        let data = RecordedData(entries: [entry("d-00000001", step: nil, status: 1), entry("d-00000002", step: nil, status: 2)])
        let server = DataServer(ServedData.make(from: data, excludeHosts: [], volatileParams: [], mocked: ["GET a.com/x"]))
        XCTAssertEqual(server.answer(method: "GET", url: "https://a.com/x", body: nil)?.status, 1)
        XCTAssertEqual(server.answer(method: "GET", url: "https://a.com/x", body: nil)?.status, 2)
        XCTAssertEqual(server.answer(method: "GET", url: "https://a.com/x", body: nil)?.status, 2)
        XCTAssertNil(server.answer(method: "GET", url: "https://a.com/y", body: nil))
        server.off()
        XCTAssertNil(server.answer(method: "GET", url: "https://a.com/x", body: nil))
    }

    func testServerNeverAnswersExcludedHosts() {
        let data = RecordedData(entries: [entry("d-00000001", step: nil, url: "https://iam.example.com/token")])
        let served = ServedData.make(from: data, excludeHosts: [], volatileParams: [],
                                     mocked: ["GET iam.example.com/token"])
        XCTAssertTrue(served.entries.isEmpty)
        XCTAssertNil(DataServer(served).answer(method: "GET", url: "https://iam.example.com/token", body: nil))
    }

    func testServerLoadReadsServedFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let served = ServedData.make(from: RecordedData(entries: [entry("d-00000001", step: nil)]), excludeHosts: [], volatileParams: [], mocked: ["GET a.com/x"])
        try JSONEncoder().encode(served).write(to: url)
        XCTAssertEqual(DataServer.load(contentsOf: url)?.answer(method: "GET", url: "https://a.com/x", body: nil)?.status, 200)
    }

    func testServerLoadRejectsGarbage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertNil(DataServer.load(contentsOf: dir.appendingPathComponent("missing.json")))
        let bad = dir.appendingPathComponent("bad.json"); try Data("{".utf8).write(to: bad)
        XCTAssertNil(DataServer.load(contentsOf: bad))
        let empty = dir.appendingPathComponent("empty.json"); try Data().write(to: empty)
        XCTAssertNil(DataServer.load(contentsOf: empty))
    }

    func testMergeKeepsLaunchAndKeptStepsThenNew() {
        let old = RecordedData(entries: [entry("d-00000001", step: nil), entry("d-00000002", step: "s1"), entry("d-00000003", step: "s2")])
        let kept = RecordedData.merged(old: old, keptSteps: ["s1"], launch: nil, new: [entry("d-00000004", step: "s9")])
        XCTAssertEqual(kept.entries.map(\.id), ["d-00000001", "d-00000002", "d-00000004"])
        let fresh = RecordedData.merged(old: old, keptSteps: [], launch: [entry("d-00000005", step: nil)], new: [])
        XCTAssertEqual(fresh.entries.map(\.id), ["d-00000005"])
    }

    func testEndpointKey() {
        XCTAssertEqual(Endpoint.key(method: "get", host: "API.Example.com", path: "/v2/shelf", op: nil), "GET api.example.com/v2/shelf")
        XCTAssertEqual(Endpoint.key(method: "POST", host: "gql.example.com", path: "/graphql", op: "getContent"), "gql:getContent")
        XCTAssertEqual(Endpoint.key(method: "GET", url: "https://api.example.com/v2/shelf?page=2&t=9", op: nil), "GET api.example.com/v2/shelf")
    }

    /// The probe's request rows carry `URL.path` (no trailing slash), recorded data `URLComponents.path` (with it):
    /// both name the same endpoint.
    func testEndpointKeyDropsOneTrailingSlash() {
        let row = RunRequest(method: "GET", host: "api.example.com", path: "/v2/shelf", status: 200)
        XCTAssertEqual(Endpoint.key(method: "GET", url: "https://api.example.com/v2/shelf/?page=2", op: nil), row.endpoint)
        XCTAssertEqual(Endpoint.key(method: "GET", host: "api.example.com", path: "/v2/shelf/", op: nil), "GET api.example.com/v2/shelf")
        XCTAssertEqual(Endpoint.key(method: "GET", host: "api.example.com", path: "/", op: nil), "GET api.example.com/")
        XCTAssertEqual(Endpoint.key(method: "GET", host: "api.example.com", path: "/a//", op: nil), "GET api.example.com/a/")
    }

    func testServedKeepsOnlyMockedEndpoints() {
        let data = RecordedData(entries: [
            entry("d-1", step: nil, url: "https://api.example.com/a"), entry("d-2", step: nil, url: "https://api.example.com/b"),
            entry("d-3", step: nil, url: "https://gql.example.com/graphql", op: "getContent", vars: #"{"id":1}"#),
            entry("d-4", step: nil, url: "https://gql.example.com/graphql", op: "getContent", vars: #"{"id":2}"#),
        ])
        let served = ServedData.make(from: data, excludeHosts: [], volatileParams: [], mocked: ["GET api.example.com/a", "gql:getContent"])
        XCTAssertEqual(served.entries.count, 3)
    }

    // MARK: The recorded answer behind an edit

    private let oldFile = #"{"schema":1,"entries":[{"id":"d-1","method":"GET","url":"https://api.example.com/a","status":500,"headers":{},"body":"x","edited":true}]}"#

    func testOldDataFileLoads() throws {
        let data = try JSONDecoder().decode(RecordedData.self, from: Data(oldFile.utf8))
        XCTAssertEqual(data.entries.map(\.edited), [true])
        XCTAssertNil(data.entries[0].original)
        // Nor is it written, so the file stays as an older SCOUT knows it.
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(data), as: UTF8.self).contains("original"))
    }

    func testOriginalIsNeverServed() throws {
        var e = entry("d-1", step: nil, url: "https://api.example.com/a", status: 500)
        e.original = .init(status: 200, body: "recorded")
        let served = ServedData.make(from: RecordedData(entries: [e]), excludeHosts: [], volatileParams: [], mocked: ["GET api.example.com/a"])
        XCTAssertEqual(served.entries.map(\.status), [500])
        let text = String(decoding: try JSONEncoder().encode(served), as: UTF8.self)
        XCTAssertFalse(text.contains("recorded") || text.contains("original"), text)
    }

    // MARK: Merge with mocks on

    private let page = "https://api.example.com/page"

    private func edited(_ id: String, step: String?, status: Int) -> RecordedEntry {
        var e = entry(id, step: step, url: page, status: status)
        e.edited = true
        return e
    }

    /// Step `s1` is kept, `/page` is mocked.
    private func mergeMocked(_ old: [RecordedEntry], launch: [RecordedEntry]? = nil, new: [RecordedEntry] = [],
                             served: [String: String] = [:]) -> RecordedData {
        RecordedData.merged(old: RecordedData(entries: old), keptSteps: ["s1"], launch: launch, new: new,
                            mocked: ["GET api.example.com/page"], served: served, volatile: DataRules.defaultVolatileParams)
    }

    func testMockedEntriesSurviveReplacedSteps() {
        var old = edited("d-1", step: "s2", status: 500)
        old.url += "?t=1"
        old.original = .init(status: 200, body: "recorded")
        let data = mergeMocked([old], served: ["GET " + page: "s9"])
        old.step = "s9"
        XCTAssertEqual(data.entries, [old])
    }

    func testUnservedMockMovesToLaunch() {
        let data = mergeMocked([edited("d-1", step: "s2", status: 500)], served: ["GET https://api.example.com/other": "s9"])
        XCTAssertEqual(data.entries, [edited("d-1", step: nil, status: 500)])
    }

    /// Only an entry whose step is gone moves.
    func testMockedEntriesOfKeptStepsAndLaunchStay() {
        let old = [edited("d-1", step: nil, status: 500), edited("d-2", step: "s1", status: 404)]
        XCTAssertEqual(mergeMocked(old, launch: [], served: ["GET " + page: "s9"]).entries, old)
    }

    func testOtherEndpointsAreReplaced() {
        let old = [entry("d-1", step: nil), entry("d-2", step: "s1"), entry("d-3", step: "s2")]
        XCTAssertEqual(mergeMocked(old, new: [entry("d-4", step: "s9")]).entries.map(\.id), ["d-1", "d-2", "d-4"])
        XCTAssertEqual(mergeMocked(old, launch: [entry("d-5", step: nil)]).entries.map(\.id), ["d-2", "d-5"])
    }

    func testOrderOfRepeatsKept() {
        let data = mergeMocked([edited("d-1", step: "s2", status: 500), entry("d-2", step: nil, url: page)],
                               launch: [entry("d-3", step: nil, url: page, status: 201)],
                               new: [entry("d-4", step: "s9", url: page, status: 202)], served: ["GET " + page: "s9"])
        XCTAssertEqual(data.entries.map(\.status), [500, 200, 201, 202])
    }

    func testServedDataStillAnswers() {
        let data = mergeMocked([edited("d-1", step: "s2", status: 500), entry("d-2", step: "s2", url: page)],
                               served: ["GET " + page: "s9"])
        let server = DataServer(ServedData.make(from: data, excludeHosts: [], volatileParams: [], mocked: ["GET api.example.com/page"]))
        XCTAssertEqual((0..<3).map { _ in server.answer(method: "GET", url: page, body: nil)?.status }, [500, 200, 200])
    }
}

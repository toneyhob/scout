import Hummingbird
import UITest
import XCTest
@testable import Host

/// A test is saved whole, so an edit made from an old copy is refused: it would undo what came between.
final class StaleEditTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private let bundle = "com.example.app"
    private let changed = "This test changed since it was opened"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("stale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = TestStore(root: root)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func makeTest() throws -> UITestCase {
        var t = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "Apple TV", osVersion: "27.0")
        t.steps = [Step(id: "s1", action: .press(.select))]
        try store.save(t)
        return try load(t)
    }

    private func load(_ t: UITestCase) throws -> UITestCase { try store.load(bundleId: bundle, id: t.id) }

    private func json(_ t: UITestCase) throws -> Data {
        try Data(contentsOf: store.testDir(bundle, t.id).appendingPathComponent("test.json"))
    }

    private func refusal(_ body: () async throws -> Any) async -> HTTPError? {
        do { _ = try await body(); return nil } catch { return error as? HTTPError }
    }

    /// Asks the real server, with the number as a page or a tool sends it.
    func testPutOfAnOldCopy() async throws {
        var opt = ServerOptions()
        opt.port = try CallerCheckTests.freePort()
        opt.webDir = root.path
        opt.testRoot = root
        let server = Task { [opt] in try await Server.run(opt) }
        func send(_ method: String, _ t: UITestCase, _ body: [String: Any]? = nil) async throws -> (Int?, [String: Any]) {
            var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(opt.port)/api/tests/\(bundle)/\(t.id)")))
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try body.map { try JSONSerialization.data(withJSONObject: $0) }
            let deadline = ContinuousClock.now + .seconds(10)
            while true {
                do {
                    let (data, response) = try await URLSession.shared.data(for: request)
                    return ((response as? HTTPURLResponse)?.statusCode, try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
                } catch let e as URLError where e.code == .cannotConnectToHost && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        let result = await Task {
            let t = try makeTest()
            let opened = try await send("GET", t).1
            var mine = opened
            for name in ["First", "Second", "Third"] {
                mine["name"] = name
                let (status, answer) = try await send("PUT", t, mine)
                XCTAssertEqual(status, 200)
                XCTAssertEqual(Array(answer.keys), ["updatedAt"])
                XCTAssertEqual(try load(t).name, name)
                XCTAssertEqual(answer["updatedAt"] as? Double, try load(t).updatedAt)
                mine["updatedAt"] = answer["updatedAt"]
            }
            let before = try json(t)
            let (status, answer) = try await send("PUT", t, opened)
            XCTAssertEqual(status, 409)
            XCTAssertEqual((answer["error"] as? [String: Any])?["message"] as? String, changed)
            XCTAssertEqual(try json(t), before)
        }.result
        server.cancel()
        _ = await server.result
        try result.get()
    }

    /// The tools send what `JSONSerialization` made of the Host's answer. A digit lost there would refuse every edit.
    func testTheNumberSurvivesTheTools() throws {
        var t = try makeTest()
        for _ in 0..<20_000 {
            t.updatedAt = Double.random(in: 1_600_000_000...2_000_000_000)
            let copy = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: JSONEncoder().encode(t)))
            let back = try JSONDecoder().decode(UITestCase.self, from: copy).updatedAt
            guard back == t.updatedAt else { return XCTFail("\(t.updatedAt) came back as \(back)") }
        }
    }

    func testRecordingAndPlayingComeFirst() async throws {
        var old = try makeTest()
        try store.save(old)
        old.name = "Old"
        let before = try json(old)
        for text in ["This test is being recorded — stop recording first", "A test is playing — stop it first"] {
            let refused = await refusal {
                try await putTest(old, bundleId: bundle, id: old.id, store: store, by: .page) { _, _ in throw HTTPError(.conflict, message: text) }
            }
            XCTAssertEqual(refused?.body, text)
        }
        let refused = await refusal { try await putTest(old, bundleId: bundle, id: old.id, store: store, by: .page) { _, _ in } }
        XCTAssertEqual(refused?.status, .conflict)
        XCTAssertEqual(refused?.body, changed)
        XCTAssertEqual(try json(old), before)
    }

    /// The page keeps its copy over a run, an accepted screen and edited answers, so none of them may move the number.
    func testWhatThePageDoesNotHearOfLeavesTheNumber() async throws {
        let t = try makeTest(), before = try json(t)
        try store.saveStepScreen(StepScreen(settled: true), bundleId: bundle, testId: t.id, stepId: "s1")
        try store.saveData(RecordedData(entries: [RecordedEntry(
            id: "d-00000001", step: "s1", method: "GET", url: "https://api.example.com/home", op: nil, vars: nil, status: 200,
            headers: [:], body: "{}", edited: false)]), bundleId: bundle, testId: t.id)
        try editEntry(store: store, bundleId: bundle, testId: t.id, entryId: "d-00000001", edit: .init(status: 500, body: ""), by: .page)
        try await restoreEntry(store: store, bundleId: bundle, testId: t.id, entryId: "d-00000001", by: .page) { _, _ in }
        try removeEntry(store: store, bundleId: bundle, testId: t.id, entryId: "d-00000001", by: .page)

        let run = TestRun(id: store.newRunId(), testId: t.id, bundleId: bundle, udid: "U", device: t.device, osVersion: t.osVersion,
                          startedAt: 1, finishedAt: 2, status: .passed,
                          steps: [RunStep(stepId: "s1", status: .passed, settled: true, screenshot: true)])
        try store.saveRun(run)
        try store.savePlayed(store.played(t, appVersion: nil), runId: run.id)
        let frame = try store.runImageURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1")
        try FileManager.default.createDirectory(at: frame.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: frame)
        _ = try await ScreenPass(store: store, onRun: { _ in }).accept(run: run, stepId: "s1", by: .page)

        XCTAssertEqual(try json(t), before)
        XCTAssertNoThrow(try saveTest(t, store: store, by: .page))
    }
}

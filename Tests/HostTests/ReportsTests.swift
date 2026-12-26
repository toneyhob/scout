import CoreGraphics
import Hummingbird
import ImageIO
import UITest
import UniformTypeIdentifiers
import XCTest
@testable import Host

final class ReportsTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private let fm = FileManager.default
    private let bundle = "com.example.app"
    /// 2026-12-23 14:32 on this Mac's clock.
    private let clock = Calendar(identifier: .gregorian).date(
        from: DateComponents(year: 2026, month: 12, day: 23, hour: 14, minute: 32))!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("reports-\(UUID().uuidString)")
        store = TestStore(root: root)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    // MARK: - Helpers

    private func reports(appName: String? = "Example App") -> Reports {
        Reports(store: store, scoutVersion: "0.6.0", appName: { _, _ in appName }, now: { [clock] in clock })
    }

    private func makeTest(_ name: String = "Home") throws -> UITestCase {
        var t = try store.create(name: name, bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        t.steps = [Step(id: "a", action: .press(.down)), Step(id: "b", action: .press(.select))]
        t.updatedAt = try store.save(t)
        return t
    }

    /// Stores a run as `Runner` does. `error` shows in the report, so it tells runs apart.
    @discardableResult
    private func play(_ t: UITestCase, _ id: String = "r-00000001", at: Double = 1, status: RunStatus = .passed,
                      error: String? = nil, pending: Bool = false, steps: [RunStep] = []) throws -> TestRun {
        let run = TestRun(id: id, testId: t.id, bundleId: bundle, udid: "SIM-1", device: "Apple TV", osVersion: "27.0",
                          startedAt: at, finishedAt: status == .running ? nil : at + 1, status: status, error: error,
                          steps: steps, screensPending: pending)
        try store.saveRun(run)
        try store.savePlayed(store.played(t, appVersion: "4.2 (118)"), runId: id)
        return run
    }

    private func make(_ runs: [(test: String, run: String?)], title: String? = nil, lang: String? = nil,
                      with r: Reports? = nil, playing: Set<String> = [], comparing: Set<String> = []) async throws -> ReportFile {
        try await (r ?? reports()).make(
            ReportRequest(bundleId: bundle, runs: runs.map { .init(testId: $0.test, runId: $0.run) }, title: title, lang: lang),
            playing: { playing.contains($0) }, comparing: { comparing.contains($0) })
    }

    private func html(_ f: ReportFile) throws -> String { try String(contentsOfFile: f.path, encoding: .utf8) }

    private func files() -> [String] {
        (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("reports").path)) ?? []
    }

    /// The request is refused with this answer and leaves no file.
    private func assertRefused(_ status: HTTPResponse.Status, _ message: String? = nil, _ body: () async throws -> ReportFile,
                               file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("expected \(status)", file: file, line: line)
        } catch let e as HTTPError {
            XCTAssertEqual(e.status, status, file: file, line: line)
            if let message { XCTAssertEqual(e.body, message, file: file, line: line) }
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
        XCTAssertEqual(files(), [], file: file, line: line)
    }

    private func assertNoFile(_ id: String, line: UInt = #line) {
        XCTAssertThrowsError(try reports().file(id: id), line: line) {
            XCTAssertEqual(($0 as? HTTPError)?.status, .notFound, line: line)
        }
    }

    private func writePNG(_ url: URL) throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    // MARK: - Refused requests

    func testInvalidData() async throws {
        let t = try makeTest()
        try play(t)
        await assertRefused(.badRequest, "Invalid data") { try await make([]) }
        await assertRefused(.badRequest, "Invalid data") { try await make([(t.id, nil)], lang: "de") }
    }

    func testPlaying() async throws {
        let t = try makeTest()
        try play(t)
        await assertRefused(.conflict, "A test is playing — wait for it to finish, then make the report") {
            try await make([(t.id, nil)], playing: [t.id])
        }
    }

    func testComparing() async throws {
        let message = "This test's screens are still being compared — try again in a moment"
        let t = try makeTest(), other = try makeTest("Other")
        try play(t)
        try play(other, "r-00000002", pending: true)
        await assertRefused(.conflict, message) { try await make([(t.id, nil)], comparing: [t.id]) }
        await assertRefused(.conflict, message) { try await make([(other.id, nil)]) }
        await assertRefused(.conflict, message) { try await make([(t.id, nil), (other.id, "r-00000002")]) }
    }

    func testRunIsGone() async throws {
        let t = try makeTest()
        try play(t)
        for id in ["r-0000000f", "../../test", ""] {
            await assertRefused(.notFound, "This run is gone: SCOUT keeps the last 10 runs of a test") {
                try await make([(t.id, nil), (t.id, id)])
            }
        }
    }

    func testNotPlayedYet() async throws {
        let t = try makeTest()
        await assertRefused(.notFound, "“Home” hasn't been played yet") { try await make([(t.id, nil)]) }
    }

    /// SCOUT quit while the test was playing: the run has no end, and nothing plays it any more.
    func testUnfinishedRun() async throws {
        let t = try makeTest()
        try play(t, "r-00000002", at: 2, status: .running)
        await assertRefused(.notFound, "“Home” hasn't been played yet") { try await make([(t.id, nil)]) }
        await assertRefused(.conflict, "A test is playing — wait for it to finish, then make the report") {
            try await make([(t.id, "r-00000002")])
        }
        try play(t, "r-00000001", at: 1, error: "older")
        let f = try await make([(t.id, nil)])
        XCTAssertTrue(try html(f).contains("older"))
    }

    func testUnknownTest() async throws {
        for id in ["t-0000000f", "../test"] {
            await assertRefused(.notFound, "Couldn't find this test") { try await make([(id, nil)]) }
        }
        await assertRefused(.notFound, "Couldn't find this test") {
            try await reports().make(ReportRequest(bundleId: "../x", runs: [.init(testId: "t-0000000f")]),
                                     playing: { _ in false }, comparing: { _ in false })
        }
    }

    // MARK: - What a report holds

    func testNewestFinishedRun() async throws {
        let t = try makeTest()
        try play(t, "r-00000001", at: 1, error: "first")
        try play(t, "r-00000003", at: 3, error: "third")
        try play(t, "r-00000002", at: 2, error: "second")
        let newest = try html(try await make([(t.id, nil)]))
        XCTAssertTrue(newest.contains("third"))
        XCTAssertFalse(newest.contains("second"))
        let given = try html(try await make([(t.id, "r-00000001")]))
        XCTAssertTrue(given.contains("first"))
        XCTAssertFalse(given.contains("third"))
    }

    func testSameRunIsListedOnce() async throws {
        let t = try makeTest()
        try play(t, "r-00000001", at: 1)
        try play(t, "r-00000002", at: 2)
        let page = try html(try await make([(t.id, nil), (t.id, "r-00000002"), (t.id, "r-00000001")]))
        XCTAssertEqual(page.components(separatedBy: "<section").count - 1, 2)
    }

    func testTitle() async throws {
        let a = try makeTest("Home"), b = try makeTest("Player")
        try play(a)
        try play(b, "r-00000002")
        let both: [(test: String, run: String?)] = [(a.id, nil), (b.id, nil)]
        func title(_ f: ReportFile) throws -> String {
            let page = try html(f)
            return String(page[page.range(of: "<title>")!.upperBound..<page.range(of: "</title>")!.lowerBound])
        }
        let given = try await make(both, title: "Nightly")
        XCTAssertEqual(try title(given), "Nightly")
        let one = try await make([(a.id, nil)], title: " ")
        XCTAssertEqual(try title(one), "Home")
        let app = try await make(both)
        XCTAssertEqual(try title(app), "Example App")
        let unknown = try await make(both, with: reports(appName: nil))
        XCTAssertEqual(try title(unknown), bundle)
    }

    func testLanguage() async throws {
        let t = try makeTest()
        try play(t)
        for (given, used) in [(nil, "en"), ("en", "en"), ("th", "th")] {
            let page = try html(try await make([(t.id, nil)], lang: given))
            XCTAssertTrue(page.contains("<html lang=\"\(used)\">"), used)
        }
    }

    func testImages() async throws {
        let t = try makeTest()
        let run = try play(t, steps: [
            RunStep(stepId: "a", status: .passed, settled: true, screenshot: true, screen: ScreenResult(status: .differs)),
            // Its image is not on disk.
            RunStep(stepId: "b", status: .passed, settled: true, screenshot: true),
        ])
        try writePNG(store.runImageURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "a"))
        try writePNG(store.runOverlayURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "a"))
        let page = try html(try await make([(t.id, nil)]))
        XCTAssertEqual(page.components(separatedBy: "data:image/jpeg;base64,").count - 1, 2)
        XCTAssertTrue(page.contains(ReportText.of(.en).noImage))
    }

    func testUneditedByLaterEdits() async throws {
        let t = try makeTest()
        try play(t)
        let before = try await make([(t.id, "r-00000001")])
        var edited = t
        edited.name = "Renamed"
        edited.steps.removeLast()
        try saveTest(edited, store: store, by: .page)
        let after = try await make([(t.id, "r-00000001")])
        XCTAssertNotEqual(before.id, after.id)
        XCTAssertEqual(try html(before), try html(after))
    }

    // MARK: - Files

    func testNames() async throws {
        let t = try makeTest()
        try play(t)
        let f = try await make([(t.id, nil)], title: "a/b: ทดสอบ")
        XCTAssertEqual(f.name, "2026-12-23 1432 a-b- ทดสอบ.html")
        XCTAssertEqual(f.path, root.appendingPathComponent("reports").appendingPathComponent(f.name).path)
        XCTAssertEqual(f.size, try Data(contentsOf: URL(fileURLWithPath: f.path)).count)
        XCTAssertNotNil(f.id.range(of: "^rp-[0-9a-f]{12}$", options: .regularExpression))

        let long = String(repeating: "กิ", count: 150)
        var names: [String] = []
        for _ in 1...3 { names.append(try await make([(t.id, nil)], title: long).name) }
        for (name, end) in zip(names, [".html", " 2.html", " 3.html"]) {
            XCTAssertLessThanOrEqual(name.utf8.count, 200)
            XCTAssertGreaterThan(name.utf8.count, 190)
            let title = name.dropFirst("2026-12-23 1432 ".count).dropLast(end.count)
            XCTAssertTrue(name.hasSuffix(end) && title.allSatisfy { $0 == "กิ" }, name)
        }
        XCTAssertEqual(Set(files()), Set(names + [f.name]), "no temporary file is left")
    }

    func testFailureLeavesNoFile() async throws {
        let t = try makeTest()
        try play(t)
        let dir = root.appendingPathComponent("reports")
        try Data("in the way".utf8).write(to: dir)
        await assertRefused(.internalServerError, "Couldn't write the report") { try await make([(t.id, nil)]) }
        XCTAssertEqual(try String(contentsOf: dir, encoding: .utf8), "in the way")
    }

    func testFoundAfterRestart() async throws {
        let t = try makeTest()
        try play(t)
        // The disk hands "é" back in another form than it was given.
        for title in ["Nightly", "Café", "ทดสอบ"] {
            let f = try await make([(t.id, nil)], title: title)
            XCTAssertEqual(try Data(contentsOf: reports().file(id: f.id)), try Data(contentsOf: URL(fileURLWithPath: f.path)))
        }
        for id in ["../test", "rp-000000000000", "", files()[0]] { assertNoFile(id) }
    }

    func testReportIsKept() async throws {
        let t = try makeTest()
        try play(t)
        let f = try await make([(t.id, nil)])
        for _ in 1...2 { _ = try fileResponse(reports().file(id: f.id), name: f.name, type: "text/html", remove: false) }
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-48 * 3600)], ofItemAtPath: f.path)
        TestImports(store: store).reset()
        XCTAssertTrue(fm.fileExists(atPath: f.path))
    }

    // MARK: - Routes

    /// Asked of the real server on a free port.
    func testDownloadHeaders() async throws {
        let t = try makeTest("Café ทดสอบ")
        try play(t)
        var opt = ServerOptions()
        opt.port = try CallerCheckTests.freePort()
        opt.webDir = root.appendingPathComponent("web").path
        opt.testRoot = root
        let server = Task { [opt] in try await Server.run(opt) }
        defer { server.cancel() }
        let url = "http://127.0.0.1:\(opt.port)/api/reports"
        func post(_ body: String) async throws -> (Data, Int) {
            var r = URLRequest(url: URL(string: url)!)
            r.httpMethod = "POST"
            r.httpBody = Data(body.utf8)
            let (data, answer) = try await URLSession.shared.data(for: r)
            return (data, (answer as! HTTPURLResponse).statusCode)
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while (try? await post("")) == nil {
            guard ContinuousClock.now < deadline else { return XCTFail("the server didn't start") }
            try await Task.sleep(for: .milliseconds(50))
        }
        for body in ["", "{", "{}", #"{"bundleId":"com.example.app","runs":[]}"#] {
            let (data, status) = try await post(body)
            XCTAssertEqual(status, 400, body)
            XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("Invalid data"), body)
        }

        let (_, status) = try await post(#"{"bundleId":"com.example.app","runs":[{"testId":"t-0000000f"}]}"#)
        XCTAssertEqual(status, 404)

        // Not made by the server: SCOUT's version is set in main.swift, which does not run in a test.
        let f = try await make([(t.id, nil)])
        for _ in 1...2 {
            let (body, answer) = try await URLSession.shared.data(from: URL(string: "\(url)/\(f.id)")!)
            let http = answer as! HTTPURLResponse
            XCTAssertEqual(http.statusCode, 200)
            XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "text/html; charset=utf-8")
            XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Disposition"), attachment(f.name))
            XCTAssertEqual(body, try Data(contentsOf: URL(fileURLWithPath: f.path)))
        }
        let (_, gone) = try await URLSession.shared.data(from: URL(string: "\(url)/rp-000000000000")!)
        XCTAssertEqual((gone as! HTTPURLResponse).statusCode, 404)
    }
}

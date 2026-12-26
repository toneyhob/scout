import CoreGraphics
import ImageIO
import XCTest
import Hummingbird
import UITest
@testable import Host

final class ChangeLogTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private let bundle = "com.example.app"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("changelog-\(UUID().uuidString)")
        store = TestStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private func makeTest(steps: [String] = ["s1"]) throws -> UITestCase {
        var t = try store.create(name: "T", bundleId: bundle, platform: "tvOS", device: "Apple TV 4K", osVersion: "18.0")
        t.steps = steps.map {
            Step(id: $0, action: .press(.select), target: StepTarget(label: "Label \($0)", frame: Rect(x: 0, y: 0, w: 1, h: 1)),
                 screenshot: true, screen: true, checks: [Check(id: "c-\($0)", kind: .noApiErrors)])
        }
        t.updatedAt = try store.save(t)
        return t
    }

    private func changes(_ t: UITestCase) -> [TestChange] { store.loadChanges(bundleId: bundle, testId: t.id) }

    private func file(_ t: UITestCase) -> URL { root.appendingPathComponent("tests/\(bundle)/\(t.id)/changes.json") }

    private func change(_ subject: String) -> TestChange {
        TestChange(at: 1, by: .page, kind: .mockOn, subject: subject, weakens: false)
    }

    /// A recorded entry "d-0000000a" answering 200.
    private func addEntry(_ t: UITestCase) throws {
        let entry = RecordedEntry(id: "d-0000000a", step: "s1", method: "GET", url: "https://api.example.com/home?token=secret",
                                  op: nil, vars: nil, status: 200, headers: ["X-Private": "header"], body: "old", edited: false)
        try store.saveData(RecordedData(entries: [entry]), bundleId: bundle, testId: t.id)
    }

    private func edit(_ t: UITestCase, _ status: Int, _ body: String) throws {
        try editEntry(store: store, bundleId: bundle, testId: t.id, entryId: "d-0000000a",
                      edit: EntryEditRequest(status: status, body: body), by: .page)
    }

    /// A 192×108 frame of one gray level.
    private func png(_ url: URL, _ gray: CGFloat) throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 192, height: 108, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 192, height: 108))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    /// A stored run of `t` whose frames have the given gray levels; the recording's frames are white.
    private func makeRun(_ t: UITestCase, _ grays: [String: CGFloat], fullVideo: String? = nil) throws -> TestRun {
        let run = TestRun(id: store.newRunId(), testId: t.id, bundleId: bundle, udid: "U", device: t.device, osVersion: t.osVersion,
                          startedAt: 1, finishedAt: 2, status: .passed,
                          steps: t.steps.map {
                              RunStep(stepId: $0.id, status: .passed, settled: true, screenshot: true,
                                      videoRect: $0.id == fullVideo ? PlayerRect(x: 0, y: 0, width: 1920, height: 1080) : nil)
                          },
                          screenInputs: ScreenInputs(editedEndpoints: [], maxDiffPercent: 0.1, minSpotPercent: 0.002))
        for (id, gray) in grays {
            try png(store.stepImageURL(bundleId: bundle, testId: t.id, stepId: id), 1)
            try store.saveStepScreen(StepScreen(settled: true), bundleId: bundle, testId: t.id, stepId: id)
            try png(store.runImageURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: id), gray)
        }
        try store.saveRun(run)
        return run
    }

    private func pass() -> ScreenPass { ScreenPass(store: store, onRun: { _ in }) }

    // MARK: - Edits

    func testSaveLogsTheDiff() throws {
        var t = try makeTest()
        t.steps[0].checks = []
        try saveTest(t, store: store, by: .ai)
        XCTAssertEqual(try store.load(bundleId: bundle, id: t.id).steps[0].checks, [])
        let logged = changes(t)
        XCTAssertEqual(logged.map(\.kind), [.checkRemoved])
        XCTAssertEqual(logged.first?.by, .ai)
        XCTAssertEqual(logged.first?.step, 1)
        XCTAssertEqual(logged.first?.weakens, true)
        XCTAssertEqual(try XCTUnwrap(logged.first).at, Date().timeIntervalSince1970, accuracy: 60)
    }

    func testSaveOfAMissingTestIsNotFound() throws {
        let t = try makeTest()
        try store.delete(bundleId: bundle, id: t.id)
        XCTAssertThrowsError(try saveTest(t, store: store, by: .page)) {
            XCTAssertEqual($0 as? TestStoreError, .notFound)
        }
        XCTAssertFalse(try store.exists(bundleId: bundle, id: t.id))
    }

    func testEntryEdit() throws {
        let t = try makeTest()
        try addEntry(t)
        try edit(t, 500, "private body")
        var entry = try XCTUnwrap(store.loadData(bundleId: bundle, testId: t.id).entries.first)
        XCTAssertEqual(entry.status, 500)
        XCTAssertEqual(entry.body, "private body")
        XCTAssertTrue(entry.edited)
        var logged = changes(t)
        XCTAssertEqual(logged.map(\.kind), [.answerEdited])
        XCTAssertEqual(logged[0].subject, "GET api.example.com/home")
        XCTAssertEqual(logged[0].from, "200")
        XCTAssertEqual(logged[0].to, "500")
        XCTAssertFalse(logged[0].weakens)

        try edit(t, 500, "other body")
        logged = changes(t)
        XCTAssertEqual(logged.count, 2)
        XCTAssertEqual(logged[1].from, "500")
        XCTAssertEqual(logged[1].to, "500")

        try edit(t, 500, "other body")
        XCTAssertEqual(changes(t).count, 2)
        entry = try XCTUnwrap(store.loadData(bundleId: bundle, testId: t.id).entries.first)
        XCTAssertEqual(entry.body, "other body")

        try removeEntry(store: store, bundleId: bundle, testId: t.id, entryId: "d-0000000a", by: .ai)
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: t.id).entries, [])
        logged = changes(t)
        XCTAssertEqual(logged.map(\.kind), [.answerEdited, .answerEdited, .answerRemoved])
        XCTAssertEqual(logged[2].subject, "GET api.example.com/home")
        XCTAssertEqual(logged[2].by, .ai)

        let text = try String(contentsOf: file(t), encoding: .utf8)
        for secret in ["body", "secret", "header"] { XCTAssertFalse(text.contains(secret), secret) }
    }

    // MARK: - The recorded answer behind an edit

    private func entry(_ t: UITestCase) throws -> RecordedEntry {
        try XCTUnwrap(store.loadData(bundleId: bundle, testId: t.id).entries.first)
    }

    private func restore(_ t: UITestCase, checkIdle: (String, String) async throws -> Void = { _, _ in }) async throws {
        try await restoreEntry(store: store, bundleId: bundle, testId: t.id, entryId: "d-0000000a", by: .ai, checkIdle: checkIdle)
    }

    private func assertRestoreRefused(_ t: UITestCase, _ message: String, line: UInt = #line,
                                      checkIdle: (String, String) async throws -> Void = { _, _ in }) async throws {
        let before = try entry(t), logged = changes(t)
        do {
            try await restore(t, checkIdle: checkIdle)
            XCTFail("expected a conflict", line: line)
        } catch let e as HTTPError {
            XCTAssertEqual(e.status, .conflict, line: line)
            XCTAssertEqual(e.body, message, line: line)
        }
        XCTAssertEqual(try entry(t), before, line: line)
        XCTAssertEqual(changes(t), logged, line: line)
    }

    func testFirstEditKeepsOriginal() throws {
        let t = try makeTest()
        try addEntry(t)
        XCTAssertNil(try entry(t).original)
        XCTAssertFalse(DataEntrySummary(try entry(t)).canRestore)
        try edit(t, 500, "new")
        XCTAssertEqual(try entry(t).original, .init(status: 200, body: "old"))
        XCTAssertTrue(DataEntrySummary(try entry(t)).canRestore)
    }

    func testSecondEditKeepsFirstOriginal() throws {
        let t = try makeTest()
        try addEntry(t)
        try edit(t, 500, "new")
        try edit(t, 404, "newer")
        XCTAssertEqual(try entry(t).status, 404)
        XCTAssertEqual(try entry(t).original, .init(status: 200, body: "old"))
    }

    func testRestore() async throws {
        let t = try makeTest()
        try addEntry(t)
        let recorded = try entry(t)
        try edit(t, 500, "new")
        try edit(t, 404, "newer")
        try await restore(t)
        XCTAssertEqual(try entry(t), recorded)
        let logged = changes(t)
        XCTAssertEqual(logged.map(\.kind), [.answerEdited, .answerEdited, .answerEdited])
        XCTAssertEqual(logged.last?.subject, "GET api.example.com/home")
        XCTAssertEqual(logged.last?.from, "404")
        XCTAssertEqual(logged.last?.to, "200")
        XCTAssertEqual(logged.last?.by, .ai)
        // Edited again, it can be put back again.
        try edit(t, 500, "new")
        XCTAssertEqual(try entry(t).original, .init(status: 200, body: "old"))
    }

    /// Also after another edit: that one would keep an edited answer as the recorded one.
    func testRestoreWithoutOriginal() async throws {
        let refused = "This answer was changed before SCOUT kept originals"
        let t = try makeTest()
        try addEntry(t)
        try await assertRestoreRefused(t, "This answer is the recorded one already")
        var data = try store.loadData(bundleId: bundle, testId: t.id)
        data.entries[0].edited = true
        try store.saveData(data, bundleId: bundle, testId: t.id)
        try await assertRestoreRefused(t, refused)
        try edit(t, 500, "new")
        XCTAssertFalse(DataEntrySummary(try entry(t)).canRestore)
        try await assertRestoreRefused(t, refused)
    }

    func testRestoreRefusedWhileQueued() async throws {
        let t = try makeTest(), playing = "A test is playing — stop it first", bundle = bundle
        try addEntry(t)
        try edit(t, 500, "new")
        try await assertRestoreRefused(t, playing) {
            if $0 == bundle, $1 == t.id { throw HTTPError(.conflict, message: playing) }
        }
    }

    func testEntryErrorsLogNothing() throws {
        let t = try makeTest()
        try addEntry(t)
        for (id, status) in [("nope", HTTPResponse.Status.badRequest), ("d-0000000b", .notFound)] {
            XCTAssertThrowsError(try removeEntry(store: store, bundleId: bundle, testId: t.id, entryId: id, by: .page)) {
                XCTAssertEqual(($0 as? HTTPError)?.status, status, id)
            }
        }
        XCTAssertEqual(changes(t), [])
    }

    // MARK: - Screens

    func testAcceptLogsEachScreen() async throws {
        let t = try makeTest(steps: ["s1", "s2", "s3", "s4"])
        // As a run compared before its video was known: s4 differs, but a video fills it.
        var run = await pass().compare(try makeRun(t, ["s1": 0, "s2": 1, "s3": 0, "s4": 0], fullVideo: "s4"))
        run.steps[3].screen = ScreenResult(status: .differs)
        try store.saveRun(run)
        XCTAssertEqual(run.steps.map(\.screen?.status), [.differs, .match, .differs, .differs])

        _ = try await acceptScreens(store: store, pass: pass(), queued: false, bundleId: bundle, testId: t.id,
                                    runId: run.id, stepId: nil, by: .ai)
        let logged = changes(t)
        XCTAssertEqual(logged.map(\.kind), [.screenAccepted, .screenAccepted])
        XCTAssertEqual(logged.map(\.step), [1, 3])
        XCTAssertEqual(logged.map(\.element), ["Label s1", "Label s3"])
        XCTAssertTrue(logged.allSatisfy { $0.run == run.id && $0.weakens && $0.by == .ai })
    }

    func testAcceptOfOneScreenLogsIt() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        let run = await pass().compare(try makeRun(t, ["s1": 0, "s2": 0]))
        _ = try await acceptScreens(store: store, pass: pass(), queued: false, bundleId: bundle, testId: t.id,
                                    runId: run.id, stepId: "s2", by: .page)
        XCTAssertEqual(changes(t).map(\.step), [2])
    }

    func testAcceptAllLogsWhatItAcceptedBeforeItFailed() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        let run = await pass().compare(try makeRun(t, ["s1": 0, "s2": 0]))
        try FileManager.default.removeItem(at: store.runImageURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s2"))
        do {
            _ = try await acceptScreens(store: store, pass: pass(), queued: false, bundleId: bundle, testId: t.id,
                                        runId: run.id, stepId: nil, by: .page)
            XCTFail("expected notFound")
        } catch let e as HTTPError { XCTAssertEqual(e.status, .notFound) }
        XCTAssertEqual(changes(t).map(\.step), [1])
    }

    /// A run may start while the screens are still being compared, and keeps the list it finds.
    func testAcceptIsLoggedBeforeTheComparisonEnds() async throws {
        let t = try makeTest()
        let run = await pass().compare(try makeRun(t, ["s1": 0]))
        let seen = Seen(), store = store!, bundle = bundle
        let watching = ScreenPass(store: store, onRun: { _ in
            await seen.add(store.loadChanges(bundleId: bundle, testId: t.id).map(\.kind))
        })
        for stepId in ["s1", nil] {
            try store.saveRun(run)   // still differs, for accept all
            _ = try await acceptScreens(store: store, pass: watching, queued: false, bundleId: bundle, testId: t.id,
                                        runId: run.id, stepId: stepId, by: .page)
        }
        let kinds = await seen.kinds
        XCTAssertEqual(kinds, [[.screenAccepted], [.screenAccepted, .screenAccepted]])
    }

    func testAcceptOfTheOpeningScreenIsStepZero() async throws {
        let t = try makeTest()
        var run = try makeRun(t, [:])
        run.launch = RunLaunch(screenshot: true, settled: true)
        try png(store.runImageURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: LaunchScreen.id), 0)
        try store.saveRun(run)
        _ = try await acceptScreens(store: store, pass: pass(), queued: false, bundleId: bundle, testId: t.id,
                                    runId: run.id, stepId: LaunchScreen.id, by: .page)
        XCTAssertEqual(changes(t).map(\.step), [0])
        XCTAssertNil(changes(t).first?.element)
    }

    func testFirstBaselineIsNotLogged() async throws {
        let t = try makeTest()
        let run = try makeRun(t, ["s1": 0])
        try store.saveStepScreen(StepScreen(settled: false), bundleId: bundle, testId: t.id, stepId: "s1")
        let out = await pass().compare(run)
        XCTAssertEqual(out.steps[0].screen?.status, .newBaseline)
        XCTAssertEqual(changes(t), [])
    }

    // MARK: - The list

    func testUnreadableListDoesNotBlockEdits() throws {
        var t = try makeTest()
        try Data("{".utf8).write(to: file(t))
        XCTAssertEqual(changes(t), [])
        t.steps[0].checks = []
        try saveTest(t, store: store, by: .page)
        XCTAssertEqual(changes(t).map(\.kind), [.checkRemoved])
    }

    /// A newer SCOUT may log what this one can't read. That entry is skipped, and still there after an edit.
    func testUnreadableEntryIsSkippedAndKept() throws {
        let t = try makeTest()
        let one = change("one"), two = change("two")
        let known = try JSONEncoder().encode(one)
        let later = #"{"at":2.5,"by":"page","kind":"later","weakens":true,"extra":{"a":[1,null,false]}}"#
        try Data("[\(later),\(String(decoding: known, as: UTF8.self)),null,7]".utf8).write(to: file(t))
        XCTAssertEqual(changes(t), [one])

        try store.addChanges([two], bundleId: bundle, testId: t.id)
        XCTAssertEqual(changes(t), [one, two])
        try store.removeUndoneChanges(bundleId: bundle, testId: t.id, keepAnswers: false)
        XCTAssertEqual(changes(t), [one, two])
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file(t))) as? [Any])
        XCTAssertEqual(stored.count, 5)
        XCTAssertEqual(stored[0] as? NSDictionary, try JSONSerialization.jsonObject(with: Data(later.utf8)) as? NSDictionary)
    }

    func testNothingToAddWritesNoFile() throws {
        let t = try makeTest()
        try saveTest(t, store: store, by: .page)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(t).path))
    }

    func testParallelEdits() async throws {
        let t = try makeTest()
        let store = store!, bundle = bundle
        let edits = (0..<50).map { change("\($0)") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for c in edits { group.addTask { try store.addChanges([c], bundleId: bundle, testId: t.id) } }
            try await group.waitForAll()
        }
        XCTAssertEqual(Set(changes(t).compactMap(\.subject)), Set(edits.compactMap(\.subject)))
        XCTAssertEqual(changes(t).count, 50)
    }

    /// Each save must compare with the one before it: read, save and append are one step.
    func testParallelSaves() async throws {
        let t = try makeTest()
        let store = store!
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 1...30 {
                group.addTask {
                    while true {
                        var edited = try store.load(bundleId: t.bundleId, id: t.id)
                        edited.settings = TestSettings(stepTimeout: 100 + Double(i))
                        do {
                            try saveTest(edited, store: store, by: .page)
                            return
                        } catch let e as HTTPError where e.status == .conflict {}
                    }
                }
            }
            try await group.waitForAll()
        }
        let logged = changes(t)
        XCTAssertEqual(logged.count, 30)
        for (a, b) in zip(logged, logged.dropFirst()) { XCTAssertEqual(a.to, b.from) }
        let last = try store.load(bundleId: bundle, id: t.id).settings?.stepTimeout
        XCTAssertEqual(logged.last?.to, last.map { "\(Int($0))" })
    }

    func testDuplicate() throws {
        let t = try makeTest()
        try store.addChanges([change("a")], bundleId: bundle, testId: t.id)
        XCTAssertEqual(changes(try store.duplicate(bundleId: bundle, id: t.id)), [change("a")])
    }

    /// `Runner.play` writes the played test twice, and an edit may come between.
    func testPlayedTestCarriesChanges() async throws {
        var t = try makeTest()
        t.settings = TestSettings(stepTimeout: 0.3, quiet: 0.02, selectGap: 0.05, launchTimeout: 0.3, focusRecheck: 0.1,
                                  stableFor: 0.02, idleHorizon: 0.5)
        try store.save(t)
        try store.addChanges([change("before")], bundleId: bundle, testId: t.id)
        XCTAssertEqual(store.played(t, appVersion: nil).changes, [change("before")])

        let launcher = FakeLauncher()
        launcher.set(onRelaunch: { [store, bundle, id = t.id, later = change("later")] in
            try? store!.addChanges([later], bundleId: bundle, testId: id)
        })
        let runner = Runner(store: store, signals: FakeSignals(), launcher: launcher, shots: FakeShots(), now: testClock,
                            match: RunnerTests.sameBytes)
        let run = await runner.play(test: t, udid: "U", device: "Apple TV", osVersion: "18.0", firebaseDebug: false,
                                    driver: FakeDriver(), isStopped: { false }, onUpdate: { _ in })
        XCTAssertEqual(changes(t).count, 2)
        XCTAssertEqual(store.loadPlayed(bundleId: bundle, testId: t.id, runId: run.id)?.changes, [change("before")])
    }

    /// Asks the real server, as the page and `scout mcp` do.
    func testPutLogsWhoAsked() async throws {
        var opt = ServerOptions()
        opt.port = try CallerCheckTests.freePort()
        opt.webDir = root.path
        opt.testRoot = root
        let server = Task { [opt] in try await Server.run(opt) }
        func put(_ t: UITestCase, client: String?) async throws -> Int? {
            var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(opt.port)/api/tests/\(bundle)/\(t.id)")))
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(client, forHTTPHeaderField: "X-Scout-Client")
            request.httpBody = try JSONEncoder().encode(t)
            let deadline = ContinuousClock.now + .seconds(10)
            while true {
                do {
                    return (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode
                } catch let e as URLError where e.code == .cannotConnectToHost && ContinuousClock.now < deadline {
                    // Still starting.
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        let result = await Task {
            for (client, author) in [("mcp", ChangeAuthor.ai), (nil, .page)] {
                var t = try makeTest()
                t.steps[0].checks = []
                let status = try await put(t, client: client)
                XCTAssertEqual(status, 200)
                XCTAssertEqual(changes(t).map(\.kind), [.checkRemoved])
                XCTAssertEqual(changes(t).map(\.by), [author])
            }
        }.result
        server.cancel()
        _ = await server.result
        try result.get()
    }

    func testAuthorFromHeader() throws {
        func author(_ client: String?) throws -> ChangeAuthor {
            var head = HTTPRequest(method: .put, scheme: "http", authority: "127.0.0.1", path: "/")
            head.headerFields[try XCTUnwrap(HTTPFields.Element.Name("X-Scout-Client"))] = client
            return changeAuthor(Request(head: head, body: RequestBody(buffer: ByteBuffer())))
        }
        XCTAssertEqual(try author("mcp"), .ai)
        XCTAssertEqual(try author("MCP2"), .page)
        XCTAssertEqual(try author(nil), .page)
    }
}

private actor Seen {
    var kinds: [[TestChange.Kind]] = []
    func add(_ k: [TestChange.Kind]) { kinds.append(k) }
}

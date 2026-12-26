import ImageIO
import XCTest
import Hummingbird
import UITest
@testable import Host

final class ServerTests: XCTestCase {
    /// A recorded homepage response can be several MB; the editor must be able to save it back.
    func testEntryEditDecodesBodyPastDefaultUploadLimit() async throws {
        let big = String(repeating: "a", count: 5 * 1024 * 1024)
        let json = Data(#"{"status":200,"body":"\#(big)"}"#.utf8)
        let req = Request(head: HTTPRequest(method: .put, scheme: "http", authority: "127.0.0.1", path: "/"),
                          body: RequestBody(buffer: ByteBuffer(data: json)))
        let edit = try await decodeEntryEdit(req)
        XCTAssertEqual(edit.status, 200)
        XCTAssertEqual(edit.body.count, big.count)
    }

    private func lead(_ steps: [RunStep], status: RunStatus, launchChecks: [CheckResult] = []) -> TestRun {
        TestRun(id: "r-00000001", testId: "t-00000001", bundleId: "com.example.app", udid: "SIM-1", device: "Apple TV",
                osVersion: "27.0", startedAt: 1, status: status, steps: steps,
                launch: RunLaunch(checks: launchChecks))
    }

    /// A lead-in stopped on the opening screen still tells QA that recording replaces the steps from step 1.
    func testLeadFailedOnOpeningScreenAnswersFromStepOne() throws {
        var a = RunStep(stepId: "a"); a.status = .skipped
        var b = RunStep(stepId: "b"); b.status = .skipped
        let run = lead([a, b], status: .failed,
                       launchChecks: [CheckResult(checkId: "c-00000001", passed: false, expected: "x", actual: "y")])
        let answer = try XCTUnwrap(LeadFailedAnswer(lead: run, keep: Runner.keep(after: run)))
        XCTAssertEqual(answer.from, 1)
        XCTAssertEqual(answer.leadFailed, "the opening screen: A check failed")
    }

    func testLeadFailedAtStepAnswersThatStep() throws {
        var a = RunStep(stepId: "a"); a.status = .passed
        var b = RunStep(stepId: "b"); b.status = .failed; b.error = "Focus isn't on the recorded element"
        let run = lead([a, b], status: .failed)
        let answer = try XCTUnwrap(LeadFailedAnswer(lead: run, keep: Runner.keep(after: run)))
        XCTAssertEqual(answer.from, 2)
        XCTAssertEqual(answer.leadFailed, "step 2: Focus isn't on the recorded element")
    }

    /// A re-record from step 1 captures the opening screen, from when the lead-in launched the app.
    func testReRecordFromStepOneCapturesOpeningScreen() {
        var a = RunStep(stepId: "a"); a.status = .skipped
        let failedAtLaunch = lead([a], status: .failed,
                                  launchChecks: [CheckResult(checkId: "c-00000001", passed: false, expected: "x", actual: "y")])
        XCTAssertEqual(openingScreenStart(lead: failedAtLaunch, keep: Runner.keep(after: failedAtLaunch)), 1)
        let fromStepOne = lead([], status: .passed)
        XCTAssertEqual(openingScreenStart(lead: fromStepOne, keep: Runner.keep(after: fromStepOne)), 1)
    }

    /// A take-over from a later step keeps the test's opening screen.
    func testReRecordFromLaterStepKeepsOpeningScreen() {
        var a = RunStep(stepId: "a"); a.status = .passed
        let run = lead([a], status: .passed)
        XCTAssertNil(openingScreenStart(lead: run, keep: Runner.keep(after: run)))
    }

    func testPassedLeadHasNoFailedAnswer() {
        var a = RunStep(stepId: "a"); a.status = .passed
        let run = lead([a], status: .passed)
        XCTAssertNil(LeadFailedAnswer(lead: run, keep: Runner.keep(after: run)))
    }

    // MARK: - Player

    private let failing = PlayerSettings(video: .app, fail: .init(status: 500, loads: 1))

    private func environment(_ r: LaunchRequest) async -> [String: String] {
        let player = PlayerServer(clipDir: URL(fileURLWithPath: "/none"), port: 7421, answered: { _, _, _, _ in })
        return await Launcher.environment(r, probe: "/p.dylib", port: 7421, playerServer: player)
    }

    func testOnlyRecordingAndReplayTouchThePlayer() async throws {
        let recording = RecordStartRequest(udid: "U", bundleId: "com.example.app", testId: "t-00000001")
        let read = "SIMCTL_CHILD_SCOUT_PLAYER", swap = "SIMCTL_CHILD_SCOUT_PLAYER_SWAP"
        for own in [nil, PlayerSettings(video: .app)] {
            let env = await environment(LaunchRequest(recording: recording, player: own))
            XCTAssertEqual(env[read], "1")
            XCTAssertNil(env[swap])
        }
        let env = await environment(LaunchRequest(recording: recording, player: failing))
        XCTAssertEqual(env[read], "1")
        XCTAssertTrue(try XCTUnwrap(env[swap]).hasPrefix("http://127.0.0.1:7421/player/"))
        XCTAssertEqual(env["SIMCTL_CHILD_SCOUT_PLAYER_OWN"], "1", "the app's own video plays after the failure")
        let other = await environment(LaunchRequest(recording: recording, player: PlayerSettings(video: .scout)))
        XCTAssertNil(other["SIMCTL_CHILD_SCOUT_PLAYER_OWN"])
        // What the page asks for is never one of them, whatever the request says.
        let page = #"{"udid":"U","bundleId":"com.example.app","readPlayer":true,"player":{"video":"scout"}}"#
        let ordinary = await environment(try JSONDecoder().decode(LaunchRequest.self, from: Data(page.utf8)))
        XCTAssertNil(ordinary[read])
        XCTAssertNil(ordinary[swap])
    }

    func testReplayLaunchCarriesThePlayer() async throws {
        struct Stop: Error {}
        let settings = failing
        let launcher = LauncherRelauncher(hub: Hub(logPath: nil), launch: { r in
            XCTAssertEqual(r.player, settings)
            XCTAssertTrue(r.readPlayer)
            throw Stop()
        })
        do {
            try await launcher.relaunch(udid: "U", bundleId: "com.example.app", firebaseDebug: false, dataFile: nil,
                                        recordBodies: false, player: settings, readPlayer: true)
            XCTFail("expected throw")
        } catch is Stop {}
    }

    // MARK: - Screen routes

    private var root: URL!
    private var store: TestStore!
    private let bundle = "com.example.app"

    private func setUpStore() throws -> UITestCase {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("server-\(UUID().uuidString)")
        store = TestStore(root: root)
        var t = try store.create(name: "T", bundleId: bundle, platform: "tvOS", device: "Apple TV 4K", osVersion: "18.0")
        t.steps = [Step(id: "s1", action: .press(.select), screenshot: true, screen: true)]
        try store.save(t)
        return t
    }

    private func saveRun(_ t: UITestCase) throws -> TestRun {
        let run = TestRun(id: store.newRunId(), testId: t.id, bundleId: bundle, udid: "U", device: "Apple TV 4K",
                          osVersion: "18.0", startedAt: 1, finishedAt: 2, status: .passed, steps: [RunStep(stepId: "s1")])
        try store.saveRun(run)
        return run
    }

    private func write(_ url: URL, _ bytes: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: url)
    }

    private func expectStatus(_ status: HTTPResponse.Status, _ body: () async throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do { try await body(); XCTFail("expected \(status)", file: file, line: line) }
        catch let e as HTTPError { XCTAssertEqual(e.status, status, file: file, line: line) }
        catch { XCTFail("\(error)", file: file, line: line) }
    }

    func testAcceptForStepNoLongerInTestIsNotFound() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let t = try setUpStore()
        let run = try saveRun(t)
        let pass = ScreenPass(store: store, onRun: { _ in })
        await expectStatus(.notFound) {
            _ = try await acceptScreens(store: store, pass: pass, queued: false, bundleId: bundle, testId: t.id,
                                        runId: run.id, stepId: "gone", by: .page)
        }
        await expectStatus(.notFound) {
            _ = try await acceptScreens(store: store, pass: pass, queued: false, bundleId: bundle, testId: t.id,
                                        runId: "r-00000000", stepId: nil, by: .page)
        }
    }

    func testAcceptOfAFullScreenVideoIsConflict() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let t = try setUpStore()
        let video = PlayerRect(x: 0, y: 0, width: 1920, height: 1080)
        let run = TestRun(id: store.newRunId(), testId: t.id, bundleId: bundle, udid: "U", device: "Apple TV 4K",
                          osVersion: "18.0", startedAt: 1, finishedAt: 2, status: .passed,
                          steps: [RunStep(stepId: "s1", screenshot: true, videoRect: video)])
        try store.saveRun(run)
        let url = try store.runImageURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 192, height: 108, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        do {
            _ = try await acceptScreens(store: store, pass: ScreenPass(store: store, onRun: { _ in }), queued: false,
                                        bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1", by: .page)
            XCTFail("expected a conflict")
        } catch let e as HTTPError {
            XCTAssertEqual(e.status, .conflict)
            XCTAssertEqual(e.body, "The video fills this screen, so it can't be a baseline")
        }
        let key = store.baselineKey(device: "Apple TV 4K", osVersion: "18.0")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try store.baselineURL(bundleId: bundle, testId: t.id, key: key, stepId: "s1").path))
    }

    func testAcceptWhileQueuedIsConflict() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let t = try setUpStore()
        let run = try saveRun(t)
        let pass = ScreenPass(store: store, onRun: { _ in })
        await expectStatus(.conflict) {
            _ = try await acceptScreens(store: store, pass: pass, queued: true, bundleId: bundle, testId: t.id,
                                        runId: run.id, stepId: "s1", by: .page)
        }
        await expectStatus(.conflict) {
            _ = try await compareScreens(store: store, pass: pass, queued: true, bundleId: bundle, testId: t.id, runId: run.id)
        }
    }

    func testOverlayRouteServesPng() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let t = try setUpStore()
        let run = try saveRun(t)
        await expectStatus(.notFound) {
            _ = try screenImageData(overlayOf: store, bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1")
        }
        try write(store.runOverlayURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1"), "overlay")
        let data = try screenImageData(overlayOf: store, bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1")
        XCTAssertEqual(data, Data("overlay".utf8))
    }

    func testBaselineRouteFallsBackToRecording() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let t = try setUpStore()
        let key = store.baselineKey(device: t.device, osVersion: t.osVersion)
        let other = store.baselineKey(device: "Apple TV HD", osVersion: "17.0")
        func fetch(_ k: String) throws -> Data {
            try screenImageData(baselineOf: store, bundleId: bundle, testId: t.id, key: k, stepId: "s1")
        }
        // No recording frame yet.
        await expectStatus(.notFound) { _ = try fetch(key) }
        try write(store.stepImageURL(bundleId: bundle, testId: t.id, stepId: "s1"), "recorded")
        // An unsettled recording frame is no baseline.
        try store.saveStepScreen(StepScreen(settled: false), bundleId: bundle, testId: t.id, stepId: "s1")
        await expectStatus(.notFound) { _ = try fetch(key) }
        try store.saveStepScreen(StepScreen(settled: true), bundleId: bundle, testId: t.id, stepId: "s1")
        XCTAssertEqual(try fetch(key), Data("recorded".utf8))
        // Another device's key is not the recording's.
        await expectStatus(.notFound) { _ = try fetch(other) }
        // An explicit baseline wins.
        try write(store.baselineURL(bundleId: bundle, testId: t.id, key: other, stepId: "s1"), "explicit")
        XCTAssertEqual(try fetch(other), Data("explicit".utf8))
    }

    // MARK: - Checks

    /// Adding a check and editing one both go through the test's PUT, which runs `prepareChecks`.
    func testPlayerCheckWithoutItsFieldsIsBadRequest() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var t = try setUpStore()
        for id in ["", "c-00000001"] {
            t.steps[0].checks = [Check(id: id, kind: .playerLoads)]
            await expectStatus(.badRequest) { try prepareChecks(&t) }
            t.steps[0].checks = []
            t.launchChecks = [Check(id: id, kind: .playerLoads)]
            await expectStatus(.badRequest) { try prepareChecks(&t) }
            t.launchChecks = []
        }
    }

    // MARK: - Accept body

    private func acceptBody(_ text: String) async throws -> String? {
        let req = Request(head: HTTPRequest(method: .post, scheme: "http", authority: "127.0.0.1", path: "/"),
                          body: RequestBody(buffer: ByteBuffer(string: text)))
        return try await decodeAcceptStep(req)
    }

    func testAcceptEmptyBodyOrNoStepMeansAll() async throws {
        let empty = try await acceptBody("")
        XCTAssertNil(empty)
        let none = try await acceptBody("{}")
        XCTAssertNil(none)
    }

    func testAcceptBodyNamesOneStep() async throws {
        let one = try await acceptBody(#"{"stepId":"s1"}"#)
        XCTAssertEqual(one, "s1")
    }

    func testAcceptUnreadableBodyIsBadRequest() async {
        await expectStatus(.badRequest) { _ = try await acceptBody(#"{"stepId":5}"#) }
        await expectStatus(.badRequest) { _ = try await acceptBody("not json") }
    }

    /// A misspelled key read as "no step" would overwrite every baseline.
    func testAcceptRefusesUnknownField() async {
        for body in [#"{"stepid":"s-1"}"#, #"{"stepId":"s-1","all":true}"#, "[]", "null", #""s-1""#] {
            await expectStatus(.badRequest) { _ = try await acceptBody(body) }
        }
    }

    // MARK: - Run progress

    func testNoRunningQueueIsNullNotMissing() throws {
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(RunNow(run: nil)), as: UTF8.self), #"{"run":null}"#)
        let now = RunNow(run: RunProgress(udid: "SIM-1", bundleId: "com.example.app", queue: ["t-00000001"]))
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(now), as: UTF8.self).contains(#""queue":["t-00000001"]"#))
    }
}

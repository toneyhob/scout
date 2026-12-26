import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
import UITest
@testable import Host

final class ScreenPassTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private let bundle = "com.example.app"
    private let square = CGRect(x: 100, y: 100, width: 20, height: 20)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("screenpass-\(UUID().uuidString)")
        store = TestStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    /// White 400×300 frame with red squares; rects are (x, y, w, h) from the top-left.
    private func png(_ url: URL, squares: [CGRect] = []) throws {
        let w = 400, h = 300
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        for s in squares { ctx.fill(CGRect(x: s.minX, y: CGFloat(h) - s.maxY, width: s.width, height: s.height)) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeTest(steps: [String], launchChecks: [Check] = [], checks: [String: [Check]] = [:]) throws -> UITestCase {
        var t = try store.create(name: "T", bundleId: bundle, platform: "tvOS", device: "Apple TV 4K", osVersion: "18.0")
        t.steps = steps.map { Step(id: $0, action: .press(.select), screenshot: true, screen: true, checks: checks[$0] ?? []) }
        t.launchChecks = launchChecks
        try store.save(t)
        return t
    }

    /// The recording frame of `stepId` and its screen file.
    private func record(_ t: UITestCase, _ stepId: String, squares: [CGRect] = [], settled: Bool?,
                        snapshot: AXSnapshot? = nil, videoRect: PlayerRect? = nil) throws {
        try png(store.stepImageURL(bundleId: bundle, testId: t.id, stepId: stepId), squares: squares)
        let screen = StepScreen(snapshot: snapshot, settled: settled, videoRect: videoRect)
        if stepId == LaunchScreen.id {
            try store.saveLaunchScreen(screen, bundleId: bundle, testId: t.id)
        } else {
            try store.saveStepScreen(screen, bundleId: bundle, testId: t.id, stepId: stepId)
        }
    }

    private func makeRun(_ t: UITestCase, steps: [RunStep], launch: RunLaunch? = nil, device: String = "Apple TV 4K",
                         status: RunStatus = .passed, inputs: ScreenInputs? = nil) -> TestRun {
        TestRun(id: store.newRunId(), testId: t.id, bundleId: bundle, udid: "U", device: device, osVersion: "18.0",
                startedAt: 1, finishedAt: 2, status: status, steps: steps, launch: launch,
                screenInputs: inputs ?? ScreenInputs(editedEndpoints: [], maxDiffPercent: 0.1, minSpotPercent: 0.002),
                screensPending: true)
    }

    /// The played frame of `stepId` in `run`.
    private func play(_ run: TestRun, _ stepId: String, squares: [CGRect] = []) throws {
        try png(store.runImageURL(bundleId: bundle, testId: run.testId, runId: run.id, stepId: stepId), squares: squares)
    }

    private func played(_ id: String, settled: Bool = true, frameSettled: Bool? = nil, copied: Bool = false,
                        requests: [RunRequest] = [], player: PlayerStatus? = nil, videoRect: PlayerRect? = nil) -> RunStep {
        RunStep(stepId: id, status: .passed, settled: settled, screenshot: true, requests: requests,
                frameSettled: frameSettled, frameCopied: copied, player: player.map(state), videoRect: videoRect)
    }

    private func state(_ status: PlayerStatus) -> PlayerState {
        PlayerState(status: status, position: 0, rate: 0, muted: false, players: status == .none ? 0 : 1)
    }

    private func pass() -> ScreenPass { ScreenPass(store: store, onRun: { _ in }) }

    private func key() -> String { store.baselineKey(device: "Apple TV 4K", osVersion: "18.0") }

    // MARK: - Compare

    func testIdenticalFrameMatches() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", squares: [square], settled: true)
        let run = makeRun(t, steps: [played("s1")])
        try play(run, "s1", squares: [square])

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .match)
        XCTAssertEqual(r.baseline, "recording")
        XCTAssertEqual(r.diffPercent, 0)
        XCTAssertTrue(r.spots.isEmpty)
        XCTAssertFalse(r.realApi)
    }

    func testChangedSquareDiffers() async throws {
        let t = try makeTest(steps: ["s1"])
        // The square at pixels 100…120 of a 400-wide frame is at points 480…576 of a 1920-wide tvOS screen.
        let node = { (label: String) in AXNode(label: label, value: nil, identifier: nil, traits: 0, frame: Rect(x: 480, y: 480, w: 96, h: 96)) }
        try record(t, "s1", settled: true, snapshot: AXSnapshot(nodes: [node("Profile1")], focus: nil))
        let run = makeRun(t, steps: [played("s1")])
        try play(run, "s1", squares: [square])
        let snap = try JSONEncoder().encode(AXSnapshot(nodes: [node("Profile2")], focus: nil))
        try snap.write(to: store.runSnapshotURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1"))

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .differs)
        XCTAssertEqual(r.spots.count, 1)
        let s = r.spots[0]
        XCTAssertEqual(s.kind, .relabeled)
        XCTAssertEqual(s.a, "Profile1")
        XCTAssertEqual(s.b, "Profile2")
        XCTAssertEqual(s.changedPercent, 400.0 / 120_000 * 100, accuracy: 1e-9)
        XCTAssertEqual(r.diffPercent ?? -1, 400.0 / 120_000 * 100, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(s.x, 100.0 / 400)
        XCTAssertGreaterThanOrEqual(s.x + s.w, 120.0 / 400)
        XCTAssertLessThanOrEqual(s.y, 100.0 / 300)
        XCTAssertGreaterThanOrEqual(s.y + s.h, 120.0 / 300)
        let overlay = try store.runOverlayURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: overlay.path))
    }

    func testEditedDataSkips() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let req = RunRequest(method: "GET", host: "example.com", path: "/home", served: true)
        let run = makeRun(t, steps: [played("s1", requests: [req])],
                          inputs: ScreenInputs(editedEndpoints: ["GET example.com/home"], maxDiffPercent: 0.1, minSpotPercent: 0.002))
        try play(run, "s1", squares: [square])

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .skipped)
        XCTAssertEqual(r.skip, .editedData)
    }

    func testRealApiDiffersSaysSo() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let req = RunRequest(method: "GET", host: "example.com", path: "/rows", served: false)
        let run = makeRun(t, steps: [played("s1", requests: [req])])
        try play(run, "s1", squares: [square])

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .differs)
        XCTAssertTrue(r.realApi)
    }

    func testBackgroundRequestWithoutMethodIsNotRealApi() async throws {
        var t = try makeTest(steps: ["s1"])
        var settings = TestSettings()
        settings.backgroundOverrides = ["GET example.com/ping": true]
        t.settings = settings
        try store.save(t)
        try record(t, "s1", settled: true)
        let req = RunRequest(method: nil, host: "example.com", path: "/ping", served: false)
        let run = makeRun(t, steps: [played("s1", requests: [req])])
        try play(run, "s1")

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .match)
        XCTAssertFalse(r.realApi)
    }

    func testValuedCheckBeforeIsComparedWithPreviousScreen() async throws {
        // s1's check reads the value of "Price"; s1's recorded screen showed that value, so s2 is no rename.
        let price = StepTarget(label: "Price", frame: Rect(x: 0, y: 0, w: 100, h: 40))
        let t = try makeTest(steps: ["s1", "s2"], checks: [
            "s1": [Check(id: "c-00000001", kind: .textIs, element: price, text: "100 THB")]])
        let node = AXNode(label: "Price", value: "100 THB", identifier: nil, traits: 0, frame: price.frame)
        try record(t, "s1", settled: true, snapshot: AXSnapshot(nodes: [node], focus: nil))
        try record(t, "s2", settled: true)
        let run = makeRun(t, steps: [played("s1"), played("s2")])
        try play(run, "s1")
        try play(run, "s2")

        let out = await pass().compare(run)
        XCTAssertEqual(out.steps.map { $0.screen?.status }, [.match, .match])
    }

    func testUnsettledRecordingFrameIsNotABaseline() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: false)
        let run = makeRun(t, steps: [played("s1")])
        try play(run, "s1", squares: [square])

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .newBaseline)
        XCTAssertEqual(r.baseline, run.id)
        let url = try store.baselineURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(store.baselineIndex(bundleId: bundle, testId: t.id, key: key())["s1"]?.source, run.id)
    }

    func testSettledReplayFrameReplacesAnUnsettledRecordingImage() async throws {
        // QA pressed before the screen settled, so the recording kept an in-between frame (a splash fading out).
        let t = try makeTest(steps: ["s1"])
        try record(t, LaunchScreen.id, settled: false)
        try record(t, "s1", settled: false)
        let run = makeRun(t, steps: [played("s1")], launch: RunLaunch(screenshot: true, settled: true))
        try play(run, LaunchScreen.id, squares: [square])
        try play(run, "s1", squares: [square])

        _ = await pass().compare(run)
        for id in [LaunchScreen.id, "s1"] {
            let shown = try Data(contentsOf: store.stepImageURL(bundleId: bundle, testId: t.id, stepId: id))
            let replay = try Data(contentsOf: store.runImageURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: id))
            XCTAssertEqual(shown, replay, id)
        }
    }

    func testRecordingImageStaysWhenTheReplayCannotStandIn() async throws {
        let t = try makeTest(steps: ["s1", "s2", "s3"])
        try record(t, "s1", settled: true)
        try record(t, "s2", settled: false)
        try record(t, "s3", settled: false)
        let before = try ["s1", "s2", "s3"].map { try Data(contentsOf: store.stepImageURL(bundleId: bundle, testId: t.id, stepId: $0)) }
        // s1 was recorded settled; s2's replay frame did not settle either; s3's frame is another step's screen.
        let run = makeRun(t, steps: [played("s1"), played("s2", frameSettled: false), played("s3", copied: true)])
        for id in ["s1", "s2", "s3"] { try play(run, id, squares: [square]) }

        _ = await pass().compare(run)
        let after = try ["s1", "s2", "s3"].map { try Data(contentsOf: store.stepImageURL(bundleId: bundle, testId: t.id, stepId: $0)) }
        XCTAssertEqual(after, before)
    }

    func testReplayOnAnotherDeviceKeepsTheRecordingImage() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: false)
        let before = try Data(contentsOf: store.stepImageURL(bundleId: bundle, testId: t.id, stepId: "s1"))
        let run = makeRun(t, steps: [played("s1")], device: "Apple TV")
        try play(run, "s1", squares: [square])

        _ = await pass().compare(run)
        XCTAssertEqual(try Data(contentsOf: store.stepImageURL(bundleId: bundle, testId: t.id, stepId: "s1")), before)
    }

    func testScreensWithABaselineOnTheRecordingDevice() async throws {
        let t = try makeTest(steps: ["s1", "s2", "s3"])
        try record(t, LaunchScreen.id, settled: false)
        try record(t, "s1", settled: true)
        try record(t, "s2", settled: false)
        try record(t, "s3", settled: nil)
        XCTAssertEqual(pass().screensWithBaseline(t), ["s1"])

        // A run seeds the opening screen and s2; one on another device seeds nothing for the recording's device.
        let run = makeRun(t, steps: [played("s2")], launch: RunLaunch(screenshot: true, settled: true))
        try play(run, LaunchScreen.id)
        try play(run, "s2")
        _ = await pass().compare(run)
        let other = makeRun(t, steps: [played("s3")], device: "Apple TV")
        try play(other, "s3")
        _ = await pass().compare(other)
        XCTAssertEqual(pass().screensWithBaseline(t), [LaunchScreen.id, "s1", "s2"])
    }

    func testOldTestFirstRunSeedsBaselines() async throws {
        // Recorded before M4: no `settled` flag on the recording, no baselines.
        let t = try makeTest(steps: ["s1", "s2"])
        try record(t, "s1", settled: nil)
        try record(t, "s2", squares: [square], settled: nil)
        let run = makeRun(t, steps: [played("s1"), played("s2", settled: false)])
        try play(run, "s1", squares: [square])
        try play(run, "s2")

        let out = await pass().compare(run)
        XCTAssertEqual(out.steps.map { $0.screen?.status }, [.newBaseline, .noBaseline])
        XCTAssertEqual(out.summary.screensDiffer, 0)

        // The next run of s1 compares with the seeded baseline.
        let next = makeRun(t, steps: [played("s1")])
        try play(next, "s1", squares: [square])
        let again = await pass().compare(next)
        let r = try XCTUnwrap(again.steps[0].screen)
        XCTAssertEqual(r.status, .match)
        XCTAssertEqual(r.baseline, run.id)
    }

    func testOtherDeviceDoesNotUseRecordingFrame() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let run = makeRun(t, steps: [played("s1")], device: "Apple TV")
        try play(run, "s1", squares: [square])

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .newBaseline)
        let other = store.baselineKey(device: "Apple TV", osVersion: "18.0")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: try store.baselineURL(bundleId: bundle, testId: t.id, key: other, stepId: "s1").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try store.baselineURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1").path))
    }

    func testStoppedRunComparesPlayedStepsOnly() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        try record(t, "s1", settled: true)
        try record(t, "s2", settled: true)
        let run = makeRun(t, steps: [played("s1"), RunStep(stepId: "s2")], status: .stopped)
        try play(run, "s1")

        let out = await pass().compare(run)
        XCTAssertEqual(out.steps[0].screen?.status, .match)
        XCTAssertNil(out.steps[1].screen)
        XCTAssertFalse(out.screensPending)
    }

    func testRunWithNoFramesClearsPending() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let run = makeRun(t, steps: [RunStep(stepId: "s1")], status: .error)

        let out = await pass().compare(run)
        XCTAssertFalse(out.screensPending)
        XCTAssertNil(out.steps[0].screen)
        XCTAssertFalse(try store.loadRun(bundleId: bundle, testId: t.id, runId: run.id).screensPending)
    }

    func testUnsettledPlayedFrameIsNoBaseline() async throws {
        let t = try makeTest(steps: ["s1"])
        // The step settled, but its kept frame (a deferred retake) did not.
        let run = makeRun(t, steps: [played("s1", settled: true, frameSettled: false)])
        try play(run, "s1")

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .noBaseline)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try store.baselineURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1").path))
    }

    func testCopiedFrameNotPlayed() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let run = makeRun(t, steps: [played("s1", copied: true)])
        try play(run, "s1", squares: [square])

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .skipped)
        XCTAssertEqual(r.skip, .notPlayed)
    }

    func testFailedStepFrameIsNotItsOwn() async throws {
        // The focus check of s2 failed: its frame is the screen s1 left, marked as not its own.
        let t = try makeTest(steps: ["s1", "s2"])
        let run = makeRun(t, steps: [played("s1", copied: true), played("s2", copied: true)], status: .failed)
        try play(run, "s1")
        try play(run, "s2")

        let out = await pass().compare(run)
        XCTAssertEqual(out.steps.map { $0.screen?.skip }, [.notPlayed, .notPlayed])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try store.baselineURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s2").path))
        do {
            _ = try await pass().accept(run: out, stepId: "s2", by: .page)
            XCTFail("expected noFrame")
        } catch ScreenPassError.noFrame {}
    }

    func testLaunchScreenMatches() async throws {
        let t = try makeTest(steps: [])
        try record(t, LaunchScreen.id, squares: [square], settled: true)
        let run = makeRun(t, steps: [], launch: RunLaunch(screenshot: true, settled: true))
        try play(run, LaunchScreen.id, squares: [square])

        let out = await pass().compare(run)
        let r = try XCTUnwrap(out.launch?.screen)
        XCTAssertEqual(r.status, .match)
        XCTAssertEqual(r.baseline, "recording")
    }

    func testPendingClearedAndSummaryCounts() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        try record(t, "s1", settled: true)
        try record(t, "s2", settled: true)
        let run = makeRun(t, steps: [played("s1"), played("s2")])
        try play(run, "s1")
        try play(run, "s2", squares: [square])
        let seen = Seen()

        let out = await ScreenPass(store: store, onRun: { await seen.add($0) }).compare(run)
        XCTAssertFalse(out.screensPending)
        XCTAssertEqual(out.summary.screensMatch, 1)
        XCTAssertEqual(out.summary.screensDiffer, 1)
        let saved = try store.loadRun(bundleId: bundle, testId: t.id, runId: run.id)
        XCTAssertEqual(saved, out)
        let runs = await seen.runs
        XCTAssertEqual(runs, [out])
    }

    func testResumePendingComparesRunsLeftPending() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let left = makeRun(t, steps: [played("s1")])
        try play(left, "s1")
        try store.saveRun(left)
        var done = makeRun(t, steps: [played("s1")])
        done.screensPending = false
        try play(done, "s1")
        try store.saveRun(done)
        let skipped = makeRun(t, steps: [played("s1")])
        try store.saveRun(skipped)

        let out = await pass().resumePending(skip: { $0.id == skipped.id })
        XCTAssertEqual(out.map(\.id), [left.id])
        let saved = try store.loadRun(bundleId: bundle, testId: t.id, runId: left.id)
        XCTAssertFalse(saved.screensPending)
        XCTAssertEqual(saved.steps[0].screen?.status, .match)
        XCTAssertNil(try store.loadRun(bundleId: bundle, testId: t.id, runId: done.id).steps[0].screen)
        XCTAssertTrue(try store.loadRun(bundleId: bundle, testId: t.id, runId: skipped.id).screensPending)
    }

    // MARK: - Accept

    func testAcceptMakesNextCompareMatch() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let run = makeRun(t, steps: [played("s1", settled: false)])
        try play(run, "s1", squares: [square])
        try png(store.runPrevURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1"),
                squares: [square, CGRect(x: 300, y: 200, width: 10, height: 10)])
        let snap = try JSONEncoder().encode(AXSnapshot(nodes: [], focus: nil))
        try snap.write(to: store.runSnapshotURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1"))
        let p = pass()
        let first = await p.compare(run)
        XCTAssertEqual(first.steps[0].screen?.status, .differs)

        let out = try await p.accept(run: run, stepId: "s1", by: .page)
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .match)
        XCTAssertEqual(r.baseline, run.id)
        XCTAssertEqual(store.baselineIndex(bundleId: bundle, testId: t.id, key: key())["s1"]?.source, run.id)
        for url in [try store.baselinePrevURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1"),
                    try store.baselineSnapshotURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1")] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    // MARK: - Video

    /// The 400×300 frames show a 1920×1440 screen, so one pixel is 4.8 points.
    private func video(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> PlayerRect {
        PlayerRect(x: x * 4.8, y: y * 4.8, width: w * 4.8, height: h * 4.8)
    }

    private func baselineRect(_ t: UITestCase, _ id: String) -> PlayerRect? {
        store.baselineIndex(bundleId: bundle, testId: t.id, key: key())[id]?.videoRect
    }

    private func hasBaseline(_ t: UITestCase, _ id: String) throws -> Bool {
        FileManager.default.fileExists(atPath: try store.baselineURL(bundleId: bundle, testId: t.id, key: key(), stepId: id).path)
    }

    func testVideoOfTheRecordingAndOfTheRunIsLeftOut() async throws {
        let t = try makeTest(steps: ["s1"])
        let one = CGRect(x: 20, y: 10, width: 80, height: 60), two = CGRect(x: 200, y: 150, width: 80, height: 60)
        try record(t, "s1", squares: [one], settled: true, videoRect: video(20, 10, 80, 60))
        let same = makeRun(t, steps: [played("s1", videoRect: video(200, 150, 80, 60))])
        try play(same, "s1", squares: [two])
        let matched = await pass().compare(same)
        XCTAssertEqual(matched.steps[0].screen?.status, .match)

        let other = makeRun(t, steps: [played("s1", videoRect: video(200, 150, 80, 60))])
        try play(other, "s1", squares: [two, CGRect(x: 300, y: 20, width: 20, height: 20)])
        let differs = await pass().compare(other)
        XCTAssertEqual(differs.steps[0].screen?.status, .differs)
        XCTAssertEqual(differs.steps[0].screen?.spots.count, 1)
    }

    func testFullScreenVideoIsSkipped() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        // 1 pixel column less than 10 % is left on the opening screen and s1, exactly 10 % on s2.
        let run = makeRun(t, steps: [played("s1", videoRect: video(0, 0, 361, 300)), played("s2", videoRect: video(0, 0, 360, 300))],
                          launch: RunLaunch(screenshot: true, settled: true, videoRect: video(0, 0, 400, 300)))
        for id in [LaunchScreen.id, "s1", "s2"] { try play(run, id) }

        let out = await pass().compare(run)
        XCTAssertEqual(out.launch?.screen, ScreenResult(status: .skipped, skip: .video))
        XCTAssertEqual(out.steps[0].screen, ScreenResult(status: .skipped, skip: .video))
        XCTAssertEqual(out.steps[1].screen?.status, .newBaseline)
        XCTAssertFalse(try hasBaseline(t, LaunchScreen.id))
        XCTAssertFalse(try hasBaseline(t, "s1"))
        XCTAssertTrue(try hasBaseline(t, "s2"))
        XCTAssertEqual(store.baselineIndex(bundleId: bundle, testId: t.id, key: key()).keys.sorted(), ["s2"])
    }

    func testFullScreenVideoKeepsAnExistingBaseline() async throws {
        let t = try makeTest(steps: ["s1"])
        let first = makeRun(t, steps: [played("s1")])
        try play(first, "s1")
        _ = await pass().compare(first)
        let url = try store.baselineURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1")
        let image = try Data(contentsOf: url), index = store.baselineIndex(bundleId: bundle, testId: t.id, key: key())

        let run = makeRun(t, steps: [played("s1", videoRect: video(0, 0, 400, 300))])
        try play(run, "s1", squares: [square])
        let p = pass()
        let out = await p.compare(run)
        XCTAssertEqual(out.steps[0].screen?.skip, .video)
        _ = try await p.acceptAll(run: out, by: .page)
        XCTAssertEqual(try Data(contentsOf: url), image)
        XCTAssertEqual(store.baselineIndex(bundleId: bundle, testId: t.id, key: key()), index)
    }

    func testBaselineKeepsItsVideoRect() async throws {
        let t = try makeTest(steps: ["s1"])
        let old = video(20, 10, 80, 60), new = video(200, 150, 80, 60)
        let seed = makeRun(t, steps: [played("s1", videoRect: old)],
                           launch: RunLaunch(screenshot: true, settled: true, videoRect: new))
        try play(seed, LaunchScreen.id)
        try play(seed, "s1")
        _ = await pass().compare(seed)
        XCTAssertEqual(baselineRect(t, "s1"), old)
        XCTAssertEqual(baselineRect(t, LaunchScreen.id), new)

        // The baseline's own area is left out too, although this run's video is elsewhere.
        let next = makeRun(t, steps: [played("s1", videoRect: new)])
        try play(next, "s1", squares: [CGRect(x: 20, y: 10, width: 80, height: 60)])
        let out = await pass().compare(next)
        XCTAssertEqual(out.steps[0].screen?.status, .match)

        _ = try await pass().accept(run: next, stepId: "s1", by: .page)
        XCTAssertEqual(baselineRect(t, "s1"), new)

        let without = makeRun(t, steps: [played("s1")])
        try play(without, "s1")
        _ = try await pass().accept(run: without, stepId: "s1", by: .page)
        XCTAssertNil(baselineRect(t, "s1"))
    }

    func testFailedPlayerIsCompared() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        var step = played("s1")
        step.player = PlayerState(status: .failed, position: 0, rate: 0, muted: false, players: 1)
        let run = makeRun(t, steps: [step])
        try play(run, "s1", squares: [square])
        let out = await pass().compare(run)
        XCTAssertEqual(out.steps[0].screen?.status, .differs)
        XCTAssertEqual(out.steps[0].screen?.spots.count, 1)
    }

    func testVideoOfTheBaselineHidesNoErrorPage() async throws {
        let page = [CGRect(x: 50, y: 40, width: 40, height: 20)]
        for (name, area) in [("full screen", video(0, 0, 400, 300)), ("partial", video(20, 10, 200, 150))] {
            let t = try makeTest(steps: ["s1"])
            try record(t, LaunchScreen.id, settled: true, videoRect: area)
            try record(t, "s1", settled: true, videoRect: area)
            // A run whose player is `status`, with no picture, on the opening screen and on s1.
            func compared(_ status: PlayerStatus?) async throws -> TestRun {
                let run = makeRun(t, steps: [played("s1", player: status)],
                                  launch: RunLaunch(screenshot: true, settled: true, player: status.map(state)))
                try play(run, LaunchScreen.id, squares: page)
                try play(run, "s1", squares: page)
                return await pass().compare(run)
            }
            for status in [PlayerStatus.failed, PlayerStatus.none, nil] {
                let out = try await compared(status)
                XCTAssertEqual(out.launch?.screen?.status, .differs, "\(name) \(String(describing: status))")
                XCTAssertEqual(out.steps[0].screen?.status, .differs, "\(name) \(String(describing: status))")
            }
            let loading = try await compared(.loading)
            let want: ScreenStatus = name == "partial" ? .match : .skipped
            XCTAssertEqual(loading.launch?.screen?.status, want, name)
            XCTAssertEqual(loading.steps[0].screen?.status, want, name)

            let failed = try await compared(.failed)
            let accepted = try await pass().accept(run: failed, stepId: "s1", by: .page)
            XCTAssertEqual(accepted.steps[0].screen?.status, .match, name)
            XCTAssertNil(baselineRect(t, "s1"), name)
            let next = try await compared(.failed)
            XCTAssertEqual(next.steps[0].screen?.status, .match, name)
        }
    }

    func testAcceptRefusesAFullScreenVideo() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        let first = makeRun(t, steps: [played("s1")])
        try play(first, "s1")
        _ = await pass().compare(first)
        let url = try store.baselineURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1")
        let image = try Data(contentsOf: url), index = store.baselineIndex(bundleId: bundle, testId: t.id, key: key())

        var run = makeRun(t, steps: [played("s1", videoRect: video(0, 0, 400, 300)), played("s2", settled: false)],
                          launch: RunLaunch(screenshot: true, settled: true, videoRect: video(0, 0, 400, 300)))
        for id in [LaunchScreen.id, "s1", "s2"] { try play(run, id, squares: [square]) }
        for id in [LaunchScreen.id, "s1"] {
            do {
                _ = try await pass().accept(run: run, stepId: id, by: .page)
                XCTFail("expected videoFillsScreen for \(id)")
            } catch ScreenPassError.videoFillsScreen {}
        }
        XCTAssertFalse(try hasBaseline(t, LaunchScreen.id))
        XCTAssertEqual(try Data(contentsOf: url), image)
        XCTAssertEqual(store.baselineIndex(bundleId: bundle, testId: t.id, key: key()), index)

        // Accept all passes over such a step, whatever result the run holds for it, and takes the others.
        run.steps[0].screen = ScreenResult(status: .differs)
        run.steps[1].screen = ScreenResult(status: .noBaseline)
        let out = try await pass().acceptAll(run: run, by: .page)
        XCTAssertEqual(out.steps.map { $0.screen?.status }, [.skipped, .match])
        XCTAssertEqual(try Data(contentsOf: url), image)
    }

    func testImageStandingInBringsItsVideoRect() async throws {
        let t = try makeTest(steps: ["s1"])
        let focus = Rect(x: 1, y: 2, w: 3, h: 4)
        try record(t, LaunchScreen.id, settled: false, videoRect: video(20, 10, 80, 60))
        try record(t, "s1", settled: false, snapshot: AXSnapshot(nodes: [], focus: focus))
        let run = makeRun(t, steps: [played("s1", videoRect: video(200, 150, 80, 60))],
                          launch: RunLaunch(screenshot: true, settled: true))
        try play(run, LaunchScreen.id)
        try play(run, "s1")

        _ = await pass().compare(run)
        let launch = try XCTUnwrap(store.launchScreen(bundleId: bundle, testId: t.id))
        XCTAssertNil(launch.videoRect)
        let s1 = try store.stepScreen(bundleId: bundle, testId: t.id, stepId: "s1")
        XCTAssertEqual(s1.videoRect, video(200, 150, 80, 60))
        XCTAssertEqual(s1.settled, false)
        XCTAssertEqual(s1.snapshot?.focus, focus)
    }

    func testClockInTheVideoDoesNotNameASpotBesideIt() async throws {
        let t = try makeTest(steps: ["s1"])
        // The spot's box is rounded out over the edge of the video, where the clock is.
        let clock = { (label: String) in
            AXSnapshot(nodes: [AXNode(label: label, value: nil, identifier: nil, traits: 0,
                                      frame: Rect(x: 400, y: 480, w: 90, h: 40))], focus: nil)
        }
        try record(t, "s1", settled: true, snapshot: clock("Kickoff"), videoRect: video(0, 0, 103, 200))
        let run = makeRun(t, steps: [played("s1", videoRect: video(0, 0, 103, 200))])
        try play(run, "s1", squares: [CGRect(x: 90, y: 100, width: 40, height: 20)])
        try JSONEncoder().encode(clock("Half time"))
            .write(to: store.runSnapshotURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s1"))

        let out = await pass().compare(run)
        XCTAssertEqual(out.steps[0].screen?.status, .differs)
        XCTAssertEqual(out.steps[0].screen?.spots.map(\.kind), [.changed])
    }

    func testAcceptUnknownStepThrows() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        let run = makeRun(t, steps: [played("s1"), RunStep(stepId: "s2")])
        try play(run, "s1")
        let p = pass()
        do {
            _ = try await p.accept(run: run, stepId: "s9", by: .page)
            XCTFail("expected unknownStep")
        } catch ScreenPassError.unknownStep {}
        do {
            _ = try await p.accept(run: run, stepId: "s2", by: .page)
            XCTFail("expected noFrame")
        } catch ScreenPassError.noFrame {}
        do {
            _ = try await p.accept(run: run, stepId: LaunchScreen.id, by: .page)
            XCTFail("expected noFrame")
        } catch ScreenPassError.noFrame {}
    }

    func testAcceptAllAcceptsDiffering() async throws {
        let t = try makeTest(steps: ["s1", "s2", "s3"])
        try record(t, "s1", settled: true)
        try record(t, "s2", settled: true)
        let run = makeRun(t, steps: [played("s1"), played("s2"), played("s3", settled: false)])
        try play(run, "s1", squares: [square])
        try play(run, "s2")
        try play(run, "s3")
        let p = pass()
        let compared = await p.compare(run)
        XCTAssertEqual(compared.steps.map { $0.screen?.status }, [.differs, .match, .noBaseline])

        let out = try await p.acceptAll(run: compared, by: .page)
        XCTAssertEqual(out.steps.map { $0.screen?.status }, [.match, .match, .match])
        XCTAssertEqual(out.steps.map { $0.screen?.baseline }, [run.id, "recording", run.id])
    }

    func testAcceptAllSkipsStepsDeletedFromTest() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let run = makeRun(t, steps: [played("s1"), played("gone")])
        try play(run, "s1", squares: [square])
        try play(run, "gone")
        var compared = await pass().compare(run)
        XCTAssertEqual(compared.steps[0].screen?.status, .differs)
        // A step deleted from the test after the run kept its differing result.
        compared.steps[1].screen = ScreenResult(status: .differs)

        let out = try await pass().acceptAll(run: compared, by: .page)
        XCTAssertEqual(out.steps[0].screen?.status, .match)
        XCTAssertEqual(out.steps[0].screen?.baseline, run.id)
    }

    func testAcceptStaysInTheReportAfterAReRecord() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let run = makeRun(t, steps: [played("s1")])
        try store.saveRun(run)
        try store.savePlayed(store.played(t, appVersion: nil), runId: run.id)
        try play(run, "s1", squares: [square])

        let out = try await pass().accept(run: run, stepId: "s1", by: .page)
        let listed = store.loadChanges(bundleId: bundle, testId: t.id)
        XCTAssertEqual(listed.map(\.kind), [.screenAccepted])
        var report = try ReportModel.test(store: store, run: out)
        XCTAssertEqual(report.changes, listed)
        XCTAssertEqual(report.weakened, 1)

        try store.removeUndoneChanges(bundleId: bundle, testId: t.id, keepAnswers: false)
        report = try ReportModel.test(store: store, run: out)
        XCTAssertEqual(report.changes, listed)
        XCTAssertEqual(report.weakened, 1)
    }

    func testAcceptOnARunWithoutAPlayedTest() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let run = makeRun(t, steps: [played("s1")])
        try play(run, "s1", squares: [square])

        let out = try await pass().accept(run: run, stepId: "s1", by: .page)
        XCTAssertEqual(out.steps[0].screen?.status, .match)
        XCTAssertEqual(store.loadChanges(bundleId: bundle, testId: t.id).map(\.kind), [.screenAccepted])
        let file = try store.runDir(bundle, t.id, run.id).appendingPathComponent("test.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// A stored run of `t` with its played test and a square on each screen.
    private func storeRun(_ t: UITestCase, squares: [String: CGRect]) throws -> TestRun {
        let run = makeRun(t, steps: t.steps.map { played($0.id) })
        for (id, square) in squares { try play(run, id, squares: [square]) }
        try store.saveRun(run)
        try store.savePlayed(store.played(t, appVersion: nil), runId: run.id)
        return run
    }

    private func report(_ run: TestRun) throws -> ReportTest { try ReportModel.test(store: store, run: run) }

    /// Accepting a screen on one run makes another run's screen match, so that run's report must say so.
    func testReportListsAScreenAcceptedOnAnotherRun() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        for id in ["s1", "s2"] { try record(t, id, settled: true) }
        let p = pass()
        var a = await p.compare(try storeRun(t, squares: ["s1": square, "s2": square]))
        var b = await p.compare(try storeRun(t, squares: ["s1": square, "s2": square]))
        XCTAssertEqual(a.steps.map(\.screen?.status), [.differs, .differs])
        b = try await p.accept(run: b, stepId: "s1", by: .ai)
        XCTAssertEqual(try report(a).changes, [], "a was not compared with it yet")

        a = try await p.accept(run: a, stepId: "s2", by: .page)
        XCTAssertEqual(a.steps.map(\.screen?.status), [.match, .match])
        let listed = store.loadChanges(bundleId: bundle, testId: t.id)
        XCTAssertEqual(try report(a).changes, listed)
        XCTAssertEqual(try report(a).changes.map(\.run), [b.id, a.id])
        XCTAssertEqual(try report(a).weakened, 2)
        XCTAssertEqual(try report(b).changes.map(\.run), [b.id])

        a = await p.compare(await p.compare(a))
        XCTAssertEqual(try report(a).changes, listed)
        try store.removeUndoneChanges(bundleId: bundle, testId: t.id, keepAnswers: false)
        XCTAssertEqual(try report(a).changes, listed)
        a = await p.compare(a)
        XCTAssertEqual(try report(a).changes, listed)
    }

    func testReportLeavesOutAnAcceptanceItsResultsDoNotRestOn() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        for id in ["s1", "s2"] { try record(t, id, settled: true) }
        let p = pass(), other = CGRect(x: 300, y: 200, width: 20, height: 20)
        var a = try await p.accept(run: try storeRun(t, squares: ["s1": square, "s2": square]), stepId: "s1", by: .page)
        XCTAssertEqual(try report(a).changes.map(\.run), [a.id])

        // The baseline of step 1 comes from b now, and that of step 2 from b only after a was compared.
        let b = try await p.accept(run: try storeRun(t, squares: ["s1": other, "s2": square]), stepId: "s1", by: .page)
        a = await p.compare(a)
        _ = try await p.accept(run: b, stepId: "s2", by: .page)
        XCTAssertEqual(a.steps.map(\.screen?.status), [.differs, .differs])
        XCTAssertEqual(try report(a).changes.map(\.run), [b.id])
        XCTAssertEqual(try report(a).changes.map(\.step), [1])
    }

    /// The step has another number by the time it is accepted; the report counts the steps that were played.
    func testReportFindsAnAcceptanceAfterAnEarlierStepWasDeleted() async throws {
        var t = try makeTest(steps: ["s1", "s2", "s3"])
        for id in ["s1", "s2", "s3"] { try record(t, id, settled: true) }
        let p = pass()
        let squares = ["s1": square, "s2": square, "s3": square]
        var a = await p.compare(try storeRun(t, squares: squares))
        let b = await p.compare(try storeRun(t, squares: squares))
        t.steps.removeFirst()
        try store.save(t)
        _ = try await p.accept(run: b, stepId: "s2", by: .page)
        XCTAssertEqual(store.loadChanges(bundleId: bundle, testId: t.id).map(\.step), [1])

        a = await p.compare(a)
        XCTAssertEqual(a.steps.map(\.screen?.status), [.differs, .match, .differs])
        XCTAssertEqual(try report(a).changes.map(\.step), [2])
    }

    func testReportOfAnOldRunListsAScreenAcceptedOnAnotherRun() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let a = makeRun(t, steps: [played("s1")])
        try play(a, "s1", squares: [square])
        try store.saveRun(a)
        let b = try await pass().accept(run: try storeRun(t, squares: ["s1": square]), stepId: "s1", by: .page)
        let out = await pass().compare(a)
        XCTAssertEqual(out.steps[0].screen?.status, .match)
        XCTAssertTrue(try report(out).mayHaveChanged)
        XCTAssertEqual(try report(out).changes.map(\.run), [b.id])
    }

    /// A newer SCOUT may have written the run.
    func testAcceptKeepsWhatItCannotReadInThePlayedTest() async throws {
        let t = try makeTest(steps: ["s1"])
        try record(t, "s1", settled: true)
        let run = try storeRun(t, squares: ["s1": square])
        let file = try store.runDir(bundle, t.id, run.id).appendingPathComponent("test.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object["changes"] = [["at": 1, "by": "page", "kind": "later", "weakens": true]]
        try JSONSerialization.data(withJSONObject: object).write(to: file)

        let out = try await pass().accept(run: run, stepId: "s1", by: .page)
        XCTAssertFalse(try report(out).mayHaveChanged)
        XCTAssertEqual(try report(out).changes.map(\.kind), [.screenAccepted])
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("\"later\""))
    }

    // MARK: - Steps deleted since the run

    func testStepDeletedSinceTheRunKeepsItsResult() async throws {
        var t = try makeTest(steps: ["s1", "s2"])
        for id in ["s1", "s2"] { try record(t, id, settled: true) }
        let run = await pass().compare(try storeRun(t, squares: ["s1": square, "s2": square]))
        let before = try XCTUnwrap(run.steps[1].screen)
        XCTAssertEqual(before.status, .differs)
        t.steps.removeLast()
        try store.save(t)

        let out = try await pass().accept(run: run, stepId: "s1", by: .page)
        XCTAssertEqual(out.steps[0].screen?.status, .match)
        XCTAssertEqual(out.steps[1].screen, before)
        let overlay = try store.runOverlayURL(bundleId: bundle, testId: t.id, runId: run.id, stepId: "s2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: overlay.path))
        XCTAssertEqual(try report(out).screensDiffer, 1)
    }

    /// Its baseline is gone with it, so nothing can be said of the screen.
    func testStepDeletedBeforeTheFirstComparisonGetsNoResult() async throws {
        var t = try makeTest(steps: ["s1", "s2"])
        for id in ["s1", "s2"] { try record(t, id, settled: true) }
        let run = try storeRun(t, squares: ["s1": square, "s2": square])
        t.steps.removeLast()
        try store.save(t)

        let out = await pass().compare(run)
        XCTAssertFalse(out.screensPending)
        XCTAssertEqual(out.steps.map(\.screen?.status), [.differs, nil])
        XCTAssertEqual(try report(out).screensDiffer, 1)
    }

    func testBusyWhilePendingOrComparing() async throws {
        let t = try makeTest(steps: ["s1"])
        let other = try makeTest(steps: ["s1"])
        var run = makeRun(t, steps: [played("s1")])
        try store.saveRun(run)
        XCTAssertTrue(pass().isBusy(bundleId: bundle, testId: t.id))
        XCTAssertFalse(pass().isBusy(bundleId: bundle, testId: other.id))

        run.screensPending = false
        try store.saveRun(run)
        let box = PassBox()
        let p = ScreenPass(store: store, onRun: { [bundle] r in await box.check(bundle, r.testId) })
        await box.set(p)
        XCTAssertFalse(p.isBusy(bundleId: bundle, testId: t.id))
        _ = await p.compare(run)
        let during = await box.busy
        XCTAssertEqual(during, true)
        XCTAssertFalse(p.isBusy(bundleId: bundle, testId: t.id))
    }
}

private actor PassBox {
    var pass: ScreenPass?
    var busy: Bool?
    func set(_ p: ScreenPass) { pass = p }
    func check(_ bundleId: String, _ testId: String) { busy = pass?.isBusy(bundleId: bundleId, testId: testId) }
}

private actor Seen {
    var runs: [TestRun] = []
    func add(_ r: TestRun) { runs.append(r) }
}

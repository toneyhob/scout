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
                        snapshot: AXSnapshot? = nil) throws {
        try png(store.stepImageURL(bundleId: bundle, testId: t.id, stepId: stepId), squares: squares)
        let screen = StepScreen(snapshot: snapshot, settled: settled)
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
                        requests: [RunRequest] = []) -> RunStep {
        RunStep(stepId: id, status: .passed, settled: settled, screenshot: true, requests: requests,
                frameSettled: frameSettled, frameCopied: copied)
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
            _ = try await pass().accept(run: out, stepId: "s2")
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

        let out = try await p.accept(run: run, stepId: "s1")
        let r = try XCTUnwrap(out.steps[0].screen)
        XCTAssertEqual(r.status, .match)
        XCTAssertEqual(r.baseline, run.id)
        XCTAssertEqual(store.baselineIndex(bundleId: bundle, testId: t.id, key: key())["s1"]?.source, run.id)
        for url in [try store.baselinePrevURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1"),
                    try store.baselineSnapshotURL(bundleId: bundle, testId: t.id, key: key(), stepId: "s1")] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    func testAcceptUnknownStepThrows() async throws {
        let t = try makeTest(steps: ["s1", "s2"])
        let run = makeRun(t, steps: [played("s1"), RunStep(stepId: "s2")])
        try play(run, "s1")
        let p = pass()
        do {
            _ = try await p.accept(run: run, stepId: "s9")
            XCTFail("expected unknownStep")
        } catch ScreenPassError.unknownStep {}
        do {
            _ = try await p.accept(run: run, stepId: "s2")
            XCTFail("expected noFrame")
        } catch ScreenPassError.noFrame {}
        do {
            _ = try await p.accept(run: run, stepId: LaunchScreen.id)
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

        let out = try await p.acceptAll(run: compared)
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

        let out = try await pass().acceptAll(run: compared)
        XCTAssertEqual(out.steps[0].screen?.status, .match)
        XCTAssertEqual(out.steps[0].screen?.baseline, run.id)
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

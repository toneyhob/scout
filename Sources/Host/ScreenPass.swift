import CoreGraphics
import CoreImage
import Foundation
import UITest

enum ScreenPassError: Error { case unknownStep, noFrame, videoFillsScreen }

/// Compares each screen of a finished run with its baseline and writes the results into the run.
struct ScreenPass: Sendable {
    let store: TestStore
    let onRun: @Sendable (TestRun) async -> Void

    private let comparing = Comparing()

    /// Spots kept per screen, largest first.
    static let maxSpots = 10
    /// Least part of the screen that must be left around the video for a comparison.
    static let minRemaining = 0.1

    init(store: TestStore, onRun: @Sendable @escaping (TestRun) async -> Void) {
        self.store = store
        self.onRun = onRun
    }

    /// Sets `screen` on the launch and each step that has a played frame, clears `screensPending`, saves and reports the run.
    /// A step no longer in the test keeps the result it has, or none: its baseline is gone.
    func compare(_ run: TestRun) async -> TestRun {
        let key = comparing.enter(run)
        defer { comparing.leave(key) }
        var run = run
        // Read before the screens too: a recording that ends meanwhile takes accepted screens off the list.
        var listed = store.loadChanges(bundleId: run.bundleId, testId: run.testId)
        if let test = try? store.load(bundleId: run.bundleId, id: run.testId) {
            let ctx = context(run, test)
            if var launch = run.launch {
                launch.screen = screen(LaunchScreen.id, run: run, ctx: ctx, frame: launch.screenshot, copied: false,
                                       videoRect: launch.videoRect, player: launch.player?.status,
                                       settled: launch.settled, requests: launch.requests,
                                       checksBefore: [], previousId: nil, ownChecks: test.launchChecks)
                run.launch = launch
            }
            let checks = Dictionary(test.steps.map { ($0.id, $0.checks) }, uniquingKeysWith: { a, _ in a })
            let order = test.steps.map(\.id)
            for i in run.steps.indices {
                let s = run.steps[i]
                guard let at = order.firstIndex(of: s.stepId) else { continue }
                let before = at == 0 ? test.launchChecks : test.steps[at - 1].checks
                let previousId = at == 0 ? LaunchScreen.id : order[at - 1]
                run.steps[i].screen = screen(s.stepId, run: run, ctx: ctx, frame: s.screenshot, copied: s.frameCopied,
                                             videoRect: s.videoRect, player: s.player?.status,
                                             settled: s.frameSettled ?? s.settled, requests: s.requests,
                                             checksBefore: before, previousId: previousId, ownChecks: checks[s.stepId] ?? [])
            }
        }
        run.screensPending = false
        listed += store.loadChanges(bundleId: run.bundleId, testId: run.testId)
        keepAcceptances(run, listed)
        try? store.saveRun(run)
        await onRun(run)
        return run
    }

    /// Keeps in the run's played test the accepted screens its results rest on: a re-record or a replacing import
    /// takes them off the test's list, `listed`.
    private func keepAcceptances(_ run: TestRun, _ listed: [TestChange]) {
        TestStore.editLock.withLock {
            guard let played = store.loadPlayed(bundleId: run.bundleId, testId: run.testId, runId: run.id) else { return }
            let kept = played.changes + played.accepted
            let new = run.screenResults.compactMap { ReportModel.acceptance(of: $0, in: kept + listed) }
                .filter { !kept.contains($0) }
            try? store.addAccepted(new, bundleId: run.bundleId, testId: run.testId, runId: run.id)
        }
    }

    /// Compares every stored run left with `screensPending`, except those `skip` names. Returns the compared runs.
    @discardableResult
    func resumePending(skip: @Sendable (TestRun) async -> Bool = { _ in false }) async -> [TestRun] {
        var done: [TestRun] = []
        for run in store.pendingScreenRuns() where !(await skip(run)) { done.append(await compare(run)) }
        return done
    }

    /// Makes the played frame of `stepId` the baseline for the run's device and OS, then compares the run again.
    func accept(run: TestRun, stepId: String, by: ChangeAuthor) async throws -> TestRun {
        let key = comparing.enter(run)
        defer { comparing.leave(key) }
        let test = try store.load(bundleId: run.bundleId, id: run.testId)
        try acceptOne(run, test, stepId: stepId, by: by)
        return await compare(run)
    }

    /// Accepts every screen that differs or has no baseline, then compares once. Steps deleted from the test since
    /// the run are left out, and so are screens a video fills.
    func acceptAll(run: TestRun, by: ChangeAuthor) async throws -> TestRun {
        let key = comparing.enter(run)
        defer { comparing.leave(key) }
        let test = try store.load(bundleId: run.bundleId, id: run.testId)
        let wanted: Set<ScreenStatus> = [.differs, .noBaseline]
        let inTest = Set(test.steps.map(\.id))
        var ids = run.steps.filter { inTest.contains($0.stepId) && ($0.screen.map { wanted.contains($0.status) } ?? false) }
            .map(\.stepId)
        if let s = run.launch?.screen, wanted.contains(s.status) { ids.insert(LaunchScreen.id, at: 0) }
        for id in ids {
            do { try acceptOne(run, test, stepId: id, by: by) } catch ScreenPassError.videoFillsScreen {}
        }
        return await compare(run)
    }

    /// Logs the screen as soon as it is the baseline: comparing takes seconds, and a run started meanwhile keeps the
    /// list it finds. The run's played test gets it too: a re-record or a replacing import takes it off the test's list.
    private func acceptOne(_ run: TestRun, _ test: UITestCase, stepId: String, by: ChangeAuthor) throws {
        try copyIn(run, test, stepId: stepId)
        let i = test.steps.firstIndex { $0.id == stepId }
        let change = TestChange(at: Date().timeIntervalSince1970, by: by, kind: .screenAccepted, step: i.map { $0 + 1 } ?? 0,
                                stepId: stepId, element: i.flatMap { test.steps[$0].target?.label }, run: run.id, weakens: true)
        try TestStore.editLock.withLock {
            try store.addChanges([change], bundleId: run.bundleId, testId: run.testId)
            try? store.addAccepted([change], bundleId: run.bundleId, testId: run.testId, runId: run.id)
        }
    }

    /// Whether the test has a run whose screens are still to be compared, or being compared or accepted now.
    func isBusy(bundleId: String, testId: String) -> Bool {
        isComparing(bundleId: bundleId, testId: testId)
            || store.pendingScreenRuns().contains { $0.bundleId == bundleId && $0.testId == testId }
    }

    /// Whether screens of the test are being compared or accepted now. Reads no files.
    func isComparing(bundleId: String, testId: String) -> Bool { comparing.contains("\(bundleId)/\(testId)") }

    /// Counts the comparisons in progress per `bundleId/testId`; `accept` compares inside its own count.
    private final class Comparing: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]

        func enter(_ run: TestRun) -> String {
            let key = "\(run.bundleId)/\(run.testId)"
            lock.withLock { counts[key, default: 0] += 1 }
            return key
        }

        func leave(_ key: String) {
            lock.withLock {
                let left = (counts[key] ?? 1) - 1
                counts[key] = left > 0 ? left : nil
            }
        }

        func contains(_ key: String) -> Bool { lock.withLock { counts[key] != nil } }
    }

    // MARK: - One screen

    private struct Context {
        var test: UITestCase
        var key: String
        var index: [String: BaselineInfo]
        var edited: Set<String>
        var maxDiff: Double
        var minSpot: Double
        var excludeHosts: [String]
        var background: Set<String>
        var sameDeviceAsRecording: Bool
    }

    /// The opening screen and steps, in order, that have a baseline on the test's own device and OS: an accepted or
    /// seeded one, or the recording frame when it was taken settled.
    func screensWithBaseline(_ test: UITestCase) -> [String] {
        let key = store.baselineKey(device: test.device, osVersion: test.osVersion)
        return ([LaunchScreen.id] + test.steps.map(\.id)).filter { id in
            if let url = try? store.baselineURL(bundleId: test.bundleId, testId: test.id, key: key, stepId: id), exists(url) { return true }
            guard (try? store.stepScreen(bundleId: test.bundleId, testId: test.id, stepId: id))?.settled == true,
                  let url = try? store.stepImageURL(bundleId: test.bundleId, testId: test.id, stepId: id) else { return false }
            return exists(url)
        }
    }

    private func context(_ run: TestRun, _ test: UITestCase) -> Context {
        let s = test.settings ?? TestSettings()
        let inputs = run.screenInputs ?? ScreenInputs(editedEndpoints: editedEndpoints(test), maxDiffPercent: s.screenMaxDiffPercent,
                                                      minSpotPercent: s.screenMinSpotPercent)
        let key = store.baselineKey(device: run.device, osVersion: run.osVersion)
        return Context(test: test, key: key, index: store.baselineIndex(bundleId: test.bundleId, testId: test.id, key: key),
                       edited: Set(inputs.editedEndpoints), maxDiff: inputs.maxDiffPercent, minSpot: inputs.minSpotPercent,
                       excludeHosts: s.dataExcludeHosts, background: store.apiBaseline(test).background,
                       sameDeviceAsRecording: run.device == test.device && run.osVersion == test.osVersion)
    }

    /// Endpoints with an edited recorded entry, from the test's current data.
    private func editedEndpoints(_ test: UITestCase) -> [String] {
        let data = (try? store.loadData(bundleId: test.bundleId, testId: test.id)) ?? RecordedData()
        return data.entries.filter(\.edited).map { Endpoint.key(method: $0.method, url: $0.url, op: $0.op) }
    }

    /// Nil when the screen has no played frame or its images cannot be read.
    private func screen(_ id: String, run: TestRun, ctx: Context, frame: Bool, copied: Bool, videoRect: PlayerRect?,
                        player: PlayerStatus?, settled: Bool, requests: [RunRequest], checksBefore: [Check], previousId: String?,
                        ownChecks: [Check]) -> ScreenResult? {
        let b = run.bundleId, t = run.testId
        guard let played = try? store.runImageURL(bundleId: b, testId: t, runId: run.id, stepId: id) else { return nil }
        let overlay = try? store.runOverlayURL(bundleId: b, testId: t, runId: run.id, stepId: id)
        if let overlay { try? FileManager.default.removeItem(at: overlay) }
        guard frame, exists(played) else { return nil }

        let recorded = try? store.stepScreen(bundleId: b, testId: t, stepId: id)
        let previous = previousId.flatMap { try? store.stepScreen(bundleId: b, testId: t, stepId: $0) }
        if let skip = ScreenSkip.reason(stepRequests: requests, editedEndpoints: ctx.edited, checksBefore: checksBefore,
                                        ownChecks: ownChecks, previous: previous?.snapshot, recorded: recorded?.snapshot,
                                        frame: true, copied: copied) {
            return ScreenResult(status: .skipped, skip: skip)
        }

        let base = baseline(id, run: run, ctx: ctx, recorded: recorded)
        // The picture of a video is never the same twice, so where it was on either side is left out. A run that shows
        // no video leaves out the baseline's only while it still loads: an error page in its place must be compared.
        let video = [videoRect != nil || player == .loading ? base?.videoRect : nil, videoRect].compactMap { $0 }
            .map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        if fills(video, image: played) { return ScreenResult(status: .skipped, skip: .video) }

        let realApi = requests.contains { r in
            !DataRules.isExcluded(host: r.host ?? "", list: ctx.excludeHosts)
                && !ctx.background.contains(r.endpoint)
                && r.served != true
        }

        guard let base else {
            guard settled, (try? copyIn(run, ctx.test, stepId: id)) != nil else {
                return ScreenResult(status: .noBaseline, realApi: realApi)
            }
            standIn(id, run: run, ctx: ctx, played: played, videoRect: videoRect)
            return ScreenResult(status: .newBaseline, realApi: realApi, baseline: run.id)
        }

        var masks: [(frame: URL, prev: URL)] = []
        if let p = base.prev, exists(p) { masks.append((base.frame, p)) }
        if let p = try? store.runPrevURL(bundleId: b, testId: t, runId: run.id, stepId: id), exists(p) { masks.append((played, p)) }
        if let overlay { try? FileManager.default.createDirectory(at: overlay.deletingLastPathComponent(), withIntermediateDirectories: true) }
        guard let d = try? ScreenCompare.diff(baseline: base.frame, played: played, masks: masks, leaveOut: video,
                                              overlay: overlay) else { return nil }

        if d.sizeMismatch {
            return ScreenResult(status: .differs, sizeMismatch: true, realApi: realApi, baseline: base.source)
        }
        let total = Double(d.width * d.height)
        let percent = { (n: Int) in total > 0 ? Double(n) / total * 100 : 0 }
        let diffPercent = percent(d.changedPixels)
        let big = d.spots.filter { percent($0.changed) >= ctx.minSpot }.sorted { $0.changed > $1.changed }
        if diffPercent <= ctx.maxDiff && big.isEmpty {
            if settled { standIn(id, run: run, ctx: ctx, played: played, videoRect: videoRect) }
            return ScreenResult(status: .match, diffPercent: diffPercent, maskedPercent: percent(d.maskedPixels),
                                realApi: realApi, baseline: base.source)
        }

        let after = snapshot(try? store.runSnapshotURL(bundleId: b, testId: t, runId: run.id, stepId: id))
        let scale = ctx.test.platform == "tvOS" ? Double(d.width) / ScreenCompare.pointsWide : nil
        let w = Double(d.width), h = Double(d.height)
        let spots = big.prefix(Self.maxSpots).map { spot -> ScreenSpot in
            let r = spot.rect
            var why: (kind: SpotKind, a: String?, b: String?, dx: Double?, dy: Double?) = (.changed, nil, nil, nil, nil)
            if let scale, scale > 0 {
                let box = Rect(x: r.minX / scale, y: r.minY / scale, w: r.width / scale, h: r.height / scale)
                why = ScreenExplain.spot(box: box, before: base.snapshot, after: after,
                                         leaveOut: video.map { Rect(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) })
            }
            return ScreenSpot(x: r.minX / w, y: r.minY / h, w: r.width / w, h: r.height / h,
                              changedPercent: percent(spot.changed), kind: why.kind, a: why.a, b: why.b, dx: why.dx, dy: why.dy)
        }
        return ScreenResult(status: .differs, diffPercent: diffPercent, maskedPercent: percent(d.maskedPixels),
                            spots: spots, realApi: realApi, baseline: base.source)
    }

    /// Whether too little of the screen in `image` is left around `video` for a comparison.
    private func fills(_ video: [CGRect], image: URL) -> Bool {
        guard !video.isEmpty, let size = CIImage(contentsOf: image)?.extent.size, size.width > 0 else { return false }
        let screen = CGSize(width: ScreenCompare.pointsWide, height: size.height * ScreenCompare.pointsWide / size.width)
        return ScreenCompare.remaining(screen: screen, leaveOut: video) < Self.minRemaining
    }

    private struct Baseline {
        var frame: URL
        var prev: URL?
        var snapshot: AXSnapshot?
        /// "recording" or a run id.
        var source: String?
        var videoRect: PlayerRect?
    }

    /// The explicit baseline for the run's device and OS, else the recording frame when it was taken settled on the
    /// test's own device and OS.
    private func baseline(_ id: String, run: TestRun, ctx: Context, recorded: StepScreen?) -> Baseline? {
        let b = run.bundleId, t = run.testId
        if let url = try? store.baselineURL(bundleId: b, testId: t, key: ctx.key, stepId: id), exists(url) {
            return Baseline(frame: url, prev: try? store.baselinePrevURL(bundleId: b, testId: t, key: ctx.key, stepId: id),
                            snapshot: snapshot(try? store.baselineSnapshotURL(bundleId: b, testId: t, key: ctx.key, stepId: id)),
                            source: ctx.index[id]?.source, videoRect: ctx.index[id]?.videoRect)
        }
        guard ctx.sameDeviceAsRecording, recorded?.settled == true,
              let url = try? store.stepImageURL(bundleId: b, testId: t, stepId: id), exists(url) else { return nil }
        return Baseline(frame: url, prev: try? store.stepPrevURL(bundleId: b, testId: t, stepId: id),
                        snapshot: recorded?.snapshot, source: "recording", videoRect: recorded?.videoRect)
    }

    // MARK: - Files

    /// Shows a settled played frame in place of a recording image taken before the screen settled (QA pressed during
    /// an animation), so the timeline and Add check show the screen QA saw. Only on the recording's device and OS.
    private func standIn(_ id: String, run: TestRun, ctx: Context, played: URL, videoRect: PlayerRect?) {
        // Read again: comparing takes seconds, and the recording may have changed since.
        let recorded = try? store.stepScreen(bundleId: run.bundleId, testId: run.testId, stepId: id)
        guard ctx.sameDeviceAsRecording, recorded?.settled != true,
              let url = try? store.stepImageURL(bundleId: run.bundleId, testId: run.testId, stepId: id),
              let data = try? Data(contentsOf: played) else { return }
        guard (try? data.write(to: url, options: .atomic)) != nil, var recorded, recorded.videoRect != videoRect else { return }
        recorded.videoRect = videoRect
        try? store.saveStepScreen(recorded, bundleId: run.bundleId, testId: run.testId, stepId: id)
    }

    /// Copies the played frame of `stepId`, with its previous frame and snapshot when they exist, into the baselines of
    /// the run's device and OS, and records the run as its source. Changes nothing when a video fills the screen.
    private func copyIn(_ run: TestRun, _ test: UITestCase, stepId: String) throws {
        let frame: Bool, videoRect: PlayerRect?
        if stepId == LaunchScreen.id {
            frame = run.launch?.screenshot ?? false
            videoRect = run.launch?.videoRect
        } else {
            guard test.steps.contains(where: { $0.id == stepId }) else { throw ScreenPassError.unknownStep }
            let s = run.steps.first { $0.stepId == stepId }
            frame = (s?.screenshot ?? false) && !(s?.frameCopied ?? false)
            videoRect = s?.videoRect
        }
        let b = run.bundleId, t = run.testId
        let played = try store.runImageURL(bundleId: b, testId: t, runId: run.id, stepId: stepId)
        guard frame, exists(played) else { throw ScreenPassError.noFrame }
        if let r = videoRect, fills([CGRect(x: r.x, y: r.y, width: r.width, height: r.height)], image: played) {
            throw ScreenPassError.videoFillsScreen
        }

        let key = store.baselineKey(device: run.device, osVersion: run.osVersion)
        let pairs = [
            (played, try store.baselineURL(bundleId: b, testId: t, key: key, stepId: stepId)),
            (try store.runPrevURL(bundleId: b, testId: t, runId: run.id, stepId: stepId),
             try store.baselinePrevURL(bundleId: b, testId: t, key: key, stepId: stepId)),
            (try store.runSnapshotURL(bundleId: b, testId: t, runId: run.id, stepId: stepId),
             try store.baselineSnapshotURL(bundleId: b, testId: t, key: key, stepId: stepId)),
        ]
        let fm = FileManager.default
        try fm.createDirectory(at: pairs[0].1.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A file the new baseline lacks must not be left over from the old one.
        for (from, to) in pairs {
            try? fm.removeItem(at: to)
            if exists(from) { try fm.copyItem(at: from, to: to) }
        }
        var index = store.baselineIndex(bundleId: b, testId: t, key: key)
        index[stepId] = BaselineInfo(source: run.id, at: Date().timeIntervalSince1970, videoRect: videoRect)
        try store.saveBaselineIndex(index, bundleId: b, testId: t, key: key)
    }

    private func snapshot(_ url: URL?) -> AXSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AXSnapshot.self, from: data)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

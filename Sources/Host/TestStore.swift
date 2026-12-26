import Foundation
import UITest

enum TestStoreError: Error {
    case notFound, invalidId
    /// The test has a `data.json`, but it can't be read.
    case dataUnreadable
}

/// Where a baseline screen came from: "recording" or the id of the run that was accepted.
struct BaselineInfo: Codable, Equatable {
    var source: String
    var at: Double
    /// Where the video was on that screen.
    var videoRect: PlayerRect?
}

/// UI tests on disk: `<root>/tests/<bundle-id>/<test-id>/test.json` plus `steps/<step-id>.png`,
/// `data.json` (recorded API responses), `changes.json` (edits since the recording) and `served.json` (what the probe
/// loads for the mocked endpoints).
struct TestStore: Sendable {
    let root: URL

    init(root: URL) { self.root = root }

    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SCOUT")
    }

    func create(name: String, bundleId: String, platform: String, device: String, osVersion: String) throws -> UITestCase {
        try checkBundle(bundleId)
        let now = Date().timeIntervalSince1970
        let t = UITestCase(
            id: "t-" + String(format: "%08x", UInt32.random(in: .min ... .max)),
            name: name, bundleId: bundleId, platform: platform, device: device, osVersion: osVersion,
            createdAt: now, updatedAt: now, steps: [])
        try write(t)
        return t
    }

    func list(bundleId: String) throws -> [TestSummary] {
        try checkBundle(bundleId)
        let dir = bundleDir(bundleId)
        guard let ids = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let tests = ids.compactMap { try? load(bundleId: bundleId, id: $0) }
        return tests
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { t in
                TestSummary(id: t.id, name: t.name, bundleId: t.bundleId, stepCount: t.steps.count, updatedAt: t.updatedAt,
                            lastRun: (try? listRuns(bundleId: bundleId, testId: t.id))?.first,
                            mockCount: mockedCount(t))
            }
    }

    /// Mocked endpoints that still have data and are not on an excluded host, as the data panel counts them.
    private func mockedCount(_ t: UITestCase) -> Int? {
        guard let s = t.settings else { return nil }
        guard !s.mockEndpoints.isEmpty else { return 0 }
        let entries = (try? loadData(bundleId: t.bundleId, testId: t.id))?.entries ?? []
        let withData = Set(entries.compactMap { e -> String? in
            DataRules.isExcluded(host: URLComponents(string: e.url)?.host ?? "", list: s.dataExcludeHosts)
                ? nil : Endpoint.key(method: e.method, url: e.url, op: e.op)
        })
        return Set(s.mockEndpoints).intersection(withData).count
    }

    func load(bundleId: String, id: String) throws -> UITestCase {
        let file = try testDir(bundleId, id).appendingPathComponent("test.json")
        guard let data = try? Data(contentsOf: file) else { throw TestStoreError.notFound }
        var t = try JSONDecoder().decode(UITestCase.self, from: data)
        if var s = t.settings, s.legacyRecorded {
            // A test that played on Recorded data keeps mocking every endpoint it has data for. Unreadable data is none:
            // the test still loads, and plays on the real API.
            let entries = (try? loadData(bundleId: bundleId, testId: id))?.entries ?? []
            var seen = Set<String>()
            s.mockEndpoints = entries.compactMap { e -> String? in
                guard !DataRules.isExcluded(host: URLComponents(string: e.url)?.host ?? "", list: s.dataExcludeHosts) else { return nil }
                let key = Endpoint.key(method: e.method, url: e.url, op: e.op)
                return seen.insert(key).inserted ? key : nil
            }
            s.legacyRecorded = false
            t.settings = s
            try write(t)
        }
        return t
    }

    /// Returns the new `updatedAt`.
    @discardableResult
    func save(_ t: UITestCase) throws -> Double {
        var t = t
        t.updatedAt = Date().timeIntervalSince1970
        try write(t)
        let steps = try testDir(t.bundleId, t.id).appendingPathComponent("steps")
        // The opening screen's image (`launch.png`) sits with the steps' files.
        let keep = Set(t.steps.map(\.id) + [LaunchScreen.id])
        for f in (try? FileManager.default.contentsOfDirectory(atPath: steps.path)) ?? [] {
            if let id = Self.stepFileId(f), !keep.contains(id) {
                try? FileManager.default.removeItem(at: steps.appendingPathComponent(f))
            }
        }
        // Baselines (every device and OS) of deleted steps go too.
        let baselines = try testDir(t.bundleId, t.id).appendingPathComponent("baselines")
        for key in (try? FileManager.default.contentsOfDirectory(atPath: baselines.path)) ?? [] {
            let dir = baselines.appendingPathComponent(key)
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                if f != "baselines.json", let id = Self.stepFileId(f), !keep.contains(id) {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
                }
            }
            if var index = baselineIndexIfAny(dir), index.keys.contains(where: { !keep.contains($0) }) {
                index = index.filter { keep.contains($0.key) }
                try writeBaselineIndex(index, dir: dir)
            }
        }
        // Recorded responses of deleted steps go with them; with data that can't be read, at a later save.
        guard var data = try? loadData(bundleId: t.bundleId, testId: t.id) else { return t.updatedAt }
        let before = data.entries.count
        data.entries.removeAll { e in e.step.map { !keep.contains($0) } ?? false }
        if data.entries.count != before { try saveData(data, bundleId: t.bundleId, testId: t.id) }
        return t.updatedAt
    }

    /// The test's recorded responses; none when it has no `data.json`. Throws `.dataUnreadable` when there is one that can't
    /// be read: taken for empty, the next write would replace it.
    func loadData(bundleId: String, testId: String) throws -> RecordedData {
        let file = try testDir(bundleId, testId).appendingPathComponent("data.json")
        do {
            return try JSONDecoder().decode(RecordedData.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return RecordedData()
        } catch {
            throw TestStoreError.dataUnreadable
        }
    }

    func saveData(_ d: RecordedData, bundleId: String, testId: String) throws {
        let dir = try testDir(bundleId, testId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(d).write(to: dir.appendingPathComponent("data.json"), options: .atomic)
    }

    /// Writes what the probe answers from in a launch with mocked endpoints; nil (and no file) when none of them has data.
    /// `t` is the whole test, also when only some of its steps are played.
    func writeServed(_ t: UITestCase) throws -> URL? {
        var data = try loadData(bundleId: t.bundleId, testId: t.id)
        // `save` leaves the answers of deleted steps in data it can't read at the time.
        let steps = Set(t.steps.map(\.id))
        data.entries.removeAll { e in e.step.map { !steps.contains($0) } ?? false }
        let s = t.settings ?? TestSettings()
        let served = ServedData.make(from: data, excludeHosts: s.dataExcludeHosts, volatileParams: s.volatileParams,
                                     mocked: Set(s.mockEndpoints))
        guard !served.entries.isEmpty else { return nil }
        let url = try testDir(t.bundleId, t.id).appendingPathComponent("served.json")
        try JSONEncoder().encode(served).write(to: url, options: .atomic)
        return url
    }

    /// Copies the test with its steps, screens, settings and data (not its runs) as "<name> (copy)".
    func duplicate(bundleId: String, id: String) throws -> UITestCase {
        let source = try load(bundleId: bundleId, id: id)
        var copy = source
        copy.id = "t-" + String(format: "%08x", UInt32.random(in: .min ... .max))
        copy.name = freeName(source.name, "copy", bundleId: bundleId)
        copy.createdAt = Date().timeIntervalSince1970
        copy.updatedAt = copy.createdAt
        let from = try testDir(bundleId, id), to = try testDir(bundleId, copy.id)
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        for item in try FileManager.default.contentsOfDirectory(atPath: from.path)
        where !["runs", "served.json", "test.json"].contains(item) {
            try FileManager.default.copyItem(at: from.appendingPathComponent(item), to: to.appendingPathComponent(item))
        }
        try write(copy)
        return copy
    }

    /// "<name> (<suffix>)", with a number from 2 when that name is taken.
    private func freeName(_ base: String, _ suffix: String, bundleId: String) -> String {
        let names = Set(((try? FileManager.default.contentsOfDirectory(atPath: bundleDir(bundleId).path)) ?? [])
            .compactMap { try? load(bundleId: bundleId, id: $0).name })
        var name = "\(base) (\(suffix))"
        var n = 2
        while names.contains(name) {
            name = "\(base) (\(suffix) \(n))"
            n += 1
        }
        return name
    }

    func exists(bundleId: String, id: String) throws -> Bool {
        FileManager.default.fileExists(atPath: try testDir(bundleId, id).path)
    }

    /// Moves the unpacked test at `content` into the store. `.replace` swaps it with the local test in one step,
    /// keeping the local runs: until the swap succeeds the local test is untouched.
    func install(_ content: URL, mode: ImportMode) throws -> UITestCase {
        let fm = FileManager.default
        // Read now, so nothing can fail once the test is in place.
        var test = try JSONDecoder().decode(UITestCase.self, from: Data(contentsOf: content.appendingPathComponent("test.json")))
        try? fm.removeItem(at: content.appendingPathComponent("manifest.json"))
        if mode == .copy {
            test.id = "t-" + String(format: "%08x", UInt32.random(in: .min ... .max))
            test.name = freeName(test.name, "imported", bundleId: test.bundleId)
            test.createdAt = Date().timeIntervalSince1970
            test.updatedAt = test.createdAt
            try write(test, in: content)
        }
        let dir = try testDir(test.bundleId, test.id)
        if try exists(bundleId: test.bundleId, id: test.id) {
            guard mode == .replace else { throw TestImportError.alreadyExists }
            let runs = dir.appendingPathComponent("runs")
            if fm.fileExists(atPath: runs.path) { try fm.copyItem(at: runs, to: content.appendingPathComponent("runs")) }
            guard renamex_np(content.path, dir.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            // The old test is now at `content`.
            try? fm.removeItem(at: content)
        } else {
            try fm.createDirectory(at: bundleDir(test.bundleId), withIntermediateDirectories: true)
            try fm.moveItem(at: content, to: dir)
        }
        return test
    }

    /// When the test last changed: the newest of its JSON files and its baseline indexes.
    func changedAt(bundleId: String, id: String) throws -> Double {
        let dir = try testDir(bundleId, id)
        let fm = FileManager.default
        func modified(_ file: String) -> Double? {
            (try? fm.attributesOfItem(atPath: dir.appendingPathComponent(file).path)[.modificationDate] as? Date)?
                .timeIntervalSince1970
        }
        guard let test = modified("test.json") else { throw TestStoreError.notFound }
        let keys = (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("baselines").path)) ?? []
        let others = ["data.json", "launch.json"] + keys.map { "baselines/\($0)/baselines.json" }
        return others.compactMap(modified).reduce(test, max)
    }

    /// Packs the test into a new `.scout` file under `<root>/exports`.
    func export(bundleId: String, id: String, scoutVersion: String) async throws -> URL {
        let manifest = ArchiveManifest(format: TestArchive.formatFor(try load(bundleId: bundleId, id: id)), scoutVersion: scoutVersion,
                                       exportedAt: Date().timeIntervalSince1970,
                                       changedAt: try changedAt(bundleId: bundleId, id: id))
        let file = root.appendingPathComponent("exports").appendingPathComponent("\(UUID().uuidString.lowercased()).scout")
        try await TestArchive.pack(testDir: testDir(bundleId, id), manifest: manifest, to: file)
        return file
    }

    func delete(bundleId: String, id: String) throws {
        let dir = try testDir(bundleId, id)
        guard FileManager.default.fileExists(atPath: dir.path) else { throw TestStoreError.notFound }
        try FileManager.default.removeItem(at: dir)
    }

    func stepImageURL(bundleId: String, testId: String, stepId: String) throws -> URL {
        guard Self.isStepId(stepId) else { throw TestStoreError.invalidId }
        return try testDir(bundleId, testId).appendingPathComponent("steps")
            .appendingPathComponent("\(stepId).png")
    }

    func saveStepScreen(_ s: StepScreen, bundleId: String, testId: String, stepId: String) throws {
        let url = try stepScreenURL(bundleId: bundleId, testId: testId, stepId: stepId)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(s).write(to: url, options: .atomic)
    }

    func stepScreen(bundleId: String, testId: String, stepId: String) throws -> StepScreen {
        let url = try stepScreenURL(bundleId: bundleId, testId: testId, stepId: stepId)
        guard let data = try? Data(contentsOf: url) else { throw TestStoreError.notFound }
        return try JSONDecoder().decode(StepScreen.self, from: data)
    }

    func saveLaunchScreen(_ s: StepScreen, bundleId: String, testId: String) throws {
        let dir = try testDir(bundleId, testId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(s).write(to: dir.appendingPathComponent("launch.json"), options: .atomic)
    }

    /// The screen data of the launch; nil when missing or unreadable.
    func launchScreen(bundleId: String, testId: String) -> StepScreen? {
        guard let dir = try? testDir(bundleId, testId),
              let data = try? Data(contentsOf: dir.appendingPathComponent("launch.json")) else { return nil }
        return try? JSONDecoder().decode(StepScreen.self, from: data)
    }

    private func screens(_ t: UITestCase) -> [(id: String, screen: StepScreen)] {
        t.steps.compactMap { step in
            (try? stepScreen(bundleId: t.bundleId, testId: t.id, stepId: step.id)).map { (step.id, $0) }
        }
    }

    /// The recording's endpoints per window, with the background rule applied.
    func apiBaseline(_ t: UITestCase) -> ApiBaseline {
        ApiCompare.baseline(launch: launchScreen(bundleId: t.bundleId, testId: t.id), steps: screens(t),
                            overrides: t.settings?.backgroundOverrides ?? [:])
    }

    /// Endpoints the recording calls in most of its steps, before any override.
    func autoBackground(_ t: UITestCase) -> [String] {
        ApiCompare.autoBackground(screens(t).map(\.screen.requests)).sorted()
    }

    /// The step id a `<id>.png`, `<id>.prev.png` or `<id>.json` file belongs to; nil for any other file.
    private static func stepFileId(_ file: String) -> String? {
        let ext = file.hasSuffix(".png") ? ".png" : file.hasSuffix(".json") ? ".json" : nil
        guard let ext else { return nil }
        var stem = String(file.dropLast(ext.count))
        if ext == ".png", stem.hasSuffix(".prev") { stem = String(stem.dropLast(5)) }
        return stem
    }

    private func checkStep(_ stepId: String) throws {
        guard Self.isStepId(stepId) else { throw TestStoreError.invalidId }
    }

    /// `<device>-<os>` for the folder of one device's baselines, with anything outside `[A-Za-z0-9._-]` as `_`.
    static func baselineKey(device: String, osVersion: String) -> String {
        String("\(device)-\(osVersion)".unicodeScalars.map { c in
            c.isASCII && (CharacterSet.alphanumerics.contains(c) || "._-".unicodeScalars.contains(c)) ? Character(c) : "_"
        })
    }

    func baselineKey(device: String, osVersion: String) -> String { Self.baselineKey(device: device, osVersion: osVersion) }

    private func baselineDir(_ bundleId: String, _ testId: String, _ key: String) throws -> URL {
        guard key.range(of: "^[A-Za-z0-9_-][A-Za-z0-9._-]{0,199}$", options: .regularExpression) != nil else { throw TestStoreError.invalidId }
        return try testDir(bundleId, testId).appendingPathComponent("baselines").appendingPathComponent(key)
    }

    func baselineURL(bundleId: String, testId: String, key: String, stepId: String) throws -> URL {
        try checkStep(stepId)
        return try baselineDir(bundleId, testId, key).appendingPathComponent("\(stepId).png")
    }

    func baselinePrevURL(bundleId: String, testId: String, key: String, stepId: String) throws -> URL {
        try checkStep(stepId)
        return try baselineDir(bundleId, testId, key).appendingPathComponent("\(stepId).prev.png")
    }

    /// The baseline's accessibility snapshot (an `AXSnapshot`).
    func baselineSnapshotURL(bundleId: String, testId: String, key: String, stepId: String) throws -> URL {
        try checkStep(stepId)
        return try baselineDir(bundleId, testId, key).appendingPathComponent("\(stepId).json")
    }

    /// Where each step's baseline came from; empty when missing or unreadable.
    func baselineIndex(bundleId: String, testId: String, key: String) -> [String: BaselineInfo] {
        guard let dir = try? baselineDir(bundleId, testId, key) else { return [:] }
        return baselineIndexIfAny(dir) ?? [:]
    }

    func saveBaselineIndex(_ index: [String: BaselineInfo], bundleId: String, testId: String, key: String) throws {
        try writeBaselineIndex(index, dir: baselineDir(bundleId, testId, key))
    }

    private func baselineIndexIfAny(_ dir: URL) -> [String: BaselineInfo]? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("baselines.json")) else { return nil }
        return try? JSONDecoder().decode([String: BaselineInfo].self, from: data)
    }

    private func writeBaselineIndex(_ index: [String: BaselineInfo], dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(index).write(to: dir.appendingPathComponent("baselines.json"), options: .atomic)
    }

    /// Removes one step's baseline files and index entries for every device and OS.
    func dropBaselines(bundleId: String, testId: String, stepId: String) throws {
        try checkStep(stepId)
        let baselines = try testDir(bundleId, testId).appendingPathComponent("baselines")
        for key in (try? FileManager.default.contentsOfDirectory(atPath: baselines.path)) ?? [] {
            let dir = baselines.appendingPathComponent(key)
            for f in ["\(stepId).png", "\(stepId).prev.png", "\(stepId).json"] {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
            }
            if var index = baselineIndexIfAny(dir), index.removeValue(forKey: stepId) != nil {
                try writeBaselineIndex(index, dir: dir)
            }
        }
    }

    /// The recording frame this one replaced (the previous frame of a screen that did not settle).
    func stepPrevURL(bundleId: String, testId: String, stepId: String) throws -> URL {
        try checkStep(stepId)
        return try testDir(bundleId, testId).appendingPathComponent("steps").appendingPathComponent("\(stepId).prev.png")
    }

    func runPrevURL(bundleId: String, testId: String, runId: String, stepId: String) throws -> URL {
        try checkStep(stepId)
        return try runDir(bundleId, testId, runId).appendingPathComponent("steps").appendingPathComponent("\(stepId).prev.png")
    }

    func runSnapshotURL(bundleId: String, testId: String, runId: String, stepId: String) throws -> URL {
        try checkStep(stepId)
        return try runDir(bundleId, testId, runId).appendingPathComponent("steps").appendingPathComponent("\(stepId).json")
    }

    func runOverlayURL(bundleId: String, testId: String, runId: String, stepId: String) throws -> URL {
        try checkStep(stepId)
        return try runDir(bundleId, testId, runId).appendingPathComponent("screens").appendingPathComponent("\(stepId).overlay.png")
    }

    private func stepScreenURL(bundleId: String, testId: String, stepId: String) throws -> URL {
        if stepId == LaunchScreen.id { return try testDir(bundleId, testId).appendingPathComponent("launch.json") }
        return try stepImageURL(bundleId: bundleId, testId: testId, stepId: stepId).deletingPathExtension()
            .appendingPathExtension("json")
    }

    static let maxRuns = 10

    func newRunId() -> String {
        "r-" + String(format: "%08x", UInt32.random(in: .min ... .max))
    }

    /// Writes the run, then drops the oldest runs of that test beyond `maxRuns`.
    func saveRun(_ run: TestRun) throws {
        let dir = try runDir(run.bundleId, run.testId, run.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(run).write(to: dir.appendingPathComponent("run.json"), options: .atomic)
        let all = try listRuns(bundleId: run.bundleId, testId: run.testId)
        for old in all.dropFirst(Self.maxRuns) {
            try? FileManager.default.removeItem(at: runDir(run.bundleId, run.testId, old.id))
        }
    }

    func loadRun(bundleId: String, testId: String, runId: String) throws -> TestRun {
        let file = try runDir(bundleId, testId, runId).appendingPathComponent("run.json")
        guard let data = try? Data(contentsOf: file) else { throw TestStoreError.notFound }
        return try JSONDecoder().decode(TestRun.self, from: data)
    }

    /// Newest first. A missing `runs` folder means no runs.
    func listRuns(bundleId: String, testId: String) throws -> [RunSummary] {
        let dir = try testDir(bundleId, testId).appendingPathComponent("runs")
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return ids.compactMap { try? loadRun(bundleId: bundleId, testId: testId, runId: $0).summary }
            .sorted { $0.startedAt > $1.startedAt }
    }

    /// Stored runs of every test whose screens were never compared (SCOUT quit before the pass ran).
    func pendingScreenRuns() -> [TestRun] {
        let fm = FileManager.default
        let bundles = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("tests").path)) ?? []
        return bundles.flatMap { b -> [TestRun] in
            let tests = (try? fm.contentsOfDirectory(atPath: bundleDir(b).path)) ?? []
            return tests.flatMap { t -> [TestRun] in
                guard let dir = try? testDir(b, t).appendingPathComponent("runs") else { return [] }
                let ids = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
                return ids.compactMap { id in
                    (try? loadRun(bundleId: b, testId: t, runId: id)).flatMap { $0.screensPending ? $0 : nil }
                }
            }
        }
    }

    func runImageURL(bundleId: String, testId: String, runId: String, stepId: String) throws -> URL {
        guard Self.isStepId(stepId) else { throw TestStoreError.invalidId }
        return try runDir(bundleId, testId, runId).appendingPathComponent("steps")
            .appendingPathComponent("\(stepId).png")
    }

    func runDir(_ bundleId: String, _ testId: String, _ runId: String) throws -> URL {
        guard runId.range(of: "^[a-z]-[0-9a-f]{8}$", options: .regularExpression) != nil else { throw TestStoreError.invalidId }
        return try testDir(bundleId, testId).appendingPathComponent("runs").appendingPathComponent(runId)
    }

    private func write(_ t: UITestCase) throws {
        try write(t, in: testDir(t.bundleId, t.id))
    }

    private func write(_ t: UITestCase, in dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(t).write(to: dir.appendingPathComponent("test.json"), options: .atomic)
    }

    private func bundleDir(_ bundleId: String) -> URL {
        root.appendingPathComponent("tests").appendingPathComponent(bundleId)
    }

    func testDir(_ bundleId: String, _ id: String) throws -> URL {
        try checkBundle(bundleId)
        guard Self.isTestId(id) else { throw TestStoreError.invalidId }
        return bundleDir(bundleId).appendingPathComponent(id)
    }

    private func checkBundle(_ bundleId: String) throws {
        guard Self.isBundleId(bundleId) else { throw TestStoreError.invalidId }
    }

    // The ids that become folder and file names, also checked on imported tests.

    static func isTestId(_ id: String) -> Bool {
        id.range(of: "^t-[0-9a-f]{8}$", options: .regularExpression) != nil
    }

    static func isBundleId(_ id: String) -> Bool {
        id.range(of: "^[A-Za-z0-9.\\-]+$", options: .regularExpression) != nil && id != "." && id != ".."
    }

    static func isStepId(_ id: String) -> Bool {
        id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil
    }
}

import Foundation
import UITest

enum TestStoreError: Error { case notFound, invalidId }

/// UI tests on disk: `<root>/tests/<bundle-id>/<test-id>/test.json` plus `steps/<step-id>.png`.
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
                            lastRun: (try? listRuns(bundleId: bundleId, testId: t.id))?.first)
            }
    }

    func load(bundleId: String, id: String) throws -> UITestCase {
        let file = try testDir(bundleId, id).appendingPathComponent("test.json")
        guard let data = try? Data(contentsOf: file) else { throw TestStoreError.notFound }
        return try JSONDecoder().decode(UITestCase.self, from: data)
    }

    func save(_ t: UITestCase) throws {
        var t = t
        t.updatedAt = Date().timeIntervalSince1970
        try write(t)
        let steps = try testDir(t.bundleId, t.id).appendingPathComponent("steps")
        let keep = Set(t.steps.map(\.id))
        for f in (try? FileManager.default.contentsOfDirectory(atPath: steps.path)) ?? [] {
            let ext = f.hasSuffix(".png") ? ".png" : f.hasSuffix(".json") ? ".json" : nil
            guard let ext else { continue }
            if !keep.contains(String(f.dropLast(ext.count))) {
                try? FileManager.default.removeItem(at: steps.appendingPathComponent(f))
            }
        }
    }

    func delete(bundleId: String, id: String) throws {
        let dir = try testDir(bundleId, id)
        guard FileManager.default.fileExists(atPath: dir.path) else { throw TestStoreError.notFound }
        try FileManager.default.removeItem(at: dir)
    }

    func stepImageURL(bundleId: String, testId: String, stepId: String) throws -> URL {
        guard stepId.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { throw TestStoreError.invalidId }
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

    private func stepScreenURL(bundleId: String, testId: String, stepId: String) throws -> URL {
        try stepImageURL(bundleId: bundleId, testId: testId, stepId: stepId).deletingPathExtension()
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

    func runImageURL(bundleId: String, testId: String, runId: String, stepId: String) throws -> URL {
        guard stepId.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { throw TestStoreError.invalidId }
        return try runDir(bundleId, testId, runId).appendingPathComponent("steps")
            .appendingPathComponent("\(stepId).png")
    }

    private func runDir(_ bundleId: String, _ testId: String, _ runId: String) throws -> URL {
        guard runId.range(of: "^[a-z]-[0-9a-f]{8}$", options: .regularExpression) != nil else { throw TestStoreError.invalidId }
        return try testDir(bundleId, testId).appendingPathComponent("runs").appendingPathComponent(runId)
    }

    private func write(_ t: UITestCase) throws {
        let dir = try testDir(t.bundleId, t.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(t).write(to: dir.appendingPathComponent("test.json"), options: .atomic)
    }

    private func bundleDir(_ bundleId: String) -> URL {
        root.appendingPathComponent("tests").appendingPathComponent(bundleId)
    }

    private func testDir(_ bundleId: String, _ id: String) throws -> URL {
        try checkBundle(bundleId)
        guard id.range(of: "^t-[0-9a-f]{8}$", options: .regularExpression) != nil else { throw TestStoreError.invalidId }
        return bundleDir(bundleId).appendingPathComponent(id)
    }

    private func checkBundle(_ bundleId: String) throws {
        guard bundleId.range(of: "^[A-Za-z0-9.\\-]+$", options: .regularExpression) != nil,
              bundleId != ".", bundleId != ".." else { throw TestStoreError.invalidId }
    }
}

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
            .map { TestSummary(id: $0.id, name: $0.name, bundleId: $0.bundleId, stepCount: $0.steps.count, updatedAt: $0.updatedAt) }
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
        for f in (try? FileManager.default.contentsOfDirectory(atPath: steps.path)) ?? [] where f.hasSuffix(".png") {
            if !keep.contains(String(f.dropLast(4))) {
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

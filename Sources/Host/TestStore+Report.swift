import Foundation
import UITest

extension TestStore {
    /// What a run of `test` keeps of it, with the statuses its mocked endpoints are answered with.
    func played(_ test: UITestCase, appVersion: String?) -> PlayedTest {
        var mocked: [MockedAnswer] = []
        if let s = test.settings, !s.mockEndpoints.isEmpty {
            for e in (try? loadData(bundleId: test.bundleId, testId: test.id))?.entries ?? [] {
                let key = Endpoint.key(method: e.method, url: e.url, op: e.op)
                guard s.mockEndpoints.contains(key),
                      !DataRules.isExcluded(host: URLComponents(string: e.url)?.host ?? "", list: s.dataExcludeHosts) else { continue }
                if let i = mocked.firstIndex(where: { $0.endpoint == key }) {
                    if !mocked[i].statuses.contains(e.status) { mocked[i].statuses.append(e.status) }
                } else {
                    mocked.append(MockedAnswer(endpoint: key, statuses: [e.status]))
                }
            }
        }
        return PlayedTest(test: test, mocked: mocked, appVersion: appVersion,
                          changes: loadChanges(bundleId: test.bundleId, testId: test.id))
    }

    func savePlayed(_ p: PlayedTest, runId: String) throws {
        let dir = try runDir(p.test.bundleId, p.test.id, runId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(p).write(to: dir.appendingPathComponent("test.json"), options: .atomic)
    }

    /// Nil when the run has none or it can't be read.
    func loadPlayed(bundleId: String, testId: String, runId: String) -> PlayedTest? {
        guard let dir = try? runDir(bundleId, testId, runId),
              let data = try? Data(contentsOf: dir.appendingPathComponent("test.json")) else { return nil }
        return try? JSONDecoder().decode(PlayedTest.self, from: data)
    }

    // MARK: - Changes since the recording (`changes.json`)

    /// Held while an edit is read, saved and logged, so that each one is compared with the one before it.
    /// Recursive: `addChanges` is called inside such an edit.
    static let editLock = NSRecursiveLock()

    /// Oldest first; empty when the test has none or they can't be read.
    func loadChanges(bundleId: String, testId: String) -> [TestChange] {
        guard let file = try? changesURL(bundleId, testId), let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([TestChange].self, from: data)) ?? []
    }

    func addChanges(_ c: [TestChange], bundleId: String, testId: String) throws {
        guard !c.isEmpty else { return }
        try Self.editLock.withLock {
            let all = loadChanges(bundleId: bundleId, testId: testId) + c
            try JSONEncoder().encode(all).write(to: changesURL(bundleId, testId), options: .atomic)
        }
    }

    func clearChanges(bundleId: String, testId: String) throws {
        try Self.editLock.withLock {
            let file = try changesURL(bundleId, testId)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
    }

    private func changesURL(_ bundleId: String, _ testId: String) throws -> URL {
        try testDir(bundleId, testId).appendingPathComponent("changes.json")
    }
}

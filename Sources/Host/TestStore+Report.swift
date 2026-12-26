import Foundation
import Shared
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

    /// Adds accepted screens to the run's played test, if it has one. Leaves the rest of the file as it is, also what
    /// a newer SCOUT wrote there.
    func addAccepted(_ c: [TestChange], bundleId: String, testId: String, runId: String) throws {
        guard !c.isEmpty else { return }
        try Self.editLock.withLock {
            let file = try runDir(bundleId, testId, runId).appendingPathComponent("test.json")
            guard let data = try? Data(contentsOf: file),
                  case .object(var played) = try JSONDecoder().decode(JSONValue.self, from: data) else { return }
            var all: [JSONValue] = []
            if case .array(let old)? = played["accepted"] { all = old }
            played["accepted"] = .array(all + (try Self.raw(c)))
            try JSONEncoder().encode(played).write(to: file, options: .atomic)
        }
    }

    // MARK: - Changes since the recording (`changes.json`)

    /// Held while an edit is read, saved and logged, so that each one is compared with the one before it.
    /// Recursive: `addChanges` is called inside such an edit.
    static let editLock = NSRecursiveLock()

    /// Oldest first, without those this version can't read; empty when the test has none.
    func loadChanges(bundleId: String, testId: String) -> [TestChange] {
        storedChanges(bundleId, testId).compactMap(\.change)
    }

    /// Every entry as it is in the file, so that an edit keeps those of a newer SCOUT.
    private func storedChanges(_ bundleId: String, _ testId: String) -> [(raw: JSONValue, change: TestChange?)] {
        guard let file = try? changesURL(bundleId, testId), let data = try? Data(contentsOf: file),
              let raw = try? JSONDecoder().decode([JSONValue].self, from: data),
              let read = try? JSONDecoder().decode([StoredChange].self, from: data) else { return [] }
        return Array(zip(raw, read.map(\.change)))
    }

    private static func raw(_ c: [TestChange]) throws -> [JSONValue] {
        try JSONDecoder().decode([JSONValue].self, from: JSONEncoder().encode(c))
    }

    func addChanges(_ c: [TestChange], bundleId: String, testId: String) throws {
        guard !c.isEmpty else { return }
        try Self.editLock.withLock {
            let all = storedChanges(bundleId, testId).map(\.raw) + (try Self.raw(c))
            try JSONEncoder().encode(all).write(to: changesURL(bundleId, testId), options: .atomic)
        }
    }

    /// Removes the changes a recording from step 1 undoes. Those of the settings and the opening screen's checks, which
    /// it leaves as they are, stay in force; so do those of recorded answers with `keepAnswers`, and what this version
    /// can't read.
    func removeUndoneChanges(bundleId: String, testId: String, keepAnswers: Bool) throws {
        try Self.editLock.withLock {
            let left = storedChanges(bundleId, testId).filter { _, change in
                guard let c = change else { return true }
                switch c.kind {
                case .settingChanged, .videoChanged, .mockOn, .mockOff, .ignoreAdded, .ignoreRemoved: return true
                case .checkAdded, .checkChanged, .checkRemoved: return c.step == 0
                case .answerEdited, .answerRemoved: return keepAnswers
                case .stepDeleted, .rerecorded, .screenAccepted: return false
                }
            }
            let file = try changesURL(bundleId, testId)
            if !left.isEmpty {
                try JSONEncoder().encode(left.map(\.raw)).write(to: file, options: .atomic)
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    private func changesURL(_ bundleId: String, _ testId: String) throws -> URL {
        try testDir(bundleId, testId).appendingPathComponent("changes.json")
    }
}

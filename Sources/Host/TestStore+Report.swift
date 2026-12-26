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
        return PlayedTest(test: test, mocked: mocked, appVersion: appVersion)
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
}

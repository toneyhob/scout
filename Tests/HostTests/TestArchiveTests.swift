import XCTest
import UITest
@testable import Host

final class TestArchiveTests: XCTestCase {
    var root: URL!
    var store: TestStore!
    let bundle = "com.example.app"
    let allowed = ["baselines/Apple_TV-27.0/a.png", "baselines/Apple_TV-27.0/baselines.json", "changes.json", "data.json",
                   "launch.json", "manifest.json", "steps/a.json", "steps/a.png", "steps/a.prev.png", "test.json"]

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func dir(_ t: UITestCase) -> URL {
        root.appendingPathComponent("tests/\(bundle)/\(t.id)")
    }

    /// A test with every kind of file an archive holds, plus some it leaves out.
    private func make() throws -> UITestCase {
        var t = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        t.steps = [Step(id: "a", action: .press(.select))]
        try store.save(t)
        for file in ["data.json", "launch.json", "steps/a.png", "steps/a.prev.png", "steps/a.json",
                     "baselines/Apple_TV-27.0/baselines.json", "baselines/Apple_TV-27.0/a.png",
                     "runs/r-00000001/run.json", "served.json", ".DS_Store"] {
            let url = dir(t).appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: url)
        }
        try Data("[]".utf8).write(to: dir(t).appendingPathComponent("changes.json"))
        return t
    }

    private func unzip(_ args: [String]) async throws -> Data {
        let r = try await Simctl.run("/usr/bin/unzip", args)
        XCTAssertEqual(r.code, 0)
        return r.out
    }

    private func names(_ file: URL) async throws -> [String] {
        String(decoding: try await unzip(["-Z1", file.path]), as: UTF8.self)
            .split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/") }.sorted()
    }

    private let manifest = ArchiveManifest(format: 1, scoutVersion: "0.4.2", exportedAt: 2000, changedAt: 1000)

    func testPackHoldsOnlyTheAllowedFiles() async throws {
        let t = try make()
        let file = root.appendingPathComponent("out/a.scout")
        try await TestArchive.pack(testDir: dir(t), manifest: manifest, to: file)
        let packed = try await names(file)
        XCTAssertEqual(packed, allowed)
        // The folder it zipped from is gone.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path), ["a.scout"])
    }

    func testPackRefusesOverEitherLimit() async throws {
        let t = try make()
        for limits in [(file: TestArchive.maxFile, unpacked: 10), (file: 10, unpacked: TestArchive.maxUnpacked)] {
            let file = root.appendingPathComponent("out/a.scout")
            do {
                try await TestArchive.pack(testDir: dir(t), manifest: manifest, to: file,
                                           maxFile: limits.file, maxUnpacked: limits.unpacked)
                XCTFail("packed over \(limits)")
            } catch TestArchiveError.tooBig(let bytes) {
                XCTAssertGreaterThan(bytes, 10)
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path), [])
        }
    }

    func testExport() async throws {
        let t = try make()
        let file = try await store.export(bundleId: bundle, id: t.id, scoutVersion: "0.4.2")
        XCTAssertEqual(file.deletingLastPathComponent().path, root.appendingPathComponent("exports").path)
        XCTAssertEqual(file.pathExtension, "scout")
        let packed = try await names(file)
        XCTAssertEqual(packed, allowed)
        let m = try JSONDecoder().decode(ArchiveManifest.self, from: try await unzip(["-p", file.path, "manifest.json"]))
        XCTAssertEqual(m.format, 1)
        XCTAssertEqual(m.scoutVersion, "0.4.2")
        XCTAssertEqual(m.changedAt, try store.changedAt(bundleId: bundle, id: t.id))
        XCTAssertEqual(m.exportedAt, Date().timeIntervalSince1970, accuracy: 60)
    }

    /// The format stays 1: an older SCOUT skips the field.
    func testExportKeepsOriginal() async throws {
        let t = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        var entry = RecordedEntry(id: "d-00000001", step: nil, method: "GET", url: "https://api.example.com/a", op: nil, vars: nil,
                                  status: 500, headers: [:], body: "new", edited: true)
        entry.original = .init(status: 200, body: "old")
        let data = RecordedData(entries: [entry])
        try store.saveData(data, bundleId: bundle, testId: t.id)
        let file = try await store.export(bundleId: bundle, id: t.id, scoutVersion: "0.4.2")
        let content = root.appendingPathComponent("in/test")
        let unpacked = try await TestArchive.unpack(file, into: content, scoutVersion: "0.4.2")
        XCTAssertEqual(unpacked.manifest.format, 1)
        let copy = try store.install(content, mode: .copy)
        XCTAssertEqual(try store.loadData(bundleId: bundle, testId: copy.id), data)
    }

    private func setModified(_ url: URL, _ at: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: at)], ofItemAtPath: url.path)
    }

    func testChangedAtFollowsDataAndBaselines() throws {
        let t = try make()
        for file in try FileManager.default.subpathsOfDirectory(atPath: dir(t).path) {
            try setModified(dir(t).appendingPathComponent(file), 1000)
        }
        XCTAssertEqual(try store.changedAt(bundleId: bundle, id: t.id), 1000)
        try setModified(dir(t).appendingPathComponent("data.json"), 2000)
        XCTAssertEqual(try store.changedAt(bundleId: bundle, id: t.id), 2000)
        try setModified(dir(t).appendingPathComponent("baselines/Apple_TV-27.0/baselines.json"), 3000)
        XCTAssertEqual(try store.changedAt(bundleId: bundle, id: t.id), 3000)
        try setModified(dir(t).appendingPathComponent("steps/a.png"), 4000)
        XCTAssertEqual(try store.changedAt(bundleId: bundle, id: t.id), 3000)
        XCTAssertThrowsError(try store.changedAt(bundleId: bundle, id: "t-00000000"))
    }

    func testFormatRisesOnlyForPlayerTests() async throws {
        let plain = try make()
        // `save` reads the recorded data, and the placeholder is not readable.
        try FileManager.default.removeItem(at: dir(plain).appendingPathComponent("data.json"))
        let check = Check(id: "c-0000000a", kind: .playerNoErrors)
        var settings = plain, onStep = plain, onLaunch = plain
        settings.settings = TestSettings(player: PlayerSettings(video: .scout))
        onStep.steps[0].checks = [check]
        onLaunch.launchChecks = [check]
        for (what, t, format) in [("plain", plain, 1), ("settings", settings, 2), ("step", onStep, 2), ("launch", onLaunch, 2)] {
            try store.save(t)
            let file = try await store.export(bundleId: bundle, id: t.id, scoutVersion: "0.4.2")
            let m = try JSONDecoder().decode(ArchiveManifest.self, from: try await unzip(["-p", file.path, "manifest.json"]))
            XCTAssertEqual(m.format, format, what)
        }
    }

    func testFileName() {
        XCTAssertEqual(TestArchive.fileName(for: "หน้า/Home: \"A\""), "หน้า-Home- \"A\".scout")
        XCTAssertEqual(TestArchive.fileName(for: "a\nb"), "a-b.scout")
        for name in ["", " ", "."] { XCTAssertEqual(TestArchive.fileName(for: name), "test.scout") }
        // 300 three-byte characters: 64 of them fit in 200 bytes with ".scout".
        XCTAssertEqual(TestArchive.fileName(for: String(repeating: "ก", count: 300)),
                       String(repeating: "ก", count: 64) + ".scout")
        // A character of several scalars is kept whole or dropped whole.
        XCTAssertEqual(TestArchive.fileName(for: String(repeating: "กิ", count: 300)),
                       String(repeating: "กิ", count: 32) + ".scout")
    }

    func testIsAllowed() {
        for name in allowed { XCTAssertTrue(TestArchive.isAllowed(name), name) }
        for name in ["../test.json", "/test.json", "steps/../test.json", "steps/.hidden", "steps/a/b.png",
                     "runs/r-00000001/run.json", "served.json", "steps/a b.png", "", "steps/", "steps/a.png\n"] {
            XCTAssertFalse(TestArchive.isAllowed(name), name)
        }
    }
}

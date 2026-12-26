import XCTest
import UITest
@testable import Host

final class TestImportsTests: XCTestCase {
    private var root: URL!
    /// The store the file comes from, and the one it goes into.
    private var a: TestStore!
    private var b: TestStore!
    private var imports: TestImports!
    private let fm = FileManager.default
    private let bundle = "com.example.app"

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("imports-\(UUID().uuidString)")
        a = TestStore(root: root.appendingPathComponent("a"))
        b = TestStore(root: root.appendingPathComponent("b"))
        imports = TestImports(store: b)
    }

    override func tearDownWithError() throws {
        // A test leaves this folder read-only.
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundleDir(b).path)
        try? fm.removeItem(at: root)
    }

    // MARK: - Helpers

    private func bundleDir(_ store: TestStore) -> URL { store.root.appendingPathComponent("tests/\(bundle)") }

    private func dir(_ store: TestStore, _ id: String) -> URL { bundleDir(store).appendingPathComponent(id) }

    private func write(_ store: TestStore, _ id: String, _ file: String, _ text: String = "{}") throws {
        let url = dir(store, id).appendingPathComponent(file)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Every file under `url`, by its path inside it.
    private func files(_ url: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for path in try fm.subpathsOfDirectory(atPath: url.path) {
            var isDir: ObjCBool = false
            let file = url.appendingPathComponent(path)
            if fm.fileExists(atPath: file.path, isDirectory: &isDir), !isDir.boolValue { out[path] = try Data(contentsOf: file) }
        }
        return out
    }

    /// A test "Home" in store A with data, a step and a baseline.
    private func make() throws -> UITestCase {
        var t = try a.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        t.steps = [Step(id: "s1", action: .press(.select))]
        try a.save(t)
        let entry = RecordedEntry(id: "1", step: "s1", method: "GET", url: "https://example.com/a", op: nil, vars: nil,
                                  status: 200, headers: [:], body: "{}", edited: false)
        try a.saveData(RecordedData(entries: [entry]), bundleId: bundle, testId: t.id)
        try write(a, t.id, "steps/s1.png", "png")
        try a.saveStepScreen(StepScreen(settled: true), bundleId: bundle, testId: t.id, stepId: "s1")
        try write(a, t.id, "baselines/Apple_TV-27.0/s1.png", "base")
        try a.saveBaselineIndex(["s1": BaselineInfo(source: "recording", at: 1)], bundleId: bundle, testId: t.id,
                                key: "Apple_TV-27.0")
        return try a.load(bundleId: bundle, id: t.id)
    }

    private func export(_ t: UITestCase, version: String = "0.4.2") async throws -> URL {
        try await a.export(bundleId: bundle, id: t.id, scoutVersion: version)
    }

    /// Uploads `file` into store B and previews it.
    private func upload(_ file: URL) async throws -> ImportPreview {
        let (token, to) = try imports.begin()
        try fm.copyItem(at: file, to: to)
        return try await imports.preview(token: token, scoutVersion: "0.4.2")
    }

    private func saveRun(_ store: TestStore, _ testId: String) throws -> TestRun {
        let run = TestRun(id: store.newRunId(), testId: testId, bundleId: bundle, udid: "U", device: "Apple TV 4K",
                          osVersion: "27.0", startedAt: 1, finishedAt: 2, status: .passed, steps: [])
        try store.saveRun(run)
        return run
    }

    private func assertThrows(_ expected: TestImportError, _ body: () async throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? TestImportError, expected, "\(error)", file: file, line: line)
        }
    }

    private func leftovers() -> [String] {
        (try? fm.contentsOfDirectory(atPath: b.root.appendingPathComponent("imports").path)) ?? []
    }

    func testPreviewShowsTheVideoChoice() async throws {
        var t = try make()
        let player = PlayerSettings(video: .url, url: "https://example.com/a.m3u8", fail: .init(status: 404, loads: 1))
        t.settings = TestSettings(player: player)
        try a.save(t)
        let preview = try await upload(try await export(t))
        XCTAssertEqual(preview.player, player)
        let installed = try imports.confirm(token: preview.token, mode: .copy)
        XCTAssertEqual(try b.load(bundleId: bundle, id: installed.id).settings?.player, player)
    }

    // MARK: - Tests

    func testVideoRectsSurviveExportAndImport() async throws {
        let t = try make(), rect = PlayerRect(x: 1, y: 2, width: 3, height: 4), key = "Apple_TV-27.0"
        try a.saveStepScreen(StepScreen(settled: true, videoRect: rect), bundleId: bundle, testId: t.id, stepId: "s1")
        try a.saveLaunchScreen(StepScreen(videoRect: rect), bundleId: bundle, testId: t.id)
        try a.saveBaselineIndex(["s1": BaselineInfo(source: "recording", at: 1, videoRect: rect)], bundleId: bundle,
                                testId: t.id, key: key)
        let preview = try await upload(try await export(t))
        _ = try imports.confirm(token: preview.token, mode: .new)
        XCTAssertEqual(try b.stepScreen(bundleId: bundle, testId: t.id, stepId: "s1").videoRect, rect)
        XCTAssertEqual(b.launchScreen(bundleId: bundle, testId: t.id)?.videoRect, rect)
        XCTAssertEqual(b.baselineIndex(bundleId: bundle, testId: t.id, key: key)["s1"]?.videoRect, rect)
    }

    func testImportIntoEmptyStore() async throws {
        let t = try make()
        _ = try saveRun(a, t.id)
        let p = try await upload(try await export(t))
        XCTAssertEqual([p.name, p.bundleId, p.testId, p.platform, p.device, p.osVersion],
                       ["Home", bundle, t.id, "tvOS", "AppleTV14,1", "27.0"])
        XCTAssertEqual(p.stepCount, 1)
        XCTAssertEqual(p.responseCount, 1)
        XCTAssertEqual(p.changedAt, try a.changedAt(bundleId: bundle, id: t.id))
        XCTAssertEqual(p.exportedAt, Date().timeIntervalSince1970, accuracy: 60)
        XCTAssertNil(p.newerVersion)
        XCTAssertNil(p.existing)
        let target = try imports.target(token: p.token)
        XCTAssertEqual([target.bundleId, target.testId], [bundle, t.id])

        let out = try imports.confirm(token: p.token, mode: .new)
        XCTAssertEqual(out, t)
        XCTAssertEqual(try b.load(bundleId: bundle, id: t.id), t)
        var expected = try files(dir(a, t.id))
        expected = expected.filter { !$0.key.hasPrefix("runs/") }
        // test.json, data.json, the step's two files and the baseline's two.
        XCTAssertEqual(expected.count, 6)
        XCTAssertEqual(try files(dir(b, t.id)), expected)
        XCTAssertFalse(fm.fileExists(atPath: dir(b, t.id).appendingPathComponent("runs").path))
        XCTAssertEqual(leftovers(), [])
    }

    func testPreviewNamesANewerVersion() async throws {
        let p = try await upload(try await export(try make(), version: "9.0.0"))
        XCTAssertEqual(p.newerVersion, "9.0.0")
    }

    func testNewRefusesWhenTheTestExists() async throws {
        let t = try make()
        let file = try await export(t)
        _ = try imports.confirm(token: try await upload(file).token, mode: .new)
        let before = try files(dir(b, t.id))

        let token = try await upload(file).token
        await assertThrows(.alreadyExists) { _ = try imports.confirm(token: token, mode: .new) }
        XCTAssertEqual(try files(dir(b, t.id)), before)
        let copy = try imports.confirm(token: token, mode: .copy)
        XCTAssertEqual(copy.name, "Home (imported)")
    }

    func testCopy() async throws {
        let t = try make()
        let file = try await export(t)
        _ = try imports.confirm(token: try await upload(file).token, mode: .new)
        let before = try files(dir(b, t.id))

        let first = try imports.confirm(token: try await upload(file).token, mode: .copy)
        let second = try imports.confirm(token: try await upload(file).token, mode: .copy)
        XCTAssertNotEqual(first.id, t.id)
        XCTAssertNotNil(first.id.range(of: "^t-[0-9a-f]{8}$", options: .regularExpression))
        XCTAssertEqual(first.name, "Home (imported)")
        XCTAssertEqual(second.name, "Home (imported 2)")
        XCTAssertEqual(first.steps, t.steps)
        XCTAssertEqual(first.createdAt, Date().timeIntervalSince1970, accuracy: 60)
        XCTAssertEqual(first.updatedAt, first.createdAt)
        XCTAssertEqual(try b.load(bundleId: bundle, id: first.id), first)
        var copied = try files(dir(b, first.id)), original = before
        copied["test.json"] = nil
        original["test.json"] = nil
        XCTAssertEqual(copied, original)
        XCTAssertEqual(try files(dir(b, t.id)), before)
    }

    func testReplaceKeepsOnlyLocalRuns() async throws {
        let t = try make()
        let file = try await export(t)
        let exported = try files(dir(a, t.id))
        _ = try imports.confirm(token: try await upload(file).token, mode: .new)
        var local = try b.load(bundleId: bundle, id: t.id)
        local.name = "Mine"
        try b.save(local)
        let run = try saveRun(b, t.id)
        try write(b, t.id, "steps/extra.png", "x")
        try write(b, t.id, "baselines/iPhone-27.0/s1.png", "x")

        let out = try imports.confirm(token: try await upload(file).token, mode: .replace)
        XCTAssertEqual(out, t)
        XCTAssertEqual(try b.loadRun(bundleId: bundle, testId: t.id, runId: run.id).id, run.id)
        XCTAssertEqual(try files(dir(b, t.id)).filter { !$0.key.hasPrefix("runs/") }, exported)
        XCTAssertFalse(fm.fileExists(atPath: dir(b, t.id).appendingPathComponent("baselines/iPhone-27.0").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bundleDir(b).path), [t.id])
        XCTAssertEqual(leftovers(), [])
    }

    private func change(_ subject: String) -> TestChange {
        TestChange(at: 1, by: .page, kind: .mockOn, subject: subject, weakens: false)
    }

    func testChangesGoAlong() async throws {
        let t = try make()
        let without = try await export(t)
        try a.addChanges([change("theirs")], bundleId: bundle, testId: t.id)
        let with = try await export(t)

        let copy = try imports.confirm(token: try await upload(with).token, mode: .copy)
        XCTAssertEqual(b.loadChanges(bundleId: bundle, testId: copy.id), [change("theirs")])

        _ = try imports.confirm(token: try await upload(without).token, mode: .new)
        try b.addChanges([change("mine")], bundleId: bundle, testId: t.id)
        _ = try imports.confirm(token: try await upload(with).token, mode: .replace)
        XCTAssertEqual(b.loadChanges(bundleId: bundle, testId: t.id), [change("theirs")])
        _ = try imports.confirm(token: try await upload(without).token, mode: .replace)
        XCTAssertEqual(b.loadChanges(bundleId: bundle, testId: t.id), [])
    }

    func testUnreadableChangesAreLeftOutOfAnExport() async throws {
        let t = try make()
        try write(a, t.id, "changes.json", "{")
        let copy = try imports.confirm(token: try await upload(try await export(t)).token, mode: .copy)
        XCTAssertEqual(copy.steps, t.steps)
        XCTAssertFalse(fm.fileExists(atPath: dir(b, copy.id).appendingPathComponent("changes.json").path))
    }

    func testOneUnreadableChangeDoesNotLoseTheListInAnExport() async throws {
        let t = try make()
        try a.addChanges([change("theirs")], bundleId: bundle, testId: t.id)
        let file = dir(a, t.id).appendingPathComponent("changes.json")
        let list = try String(contentsOf: file, encoding: .utf8)
        try write(a, t.id, "changes.json", #"[{"at":1,"by":"page","kind":"later","weakens":true},"# + list.dropFirst())
        let copy = try imports.confirm(token: try await upload(try await export(t)).token, mode: .copy)
        XCTAssertEqual(b.loadChanges(bundleId: bundle, testId: copy.id), [change("theirs")])
    }

    func testReplaceWithoutALocalTestInstallsIt() async throws {
        let t = try make()
        let out = try imports.confirm(token: try await upload(try await export(t)).token, mode: .replace)
        XCTAssertEqual(out, t)
        XCTAssertEqual(try files(dir(b, t.id)), try files(dir(a, t.id)))
    }

    func testReplaceLeavesLocalTestWhenTheSwapFails() async throws {
        let t = try make()
        let file = try await export(t)
        _ = try imports.confirm(token: try await upload(file).token, mode: .new)
        var local = try b.load(bundleId: bundle, id: t.id)
        local.name = "Mine"
        try b.save(local)
        _ = try saveRun(b, t.id)
        let before = try files(dir(b, t.id))

        let token = try await upload(file).token
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bundleDir(b).path)
        XCTAssertThrowsError(try imports.confirm(token: token, mode: .replace)) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .EACCES, "\($0)")
        }
        XCTAssertEqual(try files(dir(b, t.id)), before)
        XCTAssertEqual(leftovers(), [])
    }

    func testPreviewShowsExisting() async throws {
        let t = try make()
        let file = try await export(t)
        _ = try imports.confirm(token: try await upload(file).token, mode: .new)

        let p = try await upload(file)
        let existing = try XCTUnwrap(p.existing)
        XCTAssertEqual(existing, ExistingTest(name: "Home", changedAt: try b.changedAt(bundleId: bundle, id: t.id)))
        // The zip keeps whole seconds.
        XCTAssertEqual(existing.changedAt, p.changedAt, accuracy: 1)
    }

    /// A folder the store can't read as a test is still one that `.new` would hit.
    func testPreviewShowsAnUnreadableExisting() async throws {
        let t = try make()
        let file = try await export(t)
        try write(b, t.id, "test.json", "not json")
        let unreadable = try await upload(file)
        XCTAssertEqual(unreadable.existing, ExistingTest(name: t.id, changedAt: try b.changedAt(bundleId: bundle, id: t.id)))

        // Only runs, no test.json: nothing to date it by.
        try fm.removeItem(at: dir(b, t.id))
        _ = try saveRun(b, t.id)
        let onlyRuns = try await upload(file)
        XCTAssertEqual(onlyRuns.existing, ExistingTest(name: t.id, changedAt: 0))
        await assertThrows(.alreadyExists) { _ = try imports.confirm(token: onlyRuns.token, mode: .new) }
    }

    func testPreviewDropsTheUploadedFile() async throws {
        let token = try await upload(try await export(try make())).token
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: b.root.appendingPathComponent("imports/\(token)").path), ["content"])
    }

    /// Every upload resets, also while a confirm of a token held over a day copies its files.
    func testAClaimedTokenIsNew() async throws {
        let token = try await upload(try await export(try make())).token
        let dir = b.root.appendingPathComponent("imports/\(token)")
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-48 * 3600)], ofItemAtPath: dir.path)
        let taken = try imports.claim(token: token)
        XCTAssertFalse(fm.fileExists(atPath: dir.path))
        imports.reset()
        XCTAssertTrue(fm.fileExists(atPath: taken.appendingPathComponent("content/test.json").path))
    }

    func testConfirmTwice() async throws {
        let token = try await upload(try await export(try make())).token
        _ = try imports.confirm(token: token, mode: .copy)
        await assertThrows(.unknownToken) { _ = try imports.confirm(token: token, mode: .copy) }
    }

    func testTokenIsChecked() async throws {
        // What `../x` would reach.
        let outside = b.root.appendingPathComponent("x")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        // An upload, so that `imports` and, unguarded, `imports/../x` are there to be found.
        let held = try imports.begin().file.deletingLastPathComponent()
        for token in ["../x", "", UUID().uuidString.lowercased()] {
            await assertThrows(.unknownToken) { _ = try await imports.preview(token: token, scoutVersion: "0.4.2") }
            await assertThrows(.unknownToken) { _ = try imports.target(token: token) }
            await assertThrows(.unknownToken) { _ = try imports.confirm(token: token, mode: .new) }
            await assertThrows(.unknownToken) { try imports.cancel(token: token) }
        }
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
        XCTAssertTrue(fm.fileExists(atPath: held.path))
        try imports.cancel(token: held.lastPathComponent)

        let (token, file) = try imports.begin()
        XCTAssertEqual(file.path, b.root.appendingPathComponent("imports/\(token)/upload.scout").path)
        XCTAssertEqual(leftovers(), [token])
        try imports.cancel(token: token)
        XCTAssertEqual(leftovers(), [])

        let (bad, to) = try imports.begin()
        try Data("not a zip".utf8).write(to: to)
        do {
            _ = try await imports.preview(token: bad, scoutVersion: "0.4.2")
            XCTFail("previewed a damaged file")
        } catch TestArchiveError.damaged {}
        XCTAssertEqual(leftovers(), [])
    }

    /// Another SCOUT on the same root may be using what is new.
    func testResetRemovesOnlyOldEntries() async throws {
        let t = try make()
        let file = try await export(t)
        _ = try b.create(name: "Keep", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        let tests = try files(bundleDir(b))
        let importsDir = b.root.appendingPathComponent("imports")
        let exports = b.root.appendingPathComponent("exports")
        try fm.createDirectory(at: exports, withIntermediateDirectories: true)
        let twoDaysAgo = Date().addingTimeInterval(-48 * 3600)
        func date(_ url: URL) throws { try fm.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: url.path) }

        /// A token folder, one claimed by a confirm and an export. Unpacked files are as old as the zip says.
        func entries() async throws -> (token: String, urls: [URL]) {
            let token = try await upload(file).token
            let taken = importsDir.appendingPathComponent("\(UUID().uuidString.lowercased()).taken")
            let inside = taken.appendingPathComponent("content/test.json")
            try fm.createDirectory(at: inside.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: inside)
            try date(inside)
            let export = exports.appendingPathComponent("\(UUID().uuidString.lowercased()).scout")
            try Data("z".utf8).write(to: export)
            return (token, [importsDir.appendingPathComponent(token), taken, export])
        }
        let old = try await entries()
        // New files inside don't make an old folder new.
        for url in old.urls { try date(url) }
        let fresh = try await entries()

        imports.reset()
        for url in old.urls { XCTAssertFalse(fm.fileExists(atPath: url.path), url.path) }
        for url in fresh.urls { XCTAssertTrue(fm.fileExists(atPath: url.path), url.path) }
        XCTAssertTrue(fm.fileExists(atPath: fresh.urls[1].appendingPathComponent("content/test.json").path))
        XCTAssertEqual(try files(bundleDir(b)), tests)
        XCTAssertEqual(try imports.confirm(token: fresh.token, mode: .new), t)

        // The same entry goes once it is a day old.
        imports.reset(now: Date().addingTimeInterval(25 * 3600))
        XCTAssertEqual(leftovers(), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: exports.path), [])
    }
}

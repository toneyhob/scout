import XCTest
import UITest
@testable import Host

final class TestArchiveReadTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default
    let current = "0.4.2"

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private var out: URL { root.appendingPathComponent("out") }

    private let test = UITestCase(
        id: "t-0000000a", name: "Home", bundleId: "com.example.app", platform: "tvOS", device: "AppleTV14,1",
        osVersion: "27.0", createdAt: 1000, updatedAt: 2000, steps: [Step(id: "a", action: .press(.select))],
        settings: TestSettings())

    private let data = RecordedData(entries: ["1", "2"].map {
        RecordedEntry(id: $0, step: "a", method: "GET", url: "https://example.com/a", op: nil, vars: nil,
                      status: 200, headers: [:], body: "{}", edited: false)
    })

    private func json<T: Encodable>(_ value: T) throws -> Data { try JSONEncoder().encode(value) }

    private func manifest(_ version: String) throws -> Data {
        try json(ArchiveManifest(format: 1, scoutVersion: version, exportedAt: 2000, changedAt: 1000))
    }

    /// The files of a test that passes every check.
    private func good() throws -> [String: Data] {
        let screen = try json(StepScreen())
        return [
            "manifest.json": try manifest(current), "test.json": try json(test), "data.json": try json(data),
            "launch.json": screen, "steps/a.json": screen, "steps/a.png": Data("png".utf8),
            "baselines/k/a.png": Data("png".utf8), "baselines/k/a.json": try json(AXSnapshot(nodes: [], focus: nil)),
            "baselines/k/baselines.json": try json(["a": BaselineInfo(source: "recording", at: 1)]),
        ]
    }

    private func folder(_ files: [String: Data]) throws -> URL {
        let dir = root.appendingPathComponent("src-\(UUID().uuidString)")
        for (name, data) in files {
            let url = dir.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        return dir
    }

    private func zip(_ dir: URL, _ options: [String] = []) async throws -> URL {
        let file = root.appendingPathComponent("\(UUID().uuidString).scout")
        let r = try await Simctl.run("/bin/sh", ["-c", "cd \"$1\" && shift && exec /usr/bin/zip -q -r \"$@\" .",
                                                 "sh", dir.path] + options + [file.path])
        XCTAssertEqual(r.code, 0)
        return file
    }

    private func zip(_ files: [String: Data], _ options: [String] = []) async throws -> URL {
        try await zip(folder(files), options)
    }

    /// Swaps a name for another of the same length in both headers of a finished zip.
    private func rename(_ file: URL, _ from: String, _ to: String) throws {
        var bytes = try Data(contentsOf: file)
        var count = 0
        while let r = bytes.range(of: Data(from.utf8)) {
            bytes.replaceSubrange(r, with: Data(to.utf8))
            count += 1
        }
        XCTAssertEqual(count, 2)
        try bytes.write(to: file)
    }

    private func unpack(_ file: URL, maxUnpacked: Int = TestArchive.maxUnpacked) async throws -> ArchiveContent {
        try await TestArchive.unpack(file, into: out.appendingPathComponent("test"), scoutVersion: current,
                                     maxUnpacked: maxUnpacked)
    }

    /// `file` is refused with `expected`, and nothing stays behind.
    private func refuses(_ file: URL, _ expected: TestArchiveError = .damaged, _ what: String = "",
                         line: UInt = #line) async throws {
        do {
            _ = try await unpack(file)
            XCTFail("unpacked \(what)", line: line)
        } catch {
            XCTAssertEqual(error as? TestArchiveError, expected, "\(what): \(error)", line: line)
        }
        XCTAssertEqual((try? fm.contentsOfDirectory(atPath: out.path)) ?? [], [], what, line: line)
    }

    func testGoodFilesUnpack() async throws {
        // With and without directory entries.
        for options in [[], ["-D"]] {
            let content = try await unpack(try await zip(good(), options))
            XCTAssertEqual(content.test, test)
            try fm.removeItem(at: out)
        }
    }

    func testRoundTrip() async throws {
        let source = try folder(good())
        try fm.removeItem(at: source.appendingPathComponent("manifest.json"))
        let entries = try good().keys.filter { $0 != "manifest.json" }
        for (i, name) in entries.sorted().enumerated() {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_001 + Double(i))],
                                 ofItemAtPath: source.appendingPathComponent(name).path)
        }
        let made = ArchiveManifest(format: 1, scoutVersion: current, exportedAt: 2000, changedAt: 1000)
        let file = root.appendingPathComponent("a.scout")
        try await TestArchive.pack(testDir: source, manifest: made, to: file)

        let content = try await unpack(file)

        XCTAssertEqual(content.test, test)
        XCTAssertEqual(content.manifest, made)
        XCTAssertEqual(content.responseCount, 2)
        XCTAssertFalse(content.madeByNewer)
        for name in entries {
            let from = source.appendingPathComponent(name), to = out.appendingPathComponent("test/\(name)")
            XCTAssertEqual(try Data(contentsOf: to), try Data(contentsOf: from), name)
            let dates = try [from, to].map {
                try XCTUnwrap(fm.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date).timeIntervalSince1970
            }
            XCTAssertEqual(dates[0].rounded(.down), dates[1].rounded(.down), name)
        }
    }

    func testRefusesWhatIsNotAZip() async throws {
        let text = root.appendingPathComponent("text.scout")
        try Data("hello".utf8).write(to: text)
        try await refuses(text, .damaged, "text")
        let whole = try Data(contentsOf: try await zip(good()))
        let half = root.appendingPathComponent("half.scout")
        try whole.prefix(whole.count / 2).write(to: half)
        try await refuses(half, .damaged, "half a zip")
    }

    func testRefusesBadNames() async throws {
        for (made, name) in [("xx/a.png", "../a.png"), ("xx/a.png", "/x/a.png"), ("steps/q.png", "steps/A.png")] {
            var files = try good()
            files[made] = Data("x".utf8)
            let file = try await zip(files, ["-D"])
            try rename(file, made, name)
            try await refuses(file, .damaged, name)
        }
        var files = try good()
        files["notes.txt"] = Data("x".utf8)
        try await refuses(try await zip(files), .damaged, "notes.txt")
    }

    func testRefusesSymlink() async throws {
        let dir = try folder(good())
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("steps/link.png").path,
                                  withDestinationPath: "/etc/hosts")
        try await refuses(try await zip(dir, ["-y"]))
    }

    func testRefusesPasswordWithoutWaiting() async throws {
        try await refuses(try await zip(good(), ["-P", "secret"]))
    }

    func testRefusesBadContent() async throws {
        func changed(_ change: (inout UITestCase) -> Void) throws -> Data {
            var t = test
            change(&t)
            return try json(t)
        }
        let cases: [(String, String, Data?)] = [
            ("no test.json", "test.json", nil),
            ("no manifest.json", "manifest.json", nil),
            ("bad data.json", "data.json", Data("{".utf8)),
            ("bad changes.json", "changes.json", Data("{".utf8)),
            ("bad launch.json", "launch.json", Data("{".utf8)),
            ("bad step screen", "steps/a.json", Data("{".utf8)),
            ("bad baseline snapshot", "baselines/k/a.json", Data("{".utf8)),
            ("bad baseline index", "baselines/k/baselines.json", Data("[]".utf8)),
            ("test id", "test.json", try changed { $0.id = "t-xyz" }),
            ("bundle id", "test.json", try changed { $0.bundleId = ".." }),
            ("step id", "test.json", try changed { $0.steps[0].id = "../a" }),
            ("test id with a newline", "test.json", try changed { $0.id += "\n" }),
            ("bundle id with a newline", "test.json", try changed { $0.bundleId = "..\n" }),
            ("step id with a newline", "test.json", try changed { $0.steps[0].id += "\n" }),
            ("reserved step id", "test.json", try changed { $0.steps[0].id = LaunchScreen.id }),
            ("repeated step id", "test.json", try changed { $0.steps.append($0.steps[0]) }),
            ("settings", "test.json", try changed { $0.settings?.stepTimeout = 0 }),
        ]
        for (what, name, data) in cases {
            var files = try good()
            files[name] = data
            try await refuses(try await zip(files), .damaged, what)
        }
    }

    func testExistingFolderIsLeftAlone() async throws {
        let dir = out.appendingPathComponent("test")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = try await zip(good())
        do {
            _ = try await unpack(file)
            XCTFail("unpacked into an existing folder")
        } catch {}
        XCTAssertTrue(fm.fileExists(atPath: dir.path))
    }

    func testUnpackedLimit() async throws {
        let file = try await zip(good())
        do {
            _ = try await unpack(file, maxUnpacked: 10)
            XCTFail("unpacked over the limit")
        } catch TestArchiveError.tooBig(let bytes) {
            XCTAssertGreaterThan(bytes, 10)
        }
        XCTAssertFalse(fm.fileExists(atPath: out.appendingPathComponent("test").path))
    }

    /// Overwrites bytes at `offset` in the central header of `name`.
    private func patch(_ file: URL, _ name: String, at offset: Int, _ value: [UInt8], line: UInt = #line) throws {
        var bytes = try Data(contentsOf: file)
        var from = 0, count = 0
        while let r = bytes.range(of: Data([0x50, 0x4b, 0x01, 0x02]), in: from ..< bytes.count) {
            let h = r.lowerBound
            from = r.upperBound
            let length = Int(bytes[h + 28]) | Int(bytes[h + 29]) << 8
            guard length == name.utf8.count, bytes[h + 46 ..< h + 46 + length].elementsEqual(name.utf8) else { continue }
            bytes.replaceSubrange(h + offset ..< h + offset + value.count, with: value)
            count += 1
        }
        XCTAssertEqual(count, 1, name, line: line)
        try bytes.write(to: file)
    }

    /// Lists `name` as 10 bytes long, whatever it holds.
    private func lie(_ file: URL, _ name: String) throws {
        try patch(file, name, at: 24, [10, 0, 0, 0])
    }

    /// Sets the Unix mode of `name`: the upper half of the external attributes, type then permissions.
    private func setMode(_ file: URL, _ name: String, _ mode: Int) throws {
        try patch(file, name, at: 40, [UInt8(mode & 0xff), UInt8(mode >> 8)])
    }

    /// Marks `name` as made on an Acorn, where the listing shows other permissions than the ones unzip applies.
    private func setAcorn(_ file: URL, _ name: String, attributes: UInt8) throws {
        try patch(file, name, at: 5, [13])
        try patch(file, name, at: 38, [attributes, 0, 0, 0])
    }

    func testModesInTheFileLeaveTheTestUsable() async throws {
        let cases: [(String, (URL) throws -> Void)] = [
            ("steps/ 0", { try self.setMode($0, "steps/", 0o040000) }),
            ("steps/ 500", { try self.setMode($0, "steps/", 0o040500) }),
            ("png 0", { try self.setMode($0, "steps/a.png", 0o100000) }),
            ("png 400", { try self.setMode($0, "steps/a.png", 0o100400) }),
            ("acorn steps/", { try self.setAcorn($0, "steps/", attributes: 0x10) }),
            ("acorn png", { try self.setAcorn($0, "steps/a.png", attributes: 0) }),
        ]
        for (what, change) in cases {
            let file = try await zip(good())
            try change(file)
            _ = try await unpack(file)
            let dir = out.appendingPathComponent("test")
            for entry in try fm.subpathsOfDirectory(atPath: dir.path) {
                let attributes = try fm.attributesOfItem(atPath: dir.appendingPathComponent(entry).path)
                let folder = attributes[.type] as? FileAttributeType == .typeDirectory
                let needed = folder ? 0o700 : 0o600
                let mode = try XCTUnwrap(attributes[.posixPermissions] as? Int)
                XCTAssertEqual(mode & needed, needed, "\(what): \(entry) has \(String(mode, radix: 8))")
            }
            try fm.removeItem(at: out)
        }
    }

    func testRefusedFileWithClosedFolderLeavesNothing() async throws {
        // Refused after unpacking.
        var files = try good()
        files["data.json"] = Data("{".utf8)
        var file = try await zip(files)
        try setAcorn(file, "steps/", attributes: 0x10)
        try await refuses(file, .damaged, "bad data.json")
        XCTAssertFalse(fm.fileExists(atPath: out.appendingPathComponent("test").path))
        // Refused by unzip itself: a compression method it does not have.
        file = try await zip(good())
        try setAcorn(file, "steps/", attributes: 0x10)
        try patch(file, "steps/a.png", at: 10, [99, 0])
        try await refuses(file, .damaged, "unknown compression")
        XCTAssertFalse(fm.fileExists(atPath: out.appendingPathComponent("test").path))
    }

    func testLyingSizeStops() async throws {
        var files = try good()
        files["steps/z.png"] = Data(count: 5 * 1024 * 1024)
        let file = try await zip(files)
        try lie(file, "steps/z.png")
        try await refuses(file)
    }

    func testLyingSizesPastTheLimitAreNeverUnpacked() async throws {
        var files = try good()
        let names = (0 ..< 5).map { "steps/z\($0).png" }
        for name in names { files[name] = Data(count: 5 * 1024 * 1024) }
        let file = try await zip(files)
        // One stays honest, so no single file is larger than the largest listed.
        for name in names.dropFirst() { try lie(file, name) }
        let limit = 8 * 1024 * 1024
        do {
            _ = try await unpack(file, maxUnpacked: limit)
            XCTFail("unpacked over the limit")
        } catch {
            XCTAssertEqual(error as? TestArchiveError, .tooBig(limit + 1))
        }
        // Refused before anything was written.
        XCTAssertFalse(fm.fileExists(atPath: out.path))
    }

    func testNewer() async throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: json(test)) as? [String: Any])
        object["launchChecks"] = [["id": "c-0000000a", "kind": "later", "onFocus": false]]
        let unknownCheck = try JSONSerialization.data(withJSONObject: object)

        for (name, content) in [("manifest.json", #"{"format":3}"#), ("test.json", #"{"schema":2,"steps":"later"}"#),
                                ("data.json", #"{"schema":2,"entries":"later"}"#)] {
            var files = try good()
            files[name] = Data(content.utf8)
            try await refuses(try await zip(files), .newer, name)
        }

        var files = try good()
        files["test.json"] = unknownCheck
        try await refuses(try await zip(files), .damaged, "unknown check from this version")
        files["manifest.json"] = try manifest("99.0.0")
        try await refuses(try await zip(files), .newer, "unknown check from a newer version")

        files = try good()
        files["manifest.json"] = try manifest("99.0.0")
        let content = try await unpack(try await zip(files))
        XCTAssertTrue(content.madeByNewer)
    }

    /// A later SCOUT may add entries. The manifest says so before anything is unpacked.
    func testNewerWithAnUnknownEntry() async throws {
        let cases: [(String, String, Data?, TestArchiveError)] = [
            ("format 3", "video/a.mov", Data(#"{"format":3,"madeWith":{"scout":"x"}}"#.utf8), .newer),
            ("newer version", "notes.json", try manifest("99.0.0"), .newer),
            ("newer version, other fields", "notes.json", Data(#"{"format":"1b","scoutVersion":"99.0.0"}"#.utf8), .newer),
            ("this version", "notes.json", try manifest(current), .damaged),
            ("no manifest", "notes.json", nil, .damaged),
            ("unreadable manifest", "notes.json", Data("{".utf8), .damaged),
            ("manifest over the cap", "notes.json",
             Data(#"{"format":3,"x":"\#(String(repeating: "x", count: 70_000))"}"#.utf8), .damaged),
        ]
        for (what, name, manifest, expected) in cases {
            var files = try good()
            files[name] = Data("x".utf8)
            files["manifest.json"] = manifest
            try await refuses(try await zip(files), expected, what)
            XCTAssertFalse(fm.fileExists(atPath: out.path), what)
        }
    }

    func testReadsFormatsOneAndTwo() async throws {
        func file(_ format: Int) async throws -> URL {
            var files = try good()
            files["manifest.json"] = try json(ArchiveManifest(format: format, scoutVersion: current, exportedAt: 2000, changedAt: 1000))
            return try await zip(files)
        }
        for format in [1, 2] {
            let content = try await unpack(try await file(format))
            XCTAssertEqual(content.manifest.format, format)
            try fm.removeItem(at: out)
        }
        try await refuses(try await file(3), .newer, "format 3")
        try await refuses(try await file(0), .damaged, "format 0")
    }

    func testImportRefusesABadPlayerCheck() async throws {
        let bad = Check(id: "c-0000000a", kind: .playerNoErrors, within: 9999)
        for onLaunch in [false, true] {
            var t = test
            if onLaunch { t.launchChecks = [bad] } else { t.steps[0].checks = [bad] }
            var files = try good()
            files["test.json"] = try json(t)
            try await refuses(try await zip(files), .damaged, onLaunch ? "launch check" : "step check")
        }
        // Ordinary checks stay valid.
        var t = test
        t.launchChecks = [CheckKind.textIs, .textContains, .visible, .focusIs, .apiCalled, .noApiErrors,
                          .eventSent, .apiMatchesRecording].map { Check(id: "c-0000000a", kind: $0) }
        var files = try good()
        files["test.json"] = try json(t)
        let content = try await unpack(try await zip(files))
        XCTAssertEqual(content.test, t)
    }

    func testIsNewer() {
        XCTAssertTrue(TestArchive.isNewer("0.10.0", than: "0.9.1"))
        XCTAssertFalse(TestArchive.isNewer("0.9.1", than: "0.10.0"))
        XCTAssertFalse(TestArchive.isNewer("0.5", than: "0.5.0"))
        XCTAssertFalse(TestArchive.isNewer("0.5.0", than: "0.5"))
        XCTAssertFalse(TestArchive.isNewer("x", than: "0.5.0"))
    }
}

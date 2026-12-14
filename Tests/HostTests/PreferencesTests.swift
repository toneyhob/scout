import XCTest
import Hummingbird
@testable import Host

final class FakeSimRunner: SimRunner, @unchecked Sendable {
    struct Call { var args: [String]; var stdin: Data? }
    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _plists: [String: Data] = [:]
    var calls: [Call] { lock.withLock { _calls } }
    var plists: [String: Data] {
        get { lock.withLock { _plists } }
        set { lock.withLock { _plists = newValue } }
    }
    var failContainer = false
    var dirs: [String: [String]] = [
        "/c/data/Library/Preferences": ["com.example.app.plist", "a.plist", "notes.txt"],
        "/c/group/Library/Preferences": ["group.com.example.app.plist"],
    ]

    func simctl(_ args: [String], stdin: Data?) async throws -> Data {
        lock.withLock { _calls.append(Call(args: args, stdin: stdin)) }
        switch args.first {
        case "get_app_container":
            if failContainer && args.last == "data" { throw CommandError(description: "No such file or directory") }
            return Data((args.last == "data" ? "/c/data\n" : "group.com.example.app\t/c/group\n").utf8)
        case "spawn":
            let path = args[4]
            if args[3] == "export" { return plists[path] ?? Data() }
            if args[3] == "import" { plists[path] = stdin }
            return Data()
        default:
            return Data()
        }
    }
}

final class PreferencesTests: XCTestCase {
    let runner = FakeSimRunner()
    let path = "/c/data/Library/Preferences/com.example.app.plist"

    func prefs(exists: Bool = true) -> Preferences {
        let dirs = runner.dirs
        return Preferences(runner: runner, listDir: { dirs[$0] ?? [] }, fileExists: { _ in exists })
    }

    func plist(_ d: [String: Any]) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }

    func testFilesListAppFileFirstThenOthersThenGroups() async throws {
        let ids = try await prefs().files(udid: "U", bundleId: "com.example.app").map(\.id)
        XCTAssertEqual(ids, ["app:com.example.app.plist", "app:a.plist", "group:group.com.example.app:group.com.example.app.plist"])
    }

    func testAppFileListedEvenWhenMissing() async throws {
        runner.dirs["/c/data/Library/Preferences"] = []
        let files = try await prefs().files(udid: "U", bundleId: "com.example.app")
        XCTAssertEqual(files.first?.id, "app:com.example.app.plist")
    }

    func testReadExportsThroughSimulator() async throws {
        runner.plists[path] = plist(["k": "v"])
        let e = try await prefs().read(udid: "U", bundleId: "com.example.app", fileId: "app:com.example.app.plist")
        XCTAssertEqual(e.map(\.key), ["k"])
        XCTAssertEqual(runner.calls.last?.args, ["spawn", "U", "defaults", "export", path, "-"])
    }

    func testWriteTerminatesThenImportsAFreshExportWithTheChange() async throws {
        runner.plists[path] = plist(["k": "v", "other": 1])
        _ = try await prefs().write(udid: "U", bundleId: "com.example.app", fileId: "app:com.example.app.plist",
                                    change: PrefChange(set: ["k": "w"], delete: []))
        let kinds = runner.calls.map { $0.args.prefix(4).joined(separator: " ") }
        XCTAssertEqual(Array(kinds.suffix(3)), ["spawn U defaults export", "terminate U com.example.app", "spawn U defaults import"])
        let saved = try PropertyListSerialization.propertyList(from: runner.plists[path]!, format: nil) as! [String: Any]
        XCTAssertEqual(saved["k"] as? String, "w"); XCTAssertEqual(saved["other"] as? Int, 1)
    }

    func testUnknownFileRefused() async throws {
        do { _ = try await prefs().read(udid: "U", bundleId: "com.example.app", fileId: "app:../x.plist"); XCTFail() }
        catch { XCTAssertEqual("\(error)", "Unknown preferences file") }
    }

    func testBadChangeImportsNothing() async throws {
        runner.plists[path] = plist(["i": 1])
        _ = try? await prefs().write(udid: "U", bundleId: "com.example.app", fileId: "app:com.example.app.plist",
                                     change: PrefChange(set: ["i": "x"], delete: []))
        XCTAssertFalse(runner.calls.contains { $0.args.contains("import") || $0.args.first == "terminate" })
    }

    func testMissingFileReadsEmptyWithoutExport() async throws {
        let e = try await prefs(exists: false).read(udid: "U", bundleId: "com.example.app", fileId: "app:com.example.app.plist")
        XCTAssertEqual(e, [])
        XCTAssertFalse(runner.calls.contains { $0.args.contains("export") })
    }

    func testWriteToMissingFileImportsIntoEmptyPlist() async throws {
        _ = try? await prefs(exists: false).write(udid: "U", bundleId: "com.example.app", fileId: "app:com.example.app.plist",
                                                  change: PrefChange(set: [:], delete: []))
        XCTAssertFalse(runner.calls.contains { $0.args.contains("export") })
        XCTAssertTrue(runner.calls.contains { $0.args.prefix(4) == ["spawn", "U", "defaults", "import"] })
    }

    func testAppNotInstalledIsNotFound() async {
        runner.failContainer = true
        do {
            _ = try await prefs().files(udid: "U", bundleId: "com.example.app")
            XCTFail("expected an error")
        } catch {
            let mapped = prefsHTTPError(error)
            XCTAssertEqual(mapped.status, .notFound)
            XCTAssertEqual(mapped.body, "This app isn't installed on this Simulator")
        }
    }

    func testPrefsErrorsMapToBadRequest() {
        let invalid = prefsHTTPError(PrefsError.invalid(key: "i", reason: "isn't a whole number"))
        XCTAssertEqual(invalid.status, .badRequest)
        XCTAssertEqual(invalid.body, "i isn't a whole number")
        let unknown = prefsHTTPError(PreferencesError.unknownFile)
        XCTAssertEqual(unknown.status, .badRequest)
        XCTAssertEqual(unknown.body, "Unknown preferences file")
        let command = prefsHTTPError(CommandError(description: "x"))
        XCTAssertEqual(command.status, .internalServerError)
        XCTAssertEqual(command.body, "x")
        let garbage = prefsHTTPError(NSError(domain: NSCocoaErrorDomain, code: 3840))
        XCTAssertEqual(garbage.status, .internalServerError)
        XCTAssertEqual(garbage.body, "Couldn't read the preferences")
    }
}

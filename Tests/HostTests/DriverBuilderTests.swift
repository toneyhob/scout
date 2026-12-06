import XCTest
@testable import Host

private final class FakeRunner: CommandRunner, @unchecked Sendable {
    struct Call { var exe: String; var args: [String] }
    private let lock = NSLock()
    private var recorded: [Call] = []
    var failSwiftc = false
    var versionOutput = "Xcode 27.0\nBuild version 27A123\n"

    var calls: [Call] { lock.withLock { recorded } }

    func run(_ exe: String, _ args: [String]) async throws -> String {
        lock.withLock { recorded.append(Call(exe: exe, args: args)) }
        if args.contains("xcodebuild") { return versionOutput }
        if args.contains("swiftc") {
            if failSwiftc { throw CommandError(description: "swiftc failed: boom") }
            let out = args[args.firstIndex(of: "-o")! + 1]
            try Data("bin".utf8).write(to: URL(fileURLWithPath: out))
        }
        return ""
    }
}

final class DriverBuilderTests: XCTestCase {
    var root: URL!
    var developer: URL!
    var source: URL!
    var cache: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        source = root.appendingPathComponent("driver")
        cache = root.appendingPathComponent("cache")
        developer = root.appendingPathComponent("Developer")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("// driver".utf8).write(to: source.appendingPathComponent("ScoutDriverUITests.swift"))

        let p = developer.appendingPathComponent("Platforms/AppleTVSimulator.platform/Developer")
        for fw in ["XCTest", "XCUIAutomation", "Testing", "_Testing_Foundation", "_Testing_CoreTransferable", "AppIntentsTesting"] {
            try fm.createDirectory(at: p.appendingPathComponent("Library/Frameworks/\(fw).framework"), withIntermediateDirectories: true)
        }
        for fw in ["XCTestCore", "XCTestSupport", "XCTAutomationSupport", "XCUnit"] {
            try fm.createDirectory(at: p.appendingPathComponent("Library/PrivateFrameworks/\(fw).framework"), withIntermediateDirectories: true)
        }
        let agent = p.appendingPathComponent("Library/Xcode/Agents/XCTRunner.app")
        try fm.createDirectory(at: agent, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "x"], format: .xml, options: 0)
            .write(to: agent.appendingPathComponent("Info.plist"))
        try fm.createDirectory(at: p.appendingPathComponent("usr/lib"), withIntermediateDirectories: true)
        try Data().write(to: p.appendingPathComponent("usr/lib/libXCTestSwiftSupport.dylib"))
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func builder(_ runner: FakeRunner) -> DriverBuilder {
        DriverBuilder(sourceDir: source, cacheRoot: cache, developerDir: developer.path, runner: runner)
    }

    func testCacheKeyUsesXcodeBuildAndSourceHash() async throws {
        let key = try await builder(FakeRunner()).cacheKey(platform: .tvOS)
        XCTAssertTrue(key.hasPrefix("tvOS-27A123-"), key)
        let sha = key.dropFirst("tvOS-27A123-".count)
        XCTAssertEqual(sha.count, 8)
        XCTAssertTrue(sha.allSatisfy { $0.isHexDigit }, key)
    }

    func testBuildRunsRecipeInOrderAndMarksComplete() async throws {
        let runner = FakeRunner()
        let app = try await builder(runner).build(platform: .tvOS)
        let calls = runner.calls
        XCTAssertEqual(calls.map { $0.args.first(where: { ["xcodebuild", "swiftc"].contains($0) }) ?? $0.exe },
                       ["xcodebuild", "swiftc"] + Array(repeating: "/usr/bin/plutil", count: 3)
                       + Array(repeating: "/usr/bin/codesign", count: 2))
        let swiftc = calls[1].args
        for needle in ["-target", "arm64-apple-tvos17.0-simulator", "-module-name", "ScoutDriverUITests", "appletvsimulator"] {
            XCTAssertTrue(swiftc.contains(needle), needle)
        }
        XCTAssertEqual(app.lastPathComponent, "ScoutDriver-Runner.app")
        XCTAssertTrue(fm.fileExists(atPath: app.deletingLastPathComponent().appendingPathComponent(".complete").path))
        XCTAssertTrue(fm.fileExists(atPath: app.appendingPathComponent("PlugIns/ScoutDriverUITests.xctest/Info.plist").path))
        XCTAssertTrue(fm.fileExists(atPath: app.appendingPathComponent("Frameworks/XCTest.framework").path))
        XCTAssertTrue(fm.fileExists(atPath: app.appendingPathComponent("Frameworks/libXCTestSwiftSupport.dylib").path))
    }

    func testBuildIsCachedWhenComplete() async throws {
        let first = FakeRunner()
        _ = try await builder(first).build(platform: .tvOS)
        let second = FakeRunner()
        _ = try await builder(second).build(platform: .tvOS)
        XCTAssertEqual(second.calls.count, 1)
        XCTAssertTrue(second.calls[0].args.contains("xcodebuild"))
    }

    func testBuildSkipsCoreTransferable() async throws {
        let app = try await builder(FakeRunner()).build(platform: .tvOS)
        let fw = app.appendingPathComponent("Frameworks")
        XCTAssertTrue(fm.fileExists(atPath: fw.appendingPathComponent("_Testing_Foundation.framework").path))
        XCTAssertFalse(fm.fileExists(atPath: fw.appendingPathComponent("_Testing_CoreTransferable.framework").path))
        XCTAssertFalse(fm.fileExists(atPath: fw.appendingPathComponent("AppIntentsTesting.framework").path))
    }

    func testFailedBuildRemovesTmpAndThrows() async throws {
        let runner = FakeRunner()
        runner.failSwiftc = true
        do {
            _ = try await builder(runner).build(platform: .tvOS)
            XCTFail("expected buildFailed")
        } catch DriverError.buildFailed(let tail) {
            XCTAssertTrue(tail.contains("boom"), tail)
        }
        let left = (try? fm.contentsOfDirectory(atPath: cache.path)) ?? []
        XCTAssertTrue(left.isEmpty, "\(left)")
    }

    func testXCTestRunHasTargetAndEnvironment() throws {
        let out = root.appendingPathComponent("run.xctestrun")
        try builder(FakeRunner()).writeXCTestRun(runnerApp: URL(fileURLWithPath: "/x/ScoutDriver-Runner.app"),
                                                 targetApp: "/x/App.app", bundleId: "com.example.app",
                                                 port: 7420, token: "tok", to: out)
        let plist = try XCTUnwrap(NSDictionary(contentsOf: out) as? [String: Any])
        let entry = try XCTUnwrap(plist["ScoutDriverUITests"] as? [String: Any])
        XCTAssertEqual(entry["UITargetAppPath"] as? String, "/x/App.app")
        XCTAssertEqual(entry["UITargetAppBundleIdentifier"] as? String, "com.example.app")
        XCTAssertEqual(entry["TestHostPath"] as? String, "/x/ScoutDriver-Runner.app")
        for key in ["EnvironmentVariables", "TestingEnvironmentVariables"] {
            let env = try XCTUnwrap(entry[key] as? [String: String])
            XCTAssertEqual(env["SCOUT_DRIVER_TOKEN"], "tok")
            XCTAssertEqual(env["SCOUT_HOST_PORT"], "7420")
        }
    }
}

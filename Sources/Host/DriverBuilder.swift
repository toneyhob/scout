import CryptoKit
import Foundation

enum DriverPlatform: String {
    case tvOS, iOS

    var platformDir: String { self == .tvOS ? "AppleTVSimulator" : "iPhoneSimulator" }
    var sdk: String { self == .tvOS ? "appletvsimulator" : "iphonesimulator" }
    var triple: String { self == .tvOS ? "arm64-apple-tvos17.0-simulator" : "arm64-apple-ios17.0-simulator" }
}

enum DriverError: Error {
    case xcodeMissing, sourceMissing, buildFailed(String), didNotConnect(String), exited(String), noReply

    var message: String {
        switch self {
        case .xcodeMissing: return "Couldn't find Xcode — install Xcode and try again"
        case .sourceMissing: return "Couldn't find the driver source (ScoutDriverUITests.swift)"
        case .buildFailed(let tail): return "Couldn't build the driver: \(tail)"
        case .didNotConnect(let log): return "The driver started but didn't connect to SCOUT: \(log)"
        case .exited(let log): return "The driver stopped unexpectedly: \(log)"
        case .noReply: return "The driver didn't reply"
        }
    }
}

protocol CommandRunner: Sendable {
    func run(_ exe: String, _ args: [String]) async throws -> String
}

/// Runs the real tool and throws `CommandError` with the trimmed stderr on a non-zero exit.
struct SystemCommandRunner: CommandRunner {
    func run(_ exe: String, _ args: [String]) async throws -> String {
        let r = try await Simctl.run(exe, args)
        guard r.code == 0 else {
            let err = String(decoding: r.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError(description: "\(exe) \(args.first ?? "") failed: \(err)")
        }
        return String(decoding: r.out, as: UTF8.self)
    }
}

/// Assembles the XCUITest runner app from the local Xcode (no WebDriverAgent) and caches it per Xcode build.
struct DriverBuilder {
    let sourceDir: URL
    let cacheRoot: URL
    let developerDir: String
    let runner: CommandRunner

    static let bundleId = "com.scout.driver.uitests"
    private static let sourceName = "ScoutDriverUITests.swift"
    private static let xcrun = "/usr/bin/xcrun"

    func cacheKey(platform: DriverPlatform) async throws -> String {
        let source = sourceDir.appendingPathComponent(Self.sourceName)
        guard let bytes = try? Data(contentsOf: source) else { throw DriverError.sourceMissing }
        let version: String
        do { version = try await runner.run(Self.xcrun, ["xcodebuild", "-version"]) } catch { throw DriverError.xcodeMissing }
        guard let line = version.split(separator: "\n").first(where: { $0.hasPrefix("Build version ") }) else {
            throw DriverError.xcodeMissing
        }
        let xcodeBuild = line.dropFirst("Build version ".count).trimmingCharacters(in: .whitespaces)
        let sha = SHA256.hash(data: bytes).prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(platform.rawValue)-\(xcodeBuild)-\(sha)"
    }

    /// The cached runner app, built first when this Xcode and source have no complete cache folder.
    func build(platform: DriverPlatform) async throws -> URL {
        let key = try await cacheKey(platform: platform)
        let fm = FileManager.default
        let dir = cacheRoot.appendingPathComponent(key)
        let app = dir.appendingPathComponent("ScoutDriver-Runner.app")
        if fm.fileExists(atPath: dir.appendingPathComponent(".complete").path) { return app }

        let tmp = cacheRoot.appendingPathComponent("\(key).tmp")
        try? fm.removeItem(at: tmp)
        try? fm.removeItem(at: dir)
        do {
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            try await assemble(platform: platform, in: tmp)
            try fm.moveItem(at: tmp, to: dir)
            try Data().write(to: dir.appendingPathComponent(".complete"))
        } catch {
            try? fm.removeItem(at: tmp)
            if let e = error as? DriverError { throw e }
            throw DriverError.buildFailed(String(String(describing: error).suffix(600)))
        }
        return app
    }

    private func assemble(platform: DriverPlatform, in tmp: URL) async throws {
        let fm = FileManager.default
        let p = URL(fileURLWithPath: developerDir)
            .appendingPathComponent("Platforms/\(platform.platformDir).platform/Developer")
        let frameworks = p.appendingPathComponent("Library/Frameworks")
        let privateFrameworks = p.appendingPathComponent("Library/PrivateFrameworks")
        let usrLib = p.appendingPathComponent("usr/lib")

        let xctest = tmp.appendingPathComponent("ScoutDriverUITests.xctest")
        try fm.createDirectory(at: xctest, withIntermediateDirectories: true)
        try await runner.run(Self.xcrun, [
            "--sdk", platform.sdk, "swiftc", "-target", platform.triple,
            "-F", frameworks.path, "-I", usrLib.path, "-L", usrLib.path,
            "-framework", "XCTest", "-framework", "XCUIAutomation", "-lXCTestSwiftSupport",
            "-emit-library", "-Xlinker", "-bundle", "-module-name", "ScoutDriverUITests",
            "-o", xctest.appendingPathComponent("ScoutDriverUITests").path,
            sourceDir.appendingPathComponent(Self.sourceName).path,
        ])
        let info: [String: Any] = [
            "CFBundleExecutable": "ScoutDriverUITests", "CFBundleIdentifier": Self.bundleId,
            "CFBundleName": "ScoutDriverUITests", "CFBundlePackageType": "BNDL", "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: xctest.appendingPathComponent("Info.plist"))

        let app = tmp.appendingPathComponent("ScoutDriver-Runner.app")
        try fm.copyItem(at: p.appendingPathComponent("Library/Xcode/Agents/XCTRunner.app"), to: app)
        let plugIns = app.appendingPathComponent("PlugIns")
        try fm.createDirectory(at: plugIns, withIntermediateDirectories: true)
        try fm.moveItem(at: xctest, to: plugIns.appendingPathComponent(xctest.lastPathComponent))

        let fwDir = app.appendingPathComponent("Frameworks")
        try fm.createDirectory(at: fwDir, withIntermediateDirectories: true)
        let publicNames = ["XCTest", "XCUIAutomation", "Testing", "_Testing_Foundation", "_Testing_UIKit",
                           "_Testing_CoreGraphics", "_Testing_CoreImage"]
        for name in publicNames {
            try copyIfPresent(frameworks.appendingPathComponent("\(name).framework"), to: fwDir)
        }
        for name in ["XCTestCore", "XCTestSupport", "XCTAutomationSupport", "XCUnit"] {
            try copyIfPresent(privateFrameworks.appendingPathComponent("\(name).framework"), to: fwDir)
        }
        for file in (try? fm.contentsOfDirectory(atPath: usrLib.path)) ?? [] where file.hasSuffix(".dylib") {
            try copyIfPresent(usrLib.appendingPathComponent(file), to: fwDir)
        }

        let plist = app.appendingPathComponent("Info.plist").path
        for (key, value) in [("CFBundleExecutable", "XCTRunner"),
                             ("CFBundleIdentifier", Self.bundleId + ".xctrunner"),
                             ("CFBundleName", "ScoutDriver-Runner")] {
            try await runner.run("/usr/bin/plutil", ["-replace", key, "-string", value, plist])
        }
        try await runner.run("/usr/bin/codesign", ["-f", "-s", "-", plugIns.appendingPathComponent(xctest.lastPathComponent).path])
        try await runner.run("/usr/bin/codesign", ["-f", "-s", "-", "--deep", app.path])
    }

    private func copyIfPresent(_ src: URL, to dir: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else { return }
        try fm.copyItem(at: src, to: dir.appendingPathComponent(src.lastPathComponent))
    }

    func writeXCTestRun(runnerApp: URL, targetApp: String, bundleId: String, port: Int, token: String, to url: URL) throws {
        let env = ["SCOUT_HOST_PORT": String(port), "SCOUT_DRIVER_TOKEN": token]
        let entry: [String: Any] = [
            "IsUITestBundle": true,
            "IsXCTRunnerHostedTestBundle": true,
            "TestBundlePath": "__TESTHOST__/PlugIns/ScoutDriverUITests.xctest",
            "TestHostPath": runnerApp.path,
            "UITargetAppPath": targetApp,
            "UITargetAppBundleIdentifier": bundleId,
            "EnvironmentVariables": env,
            "TestingEnvironmentVariables": env,
            "CommandLineArguments": [String](),
        ]
        let root: [String: Any] = ["__xctestrun_metadata__": ["FormatVersion": 1], "ScoutDriverUITests": entry]
        try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0).write(to: url)
    }
}

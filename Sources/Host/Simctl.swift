import Foundation

struct Simulator: Codable, Sendable {
    var udid: String
    var name: String
    var runtime: String     // e.g. "tvOS 27.0"
    var state: String       // "Booted" | "Shutdown" | ...
}

struct InstalledApp: Codable, Sendable {
    var bundleId: String
    var name: String
    var version: String
}

struct AppBuild: Codable, Sendable {
    var path: String
    var bundleId: String
    var name: String
    var version: String
    var build: String
    var configuration: String   // e.g. "Debug-staging-appletvsimulator"
    var modified: Double
}

struct CommandError: Error, CustomStringConvertible {
    var description: String
}

/// Thin async wrapper around `xcrun simctl` (F-SIM-01..03).
enum Simctl {
    struct Output { var code: Int32; var out: Data; var err: Data }

    static func run(_ exe: String = "/usr/bin/xcrun", _ args: [String], env: [String: String] = [:],
                    stdin: Data? = nil) async throws -> Output {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                let input = stdin.map { _ in Pipe() }
                if let input { p.standardInput = input }
                do { try p.run() } catch { cont.resume(throwing: error); return }
                if let input, let stdin {
                    input.fileHandleForWriting.write(stdin)
                    try? input.fileHandleForWriting.close()
                }
                var outData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    outData = out.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                cont.resume(returning: Output(code: p.terminationStatus, out: outData, err: errData))
            }
        }
    }

    @discardableResult
    static func simctl(_ args: [String], env: [String: String] = [:]) async throws -> String {
        let r = try await run("/usr/bin/xcrun", ["simctl"] + args, env: env)
        guard r.code == 0 else {
            throw CommandError(description: "simctl \(args.first ?? "") failed: \(String(decoding: r.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return String(decoding: r.out, as: UTF8.self)
    }

    static func devices() async throws -> [Simulator] {
        let json = try await simctl(["list", "devices", "available", "-j"])
        guard let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let byRuntime = obj["devices"] as? [String: [[String: Any]]] else { return [] }
        var sims: [Simulator] = []
        for (key, list) in byRuntime {
            // com.apple.CoreSimulator.SimRuntime.tvOS-27-0 → "tvOS 27.0"
            let tail = key.split(separator: ".").last.map(String.init) ?? key
            let parts = tail.split(separator: "-")
            let runtime = parts.count > 1 ? "\(parts[0]) \(parts.dropFirst().joined(separator: "."))" : tail
            for d in list {
                sims.append(Simulator(udid: d["udid"] as? String ?? "", name: d["name"] as? String ?? "",
                                      runtime: runtime, state: d["state"] as? String ?? ""))
            }
        }
        return sims.sorted { ($0.runtime, $0.name) < ($1.runtime, $1.name) }
    }

    static func boot(_ udid: String) async throws {
        _ = try await run("/usr/bin/xcrun", ["simctl", "boot", udid])   // fails harmlessly if already booted
        try await simctl(["bootstatus", udid, "-b"])
    }

    /// Set once at start: false for a script's own SCOUT, whose many launches would take over the Mac's screen.
    nonisolated(unsafe) static var opensWindows = true

    /// Bring the Simulator window for this device to the front (Phase 1 has no live mirror), through the active
    /// Xcode: `open -a Simulator` can pick another Xcode's app, which shows a second window of the same device.
    static func showWindow(_ udid: String) async {
        guard opensWindows else { return }
        var dir: String?
        if let r = try? await run("/usr/bin/xcode-select", ["-p"]), r.code == 0 {
            dir = String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let args = windowOpenArgs(udid, developerDir: dir, exists: { FileManager.default.fileExists(atPath: $0) })
        _ = try? await run("/usr/bin/open", args)
    }

    /// `open` arguments that show `udid`: Xcode 27+ shows simulators in DeviceHub, older Xcodes in their own
    /// Simulator.app. Without a known Xcode, Simulator by name, as before.
    static func windowOpenArgs(_ udid: String, developerDir: String?, exists: (String) -> Bool) -> [String] {
        if let dev = developerDir {
            let hub = (dev as NSString).deletingLastPathComponent + "/Applications/DeviceHub.app"
            if exists(hub) { return ["-a", hub, "devices://device/open?id=\(udid)"] }
            let sim = dev + "/Applications/Simulator.app"
            if exists(sim) { return ["-a", sim, "--args", "-CurrentDeviceUDID", udid] }
        }
        return ["-a", "Simulator", "--args", "-CurrentDeviceUDID", udid]
    }

    static func installedApps(_ udid: String) async throws -> [InstalledApp] {
        // `listapps` prints an old-style plist; plutil converts it to JSON.
        let plist = try await simctl(["listapps", udid])
        let r = try await run("/usr/bin/plutil", ["-convert", "json", "-o", "-", "--", "-"], stdin: Data(plist.utf8))
        guard let obj = try? JSONSerialization.jsonObject(with: r.out) as? [String: [String: Any]] else { return [] }
        return obj.compactMap { id, info in
            guard info["ApplicationType"] as? String == "User" else { return nil }
            return InstalledApp(bundleId: id,
                                name: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? id,
                                version: info["CFBundleShortVersionString"] as? String ?? "")
        }.sorted { $0.bundleId < $1.bundleId }
    }

    /// pid of the running app, from launchd inside the simulator.
    static func runningPid(_ udid: String, bundleId: String) async -> Int? {
        guard let list = try? await simctl(["spawn", udid, "launchctl", "list"]) else { return nil }
        for line in list.split(separator: "\n") where line.contains("UIKitApplication:\(bundleId)[") {
            return Int(line.split(separator: "\t").first ?? "")
        }
        return nil
    }

    /// Path of the installed `.app` bundle inside the simulator.
    static func appContainer(udid: String, bundleId: String) async throws -> String {
        try await simctl(["get_app_container", udid, bundleId, "app"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func appInfo(at path: String) -> AppBuild? {
        let url = URL(fileURLWithPath: path)
        guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0
        return AppBuild(path: path, bundleId: id,
                        name: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? id,
                        version: info["CFBundleShortVersionString"] as? String ?? "",
                        build: info["CFBundleVersion"] as? String ?? "",
                        configuration: url.deletingLastPathComponent().lastPathComponent, modified: modified)
    }

    private static let skipDirs: Set<String> = [
        "Index.noindex", "ModuleCache.noindex", "SourcePackages", "Intermediates.noindex", "Logs", "node_modules", ".build",
    ]

    /// Finds simulator `.app` builds under the given folders (DerivedData style layout).
    static func findBuilds(in roots: [String]) -> [AppBuild] {
        var found: [AppBuild] = []
        let fm = FileManager.default
        for root in roots {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey],
                                        options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in e {
                if e.level > 7 || skipDirs.contains(url.lastPathComponent) { e.skipDescendants(); continue }
                guard url.pathExtension == "app" else { continue }
                e.skipDescendants()
                guard url.deletingLastPathComponent().lastPathComponent.hasSuffix("simulator"),
                      let b = appInfo(at: url.path) else { continue }
                found.append(b)
            }
        }
        return found.sorted { $0.modified > $1.modified }
    }
}

import Foundation

protocol SimRunner: Sendable {
    func simctl(_ args: [String], stdin: Data?) async throws -> Data
}

struct SystemSimRunner: SimRunner {
    func simctl(_ args: [String], stdin: Data?) async throws -> Data {
        let r = try await Simctl.run("/usr/bin/xcrun", ["simctl"] + args, stdin: stdin)
        guard r.code == 0 else {
            throw CommandError(description: String(decoding: r.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return r.out
    }
}

struct PrefFile: Codable, Sendable, Equatable {
    var id: String
    var label: String
    var path: String
}

enum PreferencesError: Error, CustomStringConvertible {
    case unknownFile
    case appNotInstalled
    case simulatorNotBooted

    var description: String {
        switch self {
        case .unknownFile: "Unknown preferences file"
        case .appNotInstalled: "This app isn't installed on this Simulator"
        case .simulatorNotBooted: "This Simulator isn't running"
        }
    }
}

/// Lists, reads and writes an app's preferences files through `simctl spawn … defaults export|import`.
struct Preferences: Sendable {
    var runner: SimRunner
    var listDir: @Sendable (String) -> [String]
    var fileExists: @Sendable (String) -> Bool

    init(runner: SimRunner = SystemSimRunner(),
         listDir: @escaping @Sendable (String) -> [String] = Preferences.defaultListDir,
         fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.runner = runner
        self.listDir = listDir
        self.fileExists = fileExists
    }

    static let defaultListDir: @Sendable (String) -> [String] = { dir in
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".plist") }.sorted()
    }

    func files(udid: String, bundleId: String) async throws -> [PrefFile] {
        let data = try await container(udid, bundleId, "data")
        let dir = "\(data)/Library/Preferences"
        let own = "\(bundleId).plist"
        let names = listDir(dir).filter { $0.hasSuffix(".plist") && $0 != own }
        var out = [PrefFile(id: "app:\(own)", label: own, path: "\(dir)/\(own)")]
        out += names.map { PrefFile(id: "app:\($0)", label: $0, path: "\(dir)/\($0)") }
        for (groupId, path) in await groups(udid, bundleId) {
            let gdir = "\(path)/Library/Preferences"
            for name in listDir(gdir) where name.hasSuffix(".plist") {
                out.append(PrefFile(id: "group:\(groupId):\(name)", label: "\(groupId) · \(name)", path: "\(gdir)/\(name)"))
            }
        }
        return out
    }

    func read(udid: String, bundleId: String, fileId: String) async throws -> [PrefEntry] {
        let file = try await resolve(udid, bundleId, fileId)
        guard fileExists(file.path) else { return [] }
        return try PrefsCodec.entries(fromPlist: try await export(udid, file.path))
    }

    func write(udid: String, bundleId: String, fileId: String, change: PrefChange) async throws -> [PrefEntry] {
        let file = try await resolve(udid, bundleId, fileId)
        let current = fileExists(file.path) ? try await export(udid, file.path) : Data()
        let updated = try PrefsCodec.apply(change, toPlist: current)
        let existing = Set(try PrefsCodec.entries(fromPlist: current).map(\.key))
        _ = try? await runner.simctl(["terminate", udid, bundleId], stdin: nil)
        _ = try await runner.simctl(["spawn", udid, "defaults", "import", file.path, "-"], stdin: updated)
        // `defaults import` merges into the domain, so removed keys need their own delete.
        for key in change.delete where existing.contains(key) {
            _ = try await runner.simctl(["spawn", udid, "defaults", "delete", file.path, key], stdin: nil)
        }
        return try PrefsCodec.entries(fromPlist: updated)
    }

    private func resolve(_ udid: String, _ bundleId: String, _ fileId: String) async throws -> PrefFile {
        guard let file = try await files(udid: udid, bundleId: bundleId).first(where: { $0.id == fileId }) else {
            throw PreferencesError.unknownFile
        }
        return file
    }

    private func export(_ udid: String, _ path: String) async throws -> Data {
        try await runner.simctl(["spawn", udid, "defaults", "export", path, "-"], stdin: nil)
    }

    private func container(_ udid: String, _ bundleId: String, _ kind: String) async throws -> String {
        do {
            let out = try await runner.simctl(["get_app_container", udid, bundleId, kind], stdin: nil)
            return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            let text = "\(error)"
            if text.contains("current state") || text.contains("Shutdown") { throw PreferencesError.simulatorNotBooted }
            throw PreferencesError.appNotInstalled
        }
    }

    private func groups(_ udid: String, _ bundleId: String) async -> [(String, String)] {
        guard let out = try? await runner.simctl(["get_app_container", udid, bundleId, "groups"], stdin: nil) else { return [] }
        return String(decoding: out, as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return (parts[0], parts[1])
        }
    }
}

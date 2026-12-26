import Foundation
import UITest

/// `manifest.json` of a `.scout` file.
struct ArchiveManifest: Codable, Equatable {
    var format: Int
    var scoutVersion: String
    var exportedAt: Double
    var changedAt: Double
}

enum TestArchiveError: Error, Equatable { case damaged, newer, tooBig(Int) }   // bytes

/// What `unpack` found in a file.
struct ArchiveContent: Sendable {
    var test: UITestCase
    var manifest: ArchiveManifest
    var responseCount: Int
    var madeByNewer: Bool
}

/// One test as a zip named `<test>.scout`: the files of its folder that another Mac needs, plus a manifest.
struct TestArchive: Sendable {
    static let format = 2
    static let maxFile = 2 * 1024 * 1024 * 1024
    static let maxUnpacked = 4 * 1024 * 1024 * 1024

    /// The format a test is written in: the older one unless it needs this one, so other SCOUTs can still read it.
    static func formatFor(_ test: UITestCase) -> Int { test.usesPlayer ? format : 1 }

    /// Whether `entry` is a file an archive may hold. Runs and `served.json` are not.
    static func isAllowed(_ entry: String) -> Bool {
        let parts = entry.split(separator: "/", omittingEmptySubsequences: false)
        switch parts.count {
        case 1: return ["manifest.json", "test.json", "data.json", "launch.json", "changes.json"].contains(entry)
        case 2: return parts[0] == "steps" && isSafe(parts[1])
        case 3: return parts[0] == "baselines" && isSafe(parts[1]) && isSafe(parts[2])
        default: return false
        }
    }

    /// `[A-Za-z0-9_-][A-Za-z0-9._-]*`
    private static func isSafe(_ name: Substring) -> Bool {
        !name.isEmpty && name.first != "." && name.utf8.allSatisfy { c in
            let s = Unicode.Scalar(c)
            return s.isASCII && (CharacterSet.alphanumerics.contains(s) || "._-".unicodeScalars.contains(s))
        }
    }

    /// `<name>.scout`, at most 200 bytes of UTF-8.
    static func fileName(for testName: String) -> String {
        let ext = ".scout"
        return cleanName(testName, maxBytes: 200 - ext.utf8.count) + ext
    }

    /// `text` as a file name without its extension; whole characters, at most `maxBytes` of UTF-8.
    static func cleanName(_ text: String, maxBytes: Int) -> String {
        var name = String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0 == "/" || $0 == ":" || $0.properties.generalCategory == .control ? "-" : $0
        })).trimmingCharacters(in: .whitespaces)
        while name.utf8.count > maxBytes { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.allSatisfy { $0 == "." } ? "test" : name
    }

    /// Zips the allowed files of `testDir` with a manifest into `file`.
    static func pack(testDir: URL, manifest: ArchiveManifest, to file: URL,
                     maxFile: Int = maxFile, maxUnpacked: Int = maxUnpacked) async throws {
        let fm = FileManager.default
        let folder = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        do {
            for entry in try fm.subpathsOfDirectory(atPath: testDir.path) where isAllowed(entry) {
                let from = testDir.appendingPathComponent(entry), to = folder.appendingPathComponent(entry)
                let attributes = try fm.attributesOfItem(atPath: from.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
                // The test works without a list it can't read, but an import would refuse it.
                if entry == "changes.json",
                   (try? JSONDecoder().decode([StoredChange].self, from: Data(contentsOf: from))) == nil { continue }
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Clones on APFS and keeps the modification date.
                try fm.copyItem(at: from, to: to)
            }
            try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("manifest.json"))
            var total = 0
            for entry in try fm.subpathsOfDirectory(atPath: folder.path) {
                let attributes = try fm.attributesOfItem(atPath: folder.appendingPathComponent(entry).path)
                if attributes[.type] as? FileAttributeType == .typeRegular { total += attributes[.size] as? Int ?? 0 }
            }
            guard total <= maxUnpacked else { throw TestArchiveError.tooBig(total) }
            // No `-X`: it drops the exact modification times.
            let zip = try await Simctl.run("/bin/sh", ["-c", "cd \"$1\" && exec /usr/bin/zip -q -r -D \"$2\" .",
                                                       "sh", folder.path, file.path])
            guard zip.code == 0 else {
                throw CommandError(description: "zip failed: \(String(decoding: zip.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            let size = try fm.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
            guard size <= maxFile else { throw TestArchiveError.tooBig(size) }
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
    }

    /// Checks `file`, unpacks it into the new folder `dir` and checks what came out. Removes `dir` on any error.
    static func unpack(_ file: URL, into dir: URL, scoutVersion: String,
                       maxUnpacked: Int = maxUnpacked) async throws -> ArchiveContent {
        let fm = FileManager.default
        let largest = try await checkListing(file, scoutVersion: scoutVersion, maxUnpacked: maxUnpacked)
        try fm.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Fails on an existing folder, which the cleanup below must not remove.
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        do {
            // A size in the listing can lie, so the kernel stops any file that outgrows the largest one.
            // `-P ""` and an empty stdin: unzip fails on a password or a question instead of waiting.
            let unzip = try await Simctl.run(
                "/bin/sh", ["-c", "ulimit -f \"$1\"; exec /usr/bin/unzip -P '' -q \"$2\" -d \"$3\"",
                            "sh", String(largest / 512 + (largest % 512 == 0 ? 1 : 2)), file.path, dir.path],
                stdin: Data())
            // The modes in the file can be anything, also ones the listing does not show, and a folder without owner
            // access can't be read or removed. Before anything else, even when unzip failed. -R follows no links.
            let chmod = try await Simctl.run("/bin/chmod", ["-R", "u+rwX", dir.path])
            guard unzip.code == 0, chmod.code == 0 else { throw TestArchiveError.damaged }
            try checkFiles(dir, maxUnpacked: maxUnpacked)
            return try checkContent(dir, scoutVersion: scoutVersion)
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    /// Compares dotted numbers: "0.10.0" is newer than "0.9.1", "0.5" is the same as "0.5.0".
    static func isNewer(_ a: String, than b: String) -> Bool {
        var x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(x.count, y.count)
        x += Array(repeating: 0, count: count - x.count)
        y += Array(repeating: 0, count: count - y.count)
        return y.lexicographicallyPrecedes(x)
    }

    /// Checks the names, types and sizes `file` lists, and the size of what it really holds, before
    /// anything is unpacked. Returns the largest listed size.
    private static func checkListing(_ file: URL, scoutVersion: String, maxUnpacked: Int) async throws -> Int {
        func lines(_ options: [String]) async throws -> [Substring] {
            let r = try await Simctl.run("/usr/bin/unzip", options + [file.path], stdin: Data())
            guard r.code == 0 else { throw TestArchiveError.damaged }
            return String(decoding: r.out, as: UTF8.self).split(separator: "\n")
        }
        let names = try await lines(["-Z1"])
        var seen = Set<String>()
        for name in names {
            guard isAllowed(String(name)) || isIgnoredFolder(name) else {
                // A later SCOUT may add entries.
                throw try await isFromNewer(file, scoutVersion: scoutVersion) ? TestArchiveError.newer : .damaged
            }
            guard seen.insert(name.lowercased()).inserted else { throw TestArchiveError.damaged }
        }
        // Two header lines, one line per entry, one line of totals.
        let listing = try await lines(["-Z", "-l"]).dropFirst(2).dropLast()
        guard listing.count == names.count else { throw TestArchiveError.damaged }
        var total = 0, largest = 0
        for line in listing {
            let fields = line.split(separator: " ")
            guard fields.count > 3, fields[0].hasPrefix("-") || fields[0].hasPrefix("d"),
                  let size = Int(fields[3]), size >= 0 else { throw TestArchiveError.damaged }
            let (sum, overflow) = total.addingReportingOverflow(size)
            guard !overflow, sum <= maxUnpacked else { throw TestArchiveError.tooBig(overflow ? .max : sum) }
            total = sum
            largest = max(largest, size)
        }
        // Listed sizes can lie: count the bytes that come out, up to one past the limit.
        let count = try await Simctl.run(
            "/bin/sh", ["-c", "/usr/bin/unzip -P '' -p \"$1\" | /usr/bin/head -c \"$2\" | /usr/bin/wc -c",
                        "sh", file.path, String(maxUnpacked + 1)],
            stdin: Data())
        let text = String(decoding: count.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard count.code == 0, let real = Int(text) else { throw TestArchiveError.damaged }
        guard real <= maxUnpacked else { throw TestArchiveError.tooBig(real) }
        return largest
    }

    /// Whether the manifest in `file` names a newer format or SCOUT. Reads only those two fields, as a later
    /// manifest may have others, and unpacks nothing.
    private static func isFromNewer(_ file: URL, scoutVersion: String) async throws -> Bool {
        let r = try await Simctl.run(
            "/bin/sh", ["-c", "/usr/bin/unzip -P '' -p \"$1\" manifest.json | /usr/bin/head -c 65536", "sh", file.path],
            stdin: Data())
        guard let manifest = try? JSONSerialization.jsonObject(with: r.out) as? [String: Any] else { return false }
        return manifest["format"] as? Int ?? format > format
            || isNewer(manifest["scoutVersion"] as? String ?? scoutVersion, than: scoutVersion)
    }

    /// `steps/`, `baselines/` or `baselines/<safe>/`.
    private static func isIgnoredFolder(_ entry: Substring) -> Bool {
        let parts = entry.split(separator: "/", omittingEmptySubsequences: false)
        switch parts.count {
        case 2: return (parts[0] == "steps" || parts[0] == "baselines") && parts[1].isEmpty
        case 3: return parts[0] == "baselines" && isSafe(parts[1]) && parts[2].isEmpty
        default: return false
        }
    }

    /// Only regular files and folders, within the limit as they are on disk.
    private static func checkFiles(_ dir: URL, maxUnpacked: Int) throws {
        let fm = FileManager.default
        var total = 0
        for entry in try fm.subpathsOfDirectory(atPath: dir.path) {
            // Does not follow links.
            let attributes = try fm.attributesOfItem(atPath: dir.appendingPathComponent(entry).path)
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory: continue
            case .typeRegular: total += attributes[.size] as? Int ?? 0
            default: throw TestArchiveError.damaged
            }
        }
        guard total <= maxUnpacked else { throw TestArchiveError.tooBig(total) }
    }

    /// Decodes every JSON file as `TestStore` will read it, and checks the ids the store makes paths from.
    private static func checkContent(_ dir: URL, scoutVersion: String) throws -> ArchiveContent {
        struct Format: Decodable { var format: Int }
        struct Schema: Decodable { var schema: Int }

        func data(_ name: String) throws -> Data {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { throw TestArchiveError.damaged }
            return data
        }
        func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
            guard let value = try? JSONDecoder().decode(type, from: data(name)) else { throw TestArchiveError.damaged }
            return value
        }
        func checkVersion(_ version: Int, _ current: Int) throws {
            if version > current { throw TestArchiveError.newer }
            if version < current { throw TestArchiveError.damaged }
        }

        let version = try decode(Format.self, "manifest.json").format
        if version > format { throw TestArchiveError.newer }
        if version < 1 { throw TestArchiveError.damaged }
        let manifest = try decode(ArchiveManifest.self, "manifest.json")
        let entries = try FileManager.default.subpathsOfDirectory(atPath: dir.path)
        let hasData = entries.contains("data.json")
        do {
            try checkVersion(decode(Schema.self, "test.json").schema, 1)
            if hasData { try checkVersion(decode(Schema.self, "data.json").schema, 1) }

            let test = try decode(UITestCase.self, "test.json")
            let responses = hasData ? try decode(RecordedData.self, "data.json").entries.count : 0
            for entry in entries where entry.lowercased().hasSuffix(".json") {
                let name = (entry as NSString).lastPathComponent.lowercased()
                if entry == "launch.json" || entry.hasPrefix("steps/") {
                    _ = try decode(StepScreen.self, entry)
                } else if entry == "changes.json" {
                    _ = try decode([StoredChange].self, entry)
                } else if entry.hasPrefix("baselines/") {
                    if name == "baselines.json" {
                        _ = try decode([String: BaselineInfo].self, entry)
                    } else {
                        _ = try decode(AXSnapshot.self, entry)
                    }
                }
            }

            let steps = test.steps.map(\.id)
            let checks = test.launchChecks + test.steps.flatMap(\.checks)
            guard checks.allSatisfy({ $0.validationError == nil }), TestStore.isTestId(test.id), TestStore.isBundleId(test.bundleId), steps.allSatisfy(TestStore.isStepId),
                  !steps.contains(LaunchScreen.id), Set(steps).count == steps.count, test.settings?.validationError == nil else {
                throw TestArchiveError.damaged
            }
            return ArchiveContent(test: test, manifest: manifest, responseCount: responses,
                                  madeByNewer: isNewer(manifest.scoutVersion, than: scoutVersion))
        } catch TestArchiveError.damaged where isNewer(manifest.scoutVersion, than: scoutVersion) {
            // A newer SCOUT may write what this one can't read, such as a new kind of check.
            throw TestArchiveError.newer
        }
    }
}

import Foundation

/// `manifest.json` of a `.scout` file.
struct ArchiveManifest: Codable, Equatable {
    var format: Int
    var scoutVersion: String
    var exportedAt: Double
    var changedAt: Double
}

enum TestArchiveError: Error, Equatable { case damaged, newer, tooBig(Int) }   // bytes

/// One test as a zip named `<test>.scout`: the files of its folder that another Mac needs, plus a manifest.
struct TestArchive: Sendable {
    static let format = 1
    static let maxFile = 2 * 1024 * 1024 * 1024
    static let maxUnpacked = 4 * 1024 * 1024 * 1024

    /// Whether `entry` is a file an archive may hold. Runs and `served.json` are not.
    static func isAllowed(_ entry: String) -> Bool {
        let parts = entry.split(separator: "/", omittingEmptySubsequences: false)
        switch parts.count {
        case 1: return ["manifest.json", "test.json", "data.json", "launch.json"].contains(entry)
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
        var name = String(String.UnicodeScalarView(testName.unicodeScalars.map {
            $0 == "/" || $0 == ":" || $0.properties.generalCategory == .control ? "-" : $0
        })).trimmingCharacters(in: .whitespaces)
        while name.utf8.count > 200 - ext.utf8.count { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return (name.allSatisfy { $0 == "." } ? "test" : name) + ext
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
}

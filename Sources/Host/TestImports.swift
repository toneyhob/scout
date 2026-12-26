import Foundation
import UITest

enum ImportMode: String, Codable, Sendable { case new, copy, replace }

struct ExistingTest: Codable, Equatable, Sendable {
    var name: String
    var changedAt: Double
}

/// What an uploaded file holds, and the local test it would meet.
struct ImportPreview: Codable, Sendable {
    var token, name, bundleId, testId, platform, device, osVersion: String
    var stepCount, responseCount: Int
    var exportedAt, changedAt: Double
    /// The file's `scoutVersion` when it is newer than this SCOUT.
    var newerVersion: String?
    var existing: ExistingTest?
    /// The video choice the test brings with it, so it shows before anything is saved.
    var player: PlayerSettings?
}

enum TestImportError: Error, Equatable { case unknownToken, alreadyExists }

/// Uploaded `.scout` files, each held in `<root>/imports/<token>` until it is installed or cancelled.
struct TestImports: Sendable {
    let store: TestStore

    /// Removes what is more than a day old from `imports` and `exports`. Newer entries stay, as another SCOUT on
    /// this root may be using them.
    func reset(now: Date = Date()) {
        let fm = FileManager.default
        for name in ["imports", "exports"] {
            let dir = store.root.appendingPathComponent(name)
            for entry in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                // The entry's own date: unpacked files carry the dates in the zip.
                let url = dir.appendingPathComponent(entry)
                guard let modified = try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
                      now.timeIntervalSince(modified) > 24 * 3600 else { continue }
                try? fm.removeItem(at: url)
            }
        }
    }

    /// A new token and where its upload goes.
    func begin() throws -> (token: String, file: URL) {
        let token = UUID().uuidString.lowercased()
        let dir = store.root.appendingPathComponent("imports").appendingPathComponent(token)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (token, dir.appendingPathComponent("upload.scout"))
    }

    /// Unpacks the upload. A file that fails is dropped with its token.
    func preview(token: String, scoutVersion: String) async throws -> ImportPreview {
        let dir = try folder(token)
        do {
            let found = try await TestArchive.unpack(dir.appendingPathComponent("upload.scout"),
                                                     into: dir.appendingPathComponent("content"), scoutVersion: scoutVersion)
            // Only the unpacked files are needed from here on.
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("upload.scout"))
            let test = found.test
            var existing: ExistingTest?
            // The folder counts even when its test.json can't be read, as `.new` refuses it then too.
            if try store.exists(bundleId: test.bundleId, id: test.id) {
                let local = try? store.load(bundleId: test.bundleId, id: test.id)
                existing = ExistingTest(name: local?.name ?? test.id,
                                        changedAt: (try? store.changedAt(bundleId: test.bundleId, id: test.id)) ?? 0)
            }
            return ImportPreview(
                token: token, name: test.name, bundleId: test.bundleId, testId: test.id, platform: test.platform,
                device: test.device, osVersion: test.osVersion, stepCount: test.steps.count,
                responseCount: found.responseCount, exportedAt: found.manifest.exportedAt,
                changedAt: found.manifest.changedAt,
                newerVersion: found.madeByNewer ? found.manifest.scoutVersion : nil, existing: existing,
                player: test.settings?.player)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    /// The test a previewed upload would install.
    func target(token: String) throws -> (bundleId: String, testId: String) {
        let file = try folder(token).appendingPathComponent("content/test.json")
        guard let data = try? Data(contentsOf: file),
              let test = try? JSONDecoder().decode(UITestCase.self, from: data) else { throw TestImportError.unknownToken }
        return (test.bundleId, test.id)
    }

    /// Installs a previewed upload and drops its token. `.new` over an existing test keeps the token.
    func confirm(token: String, mode: ImportMode) throws -> UITestCase {
        let (bundleId, testId) = try target(token: token)
        if mode == .new, try store.exists(bundleId: bundleId, id: testId) { throw TestImportError.alreadyExists }
        let taken = try claim(token: token)
        defer { try? FileManager.default.removeItem(at: taken) }
        // An edit must not compare itself with the test that this replaces.
        return try TestStore.editLock.withLock { try store.install(taken.appendingPathComponent("content"), mode: mode) }
    }

    /// Takes the token's folder away, so a second confirm finds none. Dated now, or `reset` could remove a folder
    /// held for over a day while it is being installed.
    func claim(token: String) throws -> URL {
        let dir = try folder(token), taken = dir.appendingPathExtension("taken")
        do {
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
            try FileManager.default.moveItem(at: dir, to: taken)
        } catch { throw TestImportError.unknownToken }
        return taken
    }

    func cancel(token: String) throws {
        try FileManager.default.removeItem(at: folder(token))
    }

    /// The token's folder. Only a UUID reaches the file system.
    private func folder(_ token: String) throws -> URL {
        let dir = store.root.appendingPathComponent("imports").appendingPathComponent(token)
        guard UUID(uuidString: token) != nil, FileManager.default.fileExists(atPath: dir.path) else {
            throw TestImportError.unknownToken
        }
        return dir
    }
}

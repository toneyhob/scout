import CryptoKit
import Foundation
import Hummingbird
import UITest

struct ReportRequest: Decodable {
    struct Run: Decodable {
        var testId: String
        /// The newest finished run when nil.
        var runId: String?
    }

    var bundleId: String
    var runs: [Run]
    var title: String?
    var lang: String?
}

struct ReportFile: Codable, Sendable, ResponseEncodable {
    var id, name, path: String
    var size: Int
}

/// Reports of played tests, kept as `<root>/reports/<yyyy-MM-dd HHmm> <title>.html`. SCOUT never deletes them.
struct Reports: Sendable {
    private let store: TestStore
    private let scoutVersion: String
    private let appName: @Sendable (_ udid: String, _ bundleId: String) async -> String?
    private let now: @Sendable () -> Date

    private var dir: URL { store.root.appendingPathComponent("reports") }

    init(store: TestStore, scoutVersion: String,
         appName: @escaping @Sendable (_ udid: String, _ bundleId: String) async -> String?,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.scoutVersion = scoutVersion; self.appName = appName; self.now = now
    }

    /// `playing`: the test is in the running queue. `comparing`: its screens are being compared.
    /// Every run is checked before anything is written.
    func make(_ r: ReportRequest, playing: (String) async -> Bool, comparing: (String) -> Bool) async throws -> ReportFile {
        guard !r.runs.isEmpty, let lang = ReportLang(rawValue: r.lang ?? "en") else {
            throw HTTPError(.badRequest, message: "Invalid data")
        }
        var tests: [ReportTest] = []
        for wanted in r.runs {
            let run = try await run(wanted, bundleId: r.bundleId, playing: playing, comparing: comparing)
            guard !tests.contains(where: { $0.run.testId == run.testId && $0.run.id == run.id }) else { continue }
            tests.append(try ReportModel.test(store: store, run: run))
        }
        let app = await appName(tests[0].run.udid, r.bundleId) ?? r.bundleId
        let given = r.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = !given.isEmpty ? given : Set(tests.map(\.run.testId)).count == 1 ? tests[0].played.test.name : app
        let head = ReportHead(title: title, app: app, madeAt: now(), scoutVersion: scoutVersion, timeZone: .current)
        // Reducing the images takes seconds.
        return try await withCheckedThrowingContinuation { [tests] cont in
            DispatchQueue.global().async {
                do {
                    cont.resume(returning: try write(tests, head: head, lang: lang))
                } catch {
                    cont.resume(throwing: HTTPError(.internalServerError, message: "Couldn't write the report"))
                }
            }
        }
    }

    /// 404 when unknown.
    func file(id: String) throws -> URL {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        guard let name = names.first(where: { $0.hasSuffix(".html") && Self.id($0) == id }) else {
            throw HTTPError(.notFound, message: "Couldn't find this report")
        }
        return dir.appendingPathComponent(name)
    }

    /// The stored run to report. An id that can't be one is answered like an unknown one.
    private func run(_ wanted: ReportRequest.Run, bundleId: String, playing: (String) async -> Bool,
                     comparing: (String) -> Bool) async throws -> TestRun {
        let isPlaying = HTTPError(.conflict, message: "A test is playing — wait for it to finish, then make the report")
        let testId = wanted.testId
        let test: UITestCase
        do { test = try store.load(bundleId: bundleId, id: testId) } catch is TestStoreError {
            throw HTTPError(.notFound, message: "Couldn't find this test")
        }
        if await playing(testId) { throw isPlaying }
        let isComparing = comparing(testId)
        let run: TestRun
        if let runId = wanted.runId {
            do { run = try store.loadRun(bundleId: bundleId, testId: testId, runId: runId) } catch is TestStoreError {
                throw HTTPError(.notFound, message: "This run is gone: SCOUT keeps the last \(TestStore.maxRuns) runs of a test")
            }
            // Without an end though nothing plays it: SCOUT quit meanwhile.
            if run.status == .running { throw isPlaying }
        } else {
            guard let newest = try store.listRuns(bundleId: bundleId, testId: testId).first(where: { $0.status != .running }) else {
                throw HTTPError(.notFound, message: "“\(test.name)” hasn't been played yet")
            }
            run = try store.loadRun(bundleId: bundleId, testId: testId, runId: newest.id)
        }
        if isComparing || run.screensPending {
            throw HTTPError(.conflict, message: "This test's screens are still being compared — try again in a moment")
        }
        return run
    }

    /// Writes to a hidden file first, so a report is never seen half done.
    private func write(_ tests: [ReportTest], head: ReportHead, lang: ReportLang) throws -> ReportFile {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let temporary = dir.appendingPathComponent(".\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: temporary) }
        try Data().write(to: temporary)
        let handle = try FileHandle(forWritingTo: temporary)
        defer { try? handle.close() }
        try ReportHTML(head: head, lang: lang, image: image).write(tests) { piece in
            try autoreleasepool { try handle.write(contentsOf: Data(piece.utf8)) }
        }
        let size = Int(try handle.offset())

        var n = 1
        while true {
            let name = Self.fileName(head.title, at: head.madeAt, number: n)
            let file = dir.appendingPathComponent(name)
            if renamex_np(temporary.path, file.path, UInt32(RENAME_EXCL)) == 0 {
                return ReportFile(id: Self.id(name), name: name, path: file.path, size: size)
            }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            n += 1
        }
    }

    private func image(_ test: ReportTest, stepId: String, overlay: Bool) -> Data? {
        let r = test.run
        guard let png = try? store.runImageURL(bundleId: r.bundleId, testId: r.testId, runId: r.id, stepId: stepId) else { return nil }
        guard overlay else { return ReportImage.jpeg(png: png) }
        guard let marks = try? store.runOverlayURL(bundleId: r.bundleId, testId: r.testId, runId: r.id, stepId: stepId) else { return nil }
        return ReportImage.jpeg(png: png, overlay: marks)
    }

    /// `<yyyy-MM-dd HHmm> <title>.html`, with the number from 2 after the title; at most 200 bytes of UTF-8.
    private static func fileName(_ title: String, at date: Date, number: Int) -> String {
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.calendar = Calendar(identifier: .gregorian)
        dates.dateFormat = "yyyy-MM-dd HHmm "
        let start = dates.string(from: date), end = (number > 1 ? " \(number)" : "") + ".html"
        return start + TestArchive.cleanName(title, maxBytes: 200 - start.utf8.count - end.utf8.count) + end
    }

    /// The same for both forms of an accented letter: the disk can hand back the other one.
    private static func id(_ name: String) -> String {
        let hash = SHA256.hash(data: Data(name.precomposedStringWithCanonicalMapping.utf8))
        return "rp-" + hash.map { String(format: "%02x", $0) }.joined().prefix(12)
    }
}

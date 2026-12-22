import XCTest
import Hummingbird
import UITest
@testable import Host

final class TestTransferTests: XCTestCase {
    private var root: URL!
    private var store: TestStore!
    private var imports: TestImports!
    private let fm = FileManager.default
    private let bundle = "com.example.app"

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("transfer-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        store = TestStore(root: root.appendingPathComponent("store"))
        imports = TestImports(store: store)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    // MARK: - Helpers

    private func body(_ data: Data) -> RequestBody { RequestBody(buffer: ByteBuffer(data: data)) }

    private func leftovers() -> [String] {
        (try? fm.contentsOfDirectory(atPath: store.root.appendingPathComponent("imports").path)) ?? []
    }

    private func assertHTTP(_ status: HTTPResponse.Status, _ message: String? = nil, _ body: () async throws -> Void,
                            file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected \(status)", file: file, line: line)
        } catch let e as HTTPError {
            XCTAssertEqual(e.status, status, file: file, line: line)
            if let message { XCTAssertEqual(e.body, message, file: file, line: line) }
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }

    /// An exported test that the store still holds.
    private func exported() async throws -> (test: UITestCase, data: Data) {
        let t = try store.create(name: "Home", bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
        let file = try await store.export(bundleId: bundle, id: t.id, scoutVersion: "0.4.2")
        return (t, try Data(contentsOf: file))
    }

    // MARK: - Tests

    func testSaveUpload() async throws {
        let data = Data((0..<5 * 1024 * 1024).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let chunks = stride(from: 0, to: data.count, by: 64 * 1024)
            .map { ByteBuffer(data: data[$0..<min($0 + 64 * 1024, data.count)]) }
        let stream = AsyncStream<ByteBuffer> { c in
            chunks.forEach { c.yield($0) }
            c.finish()
        }
        let file = root.appendingPathComponent("upload")
        try await saveUpload(RequestBody(asyncSequence: stream), to: file)
        XCTAssertEqual(try Data(contentsOf: file), data)

        let small = root.appendingPathComponent("small")
        await assertHTTP(.contentTooLarge) { try await saveUpload(body(Data(count: 11)), to: small, limit: 10) }
        XCTAssertFalse(fm.fileExists(atPath: small.path))
        try await saveUpload(body(Data(count: 10)), to: small, limit: 10)
        XCTAssertEqual(try Data(contentsOf: small).count, 10)
    }

    func testReceiveImport() async throws {
        let (t, data) = try await exported()
        let preview = try await receiveImport(imports, body: body(data), scoutVersion: "0.4.2")
        XCTAssertEqual(preview.testId, t.id)
        XCTAssertEqual(leftovers(), [preview.token])
        try imports.cancel(token: preview.token)

        await assertHTTP(.badRequest, "This file is damaged or isn't a SCOUT test") {
            _ = try await receiveImport(imports, body: body(Data("not a zip".utf8)), scoutVersion: "0.4.2")
        }
        XCTAssertEqual(leftovers(), [])

        struct Broken: Error {}
        let broken = AsyncThrowingStream<ByteBuffer, Error> { c in
            c.yield(ByteBuffer(data: data.prefix(10)))
            c.finish(throwing: Broken())
        }
        await assertHTTP(.internalServerError) {
            _ = try await receiveImport(imports, body: RequestBody(asyncSequence: broken), scoutVersion: "0.4.2")
        }
        XCTAssertEqual(leftovers(), [])
    }

    func testReceiveImportRemovesOldLeftovers() async throws {
        let (_, data) = try await exported()
        let old = try imports.begin(), held = try imports.begin()
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-48 * 3600)],
                             ofItemAtPath: old.file.deletingLastPathComponent().path)
        let preview = try await receiveImport(imports, body: body(data), scoutVersion: "0.4.2")
        XCTAssertEqual(Set(leftovers()), [held.token, preview.token])
    }

    func testImportOrigin() async {
        let allowed: [(String?, String?)] = [
            (nil, "127.0.0.1:7420"), (nil, nil),
            ("http://127.0.0.1:7420", "127.0.0.1:7420"), ("http://LOCALHOST:7420", "localhost:7420"),
            // The Vite dev server's proxy sends its own page's origin and SCOUT's host.
            ("http://localhost:5173", "127.0.0.1:7420"),
        ]
        for (origin, host) in allowed {
            XCTAssertNoThrow(try checkImportOrigin(origin, host: host), "\(origin ?? "-") to \(host ?? "-")")
        }
        let refused: [(String, String?)] = [
            ("https://example.com", "127.0.0.1:7420"), ("null", "127.0.0.1:7420"), ("null", "null"), ("", ""),
            ("http://127.0.0.1:7421", "127.0.0.1:7420"), ("http://127.0.0.1", "127.0.0.1:7420"),
            ("http://localhost:7420", "127.0.0.1:7420"), ("http://localhost:7420", nil),
            ("http://localhost:5174", "127.0.0.1:7420"), ("http://localhost:5173.example.com", "127.0.0.1:7420"),
            ("http://127.0.0.1:7420.example.com", "127.0.0.1:7420"),
        ]
        for (origin, host) in refused {
            await assertHTTP(.forbidden) { try checkImportOrigin(origin, host: host) }
        }
    }

    /// What export and a replace both ask before they touch a test's files.
    func testCheckUnused() async throws {
        let playing = "A test is playing — stop it first"
        await assertHTTP(.conflict, playing) {
            try await checkUnused(bundle, "t-1", checkIdle: { _, _ in throw HTTPError(.conflict, message: playing) },
                                  isBusy: { _, _ in false })
        }
        await assertHTTP(.conflict, "This test's screens are still being compared — try again in a moment") {
            try await checkUnused(bundle, "t-1", checkIdle: { _, _ in }, isBusy: { $0 == bundle && $1 == "t-1" })
        }
        try await checkUnused(bundle, "t-2", checkIdle: { _, _ in }, isBusy: { $0 == bundle && $1 == "t-1" })
    }

    func testAttachment() throws {
        let value = attachment("หน้า \"A\".scout")
        XCTAssertTrue(value.allSatisfy(\.isASCII))
        XCTAssertEqual(value, "attachment; filename=\"____ _A_.scout\"; "
                       + "filename*=UTF-8''%E0%B8%AB%E0%B8%99%E0%B9%89%E0%B8%B2%20%22A%22.scout")
    }

    func testFileResponse() async throws {
        let data = Data((0..<300 * 1024).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let file = root.appendingPathComponent("out.scout")
        try data.write(to: file)

        let response = try fileResponse(file, name: "Home.scout")
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertEqual(response.headers[.contentLength], String(data.count))
        XCTAssertEqual(response.headers[.contentType], "application/zip")
        XCTAssertEqual(response.headers[.contentDisposition], attachment("Home.scout"))

        let collected = Collected()
        try await response.body.write(Writer(into: collected))
        XCTAssertEqual(collected.data, data)
        XCTAssertEqual(collected.chunks, [128 * 1024, 128 * 1024, 44 * 1024])
    }

    func testErrors() {
        func check(_ error: Error, _ status: HTTPResponse.Status, _ message: String, line: UInt = #line) {
            let e = transferHTTPError(error)
            XCTAssertEqual(e.status, status, line: line)
            XCTAssertEqual(e.body, message, line: line)
        }
        check(TestArchiveError.damaged, .badRequest, "This file is damaged or isn't a SCOUT test")
        check(TestArchiveError.newer, .badRequest,
              "This file was made by a newer SCOUT. Update SCOUT, then import it again")
        check(TestArchiveError.tooBig(5_368_709_120), .contentTooLarge, "This test is too big to share (5.4 GB)")
        check(TestImportError.unknownToken, .notFound, "This import has expired — choose the file again")
        check(TestImportError.alreadyExists, .conflict, "This test was added since you opened the file — choose the file again")
        check(TestStoreError.notFound, .notFound, "Couldn't find this test")
        check(TestStoreError.invalidId, .badRequest, "Invalid id")
        check(HTTPError(.conflict, message: "as is"), .conflict, "as is")
    }

    func testReplaceRefused() async throws {
        let (t, data) = try await exported()
        let token = try await receiveImport(imports, body: body(data), scoutVersion: "0.4.2").token

        await assertHTTP(.conflict, "A test is playing — stop it first") {
            _ = try await confirmImport(imports, token: token, mode: .replace,
                                        checkIdle: { _, _ in throw HTTPError(.conflict, message: "A test is playing — stop it first") },
                                        isBusy: { _, _ in false })
        }
        await assertHTTP(.conflict, "This test's screens are still being compared — try again in a moment") {
            _ = try await confirmImport(imports, token: token, mode: .replace, checkIdle: { _, _ in },
                                        isBusy: { $0 == bundle && $1 == t.id })
        }
        let copy = try await confirmImport(imports, token: token, mode: .copy,
                                           checkIdle: { _, _ in XCTFail("checked idle for a copy") },
                                           isBusy: { _, _ in XCTFail("checked busy for a copy"); return true })
        XCTAssertNotEqual(copy.id, t.id)

        // A refusal keeps the token.
        let again = try await receiveImport(imports, body: body(data), scoutVersion: "0.4.2").token
        await assertHTTP(.conflict) {
            _ = try await confirmImport(imports, token: again, mode: .replace, checkIdle: { _, _ in },
                                        isBusy: { _, _ in true })
        }
        let replaced = try await confirmImport(imports, token: again, mode: .replace, checkIdle: { _, _ in },
                                               isBusy: { _, _ in false })
        XCTAssertEqual(replaced.id, t.id)
        await assertHTTP(.notFound) {
            _ = try await confirmImport(imports, token: again, mode: .replace, checkIdle: { _, _ in },
                                        isBusy: { _, _ in false })
        }
    }
}

private final class Collected: @unchecked Sendable {
    var data = Data()
    var chunks: [Int] = []
}

private struct Writer: ResponseBodyWriter {
    let into: Collected

    mutating func write(_ buffer: ByteBuffer) async throws {
        into.data.append(contentsOf: buffer.readableBytesView)
        into.chunks.append(buffer.readableBytes)
    }

    consuming func finish(_ trailingHeaders: HTTPFields?) async throws {}
}

import Foundation
import Hummingbird
import UITest

/// The HTTP side of exporting and importing `.scout` files.

extension ImportPreview: ResponseEncodable {}

struct ImportRequest: Decodable { var mode: ImportMode }

/// Refuses an upload sent by another site's page, which could otherwise fill the disk. `host` is the request's own.
/// No origin (curl) is fine, and so is the page of `npm run dev`: its proxy keeps the origin but not the host.
func checkImportOrigin(_ origin: String?, host: String?) throws {
    guard let origin = origin?.lowercased(), origin != "http://localhost:5173" else { return }
    guard let host, let scheme = origin.range(of: "://"), origin[scheme.upperBound...] == host.lowercased() else {
        throw HTTPError(.forbidden, message: "A test can only be imported from SCOUT's own page")
    }
}

/// Writes the body to the new file `file` as it arrives, so an upload is never held in memory. Leaves no file
/// when the body fails or grows past `limit`.
func saveUpload(_ body: RequestBody, to file: URL, limit: Int = TestArchive.maxFile) async throws {
    try Data().write(to: file)
    do {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var size = 0
        for try await chunk in body {
            size += chunk.readableBytes
            guard size <= limit else { throw transferHTTPError(TestArchiveError.tooBig(size)) }
            try handle.write(contentsOf: chunk.readableBytesView)
        }
    } catch {
        try? FileManager.default.removeItem(at: file)
        throw error
    }
}

/// Holds an uploaded file and answers what is in it. The token reaches the client only in this answer, so an
/// upload that fails drops it. Clears old leftovers first, as SCOUT may run for weeks.
func receiveImport(_ imports: TestImports, body: RequestBody, scoutVersion: String) async throws -> ImportPreview {
    imports.reset()
    do {
        let (token, file) = try imports.begin()
        do {
            try await saveUpload(body, to: file)
            return try await imports.preview(token: token, scoutVersion: scoutVersion)
        } catch {
            try? imports.cancel(token: token)
            throw error
        }
    } catch {
        throw transferHTTPError(error)
    }
}

/// Refuses while a test is recording or playing, or while its screens are still being compared: that goes on after
/// the run and writes baselines.
func checkUnused(_ bundleId: String, _ testId: String, checkIdle: (String, String) async throws -> Void,
                 isBusy: (String, String) -> Bool) async throws {
    try await checkIdle(bundleId, testId)
    if isBusy(bundleId, testId) {
        throw HTTPError(.conflict, message: "This test's screens are still being compared — try again in a moment")
    }
}

/// Installs a previewed upload. A replace is refused while the local test is in use; the token stays usable.
func confirmImport(_ imports: TestImports, token: String, mode: ImportMode, checkIdle: (String, String) async throws -> Void,
                   isBusy: (String, String) -> Bool) async throws -> UITestCase {
    do {
        if mode == .replace {
            let (bundleId, testId) = try imports.target(token: token)
            try await checkUnused(bundleId, testId, checkIdle: checkIdle, isBusy: isBusy)
        }
        return try imports.confirm(token: token, mode: mode)
    } catch {
        throw transferHTTPError(error)
    }
}

/// `Content-Disposition` for a download: an ASCII stand-in, and the real name for the browsers that read `filename*`.
func attachment(_ fileName: String) -> String {
    let ascii = String(String.UnicodeScalarView(fileName.unicodeScalars.map {
        (" "..."~").contains($0) && $0 != "\"" && $0 != "\\" ? $0 : "_"
    }))
    let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
    let encoded = fileName.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ascii
    return "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
}

/// Streams `file` as a download and removes it from disk at once; the open handle still reads it.
func fileResponse(_ file: URL, name: String) throws -> Response {
    let handle = try FileHandle(forReadingFrom: file)
    let size = try handle.seekToEnd()
    try handle.seek(toOffset: 0)
    try FileManager.default.removeItem(at: file)
    var headers = HTTPFields()
    headers[.contentType] = "application/zip"
    headers[.contentDisposition] = attachment(name)
    return Response(status: .ok, headers: headers, body: .init(contentLength: Int(size)) { writer in
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 128 * 1024), !chunk.isEmpty {
            try await writer.write(ByteBuffer(bytes: chunk))
        }
        try await writer.finish(nil)
    })
}

/// Maps export and import errors to HTTP answers.
func transferHTTPError(_ error: Error) -> HTTPError {
    switch error {
    case let e as HTTPError: return e
    case TestArchiveError.damaged: return HTTPError(.badRequest, message: "This file is damaged or isn't a SCOUT test")
    case TestArchiveError.newer:
        return HTTPError(.badRequest, message: "This file was made by a newer SCOUT. Update SCOUT, then import it again")
    case TestArchiveError.tooBig(let bytes):
        return HTTPError(.contentTooLarge,
                         message: "This test is too big to share (\(String(format: "%.1f", Double(bytes) / 1e9)) GB)")
    case TestImportError.unknownToken:
        return HTTPError(.notFound, message: "This import has expired — choose the file again")
    case TestImportError.alreadyExists:
        return HTTPError(.conflict, message: "This test was added since you opened the file — choose the file again")
    case TestStoreError.notFound: return HTTPError(.notFound, message: "Couldn't find this test")
    case TestStoreError.invalidId: return HTTPError(.badRequest, message: "Invalid id")
    case let e as CommandError: return HTTPError(.internalServerError, message: e.description)
    default: return HTTPError(.internalServerError, message: "Couldn't read or write the test file")
    }
}

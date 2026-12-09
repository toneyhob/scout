import XCTest
import Hummingbird
import UITest
@testable import Host

final class ServerTests: XCTestCase {
    /// A recorded homepage response can be several MB; the editor must be able to save it back.
    func testEntryEditDecodesBodyPastDefaultUploadLimit() async throws {
        let big = String(repeating: "a", count: 5 * 1024 * 1024)
        let json = Data(#"{"status":200,"body":"\#(big)"}"#.utf8)
        let req = Request(head: HTTPRequest(method: .put, scheme: "http", authority: "127.0.0.1", path: "/"),
                          body: RequestBody(buffer: ByteBuffer(data: json)))
        let edit = try await decodeEntryEdit(req)
        XCTAssertEqual(edit.status, 200)
        XCTAssertEqual(edit.body.count, big.count)
    }
}

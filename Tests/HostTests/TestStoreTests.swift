import XCTest
import UITest
@testable import Host

final class TestStoreTests: XCTestCase {
    var root: URL!
    var store: TestStore!
    let bundle = "com.tvs.truevisionsnow.stg"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = TestStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func make(_ name: String = "Home") throws -> UITestCase {
        try store.create(name: name, bundleId: bundle, platform: "tvOS", device: "AppleTV14,1", osVersion: "27.0")
    }

    func testCreateThenLoad() throws {
        let t = try make()
        let loaded = try store.load(bundleId: bundle, id: t.id)
        XCTAssertEqual(loaded, t)
        XCTAssertTrue(loaded.steps.isEmpty)
        XCTAssertEqual(loaded.schema, 1)
    }

    func testNameIsNotUsedInPath() throws {
        let t = try make("หน้า/Home ทดสอบ")
        XCTAssertNotNil(t.id.range(of: "^t-[0-9a-f]{8}$", options: .regularExpression))
        XCTAssertEqual(try store.load(bundleId: t.bundleId, id: t.id).name, "หน้า/Home ทดสอบ")
    }

    func testListNewestFirst() throws {
        var first = try make("first")
        let second = try make("second")
        first.steps = [Step(id: "a", action: .press(.select))]
        Thread.sleep(forTimeInterval: 0.01)
        try store.save(first)
        let list = try store.list(bundleId: bundle)
        XCTAssertEqual(list.map(\.id), [first.id, second.id])
        XCTAssertEqual(list.map(\.stepCount), [1, 0])
        XCTAssertEqual(try store.list(bundleId: "com.unknown"), [])
    }

    func testSaveRemovesImagesOfDeletedSteps() throws {
        var t = try make()
        t.steps = [Step(id: "a", action: .press(.up), screenshot: true), Step(id: "b", action: .press(.down), screenshot: true)]
        try store.save(t)
        let a = try store.stepImageURL(bundleId: bundle, testId: t.id, stepId: "a")
        let b = try store.stepImageURL(bundleId: bundle, testId: t.id, stepId: "b")
        try FileManager.default.createDirectory(at: a.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: a)
        try Data([2]).write(to: b)
        t.steps = [t.steps[1]]
        try store.save(t)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
    }

    func testRejectsPathLikeIds() {
        XCTAssertThrowsError(try store.load(bundleId: "../x", id: "t-00000000")) {
            XCTAssertEqual($0 as? TestStoreError, .invalidId)
        }
        XCTAssertThrowsError(try store.load(bundleId: bundle, id: "../../etc")) {
            XCTAssertEqual($0 as? TestStoreError, .invalidId)
        }
    }

    private func assertInvalid(_ body: @autoclosure () throws -> Any, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? TestStoreError, .invalidId, line: line) }
    }

    func testRejectsPathLikeIdsOnOtherOperations() throws {
        var t = try make()
        t.id = "../x"
        assertInvalid(try store.save(t))
        t.id = "t-00000000"
        t.bundleId = "../x"
        assertInvalid(try store.save(t))
        assertInvalid(try store.delete(bundleId: "../x", id: "t-00000000"))
        assertInvalid(try store.delete(bundleId: bundle, id: "../../etc"))
        assertInvalid(try store.create(name: "n", bundleId: "../x", platform: "tvOS", device: "d", osVersion: "1"))
        assertInvalid(try store.stepImageURL(bundleId: bundle, testId: "../../x", stepId: "a"))
        assertInvalid(try store.stepImageURL(bundleId: "../x", testId: "t-00000000", stepId: "a"))
        assertInvalid(try store.stepImageURL(bundleId: bundle, testId: "t-00000000", stepId: "../../foo"))
    }

    func testDeleteRemovesFolder() throws {
        let t = try make()
        let dir = root.appendingPathComponent("tests/\(bundle)/\(t.id)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
        try store.delete(bundleId: bundle, id: t.id)
        XCTAssertThrowsError(try store.load(bundleId: bundle, id: t.id)) {
            XCTAssertEqual($0 as? TestStoreError, .notFound)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }
}

import XCTest
@testable import Host

final class PrefsCodecTests: XCTestCase {
    private func plist(_ d: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }
    private func read(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testEntriesKeepTypesSortedByKey() throws {
        let json = Data(#"{"updateAt":"2026-12-14T10:00:00Z","n":1}"#.utf8)
        let e = try PrefsCodec.entries(fromPlist: plist(["s": "hi", "i": 3, "r": 1.5, "b": true, "j": json,
                                                          "bin": Data([0xff, 0x00]), "a": [1, 2], "ad": [Data([1])]]))
        XCTAssertEqual(e.map(\.key), ["a", "ad", "b", "bin", "i", "j", "r", "s"])
        let by = Dictionary(uniqueKeysWithValues: e.map { ($0.key, $0) })
        XCTAssertEqual(by["i"]?.type, .integer); XCTAssertEqual(by["i"]?.value, "3")
        XCTAssertEqual(by["r"]?.type, .real); XCTAssertEqual(by["r"]?.value, "1.5")
        XCTAssertEqual(by["b"]?.type, .bool); XCTAssertEqual(by["b"]?.value, "true")
        XCTAssertEqual(by["j"]?.type, .data); XCTAssertEqual(by["j"]?.size, json.count)
        XCTAssertEqual(by["j"]?.json, "{\n  \"n\" : 1,\n  \"updateAt\" : \"2026-12-14T10:00:00Z\"\n}")
        XCTAssertEqual(by["j"]?.editable, true)
        XCTAssertNil(by["bin"]?.json); XCTAssertEqual(by["bin"]?.size, 2); XCTAssertEqual(by["bin"]?.editable, false)
        XCTAssertEqual(by["a"]?.type, .array); XCTAssertEqual(by["a"]?.editable, true)
        XCTAssertEqual(by["ad"]?.editable, false)
    }

    func testApplyChangesOnlyStagedKeysAndKeepsTypes() throws {
        let src = try plist(["i": 3, "r": 1.5, "b": true, "j": Data(#"{"n":1}"#.utf8), "keep": Data([0xff])])
        let out = try read(PrefsCodec.apply(PrefChange(set: ["i": "4", "r": "2", "b": "false", "j": "{\"n\": 2}"],
                                                       delete: []), toPlist: src))
        XCTAssertEqual(out["i"] as? Int, 4)
        XCTAssertFalse(CFNumberIsFloatType(out["i"] as! CFNumber))
        XCTAssertTrue(CFNumberIsFloatType(out["r"] as! CFNumber)); XCTAssertEqual(out["r"] as? Double, 2)
        XCTAssertEqual(out["b"] as? Bool, false)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: out["j"] as! Data) as? [String: Int], ["n": 2])
        XCTAssertEqual(out["keep"] as? Data, Data([0xff]))
    }

    func testApplyDeletesAndRefusesBadInput() throws {
        let src = try plist(["i": 3, "bin": Data([0xff]), "j": Data("{}".utf8)])
        XCTAssertNil(try read(PrefsCodec.apply(PrefChange(set: [:], delete: ["i"]), toPlist: src))["i"])
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["i": "12a"], delete: []), toPlist: src))
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["j": "{"], delete: []), toPlist: src))
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["bin": "x"], delete: []), toPlist: src))
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["nope": "x"], delete: []), toPlist: src))
    }

    func testEmptyPlistIsNoEntriesAndAcceptsNoChanges() throws {
        XCTAssertEqual(try PrefsCodec.entries(fromPlist: Data()), [])
        XCTAssertEqual(try read(PrefsCodec.apply(PrefChange(set: [:], delete: []), toPlist: Data())).count, 0)
    }

    func testApplyKeepsDateAndStringAndChecksJSONKind() throws {
        let src = try plist(["d": Date(timeIntervalSince1970: 0), "s": "a", "arr": [1], "dict": ["k": 1], "keep": Date(timeIntervalSince1970: 5)])
        let out = try read(PrefsCodec.apply(PrefChange(set: ["d": "2026-12-14T10:00:00Z", "s": "b", "arr": "[2,3]", "dict": "{\"k\":2}"],
                                                       delete: []), toPlist: src))
        XCTAssertEqual(out["d"] as? Date, ISO8601DateFormatter().date(from: "2026-12-14T10:00:00Z"))
        XCTAssertEqual(out["s"] as? String, "b")
        XCTAssertEqual(out["arr"] as? [Int], [2, 3])
        XCTAssertEqual(out["dict"] as? [String: Int], ["k": 2])
        XCTAssertEqual(out["keep"] as? Date, Date(timeIntervalSince1970: 5))
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["arr": "{}"], delete: []), toPlist: src))
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["dict": "[]"], delete: []), toPlist: src))
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["d": "yesterday"], delete: []), toPlist: src))
    }

    func testNullNonFiniteAndHugeIntegersAreRefusedCleanly() throws {
        let src = try plist(["arr": [1], "dict": ["k": 1], "nan": [Double.nan], "i": 1])
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["arr": "[null]"], delete: []), toPlist: src)) {
            XCTAssertTrue($0 is PrefsError)
        }
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["dict": "{\"a\":null}"], delete: []), toPlist: src)) {
            XCTAssertTrue($0 is PrefsError)
        }
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["i": "99999999999999999999"], delete: []), toPlist: src)) {
            XCTAssertEqual("\($0)", "i is too large")
        }
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["nan": "[1]"], delete: []), toPlist: src))
        let e = try PrefsCodec.entries(fromPlist: src).first { $0.key == "nan" }
        XCTAssertEqual(e?.editable, false)
        XCTAssertTrue(e?.json?.contains("nan") == true)
    }

    func testReadOnlyContainerShowsDisplayJSON() throws {
        let src = try plist(["c": ["when": Date(timeIntervalSince1970: 0), "blob": Data([1, 2]), "n": 1]])
        let e = try PrefsCodec.entries(fromPlist: src).first { $0.key == "c" }
        XCTAssertEqual(e?.editable, false)
        XCTAssertTrue(e?.json?.contains("1970-01-01T00:00:00.000Z") == true, e?.json ?? "nil")
        XCTAssertTrue(e?.json?.contains("<2 bytes>") == true)
        XCTAssertTrue(e?.json?.contains("\"n\" : 1") == true)
    }

    func testJSONIsNotSlashEscapedAndGrammarIsFixed() throws {
        let d = try JSONSerialization.data(withJSONObject: ["u": "https://a.b/c"])
        let src = try plist(["d": d, "arr": [1]])
        let e = try PrefsCodec.entries(fromPlist: src).first { $0.key == "d" }
        XCTAssertTrue(e?.json?.contains("https://a.b/c") == true, e?.json ?? "nil")
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["arr": "{}"], delete: []), toPlist: src)) {
            XCTAssertEqual("\($0)", "arr must be a JSON array")
        }
        XCTAssertThrowsError(try PrefsCodec.apply(PrefChange(set: ["d": "5"], delete: []), toPlist: src)) {
            XCTAssertEqual("\($0)", "d must be a JSON array or object")
        }
    }
}

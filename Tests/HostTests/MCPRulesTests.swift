import Shared
import XCTest
@testable import Host

/// "abc123" stands for the secret in every body here.
final class MCPRulesTests: XCTestCase {
    private func assertMasked(_ body: String, _ expected: String, line: UInt = #line) {
        XCTAssertEqual(Masking.body(body), expected, line: line)
    }

    /// For bodies where how much is masked matters less than the secret being gone.
    private func assertNoSecret(_ body: String, line: UInt = #line) {
        let masked = Masking.body(body)
        XCTAssertFalse(masked.contains("abc123"), masked, line: line)
        XCTAssertTrue(masked.contains(Masking.mark), masked, line: line)
    }

    private func assertUnchanged(_ body: String, line: UInt = #line) { assertMasked(body, body, line: line) }

    private func message(_ work: () throws -> String) -> String {
        do { return "no error: " + (try work()) } catch { return (error as? MCPToolError)?.message ?? "\(error)" }
    }

    // MARK: Masking

    func testNames() {
        for name in ["accessToken", "access_token", "X-Api-Key", "api key", "Set-Cookie", "sessionId", "OTP", "Authorization",
                     "PASSWORD", "client.secret", "to\u{200D}ken"] {
            XCTAssertTrue(Masking.hides(name), name)
        }
        for name in ["title", "id", "key", "api", ""] { XCTAssertFalse(Masking.hides(name), name) }
    }

    /// "otp" made by the end of one word and the start of the next, as in "not playable", isn't a code.
    func testOtpAcrossWords() {
        for name in ["notPlayable", "hotPicks", "screenshotPath", "rootPath", "slot_position", "ROOT_PATH", "X-Hot-Picks"] {
            XCTAssertFalse(Masking.hides(name), name)
        }
        for name in ["OTPs", "smsOTPs", "OTPassword", "OtP", "ot_p", "o-t-p", "userOtP", "notPlayableOtp", "screenshotpath", "hotOTP"] {
            XCTAssertTrue(Masking.hides(name), name)
        }
    }

    func testHeaders() {
        XCTAssertEqual(
            Masking.headers(["Authorization": "Bearer abc123", "Location": "https://example.com/?code=1&token=abc123", "Accept": "*/*"]),
            ["Authorization": "[masked]", "Location": "https://example.com/?code=1&token=[masked]", "Accept": "*/*"])
    }

    func testNestedJSON() {
        assertMasked(#"{"id": 12345678901234567890, "user": {"Access_Token": "abc123", "name": "Ann"}, "n": 1.0}"#,
                     #"{"id": 12345678901234567890, "user": {"Access_Token": "[masked]", "name": "Ann"}, "n": 1.0}"#)
        assertMasked(#"[{"session":{"id":"abc123","x":["}"]}},{"otp":123456},{"cookies":["abc123"]},{"token":null}]"#,
                     #"[{"session":"[masked]"},{"otp":"[masked]"},{"cookies":"[masked]"},{"token":"[masked]"}]"#)
        assertMasked(#"{"token":"abc123","token":"abc123"}"#, #"{"token":"[masked]","token":"[masked]"}"#)
        assertMasked(#"{"\u0074oken":"abc123"}"#, #"{"\u0074oken":"[masked]"}"#)
        assertUnchanged(#"{"title":"Late \"night\" \u0e01","time":"10:30","items":[1,-2.5e3,true,null,{}],"tags":["secret","drama"]}"#)
    }

    func testNamedValues() {
        assertMasked(#"[{"name":"Authorization","value":"Bearer abc123"},{"value":"abc123","key":"token"},{"name":"Accept","value":"a"}]"#,
                     #"[{"name":"Authorization","value":"[masked]"},{"value":"[masked]","key":"token"},{"name":"Accept","value":"a"}]"#)
        assertMasked(#"[["Cookie","abc123"],["Accept","a"]]"#, #"[["Cookie","[masked]"],["Accept","a"]]"#)
        assertMasked(#"[["Set-Cookie","abc","abc123"]]"#, #"[["Set-Cookie","[masked]","[masked]"]]"#)
        assertMasked(#"["Cookie: abc123","Accept: a"]"#, #"["Cookie: [masked]","Accept: a"]"#)
        assertNoSecret(#"[{"value":"abc123","na"#)
        assertUnchanged(#"{"value":[1,"a"],"next":"#)
        assertNoSecret(#"{"name":"token","value":{"a":oops "abc123"}}"#)
        assertNoSecret(#"{"name":"token" "value":"abc123"}"#)
    }

    func testNamedValuesInDeepAndOddJSON() throws {
        func lists(_ n: Int, _ inside: String) -> String { String(repeating: "[", count: n) + inside + String(repeating: "]", count: n) }
        for n in [13, 14, 15, 17, 120, 128, 200] {
            for body in [#"{"deep":\#(lists(n, "1")),"name":"token","value":"abc123"}"#, lists(n, #""Cookie","abc123""#),
                         lists(n, #"{"value":"abc123","name":"token"}"#), lists(n, #"{"value":{"a":["abc123"]},"name":"token"}"#)] {
                assertNoSecret(body)
                let masked = Masking.body(body)
                XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(masked.utf8)), masked)
                assertUnchanged(masked)
            }
        }
        assertUnchanged(lists(100, #"{"title":"One"}"#))
        assertMasked(#"{"a":NaN,"name":"token","value":"abc123"}"#, #"{"a":NaN,"name":"token","value":"[masked]"}"#)
        assertNoSecret(#"{"a":token=abc123,"b":1}"#)
        assertNoSecret(#"{"a":Some({"token":{"b":1,"c":"abc123"}})}"#)
    }

    func testJSONInString() {
        assertMasked(#"{"payload":"{\"token\":\"abc123\",\"id\":1}"}"#, #"{"payload":"{\"token\":\"[masked]\",\"id\":1}"}"#)
        assertMasked(#""{\"token\":\"abc123\"}""#, #""{\"token\":\"[masked]\"}""#)
        assertNoSecret(#"{"a":"{\"b\":\"{\\\"token\\\":\\\"abc123\\\"}\"}"}"#)
        assertNoSecret(#"{"a":"{\"token\":\"abc123"#)
        assertMasked(#"{"next":"https:\/\/example.com\/?token=abc123"}"#, #"{"next":"https://example.com/?token=[masked]"}"#)
        assertMasked(#"{"body":"id=1&token=abc123"}"#, #"{"body":"id=1&token=[masked]"}"#)
    }

    func testURLQuery() {
        for (url, expected) in [
            ("https://example.com/a?id=1&access_token=abc123&q=x%20y", "https://example.com/a?id=1&access_token=[masked]&q=x%20y"),
            ("https://example.com/a?%74oken=abc123", "https://example.com/a?%74oken=[masked]"),
            ("https://example.com/cb#access_token=abc123&state=1", "https://example.com/cb#access_token=[masked]&state=1"),
            ("https://example.com/#/cb?token=abc123", "https://example.com/#/cb?token=[masked]"),
            ("https://example.com/a;jsessionid=abc123/b", "https://example.com/a;jsessionid=[masked]/b"),
            ("https://ann:abc123@example.com/", "https://[masked]@example.com/"),
            ("/a?next=%2Fb%3Ftoken%3Dabc123&id=1", "/a?next=/b?token%3D[masked]&id=1"),
            ("https://auth.example.com:8080/auth/login?id=1", "https://auth.example.com:8080/auth/login?id=1"),
        ] {
            XCTAssertEqual(Masking.url(url), expected)
            XCTAssertEqual(Masking.body(url), expected)
        }
        XCTAssertFalse(Masking.url("https://example.com/?u=" + String(repeating: "https://example.com/?u=", count: 5000) + "&token=abc123")
            .contains("abc123"))
    }

    func testFormBody() {
        assertMasked("user=ann&password=abc123+abc%26&x=1", "user=ann&password=[masked]&x=1")
        assertMasked("user[password]=abc123 abc123&x=1", "user[password]=[masked]&x=1")
        assertNoSecret("data=%7B%22token%22%3A%22abc123%22%7D")
        assertNoSecret("%7B%22token%22%3A%22abc123%22%7D")
        assertMasked("--b\r\nContent-Disposition: form-data; name=\"password\"\r\n\r\nabc123\r\n--b\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n7\r\n--b--",
                     "--b\r\nContent-Disposition: form-data; name=\"password\"\r\n\r\n[masked]\r\n--b\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n7\r\n--b--")
        assertUnchanged("user=ann&x=%20+1")
        assertMasked("password=p&abc123", "password=[masked]&abc123")
    }

    func testAmpersandInsideQuotes() {
        for body in [#"payload={"password":"p&abc123","id":1}"#, #"window.__S__={"a":"b&c","password":"q&abc123"}"#,
                     #"state={"a":"b&c","name":"token","value":"abc123"}"#, #"level=info msg="Cookie: a=1&abc123""#,
                     "--=_b\r\nContent-Disposition: form-data; name=\"token\"\r\n\r\nx&abc123\r\n--=_b--"] {
            assertNoSecret(body)
        }
    }

    func testFormWithApostrophe() {
        assertMasked("comment=It's+great&password=a%26abc123&x=1", "comment=It's+great&password=[masked]&x=1")
        assertMasked("note=It's%20great&password=a%26abc123", "note=It's%20great&password=[masked]")
        for body in ["comment=It's great, thanks&redirect=https%3A%2F%2Fe.com%2F%3Ftoken%3Dabc123", "q='tis&password=x'abc123&id=1",
                     "q='tis&password=a%26abc123", #"q="a"&password=a%26abc123"#] {
            assertNoSecret(body)
        }
        // Single quotes around a value still hold it together.
        for body in ["level=info msg='Cookie: a=1&abc123'", "msg='Cookie:a=1&abc123'", "msg='Cookie:%20a=1&abc123'",
                     "state={'a':'b&c','password':'q&abc123'}", "x='y' token='a&abc123'"] {
            assertNoSecret(body)
        }
    }

    func testEncodedTextInsideText() {
        assertMasked("GET /a?next=%2Fb%3Ftoken%3Dabc123 HTTP/1.1", "GET /a?next=/b?token%3D[masked] HTTP/1.1")
        assertMasked(#"{"links":"see /a?next=%2Fb%3Ftoken%3Dabc123 now"}"#, #"{"links":"see /a?next=/b?token%3D[masked] now"}"#)
        assertMasked(#"<a href="/a?next=%2Fb%3Ftoken%3Dabc123">b</a>"#, #"<a href="/a?next=/b?token%3D[masked]">b</a>"#)
        assertMasked("</a?next=%2Fb%3Ftoken%3Dabc123>; rel=next", "</a?next=/b?token%3D[masked]>; rel=next")
        for body in ["GET /to/https%3A%2F%2Fe.com%3Ftoken%3Dabc123 HTTP/1.1", "see token%3Dabc123 now", "a: token%3Dx:abc123 b",
                     "a=1\nnext=%2F%3Ftoken%3Dabc123", "x token%20id:abc123", "%7B%22token%22:%22a&abc123%22%7D"] {
            assertNoSecret(body)
        }
        assertUnchanged("GET /a%20b?next=%2Fb%3Fid%3D1&x=100% HTTP/1.1")
        // A colon after the address doesn't make it a name.
        for (body, rest) in [("GET /a?next=%2Fb%3Ftoken%3Dabc123: 200 OK", " 200 OK"),
                             (#"{"error":"GET /a?next=%2Fb%3Ftoken%3Dabc123: timeout"}"#, #" timeout"}"#),
                             ("Error (next=%2Fb%3Ftoken%3Dabc123): x", " x"),
                             ("GET /a?next=/b?token%3Dabc123%26at%3D10:30 HTTP/1.1", " HTTP/1.1"),
                             ("GET /a?data=%7B%22token%22%3A%22abc123%22%7D: timeout", " timeout")] {
            assertNoSecret(body)
            XCTAssertTrue(Masking.body(body).hasSuffix(rest), Masking.body(body))
        }
    }

    func testMultipartEndsAtItsBoundary() {
        assertMasked("\r\n--b\r\nContent-Disposition: form-data; name=\"token\"\r\n\r\nabc123\r\n--b--\r\n",
                     "\r\n--b\r\nContent-Disposition: form-data; name=\"token\"\r\n\r\n[masked]\r\n--b--\r\n")

        for name in [#"name="token""#, "name=token", "name*=UTF-8''token", #"filename="\#(String(repeating: "a", count: 300))"; name="token""#] {
            for end in ["\r\n", "\n"] {
                let start = ["--b", "Content-Disposition: form-data; \(name)", "", ""].joined(separator: end)
                let rest = ["", "--b", #"Content-Disposition: form-data; name="id""#, "", "7", "--b--", ""].joined(separator: end)
                assertMasked(start + "x\(end)--abc123\(end)abc123" + rest, start + "[masked]" + rest)
            }
        }
    }

    func testCutJSONIsMasked() {
        let whole = #"{"id":1,"a":{"token":{"v":["abc123","abc123"]},"password":"abc123 \"abc123\"","next":"https://example.com/?otp=abc123"},"z":"{\"otp\":\"abc123\"}"}"#
        for n in 1...whole.count {
            let masked = Masking.body(String(whole.prefix(n)))
            XCTAssertFalse(masked.contains("abc1"), masked)
        }
        assertMasked(#"{"id":1,"token":"abc1"#, #"{"id":1,"token":"[masked]""#)
    }

    func testBrokenJSONIsMasked() {
        for body in [#"{"token" = "abc123"}"#, #"{token: "abc123", "id": 1}"#, #"{'token': 'abc123'}"#, #"{"a": oops, "token": {"b": "abc123"}}"#,
                     #"{"password":"my "abc123" word"}"#, #"["Authorization": "Bearer abc123", "Accept": "a"]"#,
                     #"{"id":1}{"token":"abc123"}"#, ")]}',\n{\"token\":\"abc123\"}", #"cb({"a":"{\"token\":\"abc123\"}"})"#,
                     #"{"token""abc123"}"#, #"{"a":"{\"token\":"abc123\"}"}"#, #"{oops, "to\\":1, "token\\":"abc123"}"#,
                     #""{\"token\":"abc123\"}""#,
                     #"log \"token\":\"abc123\" end"#, String(repeating: "[", count: 100_000) + #"{"token":"abc123"}"#] {
            assertNoSecret(body)
        }
    }

    func testPlainTextTokenPair() {
        assertMasked("login token=abc123 user=ann", "login token=[masked] user=ann")
        assertMasked("GET /a\nCookie: a=\"x\"; b=abc123\nAccept: a", "GET /a\nCookie: [masked]\nAccept: a")
        assertMasked("curl -H 'Authorization: Bearer abc123' -H \"X-Api-Key: abc123\" 'https://example.com/?token=abc123&id=1' -d '{\"otp\":\"abc123\"}'",
                     "curl -H 'Authorization: [masked]' -H \"X-Api-Key: [masked]\" 'https://example.com/?token=[masked]&id=1' -d '{\"otp\":\"[masked]\"}'")
        assertMasked("API key: abc123", "API key: [masked]")
        assertNoSecret("password:\nabc123")
        assertMasked("token = \"abc123\"; id = 1", "token = \"[masked]\"; id = 1")
        assertMasked("GET https://e.com/?token=x'abc123 now", "GET https://e.com/?token=[masked] now")
        assertMasked("x postgres://ann:abc'abc123@h/ y", "x postgres://[masked]@h/ y")
        assertNoSecret(#"{"a":oops,"token/v2":"abc123"}"#)
        assertUnchanged("Session 1: Introduction")
        assertUnchanged("Meet the authors of the show. Rating: 5")
        assertUnchanged("We got punched: hard")
        assertUnchanged("Starts at 10:30, a=b, see https://example.com/auth/x")
    }

    func testMarkup() {
        assertMasked("<a><Token>abc123</Token><id>1</id></a>", "<a><Token>[masked]</Token><id>1</id></a>")
        assertMasked("<r><sessionId/><title>One</title><year>1911</year></r>", "<r><sessionId/><title>One</title><year>1911</year></r>")
        assertMasked("<r><AuthInfo /><id>1</id></r>", "<r><AuthInfo/><id>1</id></r>")
        assertMasked(#"<r><AuthToken xsi:nil="true"/><id>1</id></r>"#, "<r><AuthToken [masked]/><id>1</id></r>")
        assertMasked(#"<r><Auth token="abc123"/><id>1</id></r>"#, "<r><Auth [masked]/><id>1</id></r>")
        assertMasked(#"<Auth value="x/>abc123"/><id>1</id>"#, "<Auth [masked]/><id>1</id>")
        assertMasked("<Auth><b/>abc123</Auth><id>1</id>", "<Auth>[masked]</Auth><id>1</id>")
        assertMasked("<a><token>abc123", "<a><token>[masked]")
        assertUnchanged(#"<div id="auth-page"><p class="a">1 < 2</p></div>"#)
    }

    func testMaskingTwiceChangesNothing() {
        for body in [#"{"token":"abc123","a":"token=abc123"}"#, "a=1&token=abc123", "Cookie: abc123", "<token>abc123</token>"] {
            assertUnchanged(Masking.body(body))
        }
    }

    /// Tools run on threads with a small stack.
    func testDeepBodyFitsTheStack() {
        var body = #"{"token":"abc123","a":"token=abc123"}"#
        for _ in 0..<8 {
            let text = String(decoding: (try? JSONEncoder().encode(body)) ?? Data(), as: UTF8.self)
            body = String(repeating: "[{\"a\":", count: 30) + text + String(repeating: "}]", count: 30)
        }
        let done = expectation(description: "masked")
        let thread = Thread { [body] in
            self.assertNoSecret(body)
            done.fulfill()
        }
        thread.stackSize = 512 << 10
        thread.start()
        wait(for: [done], timeout: 60)
    }

    func testBigBodyIsQuick() {
        let start = Date()
        assertNoSecret("{" + String(repeating: #""value":"a","#, count: 50_000) + #""name":"token","value":"abc123"}"#)
        let row = #"{"id":1,"title":"A title: one","image":"https://example.com/a.jpg?w=100","token":"abc123"},"#
        assertNoSecret("[" + String(repeating: row, count: 3000))
        for part in ["a ", "<a", "a=", "\"", "\\", "token", "[{", "[", "{\"a\":", "<key>", "x=", "Cookie:\n", "%41", "https://", "<token ", "{\"value\":1,", "\"value\":1,", "a=%41", "%41 ", "%41:", "%41\\", "<token/>",
                     "<token </token", "a='%25"] { _ = Masking.body("x " + String(repeating: part, count: 20_000)) }
        _ = Masking.body(String(repeating: "--b\ncontent-disposition: form-data; name=x\n\n1\n", count: 20_000))
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    }

    func testHAR() throws {
        let har = #"""
        {"log":{"version":"1.2","entries":[{"time":5,"request":{"method":"POST","url":"https://example.com/a?token=abc123&id=1",
          "headers":[{"name":"X-Api-Key","value":"abc123"},{"name":"Accept","value":"a"}],
          "queryString":[{"name":"token","value":"abc123"},{"name":"id","value":"1"}],
          "cookies":[{"name":"sid","value":"abc123","path":"/"}],
          "postData":{"mimeType":"application/json","text":"{\"password\":\"abc123\"}","params":[{"name":"otp","value":"abc123"}]}},
         "response":{"status":200,"redirectURL":"/b?token=abc123","cookies":[],"headers":[{"name":"Set-Cookie","value":"abc123"}],
          "content":{"mimeType":"application/json","text":"{\"title\":\"One\",\"accessToken\":\"abc123\"}"}}}]}}
        """#
        let out = try Masking.har(Data(har.utf8))
        XCTAssertFalse(String(decoding: out, as: UTF8.self).contains("abc123"))

        let log = try XCTUnwrap((JSONSerialization.jsonObject(with: out) as? [String: Any])?["log"] as? [String: Any])
        let entries = try XCTUnwrap(log["entries"] as? [[String: Any]])
        let request = try XCTUnwrap(entries[0]["request"] as? [String: Any])
        XCTAssertEqual(request["url"] as? String, "https://example.com/a?token=[masked]&id=1")
        XCTAssertEqual(request["headers"] as? [[String: String]],
                       [["name": "X-Api-Key", "value": "[masked]"], ["name": "Accept", "value": "a"]])
        XCTAssertEqual(request["cookies"] as? [[String: String]], [["name": "sid", "value": "[masked]", "path": "/"]])
        let content = try XCTUnwrap((entries[0]["response"] as? [String: Any])?["content"] as? [String: String])
        XCTAssertEqual(content["text"], #"{"title":"One","accessToken":"[masked]"}"#)

        XCTAssertThrowsError(try Masking.har(Data("oops".utf8)))
        XCTAssertThrowsError(try Masking.har(Data("{}".utf8)))
    }

    // MARK: Codes

    private func code(in answer: String?) throws -> String {
        let answer = try XCTUnwrap(answer)
        return String(try XCTUnwrap(answer.firstMatch(of: #/code "([^"]+)"/#)).1)
    }

    func testCodeOnce() async throws {
        let codes = Confirmations()
        let first = await codes.check(tool: "delete_test", target: "t1", impact: "Deletes 3 steps.", code: nil)
        XCTAssertTrue(try XCTUnwrap(first).contains("Deletes 3 steps."))
        XCTAssertTrue(try XCTUnwrap(first).localizedCaseInsensitiveContains("ask the person first"))
        let code = try code(in: first)
        let allowed = await codes.check(tool: "delete_test", target: "t1", impact: "Deletes 3 steps.", code: code)
        XCTAssertNil(allowed)
        let again = await codes.check(tool: "delete_test", target: "t1", impact: "Deletes 3 steps.", code: code)
        XCTAssertNotEqual(try self.code(in: again), code)
    }

    /// Asking twice must not leave a second code that works after the first one did.
    func testOnlyTheNewestCodeWorks() async throws {
        let codes = Confirmations()
        let old = try code(in: await codes.check(tool: "delete_test", target: "t1", impact: "i", code: nil))
        _ = await codes.check(tool: "delete_test", target: "t1", impact: "i", code: nil)
        let refused = await codes.check(tool: "delete_test", target: "t1", impact: "i", code: old)
        XCTAssertNotNil(refused)
    }

    func testCodeOfAnotherTarget() async throws {
        let codes = Confirmations()
        let code = try code(in: await codes.check(tool: "delete_test", target: "t1", impact: "i", code: nil))
        let otherTarget = await codes.check(tool: "delete_test", target: "t2", impact: "i", code: code)
        XCTAssertNotEqual(try self.code(in: otherTarget), code)
        let otherTool = await codes.check(tool: "accept_screens", target: "t1", impact: "i", code: code)
        XCTAssertNotEqual(try self.code(in: otherTool), code)
    }

    func testCodeAfterChange() async throws {
        let codes = Confirmations()
        let code = try code(in: await codes.check(tool: "delete_test", target: "t1", impact: "Deletes 3 steps.", code: nil))
        let refused = await codes.check(tool: "delete_test", target: "t1", impact: "Deletes 4 steps.", code: code)
        XCTAssertTrue(try XCTUnwrap(refused).contains("Deletes 4 steps."))
        XCTAssertNotEqual(try self.code(in: refused), code)
    }

    func testCodeExpires() async throws {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let codes = Confirmations(now: { clock.now })
        var code = try code(in: await codes.check(tool: "delete_test", target: "t1", impact: "i", code: nil))
        clock.now += 601
        let late = await codes.check(tool: "delete_test", target: "t1", impact: "i", code: code)
        code = try self.code(in: late)
        clock.now += 599
        let inTime = await codes.check(tool: "delete_test", target: "t1", impact: "i", code: code)
        XCTAssertNil(inTime)
    }

    // MARK: JSON paths

    private let body = #"{"data": {"items": [{"title": "One", "n": 1.0}, [7, 8]], "a": {}}, "id": 12345678901234567890}"#

    func testPathGetSet() throws {
        XCTAssertEqual(try JSONPath.get(body, "data.items[0].title"), #""One""#)
        XCTAssertEqual(try JSONPath.get(body, "data.items[1][1]"), "8")
        XCTAssertEqual(try JSONPath.get(body, "data.items[1]"), "[7, 8]")
        XCTAssertEqual(try JSONPath.get(#" [{"\u0061": 5}] "#, "[0].a"), "5")
        XCTAssertEqual(try JSONPath.set(body, "data.items[0].title", to: .string("Two \"2\"/ก")),
                       body.replacingOccurrences(of: #""One""#, with: #""Two \"2\"/ก""#))
        XCTAssertEqual(try JSONPath.set(body, "data.items[1]", to: .object(["b": .bool(true)])),
                       body.replacingOccurrences(of: "[7, 8]", with: #"{"b":true}"#))
        XCTAssertEqual(try JSONPath.set(body, "data.a.new", to: .number(3)), body.replacingOccurrences(of: "{}", with: #"{"new":3}"#))
        XCTAssertEqual(try JSONPath.set(#"{"a": 1 }"#, "b", to: .null), #"{"a": 1 ,"b":null}"#)
    }

    func testBigIntegerSurvivesSet() throws {
        let out = try JSONPath.set(body, "data.items[0].title", to: .string("Two"))
        XCTAssertTrue(out.contains("12345678901234567890") && out.contains("1.0"), out)
        XCTAssertEqual(try JSONPath.get(out, "id"), "12345678901234567890")
    }

    func testSetInOddJSON() throws {
        XCTAssertEqual(try JSONPath.set(#"{"a":1,}"#, "b", to: .number(2)), #"{"a":1,"b":2}"#)
        XCTAssertEqual(try JSONPath.set("\u{FEFF}{\"a\":1}", "a", to: .number(2)), "\u{FEFF}{\"a\":2}")
        for value in [JSONValue.number(9_007_199_254_740_992), .array([.object(["a": .number(-1e17)])])] {
            XCTAssertTrue(message { try JSONPath.set(body, "id", to: value) }.contains("too large"))
        }
        XCTAssertEqual(try JSONPath.set(#"{"a":1}"#, "a", to: .number(9_007_199_254_740_991)), #"{"a":9007199254740991}"#)
    }

    /// Of two fields with one name, Foundation reads one; that is the one a path means.
    func testDuplicateKeyIsTheOneFoundationReads() throws {
        let json = #"{"a":1,"a":2}"#
        let read = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Int])["a"]
        XCTAssertEqual(try JSONPath.get(json, "a"), read.map(String.init))
    }

    func testPathErrorsNameTheKeysThere() {
        XCTAssertEqual(message { try JSONPath.get(body, "data.itms") }, "`data` has no `itms`; it has: items, a")
        XCTAssertEqual(message { try JSONPath.get(body, "nope") }, "the body has no `nope`; it has: data, id")
        XCTAssertEqual(message { try JSONPath.set(body, "nope.title", to: .null) }, "the body has no `nope`; it has: data, id")
        XCTAssertEqual(message { try JSONPath.set(body, "data.items[2]", to: .null) }, "`data.items` has 2 items, so there is no [2]")
        XCTAssertEqual(message { try JSONPath.get(body, "data.items.title") }, "`data.items` is a list, so it has no `title`; use [0] to [1]")
        XCTAssertEqual(message { try JSONPath.get(body, "data[0]") }, "`data` isn't a list; it has: items, a")
        XCTAssertEqual(message { try JSONPath.get(#"{"a\nb":1,"c\u2028d":2}"#, "x") }, "the body has no `x`; it has: a b, c d")
        XCTAssertEqual(message { try JSONPath.get(body, "id.x") }, "`id` is a single value, so it has no `x`")
        XCTAssertEqual(message { try JSONPath.get(#"{"a":1"#, "a") }, "the body isn't valid JSON, so a path can't be used")
        for path in ["", "a..b", "a.", ".a", "a[", "a[x]", "a[-1]", "a[0]b", "a[99999999999999999999]"] {
            XCTAssertTrue(message { try JSONPath.get(#"{"a":[{"b":1}]}"#, path) }.hasPrefix("`\(path)` isn't a path"), path)
        }
    }

    /// `set` works on the real body, so its errors must not show what is masked, and the mask must not get into it.
    func testSetNeitherShowsNorWritesTheMask() {
        XCTAssertFalse(message { try JSONPath.set(#"{"sessions":{"abc123":{}}}"#, "sessions.x.y", to: .null) }.contains("abc123"))
        XCTAssertFalse(message { try JSONPath.set(#"{"a":{"token=abc123":1}}"#, "a.x.y", to: .null) }.contains("abc123"))
        XCTAssertTrue(message { try JSONPath.set(body, "id", to: .array([.string("a [masked]")])) }.contains("[masked]"))
    }

    // MARK: Short answers

    func testShortenThai() {
        XCTAssertEqual(shorten("ที่นี่", limit: 18), "ที่นี่")
        for limit in 9..<18 {
            XCTAssertEqual(shorten("ที่นี่", limit: limit), "ที่\n[cut here: this is the first 9 of 18 bytes]")
        }
        XCTAssertTrue(shorten(String(repeating: "a", count: 20_001)).hasPrefix(String(repeating: "a", count: 20_000) + "\n[cut"))
    }
}

import CryptoKit
import UITest
import XCTest
@testable import Host

final class ReportHTMLTests: XCTestCase {
    private let bundle = "com.example.app"
    private let jpeg = Data([0xFF, 0xD8, 0xFF])

    private func check(_ id: String, _ text: String) -> Check {
        Check(id: id, kind: .textIs, element: StepTarget(label: "Title", frame: Rect(x: 0, y: 0, w: 10, h: 10)), text: text)
    }

    private func step(_ id: String, _ label: String = "Live", checks: [Check] = []) -> Step {
        Step(id: id, action: .press(.select), target: StepTarget(label: label, frame: Rect(x: 0, y: 0, w: 10, h: 10)),
             checks: checks)
    }

    private func change(_ kind: TestChange.Kind, step: Int? = nil, subject: String? = nil, from: String? = nil,
                        to: String? = nil, by: ChangeAuthor = .page, weakens: Bool = false) -> TestChange {
        TestChange(at: 1_766_475_120, by: by, kind: kind, step: step, subject: subject, from: from, to: to, weakens: weakens)
    }

    /// As `ReportModel.test` builds it. 1_766_475_120 is 23 Dec 2025 14:32 in Bangkok.
    private func report(name: String = "Home", status: RunStatus = .passed, steps: [Step] = [], results: [RunStep] = [],
                        launchChecks: [Check] = [], launch: RunLaunch? = nil, error: String? = nil, warning: String? = nil,
                        settings: TestSettings? = nil, mocked: [MockedAnswer] = [], changes: [TestChange] = [],
                        device: String = "Apple TV 4K", version: String? = "4.2 (118)",
                        mayHaveChanged: Bool = false) -> ReportTest {
        let test = UITestCase(id: "t-1", name: name, bundleId: bundle, platform: "tvOS", device: "AppleTV14,1",
                              osVersion: "27.0", createdAt: 1, updatedAt: 1, steps: steps, settings: settings,
                              launchChecks: launchChecks)
        let run = TestRun(id: "r-00000001", testId: "t-1", bundleId: bundle, udid: "SIM-1", device: device, osVersion: "27.0",
                          startedAt: 1_766_475_120, finishedAt: 1_766_475_134, status: status, error: error, steps: results,
                          launch: launch, warning: warning)
        let rows = steps.enumerated().map { i, s in
            ReportTest.Row(number: i + 1, step: s, result: results.first { $0.stepId == s.id })
        }
        let launchFailed = launch?.checks.contains { !$0.passed } ?? false
        return ReportTest(run: run, played: PlayedTest(test: test, mocked: mocked, appVersion: version, changes: changes),
                          mayHaveChanged: mayHaveChanged, changes: changes, weakened: changes.filter(\.weakens).count,
                          checkCount: launchChecks.count + steps.reduce(0) { $0 + $1.checks.count },
                          failedStep: launchFailed ? 0 : rows.first { $0.result?.status == .failed }?.number,
                          screensDiffer: run.summary.screensDiffer, rows: rows)
    }

    private func html(_ tests: [ReportTest], lang: ReportLang = .en,
                      image: ((ReportTest, String, Bool) -> Data?)? = nil) throws -> String {
        let head = ReportHead(title: "Nightly", app: "Example App", madeAt: Date(timeIntervalSince1970: 1_766_480_000),
                              scoutVersion: "0.6.0", timeZone: TimeZone(identifier: "Asia/Bangkok")!)
        let jpeg = jpeg
        var out = ""
        try ReportHTML(head: head, lang: lang, image: image ?? { _, _, _ in jpeg }).write(tests) { out += $0 }
        return out
    }

    private func matches(_ pattern: String, in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
            String(text[Range($0.range(at: $0.numberOfRanges - 1), in: text)!])
        }
    }

    /// The test's line at the top.
    private func line(_ html: String, _ n: Int = 1) throws -> String {
        try XCTUnwrap(matches("<a href=\"#t\(n)\">(.*?)</a>", in: html).first)
    }

    private func assertOrder(_ parts: [String], in text: String, file: StaticString = #filePath, line: UInt = #line) {
        var from = text.startIndex
        for part in parts {
            guard let found = text.range(of: part, range: from..<text.endIndex) else {
                return XCTFail("\(part) is missing or out of order", file: file, line: line)
            }
            from = found.upperBound
        }
    }

    private func full() -> ReportTest {
        report(status: .failed, steps: [step("a", checks: [check("c-1", "Watch Now")]), step("b")],
               results: [RunStep(stepId: "a", status: .passed, durationMs: 1200,
                                 checks: [CheckResult(checkId: "c-1", passed: true, expected: "\"Watch Now\"", actual: "\"Watch Now\"")],
                                 screen: ScreenResult(status: .differs, diffPercent: 1.234)),
                         RunStep(stepId: "b", status: .failed, error: "Focus didn't reach the element")],
               launch: RunLaunch(screenshot: true), mocked: [MockedAnswer(endpoint: "GET api.example.com/channels", statuses: [500])],
               changes: [change(.checkRemoved, step: 1, from: "Text is \"Buy\"", weakens: true)])
    }

    func testIsSelfContained() throws {
        let page = try html([full()])
        let links = try matches("\\b(?:src|href)=\"([^\"]*)\"", in: page)
        XCTAssertFalse(links.isEmpty)
        for link in links { XCTAssertTrue(link.hasPrefix("data:") || link.hasPrefix("#"), link) }
        XCTAssertEqual(page.components(separatedBy: "src=").count + page.components(separatedBy: "href=").count - 2, links.count)
        XCTAssertFalse(page.contains("url("))
        XCTAssertFalse(page.contains("@import"))
        XCTAssertEqual(page.components(separatedBy: "<script").count, 2)
        let script = try XCTUnwrap(matches("<script>(.*?)</script>", in: page).first)
        let hash = Data(SHA256.hash(data: Data(script.utf8))).base64EncodedString()
        XCTAssertTrue(page.contains("""
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'sha256-\(hash)'">
        """))
    }

    func testEscapesAppText() throws {
        for bad in ["<script>alert(1)</script>", "\"><img src=x>"] {
            let page = try html([report(
                name: bad, status: .failed, steps: [step("a", bad, checks: [check("c-1", bad)])],
                results: [RunStep(stepId: "a", status: .failed, error: bad, expected: bad, actual: bad,
                                  requests: [RunRequest(method: bad, host: bad, path: bad, op: bad, error: bad)], events: [bad],
                                  checks: [CheckResult(checkId: "c-1", passed: false, expected: bad, actual: bad)],
                                  playerEvents: [PlayerEvent(ts: 1, player: 1, main: true, kind: .load, name: bad)])],
                error: bad, warning: bad, mocked: [MockedAnswer(endpoint: bad, statuses: [200])],
                changes: [change(.mockOn, subject: bad), change(.checkChanged, step: 1, from: bad, to: bad)],
                device: bad, version: bad)])
            XCTAssertFalse(page.contains(bad))
            let escaped = ReportHTML.escape(bad)
            XCTAssertGreaterThan(page.components(separatedBy: escaped).count, 18)
            XCTAssertEqual(page.components(separatedBy: "<script").count, 2)
        }
        XCTAssertEqual(ReportHTML.escape("<a b=\"c\">'&amp;"), "&lt;a b=&quot;c&quot;&gt;&#39;&amp;amp;")
    }

    func testLeavesOutQueries() throws {
        let q = "?token=s3cret", url = "https://cdn.example.com/live.m3u8?token=s3cret#s3cret"
        let page = try html([report(
            status: .failed,
            steps: [step("a", checks: [Check(id: "c-1", kind: .apiCalled, api: "/channels" + q)])],
            results: [RunStep(stepId: "a", status: .failed, error: "Couldn't load \(url)", expected: url, actual: "GET /a\(q), GET /b\(q)&x=1",
                              requests: [RunRequest(method: "GET", host: "api.example.com", path: "/channels" + q, error: "No answer from \(url)")],
                              checks: [CheckResult(checkId: "c-1", passed: false, expected: "/channels" + q,
                                                   actual: "GET /home\(q) 500, GET /user#s3cret")],
                              playerEvents: [PlayerEvent(ts: 1, player: 1, main: true, kind: .error, message: "Failed: \(url)")])],
            error: "Failed at \(url)", warning: "See \(url)",
            settings: TestSettings(player: PlayerSettings(video: .url, url: "https://me:s3cret@cdn.example.com/own.m3u8" + q)),
            mocked: [MockedAnswer(endpoint: "GET api.example.com/mocked" + q, statuses: [500])],
            changes: [change(.mockOn, subject: "GET api.example.com/on" + q),
                      change(.ignoreAdded, subject: "token=s3cret"),
                      change(.checkChanged, step: 1, from: "Calls API /old" + q, to: "Calls API /new" + q),
                      change(.videoChanged, from: "app", to: "url " + url)])])
        XCTAssertFalse(page.contains("s3cret"))
        for kept in ["/channels", "https://cdn.example.com/live.m3u8", "https://cdn.example.com/own.m3u8",
                     "GET api.example.com/mocked → 500", "GET api.example.com/on", "Calls API /old", "Calls API /new",
                     "GET /a, GET /b", "GET /home 500, GET /user"] {
            XCTAssertTrue(page.contains(kept), kept)
        }
    }

    func testCutsOnlyQueries() {
        for plain in ["Are you sure?", "Are you sure? Yes/No", "Play/Pause?", "\"TV/Radio?\"", "Channel #1", "#live-button",
                      "Really?Yes", "screen (name=home)", "ดูต่อ/เริ่มใหม่?"] {
            XCTAssertEqual(ReportHTML.cut(plain), plain)
        }
        XCTAssertEqual(ReportHTML.cut("Text is \"https://example.com/a?b=c\""), "Text is \"https://example.com/a\"")
        XCTAssertEqual(ReportHTML.cut("opened (url=https://example.com/a?b=c&d=e)"), "opened (url=https://example.com/a)")
        XCTAssertEqual(ReportHTML.cut("https://example.com?abc and more"), "https://example.com and more")
        XCTAssertEqual(ReportHTML.cut("/search?q=two words&token=abc"), "/search")
        XCTAssertEqual(ReportHTML.cut("/search?f={\"id\":1}&token=abc"), "/search")
        XCTAssertEqual(ReportHTML.cut("channels?token=abc"), "channels")
    }

    func testCutsWhatIdentifiesTheUser() {
        XCTAssertEqual(ReportHTML.cut("No answer from https://me:s3cret@example.com/a, retry"), "No answer from https://example.com/a, retry")
        XCTAssertEqual(ReportHTML.cut("(https://me@example.com)"), "(https://example.com)")
        XCTAssertEqual(ReportHTML.cut("https://me:p@s3cret@example.com/a"), "https://example.com/a")
        XCTAssertEqual(ReportHTML.cut("https://me:p#s3cret@example.com/a?b=c"), "https://example.com/a")
        for plain in ["Write to me@example.com", "https://example.com:8443/@me", "https://example.com/users/me@example.com"] {
            XCTAssertEqual(ReportHTML.cut(plain), plain)
        }
    }

    func testCutsFragmentsThatLookLikeAQuery() {
        XCTAssertEqual(ReportHTML.cut("home#access_token=s3cret"), "home")
        XCTAssertEqual(ReportHTML.cut("Opened x.example.com#access_token=s3cret now"), "Opened x.example.com now")
        for plain in ["Channel #5", "Top#5", "Shows #live-button"] { XCTAssertEqual(ReportHTML.cut(plain), plain) }
    }

    func testCutsQueriesWithSpacesAndQuestionMarks() {
        XCTAssertEqual(ReportHTML.cut("/a?a=b c?d&token=s3cret"), "/a")
        XCTAssertEqual(ReportHTML.cut("/a?a=b c/d&token=s3cret"), "/a")
        XCTAssertFalse(ReportHTML.cut("/a?a=b c/d?\"&token=s3cret").contains("s3cret"))
        XCTAssertEqual(ReportHTML.cut("GET /a?x=1, GET /b?y=1&z=2, GET home?x=1&y=2"), "GET /a, GET /b, GET home")
        XCTAssertEqual(ReportHTML.cut("Rock & Roll, Q&A"), "Rock & Roll, Q&A")
    }

    /// The text comes from the app, so it may be anything.
    func testLongTextIsShortenedAndCutFast() {
        for part in ["/?", ").", "x&", " a?b&", "/a?b=c d&", "://a:b", "a/", "/a?b c/d&"] {
            let start = Date()
            let cut = ReportHTML.cut("/a?" + String(repeating: part, count: 10_000) + "x")
            XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, part)
            XCTAssertLessThan(cut.count, 2100, part)
            XCTAssertTrue(cut.hasSuffix("…"), part)
        }
        let long = String(repeating: "ก", count: 1990)
        XCTAssertEqual(ReportHTML.cut(long), long)
        // Shortened before the `@` that shows it is a password.
        XCTAssertEqual(ReportHTML.cut(long + "https://me:s3cret@example.com"), long + "https://…")
    }

    func testEventNames() throws {
        let page = try html([report(steps: [step("a")],
                                    results: [RunStep(stepId: "a", status: .passed, events: ["screen_view", "select_content"])])])
        assertOrder(["Firebase events", "screen_view", "select_content"], in: page)
    }

    func testFailedStepIsOpen() throws {
        let c = check("c-1", "Live")
        func page(_ status: StepStatus, passed: Bool) throws -> String {
            try html([report(steps: [step("a", checks: [c])], results: [
                RunStep(stepId: "a", status: status, error: status == .failed ? "Too late" : nil,
                        checks: [CheckResult(checkId: "c-1", passed: passed, expected: "Live", actual: "Live")])])])
        }
        XCTAssertTrue(try page(.failed, passed: true).contains("<details open"))
        XCTAssertTrue(try page(.passed, passed: false).contains("<details open"))
        let closed = try page(.passed, passed: true)
        XCTAssertFalse(closed.contains("<details open"))
        XCTAssertTrue(closed.contains("<details"))
    }

    func testFailedOpeningScreenIsOpen() throws {
        let page = try html([report(
            status: .failed, launchChecks: [check("c-1", "Welcome")],
            launch: RunLaunch(checks: [CheckResult(checkId: "c-1", passed: false, expected: "\"Welcome\"", actual: "\"Hello\"")]))])
        XCTAssertTrue(page.contains("<details open"))
        XCTAssertTrue(try line(page).contains("opening screen"))
        assertOrder(["Opening screen", "Failed", "&quot;Hello&quot;"], in: page)
    }

    func testChecks() throws {
        let page = try html([report(
            status: .failed, steps: [step("a", checks: [check("c-1", "Try again"), check("c-2", "Back")])],
            results: [RunStep(stepId: "a", status: .failed, error: "A check failed", checks: [
                CheckResult(checkId: "c-1", passed: false, expected: "\"Try again\"", actual: "\"Something went wrong\"")])])])
        assertOrder(["Failed", "Text is &quot;Try again&quot;", "Expected", "&quot;Try again&quot;", "Found",
                     "&quot;Something went wrong&quot;", "Not judged", "Text is &quot;Back&quot;"], in: page)
    }

    /// An old run is shown with today's test, which may have lost the check that failed.
    func testResultOfARemovedCheck() throws {
        let page = try html([report(status: .failed, steps: [step("a")], results: [
            RunStep(stepId: "a", status: .failed, checks: [
                CheckResult(checkId: "c-9", passed: false, expected: "\"Buy\"", actual: "\"Sold out\"")])], mayHaveChanged: true)])
        assertOrder(["A check no longer in the test", "&quot;Buy&quot;", "&quot;Sold out&quot;"], in: page)
    }

    func testStoppedRun() throws {
        let page = try html([report(status: .stopped, steps: ["a", "b", "c", "d", "e"].map { step($0) }, results: [
            RunStep(stepId: "a", status: .passed), RunStep(stepId: "b", status: .skipped, startedAt: 2),
            RunStep(stepId: "c", status: .skipped), RunStep(stepId: "d", status: .pending)])])
        XCTAssertEqual(page.components(separatedBy: "Not played").count - 1, 3)
        XCTAssertEqual(page.components(separatedBy: "<img").count - 1, 2)
        XCTAssertTrue(try line(page).contains("Stopped"))
    }

    func testMissingImage() throws {
        let page = try html([full()], image: { _, _, _ in nil })
        XCTAssertFalse(page.contains("<img"))
        XCTAssertTrue(page.contains("No image"))
        assertOrder(["Opening screen", "Select", "Text is &quot;Watch Now&quot;", "Focus didn&#39;t reach the element"], in: page)
    }

    func testImages() throws {
        var asked: [String] = []
        let page = try html([full()], image: { test, id, overlay in
            asked.append("\(test.run.id) \(id) \(overlay)")
            return Data([1, 2, 3])
        })
        XCTAssertEqual(asked, ["r-00000001 launch false", "r-00000001 a false", "r-00000001 a true", "r-00000001 b false"])
        XCTAssertTrue(page.contains("src=\"data:image/jpeg;base64,AQID\""))
        XCTAssertTrue(page.contains("alt=\"Step 1: Press Select on &quot;Live&quot;\""))
    }

    func testStepsThatNeverSettled() throws {
        func page(_ lang: ReportLang) throws -> String {
            try html([report(steps: ["a", "b", "c", "d", "e"].map { step($0) }, results: [
                RunStep(stepId: "a", status: .passed, settled: false, settleReason: .appBusy),
                RunStep(stepId: "b", status: .passed, settled: false, settleReason: .screenMoving),
                RunStep(stepId: "c", status: .passed, settled: false),
                RunStep(stepId: "d", status: .passed),
                // As on the page: a failed step says why it failed.
                RunStep(stepId: "e", status: .failed, settled: false, settleReason: .appBusy)],
                launch: RunLaunch(settled: false, settleReason: .appBusy))], lang: lang)
        }
        func headings(_ page: String) throws -> [String] { try matches("<h4>(.*?)</h4>", in: page) }
        let en = try page(.en)
        let expected = ["Not settled: app still busy", "Not settled: app still busy", "Not settled: screen kept moving", "Not settled"]
        let heads = try headings(en)
        for (head, text) in zip(heads, expected) { XCTAssertTrue(head.contains("<span class=\"pill warn\">\(text)</span>"), text) }
        for head in heads.suffix(2) { XCTAssertFalse(head.contains("Not settled")) }
        XCTAssertTrue(try line(en).contains("4 screens did not settle"))
        XCTAssertTrue(try headings(page(.th))[2].contains("ยังไม่นิ่ง: หน้าจอยังขยับอยู่"))
        XCTAssertFalse(try line(html([full()])).contains("settle"))
    }

    func testCallsTheMocksDidNotAnswer() throws {
        let missed = RunRequest(method: "GET", host: "api.example.com", path: "/missed?token=s3cret", status: 404)
        let op = RunRequest(method: "POST", host: "api.example.com", path: "/graphql", op: "HomeQuery", error: "Timed out")
        let test = report(steps: [step("a")], results: [RunStep(stepId: "a", status: .passed, events: ["seen"], dataMisses: [missed, op])],
                          launch: RunLaunch(dataMisses: [missed]))
        let page = try html([test])
        XCTAssertFalse(page.contains("s3cret"))
        assertOrder(["Opening screen", "Not in the recorded data, and the real call failed", "api.example.com/missed",
                     "Press Select", "Not in the recorded data, and the real call failed", "GET", "api.example.com/missed", "POST",
                     "api.example.com/graphql", "HomeQuery", "<details"], in: page)
        XCTAssertTrue(try line(page).contains("3 calls missing from the recorded data"))
        XCTAssertTrue(try html([test], lang: .th).contains("ไม่มีในข้อมูลที่บันทึกไว้ และเรียกจริงไม่สำเร็จ"))
        XCTAssertFalse(try line(html([full()])).contains("recorded data"))
    }

    func testPictureFromAnotherMoment() throws {
        let caption = "A screen from another moment of this run, not what this press led to"
        let skipped = ScreenResult(status: .skipped, skip: .notPlayed)
        func page(_ status: StepStatus, copied: Bool, image: Data? = Data([1])) throws -> String {
            try html([report(steps: [step("a")], results: [
                RunStep(stepId: "a", status: status, screenshot: true, frameCopied: copied, screen: skipped)])], image: { _, _, _ in image })
        }
        for status in [StepStatus.passed, .failed] {
            let copied = try page(status, copied: true)
            assertOrder(["<img", caption, "Screen not compared: the picture is from another moment of this run"], in: copied)
            XCTAssertFalse(copied.contains("no picture from this run"))
        }
        XCTAssertFalse(try page(.passed, copied: false).contains(caption))
        XCTAssertFalse(try page(.passed, copied: true, image: nil).contains(caption))
    }

    func testDifferingScreenOnTheRealApi() throws {
        let note = "This step used the real API; its data may have changed"
        func page(_ screen: ScreenResult, _ lang: ReportLang = .en) throws -> String {
            try html([report(steps: [step("a")], results: [RunStep(stepId: "a", status: .passed, screen: screen)])], lang: lang)
        }
        XCTAssertTrue(try page(ScreenResult(status: .differs, diffPercent: 1, realApi: true)).contains(note))
        XCTAssertTrue(try page(ScreenResult(status: .differs, realApi: true), .th).contains("step นี้ใช้ API จริง ข้อมูลอาจเปลี่ยนเอง"))
        XCTAssertFalse(try page(ScreenResult(status: .differs, diffPercent: 1)).contains(note))
        XCTAssertFalse(try page(ScreenResult(status: .match, realApi: true)).contains(note))
    }

    /// Images of a whole report would not fit in memory.
    func testWritesStepByStep() throws {
        let head = ReportHead(title: "", app: "", madeAt: Date(), scoutVersion: "", timeZone: .current)
        var pieces: [Set<String>] = []
        try ReportHTML(head: head, lang: .en, image: { _, id, _ in Data("<\(id)>".utf8) }).write([full(), full()]) { piece in
            let ids = ["launch", "a", "b"].filter { piece.contains(Data("<\($0)>".utf8).base64EncodedString()) }
            if !ids.isEmpty { pieces.append(Set(ids)) }
        }
        XCTAssertEqual(pieces, [["launch"], ["a"], ["b"], ["launch"], ["a"], ["b"]])
    }

    func testScreenComparison() throws {
        func page(_ screen: ScreenResult) throws -> (String, overlays: Int) {
            var overlays = 0
            let page = try html([report(steps: [step("a")], results: [RunStep(stepId: "a", status: .passed, screen: screen)])],
                                image: { _, _, overlay in overlays += overlay ? 1 : 0; return Data([1]) })
            return (page, overlays)
        }
        let match = try page(ScreenResult(status: .match))
        XCTAssertTrue(match.0.contains("Screen matches the baseline"))
        XCTAssertEqual(match.overlays, 0)

        let differs = try page(ScreenResult(status: .differs, diffPercent: 1.234))
        XCTAssertTrue(differs.0.contains("Screen differs from the baseline: 1.23% of the picture"))
        XCTAssertEqual(differs.overlays, 1)
        XCTAssertTrue(try line(differs.0).contains("1 screen differs"))
        XCTAssertTrue(try page(ScreenResult(status: .differs, diffPercent: 0.0021)).0.contains("0.0021%"))

        // Images of different sizes cannot be laid over each other.
        let size = try page(ScreenResult(status: .differs, sizeMismatch: true))
        XCTAssertTrue(size.0.contains("different screen size"))
        XCTAssertEqual(size.overlays, 0)

        let reasons: [(ScreenSkipReason, String)] = [
            (.editedData, "data was edited"), (.renamed, "a text check changes it"),
            (.notPlayed, "no picture from this run"), (.video, "the video fills the screen")]
        for (reason, text) in reasons {
            XCTAssertTrue(try page(ScreenResult(status: .skipped, skip: reason)).0.contains("Screen not compared: \(text)"))
        }
        XCTAssertTrue(try page(ScreenResult(status: .noBaseline)).0.contains("Screen not compared: no baseline"))
        XCTAssertTrue(try page(ScreenResult(status: .newBaseline)).0.contains("new baseline"))
    }

    func testMarkedChanges() throws {
        let page = try html([report(steps: [step("a")], changes: [
            change(.mockOn, subject: "GET api.example.com/plain"),
            change(.checkRemoved, step: 1, from: "Text is \"Buy\"", by: .ai, weakens: true),
            change(.settingChanged, subject: "stepTimeout", from: "10", to: "30", weakens: true)])])
        XCTAssertTrue(try line(page).contains("2 changes can hide a failure"))
        assertOrder(["Changes since the recording", "Check removed", "Text is &quot;Buy&quot;", "23 Dec 2025 14:32", "AI",
                     "Wait for the screen to settle per step", "10 s", "30 s", "page", "GET api.example.com/plain"], in: page)
        XCTAssertFalse(page.contains("stepTimeout"))
    }

    func testOneChangeSingular() throws {
        let page = try html([report(changes: [change(.stepDeleted, step: 3, weakens: true)])])
        XCTAssertTrue(try line(page).contains("1 change can hide a failure"))
    }

    func testEveryChangeHasItsText() throws {
        let kinds: [(TestChange.Kind, String)] = [
            (.checkAdded, "Check added"), (.checkChanged, "Check changed"), (.checkRemoved, "Check removed"),
            (.stepDeleted, "Step deleted"), (.rerecorded, "Recorded again from here"), (.mockOn, "Mock turned on"),
            (.mockOff, "Mock turned off"), (.answerEdited, "Mocked answer edited"), (.answerRemoved, "Mocked answer removed"),
            (.videoChanged, "Video changed"), (.settingChanged, "Setting changed"), (.ignoreAdded, "Ignored address added"),
            (.ignoreRemoved, "Ignored address removed"), (.screenAccepted, "Screen accepted as the new baseline")]
        for (kind, text) in kinds {
            XCTAssertTrue(try html([report(changes: [change(kind, step: 0)])]).contains(text), text)
        }
        let page = try html([report(changes: [
            change(.answerEdited, subject: "GET a", from: "200", to: "200"),
            change(.settingChanged, subject: "screenMaxDiffPercent", from: "0.1", to: "5"),
            change(.settingChanged, subject: "dataExcludeHosts", from: "", to: "login."),
            change(.videoChanged, from: "app", to: "scout, HTTP 500 every load")])])
        assertOrder(["GET a", "status 200", "0.1% → 5%", "defaults → login.", "App&#39;s own video → SCOUT test video, HTTP 500 every load"], in: page)
    }

    func testSettingNamesInBothLanguages() throws {
        for key in ["stepTimeout", "launchTimeout", "focusRecheck", "screenMaxDiffPercent", "screenMinSpotPercent", "quiet",
                    "selectGap", "stableFor", "idleHorizon", "dataExcludeHosts", "volatileParams"] {
            for lang in [ReportLang.en, .th] {
                let page = try html([report(changes: [change(.settingChanged, subject: key, from: "1", to: "2")])], lang: lang)
                XCTAssertFalse(page.contains(key), "\(key) \(lang)")
            }
        }
    }

    func testSetup() throws {
        let fail = PlayerSettings.Fail(status: 503, loads: 2)
        let page = try html([report(settings: TestSettings(player: PlayerSettings(video: .scout, fail: fail)),
                                    mocked: [MockedAnswer(endpoint: "GET api.example.com/channels", statuses: [200, 500])])])
        assertOrder(["GET api.example.com/channels → 200, 500", "SCOUT test video", "HTTP 503 for the first 2 loads"], in: page)
        XCTAssertFalse(try html([report()]).contains("Set up"))
    }

    func testNoChecksLine() throws {
        let text = "no checks: only that the steps could be played"
        XCTAssertTrue(try line(html([report(steps: [step("a")])])).contains(text))
        XCTAssertFalse(try line(html([report(steps: [step("a", checks: [check("c-1", "Live")])])])).contains(text))
    }

    func testMayHaveChangedLine() throws {
        XCTAssertTrue(try html([report(mayHaveChanged: true)]).contains("may have changed since"))
        XCTAssertFalse(try html([report()]).contains("may have changed since"))
    }

    /// The step that failed was deleted from the test after an old run.
    func testFailedStepNoLongerInTheTest() throws {
        let page = try html([report(status: .failed, steps: [step("a")], results: [
            RunStep(stepId: "gone", status: .failed, error: "Focus was lost", screen: ScreenResult(status: .differs)),
            RunStep(stepId: "gone2", status: .passed, screen: ScreenResult(status: .differs))], mayHaveChanged: true)])
        let top = try line(page)
        XCTAssertTrue(top.contains("at a step no longer in the test"))
        XCTAssertTrue(top.contains("2 screens differ"))
        XCTAssertTrue(page.contains("Focus was lost"))
    }

    func testTopLines() throws {
        let page = try html([
            report(name: "Good", steps: [step("a"), step("b")]),
            report(name: "Bad", status: .failed, steps: [step("a"), step("b")],
                   results: [RunStep(stepId: "a", status: .passed), RunStep(stepId: "b", status: .failed)])])
        assertOrder(["Nightly", "Example App 4.2 (118)", "Apple TV 4K, tvOS 27.0", "23 Dec 2025 14:32",
                     "2 tests: 1 passed, 1 failed"], in: page)
        let bad = try line(page, 1), good = try line(page, 2)
        for part in ["Failed", "Bad", "step 2", "14 s"] { XCTAssertTrue(bad.contains(part), part) }
        for part in ["Passed", "Good", "2 steps", "14 s"] { XCTAssertTrue(good.contains(part), part) }
        XCTAssertEqual(page.components(separatedBy: "Apple TV 4K").count, 2)
        assertOrder(["id=\"t1\"", "Bad", "id=\"t2\"", "Good", "SCOUT 0.6.0"], in: page)
    }

    func testDifferentDevices() throws {
        let page = try html([report(name: "One"), report(name: "Two", device: "Apple TV", version: "4.3 (120)")])
        assertOrder(["id=\"t1\"", "Apple TV 4K, tvOS 27.0", "4.2 (118)", "id=\"t2\"", "Apple TV, tvOS 27.0", "4.3 (120)"], in: page)
        XCTAssertEqual(page.components(separatedBy: "4.2 (118)").count, 2)
    }

    func testPlayerAndCalls() throws {
        let state = PlayerState(status: .playing, position: 22, duration: 3723, rate: 1, muted: false,
                                audio: PlayerOption(name: "English"), audioOptions: [PlayerOption(name: "English")],
                                subtitleOptions: [PlayerOption(name: "French")])
        let page = try html([report(steps: [step("a")], results: [RunStep(
            stepId: "a", status: .passed,
            requests: [RunRequest(method: "GET", host: "api.example.com", path: "/channels", status: 500, durationMs: 42, served: true),
                       RunRequest(method: "POST", host: "api.example.com", path: "/graphql", op: "Home", error: "Timed out")],
            player: state,
            playerEvents: [PlayerEvent(ts: 11.5, player: 1, main: true, kind: .jump, from: 10, to: 20),
                           PlayerEvent(ts: 12, player: 1, main: true, kind: .error, domain: "AV", code: -11, http: 503)],
            pressedAt: 10)])])
        assertOrder(["Playing 0:22 / 1:02:03 · Audio English · Subtitles off", "+1.5 s", "Skipped +10 s, 0:10 → 0:20",
                     "+2.0 s", "Error AV -11 · HTTP 503"], in: page)
        assertOrder(["GET", "api.example.com/channels", "500", "42 ms", "Mocked", "POST", "api.example.com/graphql", "Home",
                     "Timed out"], in: page)
    }

    func testThai() throws {
        let page = try html([full()], lang: .th)
        XCTAssertTrue(page.contains("<html lang=\"th\">"))
        for text in ["ไม่ผ่าน", "การแก้ไขหลังบันทึก", "หน้าเปิดแอป", "Text is &quot;Watch Now&quot;", "23 Dec 2025 14:32"] {
            XCTAssertTrue(page.contains(text), text)
        }
        for text in ["Opening screen", "Failed", "Details", "Changes since"] { XCTAssertFalse(page.contains(text), text) }
        XCTAssertTrue(try html([full()]).contains("<html lang=\"en\">"))
    }

    func testWriteErrorIsPassedOn() {
        struct Full: Error {}
        let head = ReportHead(title: "", app: "", madeAt: Date(), scoutVersion: "", timeZone: .current)
        XCTAssertThrowsError(try ReportHTML(head: head, lang: .en, image: { _, _, _ in nil }).write([full()]) { _ in throw Full() })
    }
}

import XCTest
@testable import UITest

final class ModelTests: XCTestCase {
    func testOldTestJSONDecodesWithoutSettings() throws {
        let json = """
        {"schema":1,"id":"t-1","name":"n","bundleId":"b","platform":"tvos","device":"d","osVersion":"26",
         "createdAt":1,"updatedAt":2,"steps":[]}
        """
        let test = try JSONDecoder().decode(UITestCase.self, from: Data(json.utf8))
        XCTAssertNil(test.settings)
    }

    func testOldTestDecodesWithoutLaunchFields() throws {
        let json = """
        {"schema":1,"id":"t-1","name":"n","bundleId":"b","platform":"tvos","device":"d","osVersion":"26",
         "createdAt":1,"updatedAt":2,"steps":[]}
        """
        let test = try JSONDecoder().decode(UITestCase.self, from: Data(json.utf8))
        XCTAssertEqual(test.launchChecks, [])
        XCTAssertFalse(test.launchScreenshot)
    }

    func testOldRunLaunchDecodes() throws {
        let l = try JSONDecoder().decode(RunLaunch.self, from: Data(#"{"requests":[],"events":[],"dataMisses":[]}"#.utf8))
        XCTAssertEqual(l.checks, [])
        XCTAssertFalse(l.screenshot)
        XCTAssertTrue(l.settled)
        XCTAssertNil(l.settleReason)
    }

    func testRunSummaryCounts() {
        let run = TestRun(id: "r-00000000", testId: "t", bundleId: "b", udid: "u", device: "d", osVersion: "26",
                          startedAt: 1, finishedAt: 2, status: .failed, error: nil, steps: [
            RunStep(stepId: "s-1", status: .passed),
            RunStep(stepId: "s-2", status: .passed, settled: false),
            RunStep(stepId: "s-3", status: .failed),
            RunStep(stepId: "s-4", status: .skipped),
        ])
        let s = run.summary
        XCTAssertEqual(s.passed, 2)
        XCTAssertEqual(s.failed, 1)
        XCTAssertEqual(s.unsettled, 1)
        XCTAssertEqual(s.id, "r-00000000")
        XCTAssertEqual(s.status, .failed)
    }

    func testRunSummaryMarksAFailedLaunchCheck() {
        var run = TestRun(id: "r-00000000", testId: "t", bundleId: "b", udid: "u", device: "d", osVersion: "26",
                          startedAt: 1, finishedAt: 2, status: .failed, steps: [RunStep(stepId: "s-1", status: .skipped)])
        XCTAssertFalse(run.summary.launchFailed)
        run.launch = RunLaunch(checks: [CheckResult(checkId: "c-1", passed: true, expected: "", actual: ""),
                                        CheckResult(checkId: "c-2", passed: false, expected: "a", actual: "b")])
        XCTAssertTrue(run.summary.launchFailed)
        XCTAssertEqual(run.summary.failed, 0)
    }

    func testOldRunSummaryDecodesWithoutLaunchFailed() throws {
        let json = #"{"id":"r-1","status":"passed","startedAt":1,"passed":1,"failed":0,"unsettled":0}"#
        XCTAssertFalse(try JSONDecoder().decode(RunSummary.self, from: Data(json.utf8)).launchFailed)
    }

    // MARK: sameElement with changing time text

    private func same(_ a: String, _ b: String) -> Bool {
        let f = Rect(x: 0, y: 0, w: 10, h: 10)
        return StepTarget(label: a, frame: f).sameElement(as: StepTarget(label: b, frame: f))
    }

    func testCountdownLabelsAreSameElement() {
        XCTAssertTrue(same("เหลืออีก 1 ชม. 28 น.", "เหลืออีก 1 ชม. 27 น."))
        XCTAssertTrue(same("2h 5m left", "2h 4m left"))
    }

    func testClockTimesAreSameElement() {
        XCTAssertTrue(same("20:00 - 21:00 ข่าว", "20:05 - 21:00 ข่าว"))
    }

    func testNumbersWithoutTimeUnitStayDifferent() {
        XCTAssertFalse(same("EP 1", "EP 2"))
        XCTAssertFalse(same("ช่อง 3", "ช่อง 7"))
        XCTAssertFalse(same("เหลืออีก 1 ชม. ข่าว", "เหลืออีก 1 ชม. กีฬา"))
    }

    func testOldSettingsDecodeWithDataDefaults() throws {
        let json = #"{"stepTimeout":10,"quiet":0.3,"selectGap":0.3,"launchTimeout":30,"focusRecheck":15,"waitIgnore":[]}"#
        let s = try JSONDecoder().decode(TestSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.mockEndpoints, [])
        XCTAssertTrue(s.dataExcludeHosts.isEmpty)
        XCTAssertTrue(s.volatileParams.isEmpty)
    }

    func testLegacyRecordedDecodesAndIsNotWritten() throws {
        let json = #"{"stepTimeout":10,"quiet":0.3,"selectGap":0.3,"launchTimeout":30,"focusRecheck":15,"waitIgnore":[],"dataMode":"recorded"}"#
        let s = try JSONDecoder().decode(TestSettings.self, from: Data(json.utf8))
        XCTAssertTrue(s.legacyRecorded)
        XCTAssertEqual(s.mockEndpoints, [])
        let out = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        XCTAssertFalse(out.contains("dataMode"))
        XCTAssertFalse(out.contains("legacyRecorded"))
    }

    func testMockEndpointsRoundTrip() throws {
        var s = TestSettings(); s.mockEndpoints = ["gql:getContent"]
        let back = try JSONDecoder().decode(TestSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.mockEndpoints, ["gql:getContent"])
        XCTAssertFalse(back.legacyRecorded)
    }

    func testOldRunDecodesWithoutLaunchOrDiff() throws {
        let json = """
        {"schema":1,"id":"r-00000001","testId":"t-1","bundleId":"b","udid":"u","device":"d","osVersion":"26",
         "startedAt":1,"status":"passed","steps":[{"stepId":"s-1","status":"passed","settled":true,"screenshot":false,
         "requests":[{"method":"GET","host":"api.example.com","path":"/a"}],"events":[]}]}
        """
        let run = try JSONDecoder().decode(TestRun.self, from: Data(json.utf8))
        XCTAssertNil(run.launch)
        XCTAssertNil(run.steps[0].settledAt)
        XCTAssertNil(run.steps[0].api)
        XCTAssertNil(run.steps[0].requests[0].ts)
    }

    func testRunWithLaunchAndDiffRoundTrips() throws {
        var step = RunStep(stepId: "s-1", status: .passed)
        step.settledAt = 4
        step.api = ApiDiff(extra: ["GET api.example.com/x"], missing: [], background: [], cut: true)
        let launch = RunLaunch(requests: [RunRequest(method: "GET", host: "api.example.com", path: "/config", ts: 1)], settledAt: 2)
        let run = TestRun(id: "r-00000001", testId: "t-1", bundleId: "com.example.app", udid: "u", device: "d",
                          osVersion: "26", startedAt: 1, status: .passed, steps: [step], launch: launch)
        let back = try JSONDecoder().decode(TestRun.self, from: JSONEncoder().encode(run))
        XCTAssertEqual(back, run)
    }

    func testOldSettingsDecodeWithoutBackgroundOverrides() throws {
        let json = #"{"stepTimeout":10,"quiet":0.3,"selectGap":0.3,"launchTimeout":30,"focusRecheck":15,"waitIgnore":[]}"#
        let s = try JSONDecoder().decode(TestSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.backgroundOverrides, [:])
        var t = TestSettings(); t.backgroundOverrides = ["gql:Ping": true]
        let back = try JSONDecoder().decode(TestSettings.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back.backgroundOverrides, ["gql:Ping": true])
    }

    func testSettingsWithoutSettleKeysDecodeDefaults() throws {
        let json = #"{"stepTimeout":10,"quiet":0.3,"selectGap":0.3,"launchTimeout":30,"focusRecheck":15,"waitIgnore":[]}"#
        let s = try JSONDecoder().decode(TestSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.stableFor, 0.4)
        XCTAssertEqual(s.idleHorizon, 1.5)
    }

    func testRunStepSettleReasonRoundTripsAndIsOptional() throws {
        let step = RunStep(stepId: "s-1", status: .passed, settled: false, settleReason: .screenMoving)
        XCTAssertEqual(try JSONDecoder().decode(RunStep.self, from: JSONEncoder().encode(step)).settleReason, .screenMoving)
        let old = #"{"stepId":"s1","status":"passed","settled":false,"screenshot":false,"requests":[],"events":[]}"#
        XCTAssertNil(try JSONDecoder().decode(RunStep.self, from: Data(old.utf8)).settleReason)
    }

    func testTargetFollowsTextCheckOnItsLabel() {
        let frame = Rect(x: 0, y: 0, w: 10, h: 10)
        let target = StepTarget(label: "Profile1", frame: frame)
        func text(_ kind: CheckKind, _ label: String, _ to: String?) -> Check {
            Check(id: "c-00000001", kind: kind, element: StepTarget(label: label, frame: frame), text: to)
        }
        XCTAssertEqual(target.renamed(by: [text(.textIs, "Profile1", "Profile2")]).label, "Profile2")
        // Only a check that expects this element's label to read otherwise renames it.
        XCTAssertEqual(target.renamed(by: [text(.textIs, "abc", "Profile2")]).label, "Profile1")
        XCTAssertEqual(target.renamed(by: [text(.textContains, "Profile1", "Profile")]).label, "Profile1")
        XCTAssertEqual(target.renamed(by: [text(.textIs, "Profile1", "")]).label, "Profile1")
        XCTAssertEqual(target.renamed(by: []), target)
        XCTAssertEqual(StepTarget(label: nil, frame: frame).renamed(by: [text(.textIs, "Profile1", "Profile2")]).label, nil)
    }
}

extension ModelTests {
    func testOldRunAndScreenFilesDecode() throws {
        let step = #"{"stepId":"s-1","status":"passed","settled":true,"screenshot":false,"requests":[],"events":[]}"#
        let run = """
        {"schema":1,"id":"r-1","testId":"t-1","bundleId":"b","udid":"u","device":"d","osVersion":"26",
         "startedAt":1,"status":"passed","steps":[\(step)],"launch":{"requests":[],"events":[],"dataMisses":[]}}
        """
        let r = try JSONDecoder().decode(TestRun.self, from: Data(run.utf8))
        XCTAssertNil(r.steps[0].screen)
        XCTAssertFalse(r.steps[0].frameCopied)
        XCTAssertNil(r.steps[0].frameSettled)
        XCTAssertNil(r.launch?.screen)
        XCTAssertNil(r.screenInputs)
        XCTAssertFalse(r.screensPending)
        XCTAssertEqual(r.summary.screensMatch, 0)
        let s = try JSONDecoder().decode(RunSummary.self, from: Data(#"{"id":"r","status":"passed","startedAt":1,"passed":1,"failed":0,"unsettled":0}"#.utf8))
        XCTAssertEqual(s.screensMatch, 0)
        XCTAssertEqual(s.screensDiffer, 0)
        let screen = try JSONDecoder().decode(StepScreen.self, from: Data(#"{"snapshot":null,"focused":null,"requests":[],"events":[]}"#.utf8))
        XCTAssertNil(screen.settled)
        let settings = try JSONDecoder().decode(TestSettings.self, from: Data(#"{"stepTimeout":10,"quiet":0.3,"selectGap":0.3,"launchTimeout":30,"focusRecheck":15,"waitIgnore":[]}"#.utf8))
        XCTAssertEqual(settings.screenMaxDiffPercent, 0.1)
        XCTAssertEqual(settings.screenMinSpotPercent, 0.002)
    }

    func testScreenResultsCountInSummaryAndRoundTrip() throws {
        var step = RunStep(stepId: "s-1", status: .passed)
        step.screen = ScreenResult(status: .differs, diffPercent: 1.5,
                                   spots: [ScreenSpot(x: 0.1, y: 0.2, w: 0.3, h: 0.1, changedPercent: 2, kind: .moved, a: "A", dy: 12)])
        var other = RunStep(stepId: "s-2", status: .passed)
        other.screen = ScreenResult(status: .match)
        let launch = RunLaunch(screen: ScreenResult(status: .match))
        let run = TestRun(id: "r-1", testId: "t", bundleId: "b", udid: "u", device: "d", osVersion: "26",
                          startedAt: 1, status: .passed, steps: [step, other], launch: launch)
        XCTAssertEqual(run.summary.screensMatch, 2)
        XCTAssertEqual(run.summary.screensDiffer, 1)
        let back = try JSONDecoder().decode(TestRun.self, from: JSONEncoder().encode(run))
        XCTAssertEqual(back, run)
    }

    func testScreenSettingsAreValidated() {
        var s = TestSettings()
        XCTAssertNil(s.validationError)
        s.screenMaxDiffPercent = 101
        XCTAssertNotNil(s.validationError)
        s.screenMaxDiffPercent = 0.1
        s.screenMinSpotPercent = -1
        XCTAssertNotNil(s.validationError)
    }

    // MARK: player

    private func decoded<T: Codable>(_ type: T.Type, _ json: String) throws -> (value: T, encoded: String) {
        let value = try JSONDecoder().decode(type, from: Data(json.utf8))
        return (value, String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
    }

    func testOldFilesDecodeWithoutPlayer() throws {
        let settings = String(decoding: try JSONEncoder().encode(TestSettings()), as: UTF8.self)
        let test = try decoded(UITestCase.self, """
        {"schema":1,"id":"t-1","name":"n","bundleId":"b","platform":"tvos","device":"d","osVersion":"26",
         "createdAt":1,"updatedAt":2,"steps":[],"settings":\(settings)}
        """)
        XCTAssertNil(test.value.settings?.player)
        XCTAssertFalse(test.value.usesPlayer)
        let step = #"{"stepId":"a","status":"passed","settled":true,"screenshot":false,"requests":[],"events":[]}"#
        let launch = #"{"requests":[],"events":[],"dataMisses":[]}"#
        let run = try decoded(TestRun.self, """
        {"schema":1,"id":"r-1","testId":"t-1","bundleId":"b","udid":"u","device":"d","osVersion":"26","startedAt":1,
         "status":"passed","steps":[\(step)],"launch":\(launch)}
        """)
        XCTAssertNil(run.value.warning)
        XCTAssertNil(run.value.steps[0].player)
        XCTAssertNil(run.value.launch?.videoRect)
        XCTAssertNil(run.value.steps[0].pressedAt)
        XCTAssertNil(run.value.launch?.launchedAt)
        let screen = try decoded(StepScreen.self, #"{"snapshot":null,"focused":null,"requests":[],"events":[]}"#)
        XCTAssertNil(screen.value.playerEvents)
        for encoded in [test.encoded, run.encoded, screen.encoded] {
            for key in [#""player""#, #""playerEvents""#, #""videoRect""#, #""warning""#, #""pressedAt""#, #""launchedAt""#, #""unjudged""#] {
                XCTAssertFalse(encoded.contains(key), "\(key) in \(encoded)")
            }
        }
    }

    func testPlayerFieldsRoundTrip() throws {
        let rect = PlayerRect(x: 1, y: 2, width: 3, height: 4)
        let state = PlayerState(status: .playing, position: 5, rate: 1, muted: false)
        let events = [PlayerEvent(ts: 1, player: 1, main: true, kind: .load, name: "example.com/a.m3u8")]
        func check<T: Codable & Equatable>(_ value: T, line: UInt = #line) throws {
            XCTAssertEqual(try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)), value, line: line)
        }
        try check(StepScreen(player: state, playerEvents: events, videoRect: rect, launchedAt: 7))
        try check(RunStep(stepId: "a", player: state, playerEvents: events, videoRect: rect, pressedAt: 7))
        try check(RunLaunch(player: state, playerEvents: events, videoRect: rect, launchedAt: 7, unjudged: true))
        try check(TestRun(id: "r", testId: "t", bundleId: "b", udid: "u", device: "d", osVersion: "26",
                          startedAt: 1, status: .passed, steps: [], warning: "w"))
        try check(TestSettings(player: PlayerSettings(video: .url, url: "https://example.com/a.m3u8",
                                                      fail: .init(status: 503, loads: 2))))
    }

    func testPlayerSettingsValidation() {
        func error(_ p: PlayerSettings) -> String? { TestSettings(player: p).validationError }
        for url in ["https://example.com/a.m3u8", "http://127.0.0.1:9000/a.m3u8", "http://localhost/a.m3u8"] {
            XCTAssertNil(error(PlayerSettings(video: .url, url: url)), url)
        }
        for url in ["http://example.com/a.m3u8", "file:///a.m3u8", "https:///a.m3u8", "a.m3u8", "", nil] {
            XCTAssertNotNil(error(PlayerSettings(video: .url, url: url)), url ?? "nil")
        }
        XCTAssertNil(error(PlayerSettings(video: .scout, url: "file:///a.m3u8")))
        for status in [403, 404, 500, 503] {
            XCTAssertNil(error(PlayerSettings(video: .app, fail: .init(status: status))), "\(status)")
        }
        for status in [200, 401, 502] {
            XCTAssertNotNil(error(PlayerSettings(video: .app, fail: .init(status: status))), "\(status)")
        }
        XCTAssertNotNil(error(PlayerSettings(video: .app, fail: .init(status: 404, loads: 0))))
        XCTAssertNil(error(PlayerSettings(video: .app, fail: .init(status: 404, loads: 1))))
    }

    func testPlayerSettingsReplaces() {
        XCTAssertFalse(PlayerSettings(video: .app).replaces)
        XCTAssertTrue(PlayerSettings(video: .scout).replaces)
        XCTAssertTrue(PlayerSettings(video: .app, fail: .init(status: 404)).replaces)
    }
}

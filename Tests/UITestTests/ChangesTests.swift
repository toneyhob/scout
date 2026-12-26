import XCTest
@testable import UITest

final class ChangesTests: XCTestCase {
    // MARK: Fixtures

    private func check(_ id: String = "c-00000001", _ kind: CheckKind = .textIs, text: String? = "Play") -> Check {
        Check(id: id, kind: kind, text: text)
    }

    private func step(_ id: String, _ label: String? = nil, _ checks: [Check] = []) -> Step {
        Step(id: id, action: .press(.select), target: label.map { StepTarget(label: $0, frame: Rect(x: 0, y: 0, w: 1, h: 1)) },
             checks: checks)
    }

    private func test(_ steps: [Step] = [], settings: TestSettings? = nil, launch: [Check] = []) -> UITestCase {
        UITestCase(id: "t", name: "Test", bundleId: "com.example.app", platform: "tvOS", device: "Apple TV",
                   osVersion: "18.0", createdAt: 1, updatedAt: 1, steps: steps, settings: settings, launchChecks: launch)
    }

    private func diff(_ old: UITestCase, _ new: UITestCase) -> [TestChange] {
        TestChanges.diff(from: old, to: new, at: 100, by: .ai)
    }

    private func settingsDiff(_ edit: (inout TestSettings) -> Void, from base: TestSettings = TestSettings()) -> [TestChange] {
        var s = base
        edit(&s)
        return diff(test(settings: base), test(settings: s))
    }

    private func change(_ kind: TestChange.Kind, weakens: Bool, step: Int? = nil, element: String? = nil,
                        subject: String? = nil, from: String? = nil, to: String? = nil) -> TestChange {
        TestChange(at: 100, by: .ai, kind: kind, step: step, element: element, subject: subject, from: from, to: to,
                   weakens: weakens)
    }

    private func edited(_ c: Check, _ edit: (inout Check) -> Void) -> Check {
        var c = c
        edit(&c)
        return c
    }

    /// `loosens` is false from `a` to `b`, and true the other way.
    private func assertStricter(_ a: Check, _ b: Check, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(TestChanges.loosens(a, b), "stricter", file: file, line: line)
        XCTAssertTrue(TestChanges.loosens(b, a), "looser", file: file, line: line)
    }

    private func assertLoosensBothWays(_ a: Check, _ b: Check, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TestChanges.loosens(a, b), file: file, line: line)
        XCTAssertTrue(TestChanges.loosens(b, a), file: file, line: line)
    }

    // MARK: diff, checks and steps

    func testNoDifference() {
        var renamed = test([step("s1", "A", [check()])], settings: TestSettings())
        let old = test([step("s1", "A", [check()])])
        renamed.name = "Other"; renamed.device = "Apple TV 4K"; renamed.updatedAt = 9
        XCTAssertEqual(diff(old, renamed), [])
        XCTAssertEqual(diff(renamed, old), [])
    }

    func testCheckRemoved() {
        XCTAssertEqual(diff(test([step("s1", "A", [check()])]), test([step("s1", "A")])),
                       [change(.checkRemoved, weakens: true, step: 1, element: "A", from: "Text is \"Play\"")])
    }

    func testCheckAdded() {
        XCTAssertEqual(diff(test([step("s1", "A")]), test([step("s1", "A", [check()])])),
                       [change(.checkAdded, weakens: false, step: 1, element: "A", to: "Text is \"Play\"")])
    }

    func testOpeningScreenIsStepZero() {
        XCTAssertEqual(diff(test(launch: [check()]), test()),
                       [change(.checkRemoved, weakens: true, step: 0, from: "Text is \"Play\"")])
        XCTAssertEqual(diff(test(), test(launch: [check()])),
                       [change(.checkAdded, weakens: false, step: 0, to: "Text is \"Play\"")])
    }

    func testExpectedTextReplacedIsMarked() {
        XCTAssertEqual(
            diff(test([step("s1", "A", [check(text: "Try again")])]),
                 test([step("s1", "A", [check(text: "Something went wrong")])])),
            [change(.checkChanged, weakens: true, step: 1, element: "A", from: "Text is \"Try again\"",
                    to: "Text is \"Something went wrong\"")])
    }

    func testStricterCheckChangeIsNotMarked() {
        XCTAssertEqual(
            diff(test(launch: [check("c-00000001", .textContains, text: "Play")]),
                 test(launch: [check(text: "Play now")])),
            [change(.checkChanged, weakens: false, step: 0, from: "Text contains \"Play\"", to: "Text is \"Play now\"")])
    }

    func testStepDeletedDoesNotListItsChecks() {
        let old = test([step("s1", "A"), step("s2", "B", [check()])])
        XCTAssertEqual(diff(old, test([step("s1", "A")])),
                       [change(.stepDeleted, weakens: true, step: 2, element: "B")])
    }

    func testStepNumbersAfterADeletion() {
        let old = test([step("s1", "A"), step("s2", "B", [check()])])
        XCTAssertEqual(diff(old, test([step("s2", "B")])), [
            change(.stepDeleted, weakens: true, step: 1, element: "A"),
            change(.checkRemoved, weakens: true, step: 2, element: "B", from: "Text is \"Play\""),
        ])
    }

    func testCheckMovedToAnotherStepIsRemovedAndAdded() {
        let old = test([step("s1", "A", [check()]), step("s2", "B")])
        let new = test([step("s1", "A"), step("s2", "B", [check()])])
        XCTAssertEqual(diff(old, new).map(\.kind), [.checkRemoved, .checkAdded])
    }

    // MARK: diff, renamed focus target

    private func text(_ text: String, _ kind: CheckKind = .textIs, on label: String = "Play") -> Check {
        Check(id: "c-00000001", kind: kind, element: StepTarget(label: label, frame: Rect(x: 0, y: 0, w: 1, h: 1)),
              text: text)
    }

    /// Changes of the checks on the first screen of a test whose second step presses "Play".
    private func renaming(_ old: [Check], _ new: [Check]) -> [Bool] {
        diff(test([step("s1", "A", old), step("s2", "Play")]),
             test([step("s1", "A", new), step("s2", "Play")])).map(\.weakens)
    }

    func testAddedCheckThatRenamesTheNextTargetWeakens() {
        XCTAssertEqual(renaming([], [text("Pause")]), [true])
    }

    func testChangedCheckThatRenamesTheNextTargetWeakens() {
        XCTAssertEqual(renaming([text("Pause")], [text("Stop")]), [true])
    }

    func testContainsToIsThatRenamesTheNextTargetWeakens() {
        XCTAssertEqual(renaming([text("Pause", .textContains)], [text("Pause", .textIs)]), [true])
    }

    func testOpeningScreenRenamesTheFirstTarget() {
        let steps = [step("s1", "Play")]
        XCTAssertEqual(diff(test(steps), test(steps, launch: [text("Pause")])).map(\.weakens), [true])
    }

    func testCheckThatRenamesNothingStaysUnmarked() {
        XCTAssertEqual(renaming([], [text("Play")]), [false])
        XCTAssertEqual(renaming([], [text("Pause", on: "Other")]), [false])
        XCTAssertEqual(renaming([text("Play", .textContains)], [text("Play")]), [false])
        // No step follows.
        XCTAssertEqual(diff(test([step("s1", "Play")]), test([step("s1", "Play", [text("Pause")])])).map(\.weakens),
                       [false])
    }

    func testOnlyTheRenamingCheckIsMarked() {
        let visible = Check(id: "c-00000002", kind: .visible)
        XCTAssertEqual(renaming([], [text("Pause"), visible]), [true, false])
    }

    // MARK: diff, settings

    func testMockEndpoints() {
        XCTAssertEqual(settingsDiff { $0.mockEndpoints = ["GET example.com/a"] },
                       [change(.mockOn, weakens: false, subject: "GET example.com/a")])
        XCTAssertEqual(settingsDiff({ $0.mockEndpoints = [] }, from: TestSettings(mockEndpoints: ["GET example.com/a"])),
                       [change(.mockOff, weakens: false, subject: "GET example.com/a")])
    }

    func testVideoChanged() {
        XCTAssertEqual(settingsDiff { $0.player = PlayerSettings(video: .scout, fail: .init(status: 404, loads: 2)) },
                       [change(.videoChanged, weakens: false, from: "app", to: "scout, HTTP 404 for 2 loads")])
        XCTAssertEqual(settingsDiff({ $0.player = nil }, from: TestSettings(player: PlayerSettings(video: .scout, fail: .init(status: 500)))),
                       [change(.videoChanged, weakens: false, from: "scout, HTTP 500 every load", to: "app")])
        XCTAssertEqual(settingsDiff { $0.player = PlayerSettings(video: .app) }, [])
    }

    func testHiddenVideoURLChangeIsSaid() {
        let base = "https://cdn.example.com/a.m3u8"
        for url in [base + "?token=xyz", "https://xyz@cdn.example.com/a.m3u8?token=abc",
                    "https://user:xyz@cdn.example.com/a.m3u8?token=abc"] {
            let old = TestSettings(player: PlayerSettings(video: .url, url: base + "?token=abc"))
            XCTAssertEqual(
                settingsDiff({ $0.player = PlayerSettings(video: .url, url: url) }, from: old),
                [change(.videoChanged, weakens: false, from: "url \(base)", to: "url \(base) (URL changed)")], url)
        }
    }

    func testVideoQueryIsLeftOut() {
        let url = "https://user:abc@cdn.example.com/a.m3u8?token=abc#abc"
        let changes = settingsDiff { $0.player = PlayerSettings(video: .url, url: url) }
        XCTAssertEqual(changes, [change(.videoChanged, weakens: false, from: "app",
                                        to: "url https://cdn.example.com/a.m3u8")])
    }

    func testLimitsWeakenWhenHigher() {
        let keys: [(String, WritableKeyPath<TestSettings, Double>)] = [
            ("stepTimeout", \.stepTimeout), ("launchTimeout", \.launchTimeout), ("screenMaxDiffPercent", \.screenMaxDiffPercent), ("screenMinSpotPercent", \.screenMinSpotPercent),
        ]
        for (key, path) in keys {
            let base = TestSettings()
            var higher = base
            higher[keyPath: path] = 50
            let up = diff(test(settings: base), test(settings: higher))
            XCTAssertEqual(up.map(\.kind), [.settingChanged], key)
            XCTAssertEqual(up.first?.subject, key)
            XCTAssertEqual(up.first?.to, "50", key)
            XCTAssertEqual(up.first?.weakens, true, key)
            XCTAssertEqual(diff(test(settings: higher), test(settings: base)).map(\.weakens), [false], key)
        }
    }

    /// The time of every check without a `within`, so a shorter one can hide a failure too.
    func testAnyFocusRecheckChangeWeakens() {
        for (value, text) in [(5.0, "5"), (30.0, "30")] {
            XCTAssertEqual(settingsDiff { $0.focusRecheck = value },
                           [change(.settingChanged, weakens: true, subject: "focusRecheck", from: "15", to: text)])
        }
    }

    func testPacingSettingsDoNotWeaken() {
        let keys: [(String, WritableKeyPath<TestSettings, Double>)] = [
            ("quiet", \.quiet), ("selectGap", \.selectGap), ("stableFor", \.stableFor), ("idleHorizon", \.idleHorizon),
        ]
        for (key, path) in keys {
            for value in [0.2, 2.5] {
                var s = TestSettings()
                s[keyPath: path] = value
                let changes = diff(test(), test(settings: s))
                XCTAssertEqual(changes.map(\.subject), [key])
                XCTAssertEqual(changes.map(\.weakens), [false], key)
            }
        }
        XCTAssertEqual(settingsDiff { $0.quiet = 0.5 },
                       [change(.settingChanged, weakens: false, subject: "quiet", from: "0.3", to: "0.5")])
    }

    func testWaitIgnore() {
        XCTAssertEqual(settingsDiff { $0.waitIgnore = ["example.com/poll"] },
                       [change(.ignoreAdded, weakens: true, subject: "example.com/poll")])
        XCTAssertEqual(settingsDiff({ $0.waitIgnore = [] }, from: TestSettings(waitIgnore: ["example.com/poll"])),
                       [change(.ignoreRemoved, weakens: false, subject: "example.com/poll")])
    }

    func testBackgroundOverrides() {
        let states: [Bool?] = [false, nil, true]
        for (i, a) in states.enumerated() {
            for (j, b) in states.enumerated() {
                var old = TestSettings(), new = TestSettings()
                old.backgroundOverrides["k"] = a
                new.backgroundOverrides["k"] = b
                let want: [TestChange] = i == j ? [] : [change(j > i ? .ignoreAdded : .ignoreRemoved, weakens: j > i, subject: "k")]
                XCTAssertEqual(diff(test(settings: old), test(settings: new)), want, "\(String(describing: a)) to \(String(describing: b))")
            }
        }
    }

    func testDataListsWeakenWithAnEntryAddedOrTheDefaultsBack() {
        let lists: [(String, WritableKeyPath<TestSettings, [String]>)] = [
            ("dataExcludeHosts", \.dataExcludeHosts), ("volatileParams", \.volatileParams),
        ]
        let cases: [(old: [String], new: [String], weakens: Bool)] = [
            ([], ["a"], true), (["a"], ["a", "b"], true), (["a"], ["b"], true), (["a", "b"], ["c"], true),
            (["a"], [], true), (["a", "b"], ["a"], false), (["a", "b"], ["b", "a"], false),
        ]
        for (key, path) in lists {
            for c in cases {
                var old = TestSettings(), new = TestSettings()
                old[keyPath: path] = c.old
                new[keyPath: path] = c.new
                XCTAssertEqual(diff(test(settings: old), test(settings: new)),
                               [change(.settingChanged, weakens: c.weakens, subject: key,
                                       from: c.old.joined(separator: ", "), to: c.new.joined(separator: ", "))],
                               "\(key) \(c.old) to \(c.new)")
            }
        }
    }

    // MARK: diff, texts of a changed check

    private func texts(_ a: Check, _ b: Check) -> [String?] {
        diff(test(launch: [a]), test(launch: [b])).flatMap { [$0.from, $0.to] }
    }

    func testEqualTextsSayWhatDiffers() {
        let home = check(text: "Home")
        XCTAssertEqual(texts(edited(home) { $0.within = 5 }, edited(home) { $0.within = 20 }),
                       ["Text is \"Home\" (within 5 s)", "Text is \"Home\" (within 20 s)"])
        XCTAssertEqual(texts(home, edited(home) { $0.within = 2.5 }),
                       ["Text is \"Home\" (within default)", "Text is \"Home\" (within 2.5 s)"])
        let skipped = Check(id: "c", kind: .playerSkipped, seconds: 10)
        XCTAssertEqual(texts(skipped, edited(skipped) { $0.tolerance = 4 }),
                       ["Skipped by +10 s (tolerance default)", "Skipped by +10 s (tolerance 4 s)"])
        XCTAssertEqual(texts(home, edited(home) { $0.onFocus = true; $0.within = 5 }),
                       ["Text is \"Home\" (within default, not on focus)", "Text is \"Home\" (within 5 s, on focus)"])
    }

    func testEqualTextsSayWhichElement() {
        let home = check(text: "Home")
        let title = StepTarget(label: "Title", frame: Rect(x: 10, y: 20, w: 30, h: 40))
        XCTAssertEqual(texts(home, edited(home) { $0.element = title }),
                       ["Text is \"Home\" (any element)", "Text is \"Home\" (element \"Title\")"])
        var moved = title
        moved.frame.y = 200
        XCTAssertEqual(texts(edited(home) { $0.element = title }, edited(home) { $0.element = moved }),
                       ["Text is \"Home\" (element \"Title\" at 10, 20, 30×40)",
                        "Text is \"Home\" (element \"Title\" at 10, 200, 30×40)"])
        var named = title
        named.identifier = "header"
        XCTAssertEqual(texts(edited(home) { $0.element = title }, edited(home) { $0.element = named }),
                       ["Text is \"Home\" (element \"Title\" at 10, 20, 30×40)",
                        "Text is \"Home\" (element \"Title\" #header at 10, 20, 30×40)"])
    }

    func testEqualTextsSayWhatRoundingHides() {
        let position = Check(id: "c", kind: .playerPosition, seconds: 10, compare: .atLeast)
        XCTAssertEqual(texts(position, edited(position) { $0.seconds = 10.5 }),
                       ["Position is at least 0:10 (seconds 10 s)", "Position is at least 0:10 (seconds 10.5 s)"])
        let audio = Check(id: "c", kind: .playerAudio, option: PlayerOption(name: "Main", language: "en"))
        XCTAssertEqual(texts(audio, edited(audio) { $0.option?.language = nil }),
                       ["Audio is Main (language en)", "Audio is Main (language default)"])
    }

    func testDifferentTextsStayAsTheyAre() {
        XCTAssertEqual(texts(check(text: "Home"), edited(check(text: "Back")) { $0.within = 5 }),
                       ["Text is \"Home\"", "Text is \"Back\""])
    }

    // MARK: loosens

    func testContainsToIsOrLongerContains() {
        let contains = check("c-00000001", .textContains, text: "Play")
        assertStricter(contains, check(text: "Play"))
        assertStricter(contains, check(text: "Play now"))
        assertStricter(contains, check("c-00000001", .textContains, text: "Play now"))
        assertLoosensBothWays(contains, check(text: "Pause"))
        assertLoosensBothWays(check(text: "Play"), check(text: "Play now"))
    }

    /// A check is dropped at its limit with the result it had, so a shorter one can keep a pass that a later
    /// poll would have taken back.
    func testWithinLoosensBothWays() {
        for c in [check(), Check(id: "c", kind: .playerStatus, status: .playing),
                  Check(id: "c", kind: .playerNoErrors), Check(id: "c", kind: .playerLoads, number: 1, compare: .atMost)] {
            let ten = edited(c) { $0.within = 10 }
            assertLoosensBothWays(ten, edited(c) { $0.within = 5 })
            assertLoosensBothWays(ten, c)
        }
    }

    func testTolerance() {
        let skipped = Check(id: "c", kind: .playerSkipped, seconds: 10)
        assertStricter(skipped, edited(skipped) { $0.tolerance = 1 })
        assertStricter(edited(skipped) { $0.tolerance = 3 }, skipped)
        assertStricter(edited(skipped) { $0.tolerance = 3 }, edited(skipped) { $0.tolerance = 1 })
    }

    func testAtLeastAndAtMost() {
        let position = Check(id: "c", kind: .playerPosition, seconds: 10, compare: .atLeast)
        assertStricter(position, edited(position) { $0.seconds = 20 })
        let picture = Check(id: "c", kind: .playerPicture, number: 720, compare: .atLeast)
        assertStricter(picture, edited(picture) { $0.number = 1080 })
        let most = edited(picture) { $0.compare = .atMost }
        assertStricter(most, edited(most) { $0.number = 480 })
    }

    func testAtMostToExactly() {
        let loads = Check(id: "c", kind: .playerLoads, number: 2, compare: .atMost)
        assertStricter(loads, edited(loads) { $0.compare = .exactly })
        assertLoosensBothWays(loads, edited(loads) { $0.compare = .exactly; $0.number = 3 })
    }

    /// `exactly` is judged once the step is over and not polled, which can shorten what `noApiErrors` sees.
    func testAtLeastToExactlyLoosens() {
        let loads = Check(id: "c", kind: .playerLoads, number: 2, compare: .atLeast)
        assertLoosensBothWays(loads, edited(loads) { $0.compare = .exactly })
    }

    /// `at` passes on any sample within the tolerance, so also short of the position `atLeast` asks for.
    func testAtLeastToAtLoosens() {
        let position = Check(id: "c", kind: .playerPosition, seconds: 10, compare: .atLeast)
        assertLoosensBothWays(position, edited(position) { $0.compare = .at })
    }

    /// A picture check knows only at least and at most; anything else is read as at most.
    func testPictureToExactlyLoosens() {
        let picture = Check(id: "c", kind: .playerPicture, number: 720, compare: .atLeast)
        XCTAssertTrue(TestChanges.loosens(picture, edited(picture) { $0.compare = .exactly }))
    }

    func testParams() {
        let event = Check(id: "c", kind: .eventSent, event: "play", params: ["a": "1"])
        assertStricter(event, edited(event) { $0.params = ["a": "1", "b": "2"] })
        assertStricter(edited(event) { $0.params = nil }, event)
        assertLoosensBothWays(event, edited(event) { $0.params = ["a": "2", "b": "2"] })
    }

    func testCode() {
        let error = Check(id: "c", kind: .playerError)
        assertStricter(error, edited(error) { $0.code = 404 })
        assertLoosensBothWays(edited(error) { $0.code = 403 }, edited(error) { $0.code = 404 })
    }

    func testOneLooserDifferenceAmongStricterOnesLoosens() {
        let error = Check(id: "c", kind: .playerError, within: 5)
        XCTAssertTrue(TestChanges.loosens(error, edited(error) { $0.code = 404; $0.within = 4 }))
        XCTAssertTrue(TestChanges.loosens(check(), edited(check()) { $0.onFocus = true }))
    }

    // MARK: stored form

    func testPlayedTestWithoutChangesDecodes() throws {
        let played = PlayedTest(test: test(), mocked: [], appVersion: "1.0 (1)")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(played)) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "changes"))
        let old = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(PlayedTest.self, from: old), played)
    }

    func testPlayedTestKeepsChanges() throws {
        let played = PlayedTest(test: test(), mocked: [], appVersion: nil,
                                changes: [change(.stepDeleted, weakens: true, step: 1)])
        XCTAssertEqual(try JSONDecoder().decode(PlayedTest.self, from: JSONEncoder().encode(played)), played)
    }

    /// A newer SCOUT may have written the run.
    func testPlayedTestSkipsAChangeItCannotRead() throws {
        let known = change(.stepDeleted, weakens: true, step: 1)
        let played = PlayedTest(test: test(), mocked: [], appVersion: nil, changes: [known])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(played)) as? [String: Any])
        let list = try XCTUnwrap(object["changes"] as? [Any])
        object["changes"] = [["at": 1, "by": "page", "kind": "later", "weakens": true] as [String: Any]] + list
        let stored = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(PlayedTest.self, from: stored), played)
    }
}

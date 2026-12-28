import CryptoKit
import Foundation
import Shared
import UITest

extension MCPField {
    static let test = MCPField(name: "test", type: .string, description: "The test's id or exact name, from list_tests.", required: true)
    static let ofApp = MCPField(name: "app", type: .string, description: """
        The bundle id of the test's app. Can be left out while that app is open in SCOUT or installed on a running Simulator.
        """)
    static let firebaseDebug = MCPField(name: "firebase_debug", type: .bool,
                                        description: "Also log Firebase's automatic events, such as session_start.")
    static let code = MCPField(name: "code", type: .string, description: "The code of the first call, once the person agreed.")
}

/// SCOUT's refusal to stop when nothing records.
private let notRecording = "Not recording"

/// What the settings dialog of the page offers; the video has a tool of its own.
private let settingNumbers = [
    ("stepTimeout", "seconds a step may take to settle, 1–120"), ("quiet", "seconds of stillness that count as settled, 0.1–5"),
    ("stableFor", "seconds the screen must stay unchanged, 0.1–2"), ("idleHorizon", "app timers due within these seconds are waited for, 0.5–5"),
    ("selectGap", "seconds before select is pressed, 0–5"), ("launchTimeout", "seconds the app may take to open, 5–300"),
    ("focusRecheck", "seconds to wait for focus to reach the recorded element, 1–120"),
    ("screenMaxDiffPercent", "percent of a screen that may differ, 0–100"),
    ("screenMinSpotPercent", "percent of a screen that one changed spot needs to fail it, 0–100"),
]
private let settingLists = [
    ("waitIgnore", "parts of URLs that are not waited for; replaces the whole list"),
    ("dataExcludeHosts", "hosts that are never recorded or mocked; replaces the whole list"),
    ("volatileParams", "query parameters left out when requests are matched; replaces the whole list"),
]
private let settingFields = settingNumbers.map { MCPField(name: $0.0, type: .number, description: $0.1) }
    + settingLists.map { MCPField(name: $0.0, type: .strings, description: $0.1) }
    + [MCPField(name: "background", type: .values(of: "endpoints, like {\"/home\": true}"), description: """
        an object like {"/home": true} of endpoints, named as for mock_response; those not in it stay. Checks of the kind \
        apiMatchesRecording leave out an endpoint that is true and look at one that is false; null goes back to SCOUT's automatic rule
        """)]

extension MCPTool {
    static func tests(_ c: ToolContext) -> [MCPTool] {
        let group = "Tests", test = MCPField.test, app = MCPField.ofApp, code = MCPField.code
        return [
            MCPTool(name: "list_tests", title: "List tests", group: group, description: """
                Lists the UI tests of an app with their ids, steps and last result; without `app`, those of the apps that are open \
                in SCOUT or installed on running Simulators. Then get_test shows one, and start_recording makes a new one.
                """, input: [MCPField(name: "app", type: .string, description: "Only this app's tests, by its bundle id.")],
                readOnly: true) { args, _ in
                MCPResult(text: try await c.listTests(app: try? args.string("app")))
            },
            MCPTool(name: "get_test", title: "Read a test", group: group, description: """
                Answers a test's steps, each with its key, the element that had focus and its checks with their ids, then its \
                settings. With `step`, answers what that step recorded: texts, requests, events and player. Read it before add_check.
                """, input: [
                    test, MCPField(name: "step", type: .integer, description: "Show this step, from 1; 0 is the opening screen."), app,
                ], readOnly: true) { args, _ in
                MCPResult(text: try await c.getTest(args))
            },
            MCPTool(name: "start_recording", title: "Record a test", group: group, description: """
                Starts recording a new test (`name`), or an existing one again from one of its steps (`test` and `from_step`), and \
                opens the app from its start. Then each press becomes a step, until stop_recording. Recording over steps first \
                answers what would be lost and a code to use once a person agrees. tvOS only.
                """, input: [
                    MCPField(name: "name", type: .string, description: "The name of a new test."),
                    MCPField(name: "test", type: .string, description: "Instead of `name`: id or exact name of the test to record again."),
                    MCPField(name: "from_step", type: .integer, description: """
                        With `test`: SCOUT plays the steps before this one, then records in place of it and all after it. 1 records all again.
                        """),
                    MCPField(name: "app", type: .string, description: """
                        The app's bundle id. Can be left out for the app that is open in SCOUT, or when `test` is found without it.
                        """),
                    .simulator,
                    MCPField(name: "keep_mocks", type: .bool,
                             description: "With `test`: its mocked answers stay and are used while recording. Otherwise they are recorded afresh."),
                    .firebaseDebug, code,
                ], asksFirst: true) { args, call in
                try await c.startRecording(args, call)
            },
            MCPTool(name: "stop_recording", title: "Stop recording", group: group, description: """
                Ends the recording that start_recording began, saves it, and answers the test's steps. Then add_check says what \
                each step must show.
                """, input: []) { _, _ in
                MCPResult(text: try await c.stopRecording())
            },
            MCPTool(name: "edit_test", title: "Edit a test", group: group, description: """
                Renames a test, changes its settings or deletes one step; what isn't given stays. Deleting a step first answers what \
                would be lost and a code to use once a person agrees. For checks use add_check and remove_check, for the video set_video.
                """, input: [
                    test, MCPField(name: "name", type: .string, description: "A new name."),
                    MCPField(name: "delete_step", type: .integer, description: "Delete this step, from 1. Those after it move up."),
                    MCPField(name: "settings", type: .object(of: settingFields), description: "Only the settings to change."),
                    app, code,
                ], asksFirst: true) { args, _ in
                MCPResult(text: try await c.edits.run { try await c.onLatest { try await c.editTest(args) } })
            },
            addCheck(c, group),
            MCPTool(name: "remove_check", title: "Remove a check", group: group, description: """
                Removes a check from a test. The first call changes nothing: it answers which check it is and a code to use once a \
                person agrees. get_test shows the ids.
                """, input: [test, MCPField(name: "check", type: .string, description: "The check's id.", required: true), app, code],
                asksFirst: true) { args, _ in
                MCPResult(text: try await c.edits.run { try await c.onLatest { try await c.removeCheck(args) } })
            },
            MCPTool(name: "set_video", title: "Choose the video", group: group, description: """
                Chooses which video the app plays in a test, and whether loading it fails, to test error screens and retries. What \
                isn't given stays. It counts from the next time the test plays or open_app opens the app with it.
                """, input: [
                    test, MCPField(name: "video", type: .oneOf(["app", "scout", "url"]), description: """
                        app: the app's own. scout: SCOUT's test video. url: the stream at `url`.
                        """, required: true),
                    MCPField(name: "url", type: .string, description: "With video url: an https address, or http on this Mac."),
                    MCPField(name: "fail_status", type: .integer,
                             description: "The stream answers with this error: 403, 404, 500 or 503. 0 stops it failing."),
                    MCPField(name: "fail_loads", type: .integer, description: "Only the first so many loads fail. 0 means every load."),
                    app,
                ]) { args, _ in
                MCPResult(text: try await c.edits.run { try await c.onLatest { try await c.setVideo(args) } })
            },
            MCPTool(name: "duplicate_test", title: "Copy a test", group: group, description: """
                Makes a copy of a test with its checks, settings and recorded answers, and answers the copy's id. Use it to try a \
                change without touching the original.
                """, input: [test, MCPField(name: "name", type: .string, description: "The copy's name. SCOUT makes one if left out."), app]) { args, _ in
                MCPResult(text: try await c.duplicateTest(args))
            },
            MCPTool(name: "delete_test", title: "Delete a test", group: group, description: """
                Deletes a test with its recordings and runs, for good. The first call changes nothing: it answers what would be lost \
                and a code to use once a person agrees. export_test can keep a copy.
                """, input: [test, app, code], asksFirst: true) { args, _ in
                MCPResult(text: try await c.edits.run { try await c.deleteTest(args) })
            },
            MCPTool(name: "export_test", title: "Export a test", group: group, description: """
                Writes a test with its recorded screens and answers to a new .scout file, which import_test or SCOUT's page on \
                another Mac can read. The file is not masked: it can hold secrets and private data.
                """, input: [
                    test, MCPField(name: "file", type: .string, description: "Full path of the new .scout file. A file that exists is never replaced.",
                                   required: true), app,
                ]) { args, _ in
                MCPResult(text: try await c.exportTest(args))
            },
            MCPTool(name: "import_test", title: "Import a test", group: group, description: """
                Adds the test in a .scout file and answers what is inside. If the test exists already, `mode` must say whether to add \
                a copy or replace it; replacing first answers what would be lost and a code to use once a person agrees.
                """, input: [
                    MCPField(name: "file", type: .string, description: "Full path of the .scout file.", required: true),
                    MCPField(name: "mode", type: .oneOf(["copy", "replace"]), description: "What to do when the test exists already."), code,
                ], asksFirst: true) { args, _ in
                MCPResult(text: try await c.edits.run { try await c.importTest(args) })
            },
        ]
    }
}

// MARK: - Tests

/// A test as SCOUT has it. Changes are made to `json`, so that settings this program doesn't know stay.
struct SavedTest {
    var test: UITestCase
    var json: [String: Any]

    var path: String { "/api/tests/\(test.bundleId)/\(test.id)" }

    /// The path of one of its runs or answers. An id with a slash would lead elsewhere, so it is refused in SCOUT's words.
    func path(of what: String, _ id: String) throws -> String {
        guard !id.contains("/") else { throw MCPToolError(message: "Invalid id") }
        return "\(path)/\(what)/\(id)"
    }

    var title: String { "“\(oneLine(test.name))” (\(test.id))" }
    /// The same text for the same test, for a confirmation.
    var state: String { canonical(json) }

    /// `Step.id` or the opening screen's, for a number from 0.
    func stepId(_ n: Int) throws -> String {
        if n == 0 { return LaunchScreen.id }
        guard test.steps.indices.contains(n - 1) else {
            throw MCPToolError(message: "\(title) has \(count(test.steps.count, "step")): `step` must be "
                + (test.steps.isEmpty ? "" : "1 to \(test.steps.count), or ") + "0 for the opening screen")
        }
        return test.steps[n - 1].id
    }

    func checks(_ step: Int) -> [Check] { step == 0 ? test.launchChecks : test.steps[step - 1].checks }

    mutating func change(checksOf step: Int, _ change: (inout [[String: Any]]) -> Void) {
        var steps = json["steps"] as? [[String: Any]] ?? []
        var checks = (step == 0 ? json : steps[step - 1])[step == 0 ? "launchChecks" : "checks"] as? [[String: Any]] ?? []
        change(&checks)
        if step == 0 { json["launchChecks"] = checks } else {
            steps[step - 1]["checks"] = checks
            json["steps"] = steps
        }
    }

    mutating func change(settings change: (inout [String: Any]) throws -> Void) throws {
        var settings = try json["settings"] as? [String: Any] ?? object(TestSettings())
        try change(&settings)
        json["settings"] = settings
    }
}

/// Lets one tool at a time read, change and save a test, first come first served: a save writes the whole test, so of two at
/// once the first would be lost. Not for work that waits long.
actor EditLock {
    private var isHeld = false
    private var waiting: [(id: UUID, turn: CheckedContinuation<Void, Error>)] = []

    /// Throws `CancellationError` when the call is cancelled before its turn.
    nonisolated func run<T>(_ edit: () async throws -> T) async throws -> T {
        try await lock()
        do {
            let result = try await edit()
            await unlock()
            return result
        } catch {
            await unlock()
            throw error
        }
    }

    private func lock() async throws {
        try Task.checkCancellation()
        guard isHeld else { isHeld = true; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { turn.resume(throwing: CancellationError()) } else { waiting.append((id, turn)) }
            }
        } onCancel: { Task { await self.leave(id) } }
    }

    /// It stays held when it goes to the next in line.
    private func unlock() {
        if waiting.isEmpty { isHeld = false } else { waiting.removeFirst().turn.resume() }
    }

    private func leave(_ id: UUID) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).turn.resume(throwing: CancellationError())
    }
}

func canonical(_ json: [String: Any]) -> String {
    (try? JSONSerialization.data(withJSONObject: json, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? ""
}

private func canonical(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

func object(_ value: some Encodable) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
}

func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

/// A text of the app, which must not look like a line of the answer.
func oneLine(_ s: String) -> String {
    s.replacingOccurrences(of: "\r\n|[\r\n\u{2028}\u{2029}\u{85}]", with: " ", options: .regularExpression)
}

/// `all` is nil when SCOUT can't read the test's answers.
private func count(answers all: [DataEntrySummary]?) -> String {
    guard let all else { return "recorded answers, which can't be read now" }
    let edited = all.filter(\.edited).count
    return (all.isEmpty ? "no recorded answers" : count(all.count, "recorded answer")) + (edited == 0 ? "" : ", \(edited) of them edited")
}

func refuseMasked(_ given: [String]) throws {
    guard !given.contains(where: { $0.contains(Masking.mark) }) else {
        throw MCPToolError(message: "\(Masking.mark) stands for a hidden value and can't be saved — ask the person for the real one")
    }
}

/// `s` without one pair of quotes around it, as texts of the screen are printed. Nil when it has none.
func unquoted(_ s: String) -> String? {
    s.count > 2 && s.hasPrefix("\"") && s.hasSuffix("\"") ? String(s.dropFirst().dropLast()) : nil
}

func stepName(_ n: Int) -> String { n == 0 ? "the opening screen" : "step \(n)" }

extension ToolContext {
    /// The test that `test` and `app` of `args` name.
    func test(_ args: MCPArguments) async throws -> SavedTest {
        let wanted = try args.string("test")
        let found: TestSummary
        if let app = try? args.string("app") { found = try await scout.test(wanted, of: app) } else {
            found = try scout.test(wanted, in: await testsOfApps(),
                                   of: "an app that is open or installed on a running Simulator (for another, give `app`)")
        }
        return try await saved(found.bundleId, found.id)
    }

    func saved(_ app: String, _ id: String) async throws -> SavedTest {
        let path = "/api/tests/\(app)/\(id)", data = try await scout.data("GET", path)
        guard let test = try? JSONDecoder().decode(UITestCase.self, from: data),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPToolError(message: "Couldn't read SCOUT's answer from \(path): it may be another version")
        }
        return SavedTest(test: test, json: json)
    }

    func save(_ t: SavedTest) async throws {
        do { _ = try await scout.data("PUT", t.path, body: try JSONSerialization.data(withJSONObject: t.json)) } catch { throw helped(error) }
    }

    /// Runs `edit`, which reads a test and saves it, and once more when the page saved the test in between. The whole edit runs
    /// again, so a code that the person gave for the test as it was allows nothing now.
    func onLatest<T>(_ edit: () async throws -> T) async throws -> T {
        do { return try await edit() } catch let e as MCPToolError where e.message == testChanged {}
        do { return try await edit() } catch let e as MCPToolError where e.message == testChanged {
            throw MCPToolError(message: "This test was changed on the page at the same moment; read it again with get_test")
        }
    }

    /// The test's recorded answers, which aren't part of the test itself; nil when SCOUT can't read them.
    private func answers(_ t: SavedTest) async throws -> [DataEntrySummary]? {
        do { return try await scout.get(t.path + "/data", as: Items<DataEntrySummary>.self).items } catch let e as MCPToolError {
            guard e.message == Runner.dataNotRead else { throw e }
            return nil
        }
    }

    /// What a confirmation needs of the recorded answers. The list tells no body, so an edited one's is read; only its hash stays.
    func state(of answers: [DataEntrySummary]?, _ t: SavedTest) async throws -> String {
        var state = try canonical(answers)
        for e in answers ?? [] where e.edited {
            // An imported one can have another id, which SCOUT doesn't read by itself.
            guard isEntryId(e.id) else { state += " unread"; continue }
            let body = try await scout.get("\(t.path)/data/\(e.id)", as: RecordedEntry.self).body
            state += " \(SHA256.hash(data: Data(body.utf8)))"
        }
        return state
    }

    /// No route has the tests of every app, so: those of the apps that are open or on running Simulators.
    func testsOfApps() async throws -> [TestSummary] {
        var apps = [try await scout.get("/api/live", as: LiveState.self).bundleId].compactMap { $0 }
        for sim in try await scout.simulators() where sim.isRunning { apps += try await scout.installedApps(on: sim).map(\.bundleId) }
        guard !apps.isEmpty else {
            throw MCPToolError(message: "No app is open and no Simulator is running — give the bundle id of the tests' app as `app`")
        }
        var all: [TestSummary] = []
        // SCOUT refuses other bundle ids, so those have no tests.
        for app in Set(apps).sorted() where TestStore.isBundleId(app) { all += try await scout.tests(of: app) }
        return all
    }

    fileprivate func listTests(app: String?) async throws -> String {
        let tests = if let app { try await scout.tests(of: app) } else { try await testsOfApps() }
        guard !tests.isEmpty else {
            return (app.map { "\($0) has no tests" } ?? "The apps that are open or installed on running Simulators have no tests")
                + ". start_recording makes one."
        }
        let apps = Dictionary(grouping: tests, by: \.bundleId).sorted { $0.key < $1.key }
        return shorten(apps.map { app, tests in "Tests of \(app):\n" + tests.map(line).joined(separator: "\n") }.joined(separator: "\n\n"))
    }

    private func line(_ t: TestSummary) -> String {
        guard let run = t.lastRun else { return "\(oneLine(t.name)) (\(t.id)), \(count(t.stepCount, "step")), not played yet" }
        let parts = [oneLine(t.name) + " (\(t.id))", count(t.stepCount, "step"),
                     "last run \(run.status.rawValue) \(clock(run.startedAt, "yyyy-MM-dd HH:mm")): \(run.passed) passed, \(run.failed) failed",
                     run.launchFailed ? "a check on the opening screen failed" : nil,
                     run.screensDiffer > 0 ? count(run.screensDiffer, "screen") + " differ\(run.screensDiffer == 1 ? "s" : "")" : nil]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Reading

    fileprivate func getTest(_ args: MCPArguments) async throws -> String {
        let t = try await test(args), test = t.test
        if let step = try? args.int("step") {
            let id = try t.stepId(step)
            do { return try await recorded(t, step, scout.get("\(t.path)/steps/\(id)/screen", as: StepScreen.self)) } catch let e as MCPToolError {
                guard e.message == noScreenData else { throw e }
                throw MCPToolError(message: "\(e.message) — start_recording records the test again")
            }
        }
        let s = test.settings ?? TestSettings(), json = try object(s)
        var settings = settingNumbers.compactMap { name, _ in (json[name] as? NSNumber).map { "\(name) \($0)" } }
        settings += settingLists.compactMap { name, _ in
            (json[name] as? [String]).flatMap { $0.isEmpty ? nil : oneLine("\(name) \($0.map(Masking.body).joined(separator: " "))") }
        }
        var lines = [oneLine("\(t.title), \(test.bundleId), recorded on \(test.device), \(test.platform) \(test.osVersion), "
            + "\(count(test.steps.count, "step")):"), "0. opening screen"]
        lines += test.launchChecks.map(line) + stepLines(test)
        lines.append("Settings: " + settings.joined(separator: ", "))
        lines.append(oneLine("Video: " + describe(s.player)))
        if !s.mockEndpoints.isEmpty { lines.append(oneLine("Mocked: " + s.mockEndpoints.map(Masking.url).joined(separator: ", "))) }
        return shorten(lines.joined(separator: "\n"))
    }

    func stepLines(_ t: UITestCase, checks: Bool = true) -> [String] {
        t.steps.indices.flatMap { i in [line(t.steps[i], i + 1)] + (checks ? t.steps[i].checks.map(line) : []) }
    }

    private func line(_ s: Step, _ n: Int) -> String {
        guard case .press(let key) = s.action else { return "\(n)." }
        let id = s.target?.label == nil ? nil : s.target?.identifier
        return oneLine("\(n). \(key.rawValue)" + (s.target.map { " on \($0.describe)" } ?? "") + (id.map { " (\($0))" } ?? ""))
    }

    private func line(_ c: Check) -> String { oneLine("   \(c.id): \(masked(c).describe)") }

    private func recorded(_ t: SavedTest, _ step: Int, _ s: StepScreen) -> String {
        var lines = ["\(t.title), \(stepName(step)). Its recorded screen:"]
        let (texts, left) = s.snapshot.map { ScreenText.elements($0) } ?? ([], 0)
        lines += texts.isEmpty ? ["(no texts)"] : texts.map(elementText)
        if left > 0 { lines.append("\(count(left, "more text")) left out.") }
        lines.append(s.requests.isEmpty ? "No requests." : "Requests:")
        lines += s.requests.map(masked).map { r in
            oneLine([r.method ?? "GET", r.path ?? "", r.status.map(String.init), r.op.map { "(\($0))" }, r.error.map { "failed: \($0)" }]
                .compactMap { $0 }.joined(separator: " "))
        }
        lines.append(s.events.isEmpty ? "No events." : "Events:")
        lines += s.events.map(masked).map { e in
            oneLine(([e.name] + e.params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }).joined(separator: "  "))
        }
        if let p = s.player {
            func names(_ all: [PlayerOption]) -> String { all.isEmpty ? "none" : all.map(\.name).joined(separator: ", ") }
            lines.append(oneLine("Player: \(p.status.rawValue) at \(String(format: "%.1f", p.position)) s, audio \(p.audio?.name ?? "unknown") "
                + "of \(names(p.audioOptions)), subtitles \(p.subtitle?.name ?? "off") of \(names(p.subtitleOptions))"
                + (p.videoHeight.map { ", \($0) lines" } ?? "")))
        }
        return shorten(lines.joined(separator: "\n"))
    }

    private func describe(_ p: PlayerSettings?) -> String {
        guard let p else { return "the app's own video" }
        let video = switch p.video {
        case .app: "the app's own video"
        case .scout: "SCOUT's test video"
        case .url: Masking.url(p.url ?? "")
        }
        return video + (p.fail.map { f in
            ", which fails with \(f.status) on " + (f.loads.map { "the first \(count($0, "load"))" } ?? "every load")
        } ?? "")
    }

    // MARK: Editing

    fileprivate func editTest(_ args: MCPArguments) async throws -> String {
        var changes: [String] = []
        let name = (try? args.string("name"))?.trimmingCharacters(in: .whitespacesAndNewlines), step = try? args.int("delete_step")
        if name == "" { throw MCPToolError(message: "`name` can't be empty") }
        let settings = try? args.object("settings"), given = settings?.isEmpty == false ? settings : nil
        guard name != nil || step != nil || given != nil else {
            throw MCPToolError(message: "Nothing to change — give `name`, `settings` or `delete_step`")
        }
        try refuseMasked([name].compactMap { $0 } + settingLists.flatMap { (try? given?.strings($0.0)) ?? [] })

        var t = try await test(args)
        let old = t, background = try await backgroundChoices(given, of: old)
        if let name, name != old.test.name { t.json["name"] = name; changes.append("name to “\(oneLine(name))”") }
        if let given {
            try t.change { s in
                for (key, _) in settingNumbers {
                    guard let n = try? given.number(key), (s[key] as? NSNumber)?.doubleValue != n else { continue }
                    changes.append("\(key) from \(s[key] ?? "its default") to \(NSNumber(value: n))")
                    s[key] = n
                }
                for (key, _) in settingLists {
                    guard let lines = try? given.strings(key) else { continue }
                    let kept = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    guard kept != s[key] as? [String] ?? [] else { continue }
                    changes.append("\(key) to " + (kept.isEmpty ? "nothing" : oneLine(kept.map(Masking.body).joined(separator: " "))))
                    s[key] = kept
                }
                var chosen = s["backgroundOverrides"] as? [String: Any] ?? [:]
                for (endpoint, isOn) in background where chosen[endpoint.key] as? Bool != isOn {
                    changes.append("\(endpoint.name) to " + (isOn.map { $0 ? "background" : "not background" } ?? "the automatic rule for background"))
                    chosen[endpoint.key] = isOn
                    s["backgroundOverrides"] = chosen
                }
            }
        }
        if let step {
            guard old.test.steps.indices.contains(step - 1) else {
                throw MCPToolError(message: old.test.steps.isEmpty ? "\(old.title) has no steps to delete"
                    : "`delete_step` must be 1 to \(old.test.steps.count)")
            }
            var steps = t.json["steps"] as? [Any] ?? []
            steps.remove(at: step - 1)
            t.json["steps"] = steps
            let gone = old.test.steps[step - 1]
            let what = ([line(gone, step)] + gone.checks.map(line)).joined(separator: "\n")
            let answers = try await answers(old), lost = count(answers: answers?.filter { $0.step == gone.id })
            let also = changes.isEmpty ? "" : "\nIt also changes " + changes.joined(separator: ", ") + "."
            // The whole test as it is and as it would be.
            let target = try await old.state + t.state + state(of: answers, old)
            if let ask = await confirmations.check(tool: "edit_test", target: target, impact: """
                This deletes this step of \(old.title), with its screen, checks, any accepted screens and \(lost):
                \(what)
                The steps after it then play without it.\(also)
                """, code: try? args.string("code")) { return ask }
            changes.append("deleted step \(what)\nwith its screen, any accepted screens and \(lost)")
        }
        guard !changes.isEmpty else { return "Nothing to change: \(old.title) is like that already." }
        try await save(t)
        return "Changed \(old.title): " + changes.joined(separator: ", ") + "."
    }

    fileprivate func setVideo(_ args: MCPArguments) async throws -> String {
        let video = try args.string("video"), url = (try? args.string("url"))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = try? args.int("fail_status"), loads = try? args.int("fail_loads")
        if url != nil, video != "url" { throw MCPToolError(message: "`url` goes with video url only") }
        try refuseMasked([url].compactMap { $0 })
        var t = try await test(args)
        var player: [String: Any] = [:], isSame = false
        try t.change { s in
            let old = s["player"] as? [String: Any]
            player = old ?? [:]
            player["video"] = video
            if video != "url" { player["url"] = nil } else if let url { player["url"] = url }
            if video == "url", player["url"] == nil { throw MCPToolError(message: "Give the address of the video as `url`") }
            var fail = player["fail"] as? [String: Any]
            if let status { fail = status == 0 ? nil : (fail ?? [:]).merging(["status": status]) { $1 } }
            if let loads {
                guard fail != nil else { throw MCPToolError(message: "`fail_loads` needs `fail_status`, the error that those loads get") }
                fail?["loads"] = loads == 0 ? nil : loads
            }
            player["fail"] = fail
            // As the page saves a test without a video of its own.
            let new = video == "app" && fail == nil ? nil : player
            isSame = canonical(old ?? [:]) == canonical(new ?? [:])
            s["player"] = new
        }
        let now = try JSONDecoder().decode(PlayerSettings.self, from: JSONSerialization.data(withJSONObject: player))
        if isSame { return "Nothing to change: \(t.title) plays \(describe(now)) already." }
        try await save(t)
        return "\(t.title) now plays \(describe(now)). open_app with `test` shows it."
    }

    fileprivate func removeCheck(_ args: MCPArguments) async throws -> String {
        let id = try args.string("check")
        var t = try await test(args)
        guard let step = (0...t.test.steps.count).first(where: { t.checks($0).contains { $0.id == id } }),
              let check = t.checks(step).first(where: { $0.id == id }) else {
            throw MCPToolError(message: "\(t.title) has no check \(id) — get_test shows them")
        }
        let what = "“\(oneLine(masked(check).describe))” (\(id)) from \(stepName(step)) of \(t.title)"
        if let ask = await confirmations.check(tool: "remove_check", target: id + t.state, impact: "This removes the check \(what).",
                                               code: try? args.string("code")) { return ask }
        t.change(checksOf: step) { $0.removeAll { $0["id"] as? String == id } }
        try await save(t)
        return "Removed the check \(what)."
    }

    fileprivate func duplicateTest(_ args: MCPArguments) async throws -> String {
        let name = (try? args.string("name"))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "" { throw MCPToolError(message: "`name` can't be empty") }
        let t = try await test(args)
        let made = try await scout.send("POST", t.path + "/duplicate", body: nil, as: UITestCase.self)
        if let name {
            try await edits.run {
                try await onLatest {
                    var copy = try await saved(made.bundleId, made.id)
                    copy.json["name"] = name
                    try await save(copy)
                }
            }
        }
        return "Copied \(t.title) to “\(oneLine(name ?? made.name))” (\(made.id)), \(count(made.steps.count, "step"))."
    }

    fileprivate func deleteTest(_ args: MCPArguments) async throws -> String {
        let t = try await test(args), checks = (0...t.test.steps.count).reduce(0) { $0 + t.checks($1).count }
        let answers = try await answers(t), runs = try await scout.get(t.path + "/runs", as: Items<RunSummary>.self).items
        let target = try await t.path + t.state + state(of: answers, t) + canonical(runs)
        if let ask = await confirmations.check(tool: "delete_test", target: target, impact: """
            This deletes \(t.title) of \(t.test.bundleId) for good: \(count(t.test.steps.count, "step")), \(count(checks, "check")), \
            its recorded screens, any accepted screens, \(count(answers: answers)), and \(runs.isEmpty ? "no runs" : count(runs.count, "run")).
            """, code: try? args.string("code")) { return ask }
        do { _ = try await scout.data("DELETE", t.path) } catch { throw helped(error) }
        return "Deleted \(t.title)."
    }

    // MARK: Files

    private func fullPath(_ path: String) throws -> String {
        let file = (path as NSString).expandingTildeInPath
        guard file.hasPrefix("/") else { throw MCPToolError(message: "`file` must be a full path, like /Users/me/Desktop/home.scout") }
        return file
    }

    fileprivate func exportTest(_ args: MCPArguments) async throws -> String {
        let file = try fullPath(args.string("file"))
        let taken = MCPToolError(message: "\(file) already exists — give another name")
        guard !FileManager.default.fileExists(atPath: file) else { throw taken }
        let t = try await test(args), data = try await scout.data("GET", t.path + "/export")
        do { try data.write(to: URL(fileURLWithPath: file), options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists { throw taken } catch {
            throw MCPToolError(message: "Couldn't write \(file): \(error.localizedDescription)")
        }
        return "Wrote \(t.title) to \(file). The file is not masked: look at what is in it before you share it."
    }

    fileprivate func importTest(_ args: MCPArguments) async throws -> String {
        let file = try fullPath(args.string("file")), mode = try? args.string("mode")
        let upload = try await scout.upload("/api/tests/import", file: URL(fileURLWithPath: file))
        guard let p = try? JSONDecoder().decode(ImportPreview.self, from: upload) else {
            throw MCPToolError(message: "Couldn't read SCOUT's answer about \(file): it may be another version")
        }
        let held = "/api/tests/import/\(p.token)"
        do {
            let inside = oneLine("“\(p.name)” (\(p.testId)) of \(p.bundleId), \(count(p.stepCount, "step")), \(count(p.responseCount, "recorded answer")), "
                + "from \(p.device), \(p.platform) \(p.osVersion)" + (p.player.map { ", with \(describe($0))" } ?? "")
                + (p.newerVersion.map { ". It was made by the newer SCOUT \($0), so something may be missing here" } ?? ""))
            if let existing = p.existing {
                guard let mode else {
                    throw MCPToolError(message: "\(file) holds \(inside). That test exists already, as “\(oneLine(existing.name))” — call import_test "
                        + "again with mode copy to add it next to that one, or replace to put it in its place")
                }
                if mode == "replace" {
                    let old = try await saved(p.bundleId, p.testId)
                    let content = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: file))).description
                    if let ask = await confirmations.check(tool: "import_test", target: "\(content) \(existing.changedAt) \(old.path)" + old.state, impact: """
                        This replaces \(old.title), \(count(old.test.steps.count, "step")), by what \(file) holds: \(inside).
                        It removes that test's steps, edited responses and accepted baselines, and can't be undone. Its run history stays.
                        """, code: try? args.string("code")) {
                        _ = try? await scout.data("DELETE", held)
                        return ask
                    }
                }
            }
            let made = try await scout.send("POST", held, body: ["mode": p.existing == nil ? "new" : mode], as: UITestCase.self)
            let done = p.existing != nil && mode == "replace" ? "Replaced the test by" : "Imported"
            return "\(done) \(inside). It is “\(oneLine(made.name))” (\(made.id)) now; get_test shows it."
        } catch {
            _ = try? await scout.data("DELETE", held)
            throw helped(error)
        }
    }

    // MARK: Recording

    fileprivate func startRecording(_ args: MCPArguments, _ call: MCPCall) async throws -> MCPResult {
        let deadline = ContinuousClock.now + limit
        let name = (try? args.string("name"))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let from = try? args.int("from_step"), keepMocks = (try? args.bool("keep_mocks")) ?? false
        guard (name == nil) != ((try? args.string("test")) == nil), name != "" else {
            throw MCPToolError(message: "Give either `name`, for a new test, or `test`, to record one again")
        }
        if name != nil, from != nil || keepMocks { throw MCPToolError(message: "`from_step` and `keep_mocks` go with `test`, not with `name`") }
        let old = name == nil ? try await test(args) : nil
        let sim = try await scout.simulator(try? args.string("simulator"))
        guard sim.isTV else { throw MCPToolError(message: "Recording works on tvOS only, and \(sim.label) isn't") }
        var app = old?.test.bundleId ?? (try? args.string("app"))
        if app == nil { app = try await scout.get("/api/live", as: LiveState.self).bundleId }
        guard let app else { throw MCPToolError(message: "No app is open — give the app's bundle id as `app`; list_apps shows them") }

        let mocked = old?.test.settings?.mockEndpoints ?? []
        func isKept(_ e: DataEntrySummary) -> Bool {
            keepMocks && mocked.contains(Endpoint.key(method: e.method, host: e.host, path: e.path, op: e.op))
        }
        if let old, !old.test.steps.isEmpty {
            let steps = old.test.steps
            // Without it SCOUT would open the app from its start and add steps after the last, which only fit there by luck.
            guard let from, steps.indices.contains(from - 1) else {
                throw MCPToolError(message: "\(old.title) has \(count(steps.count, "step")): give `from_step`, 1 to \(steps.count), "
                    + "the first one to record again. For another test give `name`.")
            }
            let lost = (from...steps.count).flatMap { [line(steps[$0 - 1], $0)] + steps[$0 - 1].checks.map(line) }
            let answers = try await answers(old), ids = Set(steps[(from - 1)...].map(\.id))
            let recorded = answers?.filter { ids.contains($0.step ?? "") }, gone = recorded?.filter { !isKept($0) }
            let ofAnswers = recorded?.isEmpty == true ? "" : gone?.isEmpty == true ? "\nIts mocked answers stay."
                : keepMocks ? "\nIts mocked answers stay, but those of these steps whose mock is off go: \(count(answers: gone))."
                : "\nTheir recorded answers go too, also mocked ones, which keep_mocks keeps: \(count(answers: gone))."
            let target = try await "\(sim.udid) \(from) \(keepMocks) " + old.state + state(of: answers, old)
            if let ask = await confirmations.check(tool: "start_recording", target: target, impact: """
                This records \(old.title) again from step \(from). What is pressed then replaces these steps, their screens, any \
                accepted screens and checks\(from == 1 ? ", and the opening screen with any accepted ones of it" : ""):
                \(shorten(lost.joined(separator: "\n"), limit: 5_000))\(ofAnswers)
                """, code: try? args.string("code")) { return MCPResult(text: ask) }
        } else if from != nil, let old {
            throw MCPToolError(message: "\(old.title) has no steps yet — leave out `from_step`")
        } else if let old {
            // Its steps were deleted, but not what the app got while it opened.
            let answers = try await answers(old), gone = answers?.filter { !isKept($0) }
            let target = try await "\(sim.udid) \(keepMocks) " + old.state + state(of: answers, old)
            if gone?.isEmpty != true, let ask = await confirmations.check(tool: "start_recording", target: target, impact: """
                This records \(old.title), which has no steps, from the app's start. What is pressed then replaces the opening screen, any \
                accepted ones of it and what was recorded with it\(keepMocks ? ", but not its mocked answers" : ", also mocked answers, which keep_mocks keeps"): \
                \(count(answers: gone)).
                """, code: try? args.string("code")) { return MCPResult(text: ask) }
        }
        let fromStep = from.flatMap { old?.test.steps[$0 - 1].id }
        let title = oneLine(old?.test.name ?? name!), firebaseDebug = try? args.bool("firebase_debug")
        try await opening.begin(app, "\(app) on \(sim.label) to record “\(title)”", hasRemote: true) { [self] in
            do {
                let live = try await scout.get("/api/live", as: LiveState.self)
                // The recording opens the app again by itself, but only an open session can press.
                if !(live.status == .ready && live.udid == sim.udid && live.bundleId == app) {
                    try await scout.openLive(LiveStartRequest(udid: sim.udid, bundleId: app), poll: poll)
                }
                var made: UITestCase?, others = ""
                if let name {
                    let same = try await scout.tests(of: app).filter { $0.name == name }.map(\.id)
                    if !same.isEmpty { others = " Another test is called “\(title)” already (\(same.joined(separator: ", "))); it stays as it is." }
                    made = try await scout.send("POST", "/api/tests", body: ["name": name, "bundleId": app, "udid": sim.udid], as: UITestCase.self)
                }
                let id = made?.id ?? old!.test.id, steps = old?.test.steps.map(\.id) ?? []
                await opening.records(.init(test: id, steps: steps, isNew: made != nil))
                let notes: String
                do { notes = try await record(app, sim, id, title, steps: steps, from: from, fromStep: fromStep, keepMocks: keepMocks,
                                              firebaseDebug: firebaseDebug) } catch {
                    if made != nil {
                        // In a task of its own, as this one may be cancelled.
                        await Task { [scout] in _ = try? await scout.data("DELETE", "/api/tests/\(app)/\(id)") }.value
                    }
                    throw error
                }
                return .init(text: "Recording “\(title)” (\(id)) of \(app) on \(sim.label)\(notes)\(others) Every press is a step now: call press, "
                    + "then stop_recording at the end. A person can watch at \(page).", hasScreen: true)
            } catch { throw helped(error) }
        }
        return try await screen(until: deadline, call)
    }

    /// Starts SCOUT's recording and returns how it began.
    private func record(_ app: String, _ sim: Simulator, _ id: String, _ title: String, steps: [String], from: Int?,
                        fromStep: String?, keepMocks: Bool, firebaseDebug: Bool?) async throws -> String {
        struct Start: Encodable { var udid, bundleId, testId: String; var fromStepId: String?; var keepMocks: Bool; var firebaseDebug: Bool? }
        struct LeadFailed: Decodable { var leadFailed: String; var from: Int }
        let start = Start(udid: sim.udid, bundleId: app, testId: id, fromStepId: fromStep, keepMocks: keepMocks, firebaseDebug: firebaseDebug)
        let answer = try await scout.data("POST", "/api/record/start", body: try JSONEncoder().encode(start))
        guard let from else { return ", from the app's start." }
        if let failed = try? JSONDecoder().decode(LeadFailed.self, from: answer) {
            let why = "The steps before step \(from) couldn't all be played: \(oneLine(Masking.body(failed.leadFailed)))."
            guard failed.from < from else {
                return ". \(why) What is pressed now replaces the saved steps from step \(failed.from) on. "
                    + "To keep the test as it was, call stop_recording before any press."
            }
            let more = "Recording from step \(failed.from) on replaces more than was agreed"
            // In a task of its own, as this one may be cancelled.
            throw await Task { [self] in
                let now: UITestCase
                do { now = try await stop() } catch let error as MCPToolError where error.message == notRecording {
                    // Someone else stopped it.
                    guard let t = try? await saved(app, id) else {
                        return MCPToolError(message: "\(why) \(more), so it was to be stopped, but someone else had done that — "
                            + "call get_test to see how “\(title)” is now")
                    }
                    now = t.test
                } catch {
                    let message = (error as? MCPToolError)?.message ?? error.localizedDescription
                    let screen = try? await scout.get("/api/live/screen", as: LiveScreen.self)
                    if let screen, screen.recordedSteps == nil {
                        return MCPToolError(message: "\(why) \(more), so it was stopped, but with an error: \(message). It doesn't run any more — "
                            + "call get_test to see how “\(title)” is now")
                    }
                    return MCPToolError(message: "\(why) \(more), but it couldn't be stopped: \(message). "
                        + "It \(screen == nil ? "may still run" : "still runs") — call stop_recording before any press")
                }
                guard now.steps.map(\.id) == steps else {
                    return MCPToolError(message: "\(why) \(more), so it was stopped, but “\(title)” isn't as it was: "
                        + "its steps changed meanwhile — call get_test to see them")
                }
                return MCPToolError(message: "\(why) The recording was stopped before any press, so “\(title)” is as it was. \(more): "
                    + "for that, call start_recording with `from_step` \(failed.from), which needs a new code")
            }.value
        }
        // SCOUT answers the same when a person stopped it while it played the steps before.
        if let s = try? await scout.get("/api/live/screen", as: LiveScreen.self), s.recordedSteps == nil {
            throw MCPToolError(message: "It was stopped before it recorded anything, and the test is as it was — call start_recording to try again")
        }
        return ", from step \(from) on."
    }

    /// SCOUT saves the test then, so no edit may have read it before.
    private func stop() async throws -> UITestCase {
        try await edits.run { try await scout.send("POST", "/api/record/stop", body: nil, as: UITestCase.self) }
    }

    fileprivate func stopRecording() async throws -> String {
        // Only the screen tells; the saved test looks the same whether its steps are new or not.
        let pressed = try? await scout.get("/api/live/screen", as: LiveScreen.self).recordedSteps
        let starting = await opening.starting, t: UITestCase
        do { t = try await stop() } catch {
            if (error as? MCPToolError)?.message == notRecording, case .working(let what) = try await opening.wait(until: .now, poll: poll) {
                throw MCPToolError(message: "SCOUT is still opening \(what), so there is no recording to stop yet — call get_screen to wait for it")
            }
            // SCOUT ends a recording also when it can't save it.
            if let e = error as? MCPToolError, e.message != notRecording,
               let screen = try? await scout.get("/api/live/screen", as: LiveScreen.self), screen.recordedSteps == nil {
                throw MCPToolError(message: "\(e.message). The recording has ended, and what was pressed may not be saved — "
                    + "call get_test to see how the test is now")
            }
            throw helped(error)
        }
        let title = "“\(oneLine(t.name))” (\(t.id))"
        if let starting, starting.test == t.id, starting.steps == t.steps.map(\.id), await opening.cancel(starting) {
            return "Stopped. The recording was cancelled while the app was still opening, so nothing was recorded. "
                + (starting.isNew ? "Its new test \(title) is deleted." : "\(title) is as it was.") + " start_recording starts another."
        }
        await opening.drop()
        guard !t.steps.isEmpty else {
            return "Stopped. \(title) has no steps, as nothing was pressed. "
                + "Record it with start_recording and `test`, or call delete_test."
        }
        if pressed == 0 {
            return "Stopped. Nothing was recorded, as nothing was pressed: \(title) is as it was, with \(count(t.steps.count, "step"))."
        }
        return shorten("Stopped. \(title) has \(count(t.steps.count, "step"))"
            + (pressed == nil ? ". SCOUT couldn't tell whether any is new" : "") + ":\n" + stepLines(t).joined(separator: "\n")
            + "\nNow call add_check for what each step must show.")
    }

    /// An error of the Host with the tool that helps, where it names none.
    func helped(_ error: Error) -> Error {
        guard let message = (error as? MCPToolError)?.message else { return error }
        switch message {
        case "A test is playing — stop it first": return MCPToolError(message: "A test is playing — wait for it or call stop_run")
        case "Already recording": return MCPToolError(message: "Already recording — call stop_recording first")
        case stillComparing:
            return MCPToolError(message: "The screens of this test are still being compared — call get_run with `wait` true, then try again")
        case notRecording: return MCPToolError(message: "Not recording — start_recording starts one")
        default: return error
        }
    }
}

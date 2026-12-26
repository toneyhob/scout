import CryptoKit
import Foundation
import Shared
import UITest

/// The queue that run_tests started, or that get_run saw playing: what get_run and make_report mean without inputs.
actor LastQueue {
    struct Queue { var app: String; var tests: [String]; var since: Double }

    private(set) var queue: Queue?

    func began(_ q: Queue) { queue = q }

    func saw(_ p: RunProgress) {
        let started = (p.finished.values.map(\.startedAt) + [p.current?.startedAt].compactMap { $0 }).min()
        if let queue, started == nil, queue.app == p.bundleId, queue.tests == p.queue { return }
        queue = Queue(app: p.bundleId, tests: p.queue, since: started ?? Date().timeIntervalSince1970)
    }
}

extension MCPTool {
    static func runs(_ c: ToolContext) -> [MCPTool] {
        let group = "Runs and reports", test = MCPField.test, app = MCPField.ofApp
        let ofTest = MCPField(name: "test", type: .string, description: "The test's id or exact name. Without it: the tests played last.")
        let run = MCPField(name: "run", type: .string, description: "The id of one of the test's last 10 runs. The newest if left out.")
        return [
            MCPTool(name: "run_tests", title: "Play tests", group: group, description: """
                Plays UI tests of an app one after another on a tvOS Simulator and answers their results, as get_run does. After \
                45 seconds it answers how far it is instead, and get_run with `wait` goes on waiting. Report a failing check to the \
                person; don't change the check to make it pass.
                """, input: [
                    MCPField(name: "tests", type: .strings, description: "Ids or exact names, in the order to play. All of the app if left out."),
                    MCPField(name: "app", type: .string, description: """
                        The app's bundle id. Can be left out for the app that is open in SCOUT, or when `tests` are found without it.
                        """),
                    .simulator,
                    MCPField(name: "wait", type: .bool, description: "false answers as soon as they started. true if left out."),
                ]) { args, call in
                MCPResult(text: try await c.runTests(args, call))
            },
            MCPTool(name: "get_run", title: "Read results", group: group, description: """
                Answers what is playing; otherwise the results of the tests played last or of one test: each step, failing checks with \
                what was expected and found, and screens that differ from the baseline. Report failures to the person; make_report \
                makes a file of them.
                """, input: [
                    ofTest, run, MCPField(name: "wait", type: .bool, description: "true waits up to 45 seconds for tests that are playing to end."), app,
                ], readOnly: true) { args, call in
                MCPResult(text: try await c.getRun(args, call))
            },
            MCPTool(name: "stop_run", title: "Stop playing", group: group, description: """
                Stops the tests that are playing: the step under way ends first and the tests after it are not played. Then get_run \
                with `wait` answers what was played.
                """, input: []) { _, _ in
                MCPResult(text: try await c.stopRun())
            },
            MCPTool(name: "accept_screens", title: "Accept screens", group: group, description: """
                Makes the screens of a run that differ or have no baseline yet the new baseline that later runs are compared with. Use \
                it only when the person says that the new look is right. The first call changes nothing: it answers which screens and \
                a code to use once the person agrees.
                """, input: [
                    test, run, MCPField(name: "step", type: .integer, description: "Only the screen of this step, from 1; 0 is the opening screen."),
                    MCPField.code, app,
                ], asksFirst: true) { args, _ in
                MCPResult(text: try await c.acceptScreens(args))
            },
            MCPTool(name: "compare_screens", title: "Compare screens again", group: group, description: """
                Compares the screens of a run again with the baselines as they are now, without playing the test, and answers which \
                differ and where. Use it after a baseline changed; a run is compared by itself when it ends.
                """, input: [test, run, app]) { args, _ in
                MCPResult(text: try await c.compareScreens(args))
            },
            MCPTool(name: "make_report", title: "Make a report", group: group, description: """
                Writes a report of runs for QA, one HTML file with results, screens and API calls, and answers its path to give to the \
                person. Without inputs it is about the tests played last with run_tests.
                """, input: [
                    MCPField(name: "runs", type: .strings, description: "Ids of runs of one app, from get_run. The tests played last if left out."),
                    MCPField(name: "test", type: .string, description: "Id or exact name of a test: its `runs`, or its newest run without them."),
                    MCPField(name: "title", type: .string, description: "The title. The test's or the app's name if left out."),
                    MCPField(name: "language", type: .oneOf(["en", "th"]), description: "Of the report. en if left out."), app,
                ]) { args, _ in
                MCPResult(text: try await c.makeReport(args))
            },
        ]
    }
}

// MARK: - A run as text

/// One screen of a run, with the test as it is now: `step` is nil when it is no longer in it.
private struct RunScreen {
    var id: String
    var step: Int?
    var name: String
    var result: ScreenResult?

    /// As the page offers it.
    var canAccept: Bool { step != nil && (result?.status == .differs || result?.status == .noBaseline) }
}

private struct RunText {
    var run: TestRun
    var saved: SavedTest
    /// The test's steps as text.
    var steps: [String]

    private let words = ReportText.en
    private var test: UITestCase { saved.test }

    init(_ run: TestRun, of saved: SavedTest, steps: [String]) { self.run = run; self.saved = saved; self.steps = steps }

    var title: String { "\(saved.title), run \(run.id)" }

    var screens: [RunScreen] {
        (run.launch.map { [RunScreen(id: LaunchScreen.id, step: 0, name: "0. opening screen", result: $0.screen)] } ?? []) + run.steps.map { s in
            let i = test.steps.firstIndex { $0.id == s.stepId }
            return RunScreen(id: s.stepId, step: i.map { $0 + 1 }, name: i.map { steps[$0] } ?? "a step no longer in the test",
                             result: s.screen)
        }
    }

    private func isPlayed(_ s: RunStep) -> Bool { s.status == .passed || s.status == .failed || s.status == .skipped && s.startedAt != nil }

    /// Each step, or only what needs a look when not `whole`.
    func text(whole: Bool) -> String {
        let left = run.steps.count { !isPlayed($0) }
        var lines = ["\(title), \(run.status.rawValue), \(clock(run.startedAt, "yyyy-MM-dd HH:mm")) on \(run.device) \(run.osVersion): "
            + "\(run.summary.passed) passed, \(run.summary.failed) failed" + (left > 0 ? ", \(left) not played" : "")]
        if test.updatedAt > run.startedAt {
            lines.append("The test was changed after this run. Steps are numbered as they are in it now.")
        }
        if let error = run.error { lines.append("Error: \(Masking.body(error))") }
        if let warning = run.warning { lines.append("Note: \(Masking.body(warning))") }
        let names = screens.map(\.name)
        if let l = run.launch {
            let failed = l.checks.contains { !$0.passed }
            let more = checks(l.checks, now: test.launchChecks) + misses(l.dataMisses) + screen(l.screen)
            if whole || failed || !more.isEmpty {
                let state = failed ? "failed" : l.unjudged == true ? "stopped" : "passed"
                lines.append("\(names[0]): \(state)\(l.settled ? "" : " (\(words.unsettled(l.settleReason)))")")
                lines += more
            }
        }
        for (s, name) in zip(run.steps, names.suffix(run.steps.count)) {
            let more = failure(s) + checks(s.checks, now: test.steps.first { $0.id == s.stepId }?.checks ?? []) + misses(s.dataMisses) + screen(s.screen)
            guard whole || isPlayed(s) && (s.status != .passed || !more.isEmpty) else { continue }
            let state = !isPlayed(s) ? "not played" : s.status == .skipped ? "stopped" : s.status.rawValue
            lines.append("\(name): \(state)" + (s.status == .passed && !s.settled ? " (\(words.unsettled(s.settleReason)))" : ""))
            lines += more
        }
        if run.screensPending { lines.append("Its screens are still being compared: call get_run with `test`, `run` and `wait` for that.") }
        if screens.contains(where: { $0.result?.status == .differs }) {
            lines.append("If the person says that the new look is right, accept_screens makes these screens the baseline; compare_screens compares them again.")
        }
        return lines.joined(separator: "\n")
    }

    private func failure(_ s: RunStep) -> [String] {
        guard s.status == .failed, s.error != nil || s.expected != nil || s.actual != nil else { return [] }
        return ["   " + ([s.error.map(Masking.body)].compactMap { $0 }
            + (s.expected == nil && s.actual == nil ? [] : [difference(s.expected ?? "", s.actual ?? "")])).joined(separator: ": ")]
    }

    private func difference(_ expected: String, _ actual: String) -> String {
        "expected \(shorten(Masking.body(expected), limit: 1_000)), found \(shorten(Masking.body(actual), limit: 1_000))"
    }

    private func checks(_ results: [CheckResult], now: [Check]) -> [String] {
        results.filter { !$0.passed }.map { r in
            "   \(now.first { $0.id == r.checkId }.map { masked($0).describe } ?? "a check no longer in the test"): \(difference(r.expected, r.actual))"
        }
    }

    private func misses(_ all: [RunRequest]) -> [String] {
        all.map(masked).map { "   \(words.dataMiss): \($0.method ?? "GET") \($0.host ?? "")\($0.path ?? "")\($0.op.map { " (\($0))" } ?? "")" }
    }

    /// Nothing for a screen that matches.
    func screen(_ r: ScreenResult?) -> [String] {
        guard let r else { return [] }
        switch r.status {
        case .match: return []
        case .skipped: return ["   " + words.skipped(r.skip ?? .notPlayed)]
        case .noBaseline: return ["   " + words.noBaseline]
        case .newBaseline: return ["   " + words.newBaseline]
        case .differs:
            let what = r.sizeMismatch ? words.differsInSize
                : r.diffPercent.map { words.differsBy(String(format: $0 < 0.01 ? "%.2g" : "%.2f", $0)) } ?? words.screenDiffers
            return ["   " + what + (r.realApi ? ". \(words.realApi)" : "")] + r.spots.prefix(10).map { "      " + spot($0) }
                + (r.spots.count > 10 ? ["      and \(count(r.spots.count - 10, "more place"))"] : [])
        }
    }

    private func spot(_ s: ScreenSpot) -> String {
        let a = "“\(s.a ?? "")”", b = "“\(s.b ?? "")”"
        switch s.kind {
        case .focusMoved: return "focus is on \(b), was on \(a)"
        case .moved:
            let dx = s.dx ?? 0, dy = s.dy ?? 0
            let way = abs(dx) > abs(dy) ? (dx < 0 ? "left" : "right") : dy < 0 ? "up" : "down"
            return "\(a) moved \(way) by \(Int(max(abs(dx), abs(dy)).rounded()))"
        case .missing: return "\(a) is missing"
        case .appeared: return "\(a) is new"
        case .relabeled: return "\(a) is \(b) now"
        case .changed:
            func percent(_ v: Double) -> Int { Int((v * 100).rounded()) }
            return "the picture changed \(percent(s.x))% from the left, \(percent(s.y))% from the top, \(percent(s.w))% wide, \(percent(s.h))% high"
        }
    }
}

// MARK: - Playing

private extension ToolContext {
    func notPlayed(_ t: SavedTest) -> MCPToolError { MCPToolError(message: "\(t.title) hasn't been played yet — run_tests plays it") }

    func render(_ run: TestRun, of t: SavedTest) -> RunText { RunText(run, of: t, steps: stepLines(t.test, checks: false)) }

    /// What plays now, remembered for later calls without inputs.
    func progress() async throws -> RunProgress? {
        let now = try await scout.get("/api/run", as: RunNow.self).run
        if let now { await queue.saw(now) }
        return now
    }

    /// What still plays at `deadline`; nil when it ended.
    func waitForQueue(until deadline: ContinuousClock.Instant, _ call: MCPCall) async throws -> RunProgress? {
        var nextReport = ContinuousClock.now
        while let p = try await progress() {
            guard ContinuousClock.now < deadline else { return p }
            if ContinuousClock.now >= nextReport {
                nextReport += .seconds(5)
                await call.progress("Playing test \(p.index + 1) of \(p.queue.count)\(step(p)).")
            }
            try await Task.sleep(for: poll)
        }
        return nil
    }

    func step(_ p: RunProgress) -> String {
        guard p.phase == .playing, let steps = p.current?.steps, !steps.isEmpty else { return ", opening the app" }
        return ", step \(steps.firstIndex { $0.status == .pending }.map { $0 + 1 } ?? steps.count) of \(steps.count)"
    }

    /// The tests that play now, one line each.
    func text(_ p: RunProgress) async throws -> String {
        let names = Dictionary(try await scout.tests(of: p.bundleId).map { ($0.id, "“\($0.name)”") }) { $1 }
        func name(_ id: String) -> String { names[id] ?? id }
        // While the next test opens there is no current one.
        let current = p.current?.testId ?? (p.queue.indices.contains(p.index) ? p.queue[p.index] : "")
        var lines = ["Playing \(name(current)), test \(p.index + 1) of \(p.queue.count) of \(p.bundleId) on the Simulator \(p.udid)\(step(p))."]
        lines += p.queue.compactMap { id in
            p.finished[id].map { "\(name(id)): \($0.status.rawValue), \($0.passed) passed, \($0.failed) failed, run \($0.id)" }
        }
        let left = p.queue.dropFirst(p.index + 1).filter { p.finished[$0] == nil }
        if !left.isEmpty { lines.append("Still to play: " + left.map(name).joined(separator: ", ")) }
        return shorten(lines.joined(separator: "\n"), limit: 5_000)
    }

    func stillWorking(_ p: RunProgress) async throws -> String {
        "Still working. \(try await text(p))\nCall get_run with `wait` true to go on waiting, or stop_run to stop it."
    }

    func runTests(_ args: MCPArguments, _ call: MCPCall) async throws -> String {
        let deadline = ContinuousClock.now + limit
        let (app, tests) = try await testsToPlay(args)
        let sim = try await scout.simulator(try? args.string("simulator"))
        guard sim.isTV else { throw MCPToolError(message: "Playing tests works on tvOS only, and \(sim.label) isn't") }
        struct Start: Encodable { var udid, bundleId: String; var testIds: [String] }
        let since = Date().timeIntervalSince1970
        do { try await scout.post("/api/run/start", Start(udid: sim.udid, bundleId: app, testIds: tests.map(\.id))) } catch {
            guard (error as? MCPToolError)?.message != "Already playing a test" else {
                throw MCPToolError(message: "Tests are playing already — get_run shows them and can wait, stop_run stops them")
            }
            throw await advised(error)
        }
        await queue.began(.init(app: app, tests: tests.map(\.id), since: since))
        await opening.drop()
        let what = "\(count(tests.count, "test")) of \(app) on \(sim.label)"
        guard (try? args.bool("wait")) ?? true else {
            return "Playing \(what). get_run shows how far it is, and waits for the results with `wait` true. A person can watch at \(page)."
        }
        if let p = try await waitForQueue(until: deadline, call) { return try await stillWorking(p) }
        return "\(what.prefix(1).uppercased() + what.dropFirst()): done.\n\n" + (try await lastResults(until: deadline))
    }

    func testsToPlay(_ args: MCPArguments) async throws -> (app: String, tests: [TestSummary]) {
        let wanted = try? args.strings("tests"), given = try? args.string("app")
        if wanted?.isEmpty == true { throw MCPToolError(message: "`tests` is empty — leave it out to play all tests of the app") }
        guard let wanted else {
            var app = given
            if app == nil { app = try await scout.get("/api/live", as: LiveState.self).bundleId }
            guard let app else { throw MCPToolError(message: "No app is open — give the app's bundle id as `app`; list_tests shows the tests") }
            let tests = try await scout.tests(of: app)
            guard !tests.isEmpty else { throw MCPToolError(message: "\(app) has no tests yet — start_recording makes one") }
            return (app, tests)
        }
        let all: [TestSummary] = if let given { try await scout.tests(of: given) } else { try await testsOfApps() }
        let owner = given ?? "an app that is open or installed on a running Simulator (for another, give `app`)"
        var tests: [TestSummary] = []
        for name in wanted {
            let test = try scout.test(name, in: all, of: owner)
            if !tests.contains(where: { $0.id == test.id }) { tests.append(test) }
        }
        guard Set(tests.map(\.bundleId)).count == 1 else {
            throw MCPToolError(message: "These are tests of several apps — play those of one app at a time:\n"
                + tests.map { "\($0.name) (\($0.id)), \($0.bundleId)" }.joined(separator: "\n"))
        }
        return (tests[0].bundleId, tests)
    }

    func stopRun() async throws -> String {
        let p = try await progress()
        do { _ = try await scout.data("POST", "/api/run/stop") } catch let e as MCPToolError where e.message == "Not playing" {
            throw MCPToolError(message: "No test is playing — get_run shows the last results")
        }
        var sofar = ""
        if let p { sofar = " Until now:\n" + (try await text(p)) }
        return "Stopping. The step under way ends first.\(sofar)\nCall get_run with `wait` true for the results."
    }

    // MARK: Results

    func getRun(_ args: MCPArguments, _ call: MCPCall) async throws -> String {
        let deadline = ContinuousClock.now + limit, wait = (try? args.bool("wait")) ?? false, runId = try? args.string("run")
        let t = args.has("test") ? try await test(args) : nil
        if runId != nil, t == nil { throw MCPToolError(message: "`run` goes with `test`, the test it is a run of") }
        // A test that has ended in the queue has its result already.
        if let p = try await progress(), t.map({ p.bundleId == $0.test.bundleId && p.queue.contains($0.test.id) && p.finished[$0.test.id] == nil }) ?? true,
           runId == nil || runId == p.current?.id {
            guard wait else { return try await text(p) + "\nCall get_run with `wait` true for the results, or stop_run to stop it." }
            if let p = try await waitForQueue(until: deadline, call) { return try await stillWorking(p) }
        }
        guard let t else { return try await lastResults(until: wait ? deadline : .now) }
        return shorten(render(try await compared(run(runId, of: t), until: wait ? deadline : .now), of: t).text(whole: true))
    }

    /// The run with this id, or the newest that ended.
    func run(_ id: String?, of t: SavedTest) async throws -> TestRun {
        var id = id
        if id == nil { id = try await runs(of: t.test.bundleId, t.test.id).first { $0.status != .running }?.id }
        guard let id else { throw notPlayed(t) }
        do { return try await scout.get("\(t.path)/runs/\(id)", as: TestRun.self) } catch is MCPToolError {
            throw MCPToolError(message: "\(t.title) has no run \(id): SCOUT keeps the last \(TestStore.maxRuns) — get_run without `run` shows the newest")
        }
    }

    /// Newest first.
    func runs(of app: String, _ test: String) async throws -> [RunSummary] {
        try await scout.get("/api/tests/\(app)/\(test)/runs", as: Items<RunSummary>.self).items
    }

    /// `run` once its screens are compared, which goes on after the last step; as it is at `deadline`.
    func compared(_ run: TestRun, until deadline: ContinuousClock.Instant) async throws -> TestRun {
        var run = run
        while run.screensPending, ContinuousClock.now < deadline {
            try await Task.sleep(for: poll)
            run = try await scout.get("/api/tests/\(run.bundleId)/\(run.testId)/runs/\(run.id)", as: TestRun.self)
        }
        return run
    }

    /// The run each test of the last queue made; nil for one that wasn't played.
    func lastRuns() async throws -> (app: String, runs: [(test: String, run: RunSummary?)])? {
        guard let q = await queue.queue else { return nil }
        var all: [(String, RunSummary?)] = []
        for id in q.tests { all.append((id, try await runs(of: q.app, id).last { $0.startedAt >= q.since && $0.status != .running })) }
        return (q.app, all)
    }

    func lastResults(until deadline: ContinuousClock.Instant) async throws -> String {
        guard let last = try await lastRuns() else {
            throw MCPToolError(message: "Nothing is playing, and nothing was played since these tools started — give `test` for its last run, "
                + "or play tests with run_tests")
        }
        var parts: [String] = []
        for (id, summary) in last.runs {
            let t = try await saved(last.app, id)
            guard let summary else {
                parts.append("\(t.title): not played")
                continue
            }
            parts.append(render(try await compared(run(summary.id, of: t), until: deadline), of: t).text(whole: last.runs.count == 1))
        }
        return shorten(parts.joined(separator: "\n\n"))
            + (parts.count > 1 ? "\n\nget_run with `test` shows every step of one test; make_report makes a file of all." : "")
    }
}

// MARK: - Screens and reports

private extension ToolContext {
    func checkNotQueued(_ t: SavedTest) async throws {
        if let p = try await progress(), p.bundleId == t.test.bundleId, p.queue.contains(t.test.id) { throw busy(MCPToolError(message: Busy.playing))! }
    }

    func acceptScreens(_ args: MCPArguments) async throws -> String {
        let t = try await test(args), step = try? args.int("step"), run = try await run(try? args.string("run"), of: t)
        try await checkNotQueued(t)
        let r = render(run, of: t)
        guard !run.screensPending else {
            throw MCPToolError(message: "The screens of \(r.title) are still being compared — call get_run with `wait` true, then try again")
        }
        var screens = r.screens.filter(\.canAccept)
        if let step {
            let id = try t.stepId(step)
            screens = screens.filter { $0.id == id }
            guard !screens.isEmpty else {
                let why = r.screens.first { $0.id == id }?.result.map {
                    $0.status == .match ? "it matches the baseline" : r.screen($0).joined().trimmingCharacters(in: .whitespaces)
                }
                throw MCPToolError(message: "\(stepName(step)) has no screen to accept in \(r.title)\(why.map { ": \($0)" } ?? "")")
            }
        }
        guard !screens.isEmpty else {
            throw MCPToolError(message: "\(r.title) has no screens to accept: none differs from its baseline — compare_screens compares them again")
        }
        // The images themselves: an older run doesn't know that a newer one's screens were accepted since.
        let key = TestStore(root: URL(fileURLWithPath: "/")).baselineKey(device: run.device, osVersion: run.osVersion)
        var target = [t.path, run.id]
        for s in screens {
            let image = try? await scout.data("GET", "\(t.path)/baselines/\(key)/\(s.id)")
            target.append(s.id + " " + (image.map { SHA256.hash(data: $0).description } ?? "none"))
        }
        let lines = screens.map { s in
            // As of the last comparison; the baseline can have changed since.
            let old = switch s.result?.baseline {
            case nil: "which had no baseline"
            case "recording": "compared with the recording"
            case let id?: "compared with the screen accepted from run \(id)"
            }
            return ([s.name + ", " + old] + r.screen(s.result)).joined(separator: "\n")
        }
        if let ask = await confirmations.check(tool: "accept_screens", target: target.joined(separator: "\n"), impact: """
            This makes \(count(screens.count, "screen")) of \(r.title), played \(clock(run.startedAt, "yyyy-MM-dd HH:mm")), the new baseline \
            for \(run.device) \(run.osVersion). Later runs pass when they look like these, and the old baseline can't be brought back:
            \(shorten(lines.joined(separator: "\n"), limit: 5_000))
            """, code: try? args.string("code")) { return ask }

        let body = try step.map { _ in try JSONEncoder().encode(["stepId": screens[0].id]) }
        let now: TestRun
        do {
            now = try JSONDecoder().decode(TestRun.self, from: await scout.data("POST", "\(t.path)/runs/\(run.id)/accept", body: body))
        } catch { throw helped(error) }
        let after = render(now, of: t), left = after.screens.filter(\.canAccept)
        let accepted = screens.filter { s in !left.contains { $0.id == s.id } }
        return shorten("Accepted \(count(accepted.count, "screen")) of \(r.title) as the baseline. " + differing(after))
    }

    func compareScreens(_ args: MCPArguments) async throws -> String {
        let t = try await test(args), run = try await run(try? args.string("run"), of: t)
        do {
            let now = render(try await scout.send("POST", "\(t.path)/runs/\(run.id)/compare", body: nil, as: TestRun.self), of: t)
            return shorten("Compared \(now.title). " + differing(now))
        } catch { throw helped(error) }
    }

    func differing(_ r: RunText) -> String {
        let results = r.screens.compactMap(\.result), differ = results.count { $0.status == .differs }
        let lines = r.screens.filter { !r.screen($0.result).isEmpty }.map { ([$0.name + ":"] + r.screen($0.result)).joined(separator: "\n") }
        return "\(count(differ, "screen")) differ\(differ == 1 ? "s" : "") from the baseline, \(results.count { $0.status == .match }) the same."
            + lines.map { "\n" + $0 }.joined()
            + (differ > 0 ? "\nIf the person says that the new look is right, accept_screens makes them the baseline." : "")
    }

    func makeReport(_ args: MCPArguments) async throws -> String {
        struct Wanted: Encodable { var testId: String; var runId: String? }
        struct Report: Encodable { var bundleId: String; var runs: [Wanted]; var title: String?; var lang: String }
        let ids = ((try? args.strings("runs")) ?? []).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var app: String, wanted: [Wanted], notPlayed: [String] = []
        if args.has("test") {
            let t = try await test(args)
            app = t.test.bundleId
            if ids.isEmpty { wanted = [Wanted(testId: t.test.id, runId: try await run(nil, of: t).id)] } else {
                wanted = ids.map { Wanted(testId: t.test.id, runId: $0) }
            }
        } else if !ids.isEmpty {
            // A run is stored with its test, so look through them.
            var tests: [TestSummary] = [], found: [String: TestSummary] = [:]
            if let given = try? args.string("app") { tests = try await scout.tests(of: given) } else { tests = try await testsOfApps() }
            for t in tests where found.count < ids.count {
                for run in try await runs(of: t.bundleId, t.id) where ids.contains(run.id) { found[run.id] = t }
            }
            if let gone = ids.first(where: { found[$0] == nil }) {
                throw MCPToolError(message: "There is no run \(gone): SCOUT keeps the last \(TestStore.maxRuns) of a test — get_run with `test` shows the newest")
            }
            app = found[ids[0]]!.bundleId
            guard found.values.allSatisfy({ $0.bundleId == app }) else {
                throw MCPToolError(message: "These are runs of several apps — make one report for each app")
            }
            wanted = ids.map { Wanted(testId: found[$0]!.id, runId: $0) }
        } else {
            if let p = try await progress() {
                throw MCPToolError(message: "Tests are still playing, so there is no report yet — call get_run with `wait` true first.\n" + (try await text(p)))
            }
            guard let last = try await lastRuns() else {
                throw MCPToolError(message: "No tests were played since these tools started — give `test` or `runs`, or play tests with run_tests")
            }
            app = last.app
            wanted = last.runs.compactMap { id, run in run.map { Wanted(testId: id, runId: $0.id) } }
            let names = Dictionary(try await scout.tests(of: app).map { ($0.id, "“\($0.name)”") }) { $1 }
            notPlayed = last.runs.filter { $0.run == nil }.map { names[$0.test] ?? $0.test }
            guard !wanted.isEmpty else { throw MCPToolError(message: "None of the last tests was played to a result — call run_tests again") }
        }
        let report = Report(bundleId: app, runs: wanted, title: try? args.string("title"), lang: (try? args.string("language")) ?? "en")
        let file: ReportFile
        do { file = try await scout.send("POST", "/api/reports", body: report, as: ReportFile.self) } catch { throw helped(error) }
        return "Wrote a report of \(count(wanted.count, "run")) of \(app) to \(file.path) (\(max(1, file.size / 1000)) KB). It opens in any browser."
            + (notPlayed.isEmpty ? "" : "\nNot in it, as they weren't played: \(notPlayed.joined(separator: ", "))")
    }
}

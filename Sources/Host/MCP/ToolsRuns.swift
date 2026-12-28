import CryptoKit
import Foundation
import Shared
import UITest

/// The queue that run_tests started, or that get_run saw playing: what get_run and make_report mean without inputs.
actor LastQueue {
    struct Queue {
        var app: String
        var tests: [String]
        var since: Double
        /// When it was first seen to have ended.
        var ended: Double?
        /// The ids of the runs it was seen to make, by test.
        var runs: [String: String] = [:]

        func isOf(_ app: String, _ tests: [String]) -> Bool { self.app == app && self.tests == tests }

        /// Its run of `test`. The Host doesn't keep which runs a queue made, so one it wasn't seen to make goes by its time.
        func run(of test: String, in all: [RunSummary]) -> RunSummary? {
            let ended = all.filter { $0.status != .running }
            return ended.first { $0.id == runs[test] }
                ?? ended.last { $0.startedAt >= since && $0.startedAt <= self.ended ?? .infinity }
        }
    }

    private(set) var queue: Queue?
    /// One seen later that no run was seen of: its first test was still opening, or it is a recording that first plays the steps
    /// before it, which saves no run. `since` is when it was last seen so, before any run it can make.
    private(set) var unsure: Queue?

    func began(_ q: Queue) { queue = q; unsure = nil }

    /// `now` is from before SCOUT was asked: a run can begin while its answer is on the way.
    func saw(_ p: RunProgress?, at now: Double) {
        guard let p else {
            if queue?.ended == nil { queue?.ended = now }
            if unsure?.ended == nil { unsure?.ended = now }
            return
        }
        var runs = p.finished
        if let current = p.current { runs[current.testId] = current.summary }
        // The run of such a recording doesn't wait for a comparison of its screens.
        if !p.finished.isEmpty || p.current?.screensPending == true {
            began(Queue(app: p.bundleId, tests: p.queue, since: runs.values.map(\.startedAt).min() ?? now, runs: runs.mapValues(\.id)))
        } else {
            unsure = Queue(app: p.bundleId, tests: p.queue, since: now)
        }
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
                    .firebaseDebug,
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
                differ and where. Use it after a baseline changed; a run is compared by itself when it ends. \
                A screen that has no baseline yet can become its first one, also when the run is old.
                """, input: [test, run, app]) { args, _ in
                MCPResult(text: try await c.compareScreens(args))
            },
            MCPTool(name: "make_report", title: "Make a report", group: group, description: """
                Writes a report of runs for QA, one HTML file with results, screens and API calls, and answers its path to give to the \
                person; `folder` saves it where the person wants it. Without inputs it is about the tests played last with run_tests.
                """, input: [
                    MCPField(name: "runs", type: .strings, description: "Ids of runs of one app, from get_run. The tests played last if left out."),
                    MCPField(name: "test", type: .string, description: "Id or exact name of a test: its `runs`, or its newest run without them."),
                    MCPField(name: "title", type: .string, description: "The title. The test's or the app's name if left out."),
                    MCPField(name: "language", type: .oneOf(["en", "th"]), description: "Of the report. en if left out."),
                    MCPField(name: "folder", type: .string,
                             description: "Full path of a folder to also save the report in. SCOUT's own folder only, if left out."), app,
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

/// How much of a run is written, so that an answer about many screens still fits.
private struct RunDetail {
    /// Of each error, expected and found text, in bytes.
    var text: Int
    /// Places of each screen that differs.
    var spots: Int

    static let all = RunDetail(text: 1_000, spots: .max)
    static let less = [RunDetail(text: 1_000, spots: 3), RunDetail(text: 1_000, spots: 0), RunDetail(text: 200, spots: 0)]

    /// What `write` makes with the most detail that fits in `limit`; `more` says how to read what is left out.
    static func fitted(_ limit: Int = 19_000, more: String, _ write: (RunDetail) -> String) -> String {
        let whole = write(.all)
        if whole.utf8.count <= limit { return whole }
        let less = less.map(write)
        return shorten(less.first { $0.utf8.count <= limit } ?? less[2], limit: limit) + "\nDetails were left out to keep this short: \(more)."
    }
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

    private var launchFailed: Bool { run.launch?.checks.contains { !$0.passed } ?? false }

    func head(_ detail: RunDetail) -> String {
        let left = run.steps.count { !isPlayed($0) }
        var lines = ["\(title), \(run.status.rawValue), \(clock(run.startedAt, "yyyy-MM-dd HH:mm")) on \(run.device) \(run.osVersion): "
            + "\(run.summary.passed) passed, \(run.summary.failed) failed" + (left > 0 ? ", \(left) not played" : "")]
        if test.updatedAt > run.startedAt {
            lines.append("The test was changed after this run. Steps are numbered as they are in it now.")
        }
        if let error = run.error { lines.append("Error: \(plain(error, detail.text))") }
        if let warning = run.warning { lines.append("Note: \(plain(warning, detail.text))") }
        if run.screensPending { lines.append("Its screens are still being compared: call get_run with `test`, `run` and `wait` for that.") }
        return lines.joined(separator: "\n")
    }

    /// What failed, with what was expected and found.
    func failures(_ detail: RunDetail) -> [String] {
        let names = screens.map(\.name)
        var lines: [String] = []
        if launchFailed, let l = run.launch {
            lines += ["\(names[0]): failed"] + checks(l.checks, now: test.launchChecks, detail) + misses(l.dataMisses)
        }
        for (s, name) in zip(run.steps, names.suffix(run.steps.count)) where s.status == .failed {
            lines += ["\(name): failed"] + failure(s, detail) + checks(s.checks, now: test.steps.first { $0.id == s.stepId }?.checks ?? [], detail)
                + misses(s.dataMisses)
        }
        return lines
    }

    /// The screens that differ, then what else is to be said of screens. Nothing for one that matches.
    func screens(_ detail: RunDetail) -> [String] {
        let differ = screens.filter { $0.result?.status == .differs }, others = screens.filter { $0.result?.status != .differs }
        let lines = (differ + others).filter { !screen($0.result, detail).isEmpty }.flatMap { ["\($0.name):"] + screen($0.result, detail) }
        let without = uncompared.compactMap(\.step), gone = uncompared.count - without.count
        return lines + (without.isEmpty ? [] : ["\(count(without.count, "screen")) not compared, for want of a picture that can be read: "
            + without.map(stepName).joined(separator: ", ")])
            + (gone == 0 ? [] : ["\(count(gone, "screen")) not compared, as the step\(gone == 1 ? " is" : "s are") no longer in the test"])
    }

    /// Played, but with no result.
    var uncompared: [RunScreen] {
        guard !run.screensPending else { return [] }
        let played = Set(run.steps.filter(isPlayed).map(\.stepId) + [LaunchScreen.id])
        return screens.filter { $0.result == nil && played.contains($0.id) }
    }

    /// Each step, or only those with something to say that isn't said by the others when not `whole`.
    func steps(whole: Bool) -> [String] {
        let names = screens.map(\.name)
        var lines: [String] = []
        if let l = run.launch {
            let more = launchFailed ? [] : misses(l.dataMisses)
            if whole || !more.isEmpty || l.unjudged == true {
                let state = launchFailed ? "failed" : l.unjudged == true ? "stopped" : "passed"
                lines += ["\(names[0]): \(state)\(l.settled ? "" : " (\(words.unsettled(l.settleReason)))")"] + more
            }
        }
        for (s, name) in zip(run.steps, names.suffix(run.steps.count)) {
            let more = s.status == .failed ? [] : misses(s.dataMisses), isStopped = isPlayed(s) && s.status == .skipped
            guard whole || isStopped || !more.isEmpty else { continue }
            let state = !isPlayed(s) ? "not played" : isStopped ? "stopped" : s.status.rawValue
            lines += ["\(name): \(state)" + (s.status == .passed && !s.settled ? " (\(words.unsettled(s.settleReason)))" : "")] + more
        }
        return lines
    }

    /// A text of the app or of an error, masked, on one line.
    private func plain(_ s: String, _ limit: Int) -> String { oneLine(shorten(Masking.body(s), limit: limit)) }

    private func failure(_ s: RunStep, _ detail: RunDetail) -> [String] {
        guard s.error != nil || s.expected != nil || s.actual != nil else { return [] }
        return ["   " + ([s.error.map { plain($0, detail.text) }].compactMap { $0 }
            + (s.expected == nil && s.actual == nil ? [] : [difference(s.expected ?? "", s.actual ?? "", detail)])).joined(separator: ": ")]
    }

    private func difference(_ expected: String, _ actual: String, _ detail: RunDetail) -> String {
        "expected \(plain(expected, detail.text)), found \(plain(actual, detail.text))"
    }

    private func checks(_ results: [CheckResult], now: [Check], _ detail: RunDetail) -> [String] {
        results.filter { !$0.passed }.map { r in
            let check = now.first { $0.id == r.checkId }.map { oneLine(masked($0).describe) } ?? "a check no longer in the test"
            return "   \(check): \(difference(r.expected, r.actual, detail))"
        }
    }

    private func misses(_ all: [RunRequest]) -> [String] {
        all.map(masked).map { "   \(words.dataMiss): " + oneLine("\($0.method ?? "GET") \($0.host ?? "")\($0.path ?? "")\($0.op.map { " (\($0))" } ?? "")") }
    }

    /// Nothing for a screen that matches.
    func screen(_ r: ScreenResult?, _ detail: RunDetail = .all) -> [String] {
        guard let r else { return [] }
        switch r.status {
        case .match: return []
        case .skipped: return ["   " + words.skipped(r.skip ?? .notPlayed)]
        case .noBaseline: return ["   " + words.noBaseline]
        case .newBaseline: return ["   " + words.newBaseline]
        case .differs:
            let what = r.sizeMismatch ? words.differsInSize
                : r.diffPercent.map { words.differsBy(String(format: $0 < 0.01 ? "%.2g" : "%.2f", $0)) } ?? words.screenDiffers
            // Equal ones once, with their count.
            let places = r.spots.map(spot).reduce(into: [(text: String, n: Int)]()) { all, text in
                if let i = all.firstIndex(where: { $0.text == text }) { all[i].n += 1 } else { all.append((text, 1)) }
            }
            let left = places.dropFirst(detail.spots).reduce(0) { $0 + $1.n }
            return ["   " + what + (r.realApi ? ". \(words.realApi)" : "")]
                + places.prefix(detail.spots).map { "      " + $0.text + ($0.n == 1 ? "" : " (\($0.n) times)") }
                + (left > 0 ? ["      \(count(left, "more place")) left out"] : [])
        }
    }

    private func spot(_ s: ScreenSpot) -> String {
        let a = "“\(plain(s.a ?? "", 200))”", b = "“\(plain(s.b ?? "", 200))”"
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
        let asked = Date().timeIntervalSince1970, now = try await scout.get("/api/run", as: RunNow.self).run
        await queue.saw(now, at: asked)
        return now
    }

    /// What still plays at `deadline`; nil when nothing plays, or what does isn't waited for.
    func waitForQueue(until deadline: ContinuousClock.Instant, _ call: MCPCall, while isWaitedFor: (RunProgress) -> Bool) async throws -> RunProgress? {
        var nextReport = ContinuousClock.now
        while let p = try await progress(), isWaitedFor(p) {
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
        let sim = try await scout.simulators().first { $0.udid == p.udid }?.label ?? p.udid
        let names = Dictionary(try await scout.tests(of: p.bundleId).map { ($0.id, "“\(oneLine($0.name))”") }) { $1 }
        func name(_ id: String) -> String { names[id] ?? id }
        // While the next test opens there is no current one.
        let current = p.current?.testId ?? (p.queue.indices.contains(p.index) ? p.queue[p.index] : "")
        var lines = ["Playing \(name(current)), test \(p.index + 1) of \(p.queue.count) of \(p.bundleId) on \(sim)\(step(p))."]
        lines += p.queue.compactMap { id in
            p.finished[id].map { "\(name(id)): \($0.status.rawValue), \($0.passed) passed, \($0.failed) failed, run \($0.id)" }
        }
        let left = p.queue.dropFirst(p.index + 1).filter { p.finished[$0] == nil }
        if !left.isEmpty { lines.append("Still to play: " + left.map(name).joined(separator: ", ")) }
        return shorten(lines.joined(separator: "\n"))
    }

    func stillWorking(_ p: RunProgress) async throws -> String {
        "Still working. \(try await text(p))\nCall get_run with `wait` true to go on waiting, or stop_run to stop it."
    }

    func runTests(_ args: MCPArguments, _ call: MCPCall) async throws -> String {
        let deadline = ContinuousClock.now + limit
        let (app, tests) = try await testsToPlay(args)
        let sim = try await scout.simulator(try? args.string("simulator"))
        guard sim.isTV else { throw MCPToolError(message: "Playing tests works on tvOS only, and \(sim.label) isn't") }
        struct Start: Encodable { var udid, bundleId: String; var testIds: [String]; var firebaseDebug: Bool? }
        let start = Start(udid: sim.udid, bundleId: app, testIds: tests.map(\.id), firebaseDebug: try? args.bool("firebase_debug"))
        let since = Date().timeIntervalSince1970
        do { try await scout.post("/api/run/start", start) } catch {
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
        let ids = tests.map(\.id)
        if let p = try await waitForQueue(until: deadline, call, while: { $0.bundleId == app && $0.queue == ids }) { return try await stillWorking(p) }
        let last = try await lastQueue().queue
        if let last, last.isOf(app, ids) { return try await results(of: last, what, until: deadline) }
        // Another began right after it.
        return try await results(of: .init(app: app, tests: ids, since: since, ended: last?.since.nextDown), what, until: deadline)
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
                + tests.map { "\(oneLine($0.name)) (\($0.id)), \($0.bundleId)" }.joined(separator: "\n"))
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
        func isWaitedFor(_ p: RunProgress) -> Bool {
            t.map { p.bundleId == $0.test.bundleId && p.queue.contains($0.test.id) && p.finished[$0.test.id] == nil } ?? true
        }
        let began = Date().timeIntervalSince1970
        var waited = false, current: String?
        if let p = try await progress(), isWaitedFor(p), runId == nil || runId == p.current?.id {
            guard wait else { return try await text(p) + "\nCall get_run with `wait` true for the results, or stop_run to stop it." }
            waited = true
            current = p.current?.id
            if let p = try await waitForQueue(until: deadline, call, while: isWaitedFor) { return try await stillWorking(p) }
        }
        guard let t else { return try await lastResults(until: wait ? deadline : .now) }
        // The screens are compared after the last test, however long that takes.
        let isPlaying = try await progress() != nil
        let result = render(try await compared(run(runId, of: t), until: wait && !isPlaying ? deadline : .now), of: t)
        var before = ""
        if runId == nil {
            let (last, opened) = try await lastQueue(), q = last.flatMap { $0.app == t.test.bundleId && $0.tests.contains(t.test.id) ? $0 : nil }
            let isSeen = [current, q?.runs[t.test.id]].contains(result.run.id)
            // With both, the wait is the later one.
            let since = waited ? max(began, q?.since ?? 0) : q?.since
            let isOlder = !isPlaying && !isSeen && !(waited && result.run.startedAt >= began)
            if let opened, isOlder, opened.app == t.test.bundleId, opened.tests.contains(t.test.id), result.run.startedAt < opened.since {
                before = playedNothing(opened) + "; the last results before that:\n"
            } else if let since, !isSeen, result.run.startedAt < since {
                before = "\(t.title) wasn't played in the last queue, from \(clock(q?.since ?? since, "yyyy-MM-dd HH:mm")). Its last run, from before that:\n"
            }
        }
        return before + text(of: [.run(result)], whole: true)
    }

    /// The run with this id, or the newest that ended.
    func run(_ id: String?, of t: SavedTest) async throws -> TestRun {
        var id = id
        if id == nil { id = try await runs(of: t.test.bundleId, t.test.id).first { $0.status != .running }?.id }
        guard let id else { throw notPlayed(t) }
        do { return try await scout.get(t.path(of: "runs", id), as: TestRun.self) } catch let e as MCPToolError {
            // The Host says the first of a run too.
            guard ["Couldn't find this test", "Invalid id"].contains(e.message) else { throw e }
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

    /// The queue that played last, and one seen after it that made no run.
    func lastQueue() async throws -> (queue: LastQueue.Queue?, opened: LastQueue.Queue?) {
        func hasRun(_ q: LastQueue.Queue) async throws -> Bool {
            for id in q.tests where q.run(of: id, in: try await runs(of: q.app, id)) != nil { return true }
            return false
        }
        let last = await queue.queue
        guard let q = await queue.unsure else { return (last, nil) }
        if try await hasRun(q) {
            await queue.began(q)
            return (q, nil)
        }
        // What run_tests started is seen opening too.
        if let last, last.isOf(q.app, q.tests), try await !hasRun(last) { return (last, nil) }
        return (last, q)
    }

    func playedNothing(_ q: LastQueue.Queue) -> String { "What was opening on \(clock(q.since, "yyyy-MM-dd HH:mm")) played no test to a result" }

    /// A test of the last queue: no name when it was deleted since, no run when it wasn't played.
    struct LastTest { var id: String; var name: String?; var run: RunSummary? }

    func tests(of q: LastQueue.Queue) async throws -> [LastTest] {
        let names = Dictionary(try await scout.tests(of: q.app).map { ($0.id, $0.name) }) { $1 }
        var all: [LastTest] = []
        for id in q.tests {
            all.append(LastTest(id: id, name: names[id], run: names[id] == nil ? nil : q.run(of: id, in: try await runs(of: q.app, id))))
        }
        return all
    }

    func lastResults(until deadline: ContinuousClock.Instant) async throws -> String {
        let (last, opened) = try await lastQueue()
        guard let last else {
            throw MCPToolError(message: (opened.map(playedNothing) ?? "Nothing is playing") + ", and nothing was played since these tools started — "
                + "give `test` for its last run, or play tests with run_tests")
        }
        return (opened.map { playedNothing($0) + "; the last results before that:\n" } ?? "")
            + (try await results(of: last, "\(count(last.tests.count, "test")) of \(last.app)", until: deadline))
    }

    /// `what` says which tests these are.
    func results(of q: LastQueue.Queue, _ what: String, until deadline: ContinuousClock.Instant) async throws -> String {
        let tests = try await tests(of: q)
        var results: [Result] = []
        for test in tests {
            guard test.name != nil else {
                results.append(.none("\(test.id): deleted since"))
                continue
            }
            let t = try await saved(q.app, test.id)
            guard let run = test.run else {
                results.append(.none("\(t.title): not played"))
                continue
            }
            results.append(.run(render(try await compared(self.run(run.id, of: t), until: deadline), of: t)))
        }
        let isStopped = tests.contains { $0.name != nil && ($0.run == nil || $0.run?.status == .stopped) }
        return "\(what.prefix(1).uppercased() + what.dropFirst()): \(isStopped ? "stopped before the end" : "done").\n\n"
            + text(of: results, whole: results.count == 1)
    }

    enum Result { case run(RunText), none(String) }

    /// How each ended and all that failed come first, so that no number of screens can cut them off.
    func text(of results: [Result], whole: Bool) -> String {
        let runs = results.compactMap { if case .run(let r) = $0 { r } else { nil } }, isOne = results.count == 1
        func part(_ r: RunText, _ lines: [String]) -> [String] { lines.isEmpty ? [] : (isOne ? [] : ["\(r.title):"]) + lines }
        func section(_ title: String, _ lines: (RunText) -> [String]) -> [String] {
            let parts = runs.map { part($0, lines($0)) }.filter { !$0.isEmpty }
            return parts.isEmpty ? [] : ["", title] + parts.joined()
        }
        var text = RunDetail.fitted(more: (isOne ? "" : "get_run with `test` shows more of one test, and ") + "make_report makes a file with all of it") { detail in
            let heads = results.map { switch $0 { case .run(let r): r.head(detail); case .none(let s): s } }
            return (heads + section("Failed:") { $0.failures(detail) } + section("Screens:") { $0.screens(detail) }
                + section(whole ? "Steps:" : "Also:") { $0.steps(whole: whole) }).joined(separator: "\n")
        }
        let left = runs.filter { r in
            (r.run.status == .failed || r.run.status == .error) && !([.all] + RunDetail.less).contains { detail in
                let failures = part(r, r.failures(detail)).joined(separator: "\n")
                return text.contains(r.head(detail)) && (failures.isEmpty || text.contains(failures))
            }
        }
        if !left.isEmpty { text += "\nFailed tests left out here, in whole or in part: \(left.map(\.saved.title).joined(separator: ", "))." }
        if runs.contains(where: { $0.screens.contains { $0.result?.status == .differs } }) {
            text += "\nIf the person says that the new look is right, accept_screens makes these screens the baseline; compare_screens compares them again."
        }
        return text + (isOne ? "" : "\n\nget_run with `test` shows every step of one test; make_report makes a file of all.")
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
        let key = TestStore.baselineKey(device: run.device, osVersion: run.osVersion)
        var target = [t.path, run.id], names: [String] = []
        for s in screens {
            var image: Data?
            do { image = try await scout.data("GET", "\(t.path)/baselines/\(key)/\(s.id)") } catch let e as MCPToolError {
                guard e.message == "No baseline for this step" else { throw e }
            }
            target.append(s.id + " " + (image.map { SHA256.hash(data: $0).description } ?? "none"))
            names.append(s.name + (image == nil ? ", which has no baseline yet" : ", in place of its baseline"))
        }
        let details = RunDetail.fitted(5_000, more: "get_run with `test` and `run` shows more, and make_report the pictures") { detail in
            screens.flatMap { ["\($0.name):"] + r.screen($0.result, detail) }.joined(separator: "\n")
        }
        if let ask = await confirmations.check(tool: "accept_screens", target: target.joined(separator: "\n"), impact: """
            This makes \(count(screens.count, "screen")) of \(r.title), played \(clock(run.startedAt, "yyyy-MM-dd HH:mm")), the new baseline \
            for \(run.device) \(run.osVersion). Later runs pass when they look like these, and the old baseline can't be brought back:
            \(names.joined(separator: "\n"))
            As last compared:
            \(details)
            """, code: try? args.string("code")) { return ask }

        let body = try step.map { _ in try JSONEncoder().encode(["stepId": screens[0].id]) }
        let now: TestRun
        do {
            now = try JSONDecoder().decode(TestRun.self, from: await scout.data("POST", "\(t.path)/runs/\(run.id)/accept", body: body))
        } catch {
            guard let message = (error as? MCPToolError)?.message, message != "A test is playing — stop it first" else { throw helped(error) }
            throw MCPToolError(message: "\(message). Some of these screens may be the baseline already — compare_screens shows which still differ")
        }
        let after = render(now, of: t), left = after.screens.filter(\.canAccept)
        let accepted = screens.filter { s in !left.contains { $0.id == s.id } }
        return "Accepted \(count(accepted.count, "screen")) of \(r.title) as the baseline. " + differing(after)
    }

    func compareScreens(_ args: MCPArguments) async throws -> String {
        let t = try await test(args), run = try await run(try? args.string("run"), of: t)
        do {
            let now = render(try await scout.send("POST", "\(t.path)/runs/\(run.id)/compare", body: nil, as: TestRun.self), of: t)
            return "Compared \(now.title). " + differing(now)
        } catch { throw helped(error) }
    }

    func differing(_ r: RunText) -> String {
        func with(_ status: ScreenStatus) -> Int { r.screens.count { $0.result?.status == status } }
        let differ = with(.differs), without = with(.skipped) + r.uncompared.count
        let counts = ["\(count(differ, "screen")) differ\(differ == 1 ? "s" : "") from the baseline", "\(with(.match)) the same"]
            + [(without, "not compared"), (with(.noBaseline), "without a baseline"), (with(.newBaseline), "made the first baseline")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return RunDetail.fitted(more: "make_report makes a file with all of it") { ([counts.joined(separator: ", ") + "."] + r.screens($0)).joined(separator: "\n") }
            + (differ > 0 ? "\nIf the person says that the new look is right, accept_screens makes them the baseline." : "")
    }

    /// Copies `file` into `folder` and gives the copy's path. A file that is there stays: the copy gets the next free name.
    func copy(_ file: String, to folder: String) throws -> String {
        let name = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        var n = 1
        while true {
            let path = URL(fileURLWithPath: folder).appendingPathComponent(name + (n == 1 ? "" : " \(n)") + ".html").path
            do { try FileManager.default.copyItem(atPath: file, toPath: path) } catch CocoaError.fileWriteFileExists { n += 1; continue }
            return path
        }
    }

    func makeReport(_ args: MCPArguments) async throws -> String {
        struct Wanted: Encodable { var testId: String; var runId: String? }
        struct Report: Encodable { var bundleId: String; var runs: [Wanted]; var title: String?; var lang: String }
        let folder = try (try? args.string("folder")).map { try fullPath($0, for: "folder", like: "/Users/me/Desktop") }
        var isFolder: ObjCBool = false
        if let folder, !FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder) || !isFolder.boolValue {
            throw MCPToolError(message: "\(folder) isn't a folder — give one that exists")
        }
        let ids = ((try? args.strings("runs")) ?? []).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var app: String, wanted: [Wanted], notPlayed: [String] = [], deleted: [String] = [], opened: LastQueue.Queue?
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
            let last: LastQueue.Queue?
            (last, opened) = try await lastQueue()
            guard let last else {
                throw MCPToolError(message: "No tests were played since these tools started — give `test` or `runs`, or play tests with run_tests")
            }
            app = last.app
            let tests = try await tests(of: last)
            wanted = tests.compactMap { test in test.run.map { Wanted(testId: test.id, runId: $0.id) } }
            notPlayed = tests.filter { $0.run == nil }.compactMap { t in t.name.map { "“\(oneLine($0))”" } }
            deleted = tests.filter { $0.name == nil }.map(\.id)
            guard !wanted.isEmpty else { throw MCPToolError(message: "None of the last tests was played to a result — call run_tests again") }
        }
        let report = Report(bundleId: app, runs: wanted, title: try? args.string("title"), lang: (try? args.string("language")) ?? "en")
        let file: ReportFile
        do { file = try await scout.send("POST", "/api/reports", body: report, as: ReportFile.self) } catch { throw helped(error) }
        var path = file.path, notCopied = ""
        if let folder {
            do { path = try copy(file.path, to: folder) } catch {
                notCopied = "\nIt couldn't be saved in \(folder): \(error.localizedDescription)"
            }
        }
        return "Wrote a report of \(count(wanted.count, "run")) of \(app) to \(path) (\(max(1, file.size / 1000)) KB). It opens in any browser. "
            + "It holds each run's result, steps, checks, screens and API calls." + notCopied
            + (opened.map { "\n\(playedNothing($0)); these are the last results before that." } ?? "")
            + (notPlayed.isEmpty ? "" : "\nNot in it, as they weren't played: \(notPlayed.joined(separator: ", "))")
            + (deleted.isEmpty ? "" : "\nNot in it, as deleted since: \(deleted.joined(separator: ", "))")
    }
}

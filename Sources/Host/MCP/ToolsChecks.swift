import Foundation
import Shared
import UITest

let noScreenData = "No screen data for this step yet"

private struct KindInputs { var required: [String] = [], optional: [String] = [] }

/// The inputs of each kind, as the page's dialog asks for them.
private func inputs(of kind: CheckKind) -> KindInputs {
    switch kind {
    case .textIs, .textContains: .init(required: ["element", "text"])
    case .visible, .focusIs: .init(required: ["element"])
    case .apiCalled: .init(required: ["api"])
    case .noApiErrors, .apiMatchesRecording: .init()
    case .eventSent: .init(required: ["event"], optional: ["params"])
    case .playerStatus: .init(required: ["status"], optional: ["within"])
    case .playerPosition: .init(required: ["seconds"], optional: ["compare", "tolerance", "within"])
    case .playerSkipped: .init(required: ["seconds"], optional: ["tolerance", "within"])
    case .playerAudio: .init(optional: ["text", "language", "within"])
    case .playerSubtitles: .init(optional: ["text", "language", "off", "within"])
    case .playerSubtitleText: .init(required: ["text"], optional: ["within"])
    case .playerPicture, .playerLoads: .init(required: ["number"], optional: ["compare", "within"])
    case .playerError: .init(optional: ["code_number", "within"])
    case .playerNoErrors: .init(optional: ["within"])
    }
}

private let kinds = [
    "textIs", "textContains", "visible", "focusIs", "apiCalled", "noApiErrors", "eventSent", "apiMatchesRecording", "playerStatus",
    "playerPosition", "playerSkipped", "playerAudio", "playerSubtitles", "playerSubtitleText", "playerPicture", "playerLoads",
    "playerError", "playerNoErrors",
]

extension MCPTool {
    static func addCheck(_ c: ToolContext, _ group: String) -> MCPTool {
        MCPTool(name: "add_check", title: "Add a check", group: group, description: """
            Adds a check to a step of a test: what must be true after its key was pressed. Answers the check in words and whether it \
            holds on the recorded screen. get_test with `step` shows what the step recorded; remove_check takes a check away.
            """, input: [
                .test, MCPField(name: "step", type: .integer, description: "The step, from 1; 0 is the opening screen.", required: true),
                MCPField(name: "kind", type: .oneOf(kinds), description: """
                    textIs, textContains: the text of `element` is or contains `text`. visible, focusIs: `element`. apiCalled: `api`. \
                    noApiErrors, apiMatchesRecording. eventSent: `event`, `params`. playerStatus: `status`. playerPosition: `seconds`, \
                    `compare` at or atLeast. playerSkipped: `seconds`, negative for back. playerAudio: `text` or `language`. \
                    playerSubtitles: `text`, `language` or `off`. playerSubtitleText: `text`. playerPicture: `number` of lines, \
                    `compare` atLeast or atMost. playerLoads: `number`, `compare` exactly, atLeast or atMost. playerError: `code_number`. \
                    playerNoErrors.
                    """, required: true),
                MCPField(name: "text", type: .string, description: "The text to expect; for audio and subtitles, the name of the track."),
                MCPField(name: "element", type: .string, description: """
                    Identifier or whole text of an element on the step's recorded screen or, if it isn't there, on the screen now.
                    """),
                MCPField(name: "api", type: .string, description: "Part of a request's path, or a GraphQL operation."),
                MCPField(name: "event", type: .string, description: "The name of a Firebase event that the step recorded."),
                MCPField(name: "params", type: .map, description: "Parameters the event must have; others are not compared."),
                MCPField(name: "status", type: .oneOf(["playing", "paused", "ended"]), description: "The player's status."),
                MCPField(name: "seconds", type: .number, description: "A position, or how far was skipped."),
                MCPField(name: "tolerance", type: .number, description: "How many seconds `seconds` may be off, 2 if left out."),
                MCPField(name: "number", type: .integer, description: "Lines of the picture, or times the stream loads."),
                MCPField(name: "compare", type: .oneOf(["at", "atLeast", "atMost", "exactly"]),
                         description: "Left out: at for a position, atLeast for the picture, exactly for loads."),
                MCPField(name: "language", type: .string, description: "The language of the audio or subtitles, like en."),
                MCPField(name: "off", type: .bool, description: "true: no subtitles."),
                MCPField(name: "code_number", type: .integer, description: "The player's error code or HTTP status. Any error if left out."),
                MCPField(name: "within", type: .number, description: "Player kinds: seconds from the press that it may take, 1 to 600."),
                .ofApp,
            ]) { args, _ in
            var stepId: String?
            return MCPResult(text: try await c.edits.run { try await c.onLatest { try await c.addCheck(args, to: &stepId) } })
        }
    }
}

// MARK: - Masking

func masked(_ r: RunRequest) -> RunRequest {
    var r = r
    r.path = r.path.map(Masking.url)
    r.error = r.error.map(Masking.body)
    return r
}

func masked(_ e: RunEvent) -> RunEvent { RunEvent(name: e.name, params: masked(e.params)) }

func masked(_ c: Check) -> Check {
    var c = c
    c.api = c.api.map(Masking.url)
    c.params = c.params.map(masked)
    return c
}

private func masked(_ params: [String: String]) -> [String: String] {
    params.reduce(into: [:]) { $0[$1.key] = Masking.hides($1.key) ? Masking.mark : Masking.body($1.value) }
}

// MARK: - Elements

/// An element that a check can be about.
private struct Candidate: Equatable {
    var text: String
    var target: StepTarget
    var focused: Bool

    var line: String { oneLine("\"\(text)\"" + (target.identifier.map { " (\($0))" } ?? "")) }

    /// As the page lists them, which also decides which one has focus.
    static func recorded(_ s: StepScreen) -> [Candidate] {
        func filled(_ s: String?) -> String? { s?.isEmpty ?? true ? nil : s }
        let nodes = (s.snapshot?.nodes ?? []).filter { filled($0.label) ?? filled($0.value) != nil }
        let focus = s.focused.flatMap { f in
            nodes.firstIndex { n in
                if let a = filled(f.identifier), let b = filled(n.identifier) { return a == b }
                if let label = filled(f.label) { return label == n.label }
                return f.frame.approxEquals(n.frame, tolerance: 4)
            }
        }
        return nodes.enumerated().map { i, n in
            Candidate(text: filled(n.label) ?? filled(n.value) ?? "",
                      target: StepTarget(identifier: filled(n.identifier), label: filled(n.label), frame: n.frame), focused: i == focus)
        }
    }

    static func live(_ s: LiveScreen) -> [Candidate] {
        let focus = s.focus.flatMap { f in s.texts.contains(where: \.focused) ? nil : f }
        return ([focus].compactMap { $0 } + s.texts).map { Candidate(text: $0.text, target: $0.element, focused: $0.focused) }
    }

    /// The one with this identifier, else with this text, also in the quotes of the lists. Several are told apart as
    /// `text #2`. Nil when there is none.
    static func pick(_ wanted: String, from all: [Candidate]) throws -> Candidate? {
        func matching(_ s: String) -> [Candidate] {
            let byId = all.filter { $0.target.identifier == s }, byText = all.filter { $0.text == s || oneLine($0.text) == s }
            if byId.isEmpty, byText.isEmpty, let s = unquoted(s) { return matching(s) }
            // The same element twice in a row of the snapshot is one for a person.
            return (byId.isEmpty ? byText : byId).reduce(into: []) { found, c in
                if !found.contains(where: { $0.text == c.text && $0.target == c.target }) { found.append(c) }
            }
        }
        let found = matching(wanted)
        if found.count == 1 { return found[0] }
        if found.isEmpty {
            guard let m = wanted.wholeMatch(of: #/(.+) #(\d+)/#), let n = Int(m.2) else { return nil }
            let numbered = matching(String(m.1))
            return numbered.indices.contains(n - 1) ? numbered[n - 1] : nil
        }
        throw MCPToolError(message: "\(found.count) elements match “\(wanted)” — give one of these as `element`:\n"
            + found.enumerated().map { i, c in
                "\(oneLine(wanted)) #\(i + 1)\(c.line == "\"\(oneLine(wanted))\"" ? "" : ": \(c.line)") at \(Int(c.target.frame.x)), \(Int(c.target.frame.y))"
            }.joined(separator: "\n"))
    }

    static func list(_ all: [Candidate]) -> String {
        var lines: [String] = []
        for c in all where !lines.contains(c.line) { lines.append(c.line) }
        return lines.isEmpty ? "(no texts)" : shorten(lines.joined(separator: "\n"), limit: 5_000)
    }
}

// MARK: - Adding

extension ToolContext {
    /// `stepId` is nil at first and then the step that the call meant: when the edit runs again its number may be another's.
    fileprivate func addCheck(_ args: MCPArguments, to stepId: inout String?) async throws -> String {
        let kind = CheckKind(rawValue: try args.string("kind"))!, number = try args.int("step")
        try checkInputs(args, kind)
        var t = try await test(args)
        let id = try stepId ?? t.stepId(number), title = t.title
        stepId = id
        guard let step = id == LaunchScreen.id ? 0 : t.test.steps.firstIndex(where: { $0.id == id }).map({ $0 + 1 }) else {
            throw MCPToolError(message: "What was \(stepName(number)) of \(title) was deleted or recorded again on the page at the same moment. "
                + "Nothing was added; read the test again with get_test")
        }
        var recorded: StepScreen?
        do { recorded = try await scout.get("\(t.path)/steps/\(id)/screen", as: StepScreen.self) } catch let e as MCPToolError {
            guard e.message == noScreenData else { throw e }
        }
        let screen = recorded ?? StepScreen(), place = stepName(step)

        var check = Check(id: "", kind: kind), verdict: String?
        if let wanted = try? args.string("element") {
            let (element, live) = try await find(wanted, on: screen, of: t.test, place)
            check.element = element.target
            if kind == .textIs || kind == .textContains {
                check.onFocus = element.focused
                check.text = try args.string("text")
            }
            if let live { verdict = "“\(wanted)” isn't on the recorded screen of \(place). " + judge(check, element) + caveat(live) }
            // A replay compares focus with the focused element as recorded, whose frame can be another than the text's.
            if live == nil, kind == .focusIs, element.focused, let focused = screen.focused { check.element = focused }
        } else {
            try fill(&check, args, from: screen, place)
        }
        if let invalid = check.validationError { throw MCPToolError(message: invalid) }

        let before = Set(t.checks(step).map(\.id)), all = { (t: UITestCase) in
            step == 0 ? t.launchChecks : t.steps.first { $0.id == id }?.checks ?? []
        }, json = try object(check)
        t.change(checksOf: step) { $0.append(json) }
        try await save(t)
        guard let made = all(try await saved(t.test.bundleId, t.test.id).test).last(where: { new in
            var same = check
            same.id = new.id
            return !before.contains(new.id) && new == same
        }) else {
            throw MCPToolError(message: "The new check wasn't kept in \(title): something else changed the test at the same time — "
                + "get_test shows it as it is now")
        }
        let key = step == 0 ? "" : " (\(stepLines(t.test, checks: false)[step - 1].dropFirst("\(step). ".count)))"
        return "Added to \(place)\(key) of \(title): \(oneLine(masked(check).describe)) (\(made.id)).\n"
            + (verdict ?? (recorded == nil ? "\(place.prefix(1).uppercased() + place.dropFirst()) has no recorded screen, so it wasn't tried."
                : judge(check, on: screen)))
    }

    /// Names what the kind lacks, or doesn't use.
    private func checkInputs(_ args: MCPArguments, _ kind: CheckKind) throws {
        let known = inputs(of: kind), all = ["text", "element", "api", "event", "params", "status", "seconds", "tolerance", "number", "compare",
                                             "language", "off", "code_number", "within"]
        let given = all.filter(args.has)
        if let missing = known.required.first(where: { !given.contains($0) }) {
            throw MCPToolError(message: "\(kind.rawValue) needs `\(missing)`")
        }
        if let extra = given.first(where: { !(known.required + known.optional).contains($0) }) {
            let uses = known.required + known.optional
            throw MCPToolError(message: "`\(extra)` isn't used by \(kind.rawValue), which takes "
                + (uses.isEmpty ? "nothing more" : uses.map { "`\($0)`" }.joined(separator: ", ")))
        }
        try refuseMasked(["text", "element", "api", "event"].compactMap { try? args.string($0) }
            + ((try? args.map("params")) ?? [:]).flatMap { [$0.key, $0.value] })
    }

    private func find(_ wanted: String, on screen: StepScreen, of test: UITestCase, _ place: String) async throws
        -> (Candidate, live: LiveScreen?) {
        let recorded = Candidate.recorded(screen)
        if let found = try Candidate.pick(wanted, from: recorded) { return (found, nil) }
        let isChanged = test.settings.map { !$0.mockEndpoints.isEmpty || $0.player?.replaces == true } ?? false
        var now = "No screen could be read now" + (isChanged ? "." : "; open_app opens the app, to look there too.")
        if let live = try? await scout.get("/api/live/screen", as: LiveScreen.self), live.answered {
            await opening.drop()
            if live.app == test.bundleId {
                let shown = Candidate.live(live)
                if let found = try Candidate.pick(wanted, from: shown) { return (found, live) }
                now = "On the screen now:\n" + Candidate.list(shown) + caveat(live)
            } else { now = "The app that is open now is another one, \(live.app)." }
        }
        if isChanged {
            now += "\nThe test plays with mocked answers or another video: to see what the app then shows, use open_app with `test` and "
                + "press to the step, then add_check again."
        }
        throw MCPToolError(message: "No element “\(wanted)”: give a whole text or identifier.\nOn the recorded screen of \(place):\n"
            + Candidate.list(recorded) + "\n\n" + now)
    }

    /// The kinds that are not about an element, with what the page would offer from the recording.
    private func fill(_ check: inout Check, _ args: MCPArguments, from screen: StepScreen, _ place: String) throws {
        if check.isPlayer, screen.player == nil, !(screen.playerEvents ?? []).contains(where: { $0.kind != .answer }) {
            throw MCPToolError(message: "There was no player when \(place) was recorded, so \(check.kind.rawValue) can't be checked there")
        }
        check.within = try? args.number("within")
        check.seconds = try? args.number("seconds")
        check.tolerance = try? args.number("tolerance")
        check.number = try? args.int("number")
        check.code = try? args.int("code_number")
        check.status = (try? args.string("status")).flatMap(PlayerStatus.init)
        check.compare = (try? args.string("compare")).flatMap(CheckCompare.init)
        switch check.kind {
        case .apiCalled:
            guard !screen.requests.isEmpty else { throw MCPToolError(message: "\(place) recorded no requests, so apiCalled can't be checked there") }
            let api = try args.string("api").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !api.isEmpty else { throw MCPToolError(message: "`api` can't be empty") }
            check.api = api
        case .eventSent:
            guard !screen.events.isEmpty else { throw MCPToolError(message: "\(place) recorded no events, so eventSent can't be checked there") }
            let name = try args.string("event"), params = (try? args.map("params")) ?? [:], named = screen.events.filter { $0.name == name }
            func names(_ all: [String]) -> String { oneLine(Set(all).sorted().joined(separator: ", ")) }
            guard !named.isEmpty else {
                throw MCPToolError(message: "\(place) recorded no event “\(oneLine(name))”; it recorded: \(names(screen.events.map(\.name)))")
            }
            guard named.contains(where: { e in params.keys.allSatisfy { e.params[$0] != nil } }) else {
                let known = names(named.flatMap(\.params.keys))
                let missing = names(params.keys.filter { p in !named.contains { $0.params[p] != nil } })
                throw MCPToolError(message: "\(oneLine(name)) was recorded without \(missing.isEmpty ? "all of these at once" : missing); "
                    + "its parameters: \(known.isEmpty ? "none" : known)")
            }
            check.event = name
            check.params = params
        case .playerAudio: check.option = try option(args, of: screen.player?.audioOptions ?? [], "audio")
        case .playerSubtitles:
            let off = (try? args.bool("off")) ?? false
            if off, (try? args.string("text")) != nil || (try? args.string("language")) != nil {
                throw MCPToolError(message: "Give either `off` or the subtitles as `text` or `language`")
            }
            check.option = off ? nil : try option(args, of: screen.player?.subtitleOptions ?? [], "subtitles")
        case .playerSubtitleText: check.text = try args.string("text")
        case .playerPosition: check.compare = check.compare ?? .at
        case .playerPicture: check.compare = check.compare ?? .atLeast
        case .playerLoads: check.compare = check.compare ?? .exactly
        default: break
        }
    }

    /// The audio or subtitles of the recording with the name and language given.
    private func option(_ args: MCPArguments, of all: [PlayerOption], _ what: String) throws -> PlayerOption {
        let name = try? args.string("text"), language = try? args.string("language")
        guard name != nil || language != nil else {
            throw MCPToolError(message: "Give the \(what) as `text` or `language`" + (what == "audio" ? "" : ", or `off`"))
        }
        let found = all.filter { (name == nil || $0.name == name) && (language == nil || $0.language == language) }
        guard found.count == 1 else {
            throw MCPToolError(message: (found.isEmpty ? "The recording has no \(what) " : "Give both `text` and `language`: the recording has several \(what) ")
                + "\([name, language].compactMap { $0 }.joined(separator: ", ")); it has: "
                + (all.isEmpty ? "none" : oneLine(all.map { $0.name + ($0.language.map { " (\($0))" } ?? "") }.joined(separator: ", "))))
        }
        return found[0]
    }

    // MARK: Trying

    /// What can make an answer from the screen now wrong; empty for one that was at rest and read whole.
    private func caveat(_ s: LiveScreen) -> String {
        (s.settled ? "" : "\nThat screen was still changing, so it may be different now.")
            + (s.left == 0 ? "" : "\n\(count(s.left, "more text")) of it \(s.left == 1 ? "was" : "were") left out.")
    }

    /// Whether the check holds on the step's recording.
    private func judge(_ c: Check, on s: StepScreen) -> String {
        func evaluate(_ c: Check, _ requests: [RunRequest], _ events: [RunEvent]) -> CheckResult {
            CheckEval.evaluate(c, snapshot: s.snapshot, requests: requests, events: events,
                               baseline: StepBaseline(endpoints: ApiCompare.endpoints(requests, until: nil), cut: true),
                               player: .window(window(s, for: c)))
        }
        // Judged by the real values, told with masked ones.
        let passed = evaluate(c, s.requests, s.events).passed
        let shown = evaluate(masked(c), s.requests.map(masked), s.events.map(masked))
        return verdict(passed, "the recorded screen", expected: shown.expected, actual: c.isPlayer ? Masking.body(shown.actual) : shown.actual)
    }

    /// For an element that is only on the screen now.
    private func judge(_ c: Check, _ e: Candidate) -> String {
        let place = "the screen as it is now"
        switch c.kind {
        case .textIs: return verdict(e.text == c.text, place, expected: "\"\(c.text ?? "")\"", actual: "\"\(e.text)\"")
        case .textContains: return verdict(e.text.contains(c.text ?? ""), place, expected: "\"\(c.text ?? "")\"", actual: "\"\(e.text)\"")
        case .focusIs: return verdict(e.focused, place, expected: "focus on \(e.line)", actual: e.focused ? "focused" : "not focused")
        default: return verdict(true, place, expected: "", actual: "Visible")
        }
    }

    private func verdict(_ passed: Bool, _ place: String, expected: String, actual: String) -> String {
        oneLine(passed ? "It holds on \(place): \(actual)."
            : "It doesn't hold on \(place): expected \(expected), found \(actual)\(expected == actual ? ", with another value behind \(Masking.mark)" : ""). "
            + "If that isn't meant, call remove_check.")
    }

    /// The recording keeps the player's last state and its events; a replay's window holds samples of it.
    private func window(_ s: StepScreen, for c: Check) -> PlayerWindow {
        let events = s.playerEvents ?? [], at = max(events.map(\.ts).max() ?? 0, s.settledAt ?? 0)
        let player = events.last(where: \.main)?.player ?? -1
        let samples = s.player.map { [PlayerSample(ts: at, player: player, state: $0)] } ?? []
        // One state can't show that the position moves: a recorded "playing" is taken for playing.
        if c.kind == .playerStatus, var before = samples.first {
            before.ts -= 1
            before.state.position -= 1
            return PlayerWindow(from: before.ts, to: at, samples: [before] + samples)
        }
        return PlayerWindow(from: 0, to: at, samples: samples, events: events)
    }
}

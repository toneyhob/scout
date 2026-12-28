import Foundation
import Shared
import UITest

extension MCPTool {
    static func responses(_ c: ToolContext) -> [MCPTool] {
        let group = "Mocked answers"
        return [
            MCPTool(name: "list_responses", title: "List recorded answers", group: group, description: """
                Lists the API answers a test recorded, by endpoint: whether the endpoint is mocked or uses the real API, and each \
                answer's id, step and status, and whether it was edited. Also whether the endpoint counts as background, which \
                apiMatchesRecording leaves out, by SCOUT's automatic rule or as chosen with edit_test. With `entry`, answers one \
                body. Read it before mock_response.
                """, input: [
                    .test, MCPField(name: "endpoint", type: .string, description: "Only endpoints with this text in them, such as /home."),
                    MCPField(name: "entry", type: .string, description: "Show the body of the answer with this id."),
                    MCPField(name: "path", type: .string, description: "With `entry`: only this part of a JSON body, like data.items[0].title."),
                    .ofApp,
                ], readOnly: true) { args, _ in
                MCPResult(text: try await c.listResponses(args))
            },
            MCPTool(name: "mock_response", title: "Mock an endpoint", group: group, description: """
                Sets what an endpoint answers while a test plays: `recorded` its recorded answers, `change` those with a new status \
                or body, `real` the real API again, `restore` puts the recorded answers in place of edited ones. To change one value \
                of a body, `set` names it by its path, like {"data.items[0].title": "Hello"}. Answers what was changed; then call run_tests, or open_app with `test`, to see it.
                """, input: [
                    .test, MCPField(name: "endpoint", type: .string, description: """
                        An endpoint from list_responses, or a part of its name that no other has.
                        """, required: true),
                    MCPField(name: "action", type: .oneOf(["recorded", "change", "real", "restore"]), description: """
                        recorded and change turn the endpoint's mock on, real turns it off, restore leaves it as it is.
                        """, required: true),
                    MCPField(name: "status", type: .integer, description: "With change: the new HTTP status, 100 to 599."),
                    MCPField(name: "set", type: .values(of: newValues), description: """
                        With change: an object of new JSON values by path, like {"data.items[0].title": "Hello"}. The rest of the body stays.
                        """),
                    MCPField(name: "body", type: .string, description: "With change, instead of `set`: the whole new body."),
                    MCPField(name: "step", type: .integer, description: """
                        With change or restore: only the answers recorded in this step, from 1; 0 is the opening screen. All if left out.
                        """),
                    MCPField(name: "entry", type: .string, description: """
                        With change or restore, instead of `step`: only the answer with this id, from list_responses.
                        """),
                    .ofApp,
                ]) { args, _ in
                MCPResult(text: try await c.edits.run { try await c.mockResponse(args) })
            },
            MCPTool(name: "delete_response", title: "Delete a recorded answer", group: group, description: """
                Deletes one recorded answer of a test, for good. The first call changes nothing: it answers which one it is, what the \
                test then plays with, and a code to use once a person agrees. To use the real API again, mock_response with `real` is \
                enough and keeps the answers.
                """, input: [
                    .test, MCPField(name: "entry", type: .string, description: "The answer's id, from list_responses.", required: true),
                    .ofApp, .code,
                ], asksFirst: true) { args, _ in
                MCPResult(text: try await c.edits.run { try await c.deleteResponse(args) })
            },
        ]
    }
}

/// The recorded answers of one endpoint.
struct RecordedEndpoint {
    /// `Endpoint.key`
    var key: String
    var entries: [DataEntrySummary]
    /// A login or token host.
    var isNeverMocked: Bool

    var name: String { oneLine(Masking.url(key)) }

    /// Those that their step doesn't tell apart.
    var twins: [DataEntrySummary] { entries.filter { e in entries.count { $0.step == e.step } > 1 } }

    static func all(_ entries: [DataEntrySummary], of test: UITestCase) -> [RecordedEndpoint] {
        var all: [RecordedEndpoint] = []
        for e in entries {
            let key = Endpoint.key(method: e.method, host: e.host, path: e.path, op: e.op)
            if let i = all.firstIndex(where: { $0.key == key }) { all[i].entries.append(e) } else {
                let isExcluded = DataRules.isExcluded(host: e.host, list: test.settings?.dataExcludeHosts ?? [])
                all.append(RecordedEndpoint(key: key, entries: [e], isNeverMocked: isExcluded))
            }
        }
        return all
    }
}

private let newValues = "new values by path, like {\"data.items[0].title\": \"Hello\"}"

/// What the app shows with a mocked answer isn't on the recorded screens.
private let checkHint = "To check what the app then shows: open_app with `test`, press to the step, add_check, then run_tests."

/// What `mock_response` with `change` saves.
private struct AnswerChange {
    var status: Int?
    var body: String?
    var set: [(path: String, value: JSONValue)]

    init(_ args: MCPArguments) throws {
        status = try? args.int("status")
        body = try? args.string("body")
        set = ((try? args.values("set")) ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        guard body == nil || set.isEmpty else { throw MCPToolError(message: "Give either `set` or `body`, not both") }
        guard status != nil || body != nil || !set.isEmpty else {
            throw MCPToolError(message: "Nothing to change: give `status`, `set` or `body`")
        }
        if let status, !(100...599).contains(status) { throw MCPToolError(message: "`status` must be 100 to 599") }
        try refuseMasked([body ?? ""] + set.map(\.path) + set.flatMap { Self.texts($0.value) })
    }

    /// Every key and text inside `value`.
    private static func texts(_ value: JSONValue) -> [String] {
        switch value {
        case .string(let s): [s]
        case .array(let items): items.flatMap(texts)
        case .object(let o): o.flatMap { [$0.key] + texts($0.value) }
        default: []
        }
    }

    /// The new status and body of `e`, and what differs, masked. Nothing differs when it is like this already.
    func apply(to e: RecordedEntry) throws -> (status: Int, body: String, differences: [String]) {
        var new = body ?? e.body, differences: [String] = []
        for (path, value) in set { new = try JSONPath.set(new, path, to: value) }
        let status = status ?? e.status
        if status != e.status { differences.append("status from \(e.status) to \(status)") }
        if new != e.body {
            differences += body == nil
                ? set.map { "\($0.path) from \(Self.shown(e.body, $0.path)) to \(Self.shown(new, $0.path))" }
                : ["the body, from \(e.body.utf8.count) to \(new.utf8.count) bytes"]
        }
        return (status, new, differences)
    }

    private static func shown(_ body: String, _ path: String) -> String {
        guard (try? JSONPath.get(body, path)) != nil else { return "nothing" }
        // Under a masked name the path leads nowhere.
        let value = (try? JSONPath.get(Masking.body(body), path)) ?? Masking.mark
        return oneLine(value.count <= 200 ? value : value.prefix(200) + "… [cut]")
    }
}

private extension UITestCase {
    /// The place of a recorded answer.
    func place(_ step: String?) -> String {
        guard let step else { return "opening screen" }
        return steps.firstIndex { $0.id == step }.map { "step \($0 + 1)" } ?? "a step no longer in the test"
    }

    func label(_ e: DataEntrySummary) -> String { "\(oneLine(e.id)) (\(place(e.step)))" }
}

extension ToolContext {
    /// What `settings.background` of edit_test chooses; nil is the automatic rule.
    func backgroundChoices(_ settings: MCPArguments?, of t: SavedTest) async throws -> [(endpoint: RecordedEndpoint, isOn: Bool?)] {
        guard let given = try? settings?.values("background") else { return [] }
        // Also one whose answers are gone.
        let all = try await recordedEndpoints(t, and: (t.test.settings?.backgroundOverrides ?? [:]).keys.sorted())
        guard !all.isEmpty else { throw MCPToolError(message: noAnswers(t)) }
        var choices: [(endpoint: RecordedEndpoint, isOn: Bool?)] = []
        for (wanted, value) in given.sorted(by: { $0.key < $1.key }) {
            let isOn: Bool?
            switch value {
            case .bool(let b): isOn = b
            case .null: isOn = nil
            default: throw MCPToolError(message: "`settings.background`: “\(wanted)” must be true, false or null")
            }
            let endpoint = try endpoint(wanted, in: all, of: t)
            guard !choices.contains(where: { $0.endpoint.key == endpoint.key }) else {
                throw MCPToolError(message: "`settings.background` names \(endpoint.name) twice")
            }
            choices.append((endpoint, isOn))
        }
        return choices
    }
}

private extension ToolContext {
    /// `keys` are added when no answer has them.
    func recordedEndpoints(_ t: SavedTest, and keys: [String] = []) async throws -> [RecordedEndpoint] {
        let all = RecordedEndpoint.all(try await scout.get(t.path + "/data", as: Items<DataEntrySummary>.self).items, of: t.test)
        return all + keys.filter { key in !all.contains { $0.key == key } }.map { RecordedEndpoint(key: $0, entries: [], isNeverMocked: false) }
    }

    func noAnswers(_ t: SavedTest) -> String { "\(t.title) has no recorded answers — start_recording records them with a test" }

    func listResponses(_ args: MCPArguments) async throws -> String {
        let t = try await test(args), path = try? args.string("path")
        if let id = try? args.string("entry") { return try await answer(id, path: path, of: t) }
        if path != nil { throw MCPToolError(message: "`path` goes with `entry`, the id of an answer") }
        let all = try await recordedEndpoints(t), mocked = t.test.settings?.mockEndpoints ?? []
        guard !all.isEmpty else { return noAnswers(t) + "." }
        var shown = all
        if let wanted = try? args.string("endpoint") {
            shown = all.filter { $0.key.localizedCaseInsensitiveContains(wanted) }
            if shown.isEmpty { throw unknown(wanted, all, t) }
        }
        let auto = try await scout.get(t.path + "/background", as: BackgroundAuto.self).auto, chosen = t.test.settings?.backgroundOverrides ?? [:]
        let twins = shown.flatMap(\.twins)
        // One endpoint's fill the answer; all of them only tell its answers apart.
        let requests = try await args.has("endpoint") ? requests(of: twins, t, limit: max(150, 15_000 / max(1, twins.count)), more: "entry")
            : requests(of: twins, t, limit: 150, more: "endpoint")
        let lines = shown.flatMap { p -> [String] in
            let use = p.isNeverMocked ? "real API, never mocked: its host is one of dataExcludeHosts" : mocked.contains(p.key) ? "mocked" : "real API"
            let background = (chosen[p.key] ?? auto.contains(p.key) ? "" : "not ") + "background (\(chosen[p.key] == nil ? "automatic" : "chosen"))"
            return ["\(p.name), \(use), \(count(p.entries.count, "answer")), \(background):"] + p.entries.map { e in
                let parts = [oneLine(e.id), t.test.place(e.step), "\(e.status)", "\(e.size) bytes", e.edited ? "edited" : nil, requests[e.id]]
                return "   " + parts.compactMap { $0 }.joined(separator: "  ")
            }
        }
        let whole = "Recorded answers of \(t.title):\n" + lines.joined(separator: "\n"), short = shorten(whole)
        return short + (short == whole || args.has("endpoint") ? "" : "\n[`endpoint` lists only the answers of one endpoint]")
    }

    /// The query and the variables of `entries`, by id. Read one by one, as the list of answers doesn't have them.
    /// `more` is the input that shows what `limit` cuts off.
    func requests(of entries: [DataEntrySummary], _ t: SavedTest, limit: Int, more: String) async throws -> [String: String] {
        var all: [String: String] = [:]
        for e in entries {
            let e = try await scout.get(t.path(of: "data", e.id), as: RecordedEntry.self), url = Masking.url(e.url)
            let parts = [url.firstIndex(of: "?").map { String(url[$0...]) }, e.vars.map(Masking.body)].compactMap { $0 }
            let whole = parts.isEmpty ? "no query" : parts.map(oneLine).joined(separator: "  ")
            // It is one line, so what `shorten` says of the cut is the next.
            all[e.id] = whole.utf8.count <= limit ? whole : shorten(whole, limit: limit).prefix { $0 != "\n" } + "… [cut: `\(more)` shows more]"
        }
        return all
    }

    func answer(_ id: String, path: String?, of t: SavedTest) async throws -> String {
        let e: RecordedEntry
        do { e = try await scout.get(t.path(of: "data", id), as: RecordedEntry.self) } catch let e as MCPToolError {
            throw MCPToolError(message: "Answer \(id): \(e.message) — list_responses without `entry` shows the ones there are")
        }
        let body = Masking.body(e.body)
        if let path { return "\(e.id), \(path): " + shorten(try JSONPath.get(body, path)) }
        let edited = e.edited ? ", edited" + (e.original.map { "; the recorded status was \($0.status)" } ?? "; the recorded answer wasn't kept") : ""
        let short = shorten(body)
        return oneLine("\(e.id), \(t.test.place(e.step)): \(e.method) \(Masking.url(e.url))\(e.op.map { " (\($0))" } ?? "")") + "\n"
            + (e.vars.map { "Variables: \(shorten(oneLine(Masking.body($0)), limit: 2_000))\n" } ?? "")
            + "Status \(e.status)\(edited)\nBody:\(body.isEmpty ? " none" : "\n" + short)" + (short == body ? "" : "\n[`path` reads one part of it]")
    }

    func unknown(_ wanted: String, _ all: [RecordedEndpoint], _ t: SavedTest) -> MCPToolError {
        MCPToolError(message: shorten("\(t.title) has no recorded answer of “\(wanted)”. To get one, record the test again with "
            + "start_recording; answers of the hosts in its dataExcludeHosts are never recorded. Its endpoints are:\n"
            + all.map(\.name).joined(separator: "\n"), limit: 5_000))
    }

    /// The endpoint with this name, or the only one that has it as a part.
    func endpoint(_ wanted: String, in all: [RecordedEndpoint], of t: SavedTest) throws -> RecordedEndpoint {
        let same = all.filter { $0.key.lowercased() == wanted.lowercased() }
        let found = same.isEmpty ? all.filter { $0.key.localizedCaseInsensitiveContains(wanted) } : same
        guard let first = found.first else { throw unknown(wanted, all, t) }
        guard found.count == 1 else {
            throw MCPToolError(message: shorten("Several endpoints have “\(wanted)” in their names — give the whole name of one:\n"
                + found.map(\.name).joined(separator: "\n"), limit: 5_000))
        }
        return first
    }

    // MARK: Changing

    /// All reading, changing and saving of a call happens in here.
    func mockResponse(_ args: MCPArguments) async throws -> String {
        let action = try args.string("action"), step = try? args.int("step"), id = try? args.string("entry")
        if action != "change", let extra = ["status", "set", "body"].first(where: args.has) {
            throw MCPToolError(message: "`\(extra)` goes with the action change, not with \(action)")
        }
        if step != nil || id != nil, ["recorded", "real"].contains(action) {
            throw MCPToolError(message: "`\(id == nil ? "step" : "entry")` goes with change or restore: an endpoint is mocked with all its answers or not")
        }
        if step != nil, id != nil { throw MCPToolError(message: "Give either `entry` or `step`, not both") }
        let change = action == "change" ? try AnswerChange(args) : nil

        let t = try await test(args), mocked = t.test.settings?.mockEndpoints ?? []
        // Also one whose answers are gone.
        let all = try await recordedEndpoints(t, and: action == "real" ? mocked : [])
        guard !all.isEmpty else { throw MCPToolError(message: noAnswers(t)) }
        let endpoint = try endpoint(args.string("endpoint"), in: all, of: t), isMocked = mocked.contains(endpoint.key)
        if endpoint.isNeverMocked, action == "recorded" || action == "change" {
            throw MCPToolError(message: "\(endpoint.name) is never mocked: its host is one of dataExcludeHosts, which are for sign-in and tokens")
        }
        var entries = try step.map { n in
            let id = n == 0 ? nil : try t.stepId(n), found = endpoint.entries.filter { $0.step == id }
            guard !found.isEmpty else {
                throw MCPToolError(message: "\(endpoint.name) has no answer recorded in \(stepName(n)); it has: "
                    + endpoint.entries.map(t.test.label).joined(separator: ", "))
            }
            return found
        } ?? endpoint.entries
        if let id {
            entries = entries.filter { $0.id == id }
            guard !entries.isEmpty else {
                throw MCPToolError(message: shorten("\(id) isn't an answer of \(endpoint.name); it has: "
                    + endpoint.entries.map(t.test.label).joined(separator: ", ")))
            }
        }

        switch change {
        case let change?: return try await save(change, to: entries, of: endpoint, in: t, isMocked: isMocked)
        case nil where action == "restore": return try await restore(entries, of: endpoint, in: t, isMocked: isMocked)
        case nil:
            let on = action == "recorded"
            if on != isMocked { try await mock(endpoint.key, on, in: t) }
            guard on else {
                return "\(endpoint.name) \(isMocked ? "uses the real API now" : "used the real API already") when \(t.title) plays."
            }
            let edited = entries.filter(\.edited)
            return "\(endpoint.name) \(isMocked ? "was mocked already" : "is mocked now"): when \(t.title) plays, the app gets its "
                + "\(count(entries.count, "recorded answer"))."
                + (edited.isEmpty ? "" : " Edited since: \(edited.map(t.test.label).joined(separator: ", ")); restore undoes that.")
                + " Call run_tests to play it. " + checkHint
        }
    }

    private func mock(_ key: String, _ on: Bool, in t: SavedTest) async throws {
        try await onLatest {
            // As it is now, not as it was before the answers were saved.
            var t = try await saved(t.test.bundleId, t.test.id)
            try t.change(settings: { settings in
                let others = (settings["mockEndpoints"] as? [String] ?? []).filter { $0 != key }
                settings["mockEndpoints"] = on ? others + [key] : others
            })
            do { try await save(t) } catch { throw refused(error) }
        }
    }

    private func refused(_ error: Error) -> Error { busy(error) ?? helped(error) }

    private func save(_ change: AnswerChange, to entries: [DataEntrySummary], of endpoint: RecordedEndpoint, in t: SavedTest,
                      isMocked: Bool) async throws -> String {
        struct Edit: Encodable { var status: Int; var body: String }
        // All of them before the first is saved: one that `set` doesn't fit leaves the others as they were.
        var edits: [(entry: DataEntrySummary, edit: Edit)] = [], lines: [String] = []
        for e in entries {
            do {
                let new = try change.apply(to: await scout.get(t.path(of: "data", e.id), as: RecordedEntry.self))
                guard !new.differences.isEmpty else {
                    lines.append("\(t.test.label(e)): already like this")
                    continue
                }
                edits.append((e, Edit(status: new.status, body: new.body)))
                lines.append("\(t.test.label(e)): " + new.differences.joined(separator: ", ")
                    + (e.edited ? " (it was edited before, so this changes the edited answer"
                        + (e.canRestore ? ")" : "; the recorded one wasn't kept)") : ""))
            } catch let error as MCPToolError {
                throw MCPToolError(message: "\(t.test.label(e)): \(error.message). Nothing was changed.")
            }
        }
        let notMocked = isMocked ? "" : " \(endpoint.name) is still not mocked."
        for (i, (entry, edit)) in edits.enumerated() {
            do { _ = try await scout.data("PUT", t.path(of: "data", entry.id), body: try JSONEncoder().encode(edit)) } catch {
                let reason = refused(error).text
                func labels(_ part: ArraySlice<(entry: DataEntrySummary, edit: Edit)>) -> String {
                    part.isEmpty ? "none" : part.map { t.test.label($0.entry) }.joined(separator: ", ")
                }
                throw MCPToolError(message: "\(reason). Changed: \(labels(edits[..<i])). Not changed: \(labels(edits[i...])).\(notMocked)")
            }
        }
        if !isMocked {
            do { try await mock(endpoint.key, true, in: t) } catch {
                throw MCPToolError(message: "\(error.text). The answers were changed, but\(notMocked) Call mock_response with recorded.\n"
                    + shorten(lines.joined(separator: "\n"), limit: 5_000))
            }
        }
        return shorten("""
            \(edits.isEmpty ? "Nothing to change in the answers" : "Changed \(count(edits.count, "answer"))") of \(endpoint.name) in \(t.title), \
            which \(isMocked ? "was mocked already" : "is mocked now"):
            \(lines.joined(separator: "\n"))
            """) + "\nCall run_tests to play it, or restore to get the recorded answers back. " + checkHint
    }

    private func restore(_ entries: [DataEntrySummary], of endpoint: RecordedEndpoint, in t: SavedTest, isMocked: Bool) async throws -> String {
        var restored: [String] = [], left: [String] = []
        for (i, e) in entries.enumerated() {
            do {
                _ = try await scout.data("POST", t.path(of: "data", e.id) + "/restore")
                restored.append(t.test.label(e))
            } catch let error as MCPToolError {
                left.append("\(t.test.label(e)): \(refused(error).text)")
                // These two are about one answer; anything else would stop the next ones too.
                guard ["This answer is the recorded one already", "This answer was changed before SCOUT kept originals"].contains(error.message) else {
                    left += entries[(i + 1)...].map { "\(t.test.label($0)): not tried" }
                    break
                }
            }
        }
        let rest = left.isEmpty ? "" : "\nNot restored:\n" + left.joined(separator: "\n")
        guard !restored.isEmpty else { throw MCPToolError(message: shorten("No answer of \(endpoint.name) was restored." + rest)) }
        return shorten("The edited answer of \(restored.joined(separator: ", ")) of \(endpoint.name) was replaced by the recorded one and is gone. "
            + "The endpoint \(isMocked ? "is still mocked" : "still uses the real API").\(rest)")
    }
}

private extension ToolContext {
    func deleteResponse(_ args: MCPArguments) async throws -> String {
        let id = try args.string("entry"), t = try await test(args), all = try await recordedEndpoints(t)
        guard let endpoint = all.first(where: { $0.entries.contains { $0.id == id } }), let e = endpoint.entries.first(where: { $0.id == id }) else {
            throw MCPToolError(message: "\(t.title) has no recorded answer \(id) — list_responses shows the ones there are")
        }
        let what = "\(t.test.label(e)) of \(endpoint.name) in \(t.title)"
        let original = !e.edited ? "" : e.canRestore ? " It was edited, and the recorded answer behind the edit goes too."
            : " It was edited, and the recorded answer behind the edit wasn't kept."
        let request = endpoint.twins.contains { $0.id == id }
            ? try await requests(of: [e], t, limit: 1_000, more: "entry")[id].map { "\nIts request: \($0)" } ?? "" : ""
        if let ask = try await confirmations.check(tool: "delete_response", target: t.state + state(of: [e], t), impact: """
            This deletes the answer \(what), status \(e.status), for good.\(original)\(request)
            \(playing(t, without: e, of: endpoint, in: all))
            """, code: try? args.string("code")) { return ask }
        do { _ = try await scout.data("DELETE", t.path(of: "data", id)) } catch { throw refused(error) }
        return "Deleted the answer \(what)."
    }

    /// What the endpoint answers in a test that plays once `e` is gone.
    private func playing(_ t: SavedTest, without e: DataEntrySummary, of endpoint: RecordedEndpoint, in all: [RecordedEndpoint]) -> String {
        let mocked = t.test.settings?.mockEndpoints ?? [], others = endpoint.entries.count - 1
        func isServed(_ p: RecordedEndpoint) -> Bool { !p.isNeverMocked && mocked.contains(p.key) }
        let left = others == 0 ? "It is the endpoint's last answer." : "The endpoint keeps \(count(others, "other answer"))."
        guard isServed(endpoint) else { return "\(left) The endpoint uses the real API already when the test plays." }
        if others > 0 { return "\(left) When the test plays, requests that only this one fits go to the real API." }
        guard all.contains(where: { $0.key != endpoint.key && isServed($0) }) else {
            return "\(left) No mocked endpoint has an answer then, so the test won't play until it is recorded again or mock_response sets "
                + "its mocked endpoints to `real`."
        }
        return "\(left) The endpoint stays set to mocked, but its requests go to the real API when the test plays."
    }
}

private extension Error {
    var text: String { (self as? MCPToolError)?.message ?? "\(self)" }
}

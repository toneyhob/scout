import Foundation

extension MCPTool {
    static func logs(_ c: ToolContext) -> [MCPTool] {
        let group = "Requests, events and storage"
        let storedApp = MCPField(name: "app", type: .string, description: "The app's bundle id.", required: true)
        let file = MCPField(name: "file", type: .string,
                            description: "A preferences file, as read_storage names it. The app's own if left out.")
        let ofLog = [MCPField(name: "app", type: .string, description: "Only this bundle id."), MCPField.simulator]
        let since = MCPField(name: "since_seconds", type: .number, description: "Only those of the last so many seconds.")
        let paging = [
            MCPField(name: "before", type: .integer, description: "Only those older than this id, to go on from an earlier answer."),
            MCPField(name: "limit", type: .integer, description: "At most this many, 1 to 100; 30 if left out."),
        ]
        let ofRequests = ofLog + [
            MCPField(name: "text", type: .string, description: "Only those with this in the URL, the GraphQL operation or the error."),
            MCPField(name: "category", type: .oneOf(["api", "image", "analytics", "ads", "media", "other"]), description: "Only this kind."),
            MCPField(name: "status", type: .string, description: "A code such as 404, or 4xx, 5xx, or error for everything that failed."),
            since,
        ]
        return [
            MCPTool(name: "list_requests", title: "List network requests", group: group, description: """
                Lists the network requests of apps opened through SCOUT, newest first, with ids. Use it to see what a screen \
                loaded or what failed, then get_request for one request's headers and bodies.
                """, input: ofRequests + paging, readOnly: true) { args, _ in
                let (sim, query) = try await c.query(args)
                let page = try await c.scout.get("/api/net", query, as: LogPage<Row>.self)
                return MCPResult(text: list(page.items.map { ($0.id, line($0, hasApp: query["bundleId"] == nil)) }, more: page.more,
                                            "requests", on: sim))
            },
            MCPTool(name: "get_request", title: "Read a network request", group: group, description: """
                Answers one request of list_requests with its headers and bodies. Secrets are shown as [masked]. A long body is \
                cut; `path` reads one part of it.
                """, input: [
                    MCPField(name: "id", type: .integer, description: "The id from list_requests.", required: true),
                    MCPField(name: "part", type: .oneOf(["request", "response", "both"]), description: "Both if left out."),
                    MCPField(name: "path", type: .string, description: """
                        One part of the JSON body, like data.items[0].title: of the response, or of the request with part request.
                        """),
                ], readOnly: true) { args, _ in
                MCPResult(text: try await c.request(args.int("id"), part: (try? args.string("part")) ?? "both", path: try? args.string("path")))
            },
            MCPTool(name: "export_har", title: "Export requests as HAR", group: group, description: """
                Writes the requests that match to a new HAR file, secrets masked, for a person to open in other tools. Takes the \
                filters of list_requests, but all that match, not a page of them.
                """, input: [
                    MCPField(name: "file", type: .string, description: "Full path of the file to make. An existing file is never replaced.", required: true),
                ] + ofRequests) { args, _ in
                MCPResult(text: try await c.exportHAR(to: args.string("file"), args))
            },
            MCPTool(name: "list_events", title: "List Firebase events", group: group, description: """
                Lists the Firebase Analytics events of apps opened through SCOUT, newest first, with their parameters. Use it to \
                see whether the app logged what it should; open_app with firebase_debug also shows Firebase's automatic events.
                """, input: ofLog + [
                    MCPField(name: "text", type: .string, description: "Only those with this in the name or the parameters."), since,
                ] + paging, readOnly: true) { args, _ in
                let (sim, query) = try await c.query(args)
                let page = try await c.scout.get("/api/analytics", query, as: LogPage<AnaEvent>.self)
                return MCPResult(text: list(page.items.map { ($0.id, line($0, hasApp: query["bundleId"] == nil)) }, more: page.more,
                                            "Firebase events", on: sim))
            },
            MCPTool(name: "clear_log", title: "Clear a log", group: group, description: """
                Empties SCOUT's list of requests or of Firebase events for a Simulator, so that the next list_requests or \
                list_events shows only what happens from now on.
                """, input: [
                    MCPField(name: "which", type: .oneOf(["network", "firebase"]), description: "Which list.", required: true), .simulator,
                ]) { args, _ in
                let which = try args.string("which"), sim = try await c.scout.simulator(try? args.string("simulator"))
                try await c.scout.post(which == "network" ? "/api/net/clear" : "/api/analytics/clear", ClearRequest(udid: sim.udid))
                return MCPResult(text: "Cleared the \(which == "network" ? "requests" : "Firebase events") of \(sim.label).")
            },
            MCPTool(name: "read_storage", title: "Read stored values", group: group, description: """
                Answers what an app stores in UserDefaults: each key with its type and value, and the names of its other \
                preferences files. Secrets are shown as [masked]. Long values are cut; `key` reads one whole.
                """, input: [storedApp, .simulator, file, MCPField(name: "key", type: .string, description: "Only this key.")],
                readOnly: true) { args, _ in
                MCPResult(text: try await c.readStorage(args))
            },
            MCPTool(name: "write_storage", title: "Change stored values", group: group, description: """
                Changes or deletes keys that an app already stores in UserDefaults, and closes the app if it runs. The first call \
                changes nothing: it answers what would change and a code to use once a person agrees. Then open_app.
                """, input: [
                    storedApp, .simulator, file,
                    MCPField(name: "set", type: .map, description: """
                        New values by key, as text: "true", "7", an ISO 8601 date, or JSON for a list or dictionary. A key keeps its type.
                        """),
                    MCPField(name: "delete", type: .strings, description: "Keys to delete."),
                    MCPField(name: "code", type: .string, description: "The code of the first call, once the person agreed."),
                ], asksFirst: true) { args, _ in
                MCPResult(text: try await c.writeStorage(args))
            },
        ].map { tool in
            var tool = tool
            tool.run = { [run = tool.run] args, call in
                let result = try await run(args, call)
                await c.opening.drop()
                return result
            }
            return tool
        }
    }
}

// MARK: - Lists

/// Whole items up to `textLimit`, and how to get the rest.
private func list(_ items: [(id: Int, text: String)], more: Bool, _ what: String, on sim: Simulator) -> String {
    guard let first = items.first else {
        return "No \(what) on \(sim.label) match. SCOUT sees only apps opened through it, with open_app."
    }
    var text = "\(what.prefix(1).uppercased() + what.dropFirst()) on \(sim.label), newest first:\n" + shorten(first.text), last = first.id
    for item in items.dropFirst() {
        guard text.utf8.count + item.text.utf8.count < textLimit else { break }
        text += "\n" + item.text
        last = item.id
    }
    return text + (more || last != items.last?.id ? "\nThere are older ones: call again with before \(last)." : "")
}

private func line(_ r: Row, hasApp: Bool, whole: Bool = false) -> String {
    let url = oneLine(Masking.url(r.url ?? ""))
    var parts = ["#\(r.id)", clock(r.ts), "\(oneLine(r.method ?? "GET")) \(r.status.map(String.init) ?? "no answer")"]
    if let ms = r.durationMs { parts.append("\(ms) ms") }
    parts.append(whole ? shorten(url) : url.count <= 300 ? url : url.prefix(300) + "…")
    if let op = r.op { parts.append("(\(oneLine(op)))") }
    if let cat = r.cat { parts.append("[\(cat)]") }
    if r.served == true { parts.append("answered by a test's mock") }
    if let error = r.error { parts.append("failed: " + oneLine(Masking.body(error))) }
    if hasApp, let app = r.bundleId { parts.append(app) }
    return parts.joined(separator: "  ")
}

private func line(_ e: AnaEvent, hasApp: Bool) -> String {
    let parts = ["#\(e.id)", clock(e.ts), e.name, e.params.map { Masking.body(Hub.paramText($0)) }, hasApp ? e.bundleId : nil]
    return oneLine(parts.compactMap { $0 }.joined(separator: "  "))
}

private extension ToolContext {
    /// The Simulator and the query of a log route, from the inputs its tools share.
    func query(_ args: MCPArguments) async throws -> (Simulator, [String: String?]) {
        let limit = (try? args.int("limit")) ?? 30, status = try? args.string("status"), since = try? args.number("since_seconds")
        guard (1...100).contains(limit) else { throw MCPToolError(message: "`limit` must be 1 to 100") }
        if let since, since < 0 { throw MCPToolError(message: "`since_seconds` can't be negative") }
        if let status, !["4xx", "5xx", "error"].contains(status), Int(status) == nil {
            throw MCPToolError(message: "`status` must be a code such as 404, or 4xx, 5xx or error")
        }
        let sim = try await scout.simulator(try? args.string("simulator"))
        return (sim, ["udid": sim.udid, "bundleId": try? args.string("app"), "q": try? args.string("text"),
                      "category": try? args.string("category"), "status": status, "since": since.map { "\($0)" },
                      "before": (try? args.int("before")).map(String.init), "limit": "\(limit)"].filter { $0.value != nil })
    }
}

// MARK: - One request

private extension ToolContext {
    func request(_ id: Int, part: String, path: String?) async throws -> String {
        let d: Detail
        do { d = try await scout.get("/api/net/\(id)", as: Detail.self) } catch let e as MCPToolError {
            throw MCPToolError(message: "Request #\(id): \(e.message) — list_requests shows the ones there are")
        }
        let type = d.reqHeaders.first { $0.key.lowercased() == "content-type" }?.value
        let request = Body(text: d.reqBody, type: type, size: d.row.bytesOut,
                           isCut: d.row.bytesOut ?? 0 > d.reqBody?.utf8.count ?? 0)
        let response = Body(text: d.respBody, type: d.row.mime, size: d.row.bytesIn, isCut: d.row.truncated == true)
        if let path {
            let isRequest = part == "request"
            return "\(isRequest ? "Request" : "Response") body, \(path): " + (try (isRequest ? request : response).value(at: path))
        }
        func headers(_ h: [String: String]) -> String {
            h.isEmpty ? " none" : shorten(Masking.headers(h).sorted { $0.key < $1.key }.map { "\n" + oneLine("\($0.key): \($0.value)") }.joined())
        }
        var parts = [line(d.row, hasApp: true, whole: true)]
        if part != "response" { parts += ["Request headers:" + headers(d.reqHeaders), "Request body: " + request.shown] }
        if part != "request" { parts += ["Response headers:" + headers(d.respHeaders), "Response body: " + response.shown] }
        return parts.joined(separator: "\n\n")
    }
}

private struct Body {
    var text: String?
    var type: String?
    var size: Int?
    /// SCOUT kept only its start.
    var isCut: Bool

    /// Why there is no text to show, if there is none.
    private var missing: String? {
        let what = "\(oneLine(type ?? "unknown type")), \(size ?? text?.utf8.count ?? 0) bytes"
        guard let text, !text.isEmpty else {
            return size ?? 0 > 0 ? "not kept (\(what)). SCOUT keeps JSON bodies, and those of old requests go first." : "none"
        }
        // Bytes that aren't text came through as U+FFFD; a cut can leave a single one.
        let start = text.unicodeScalars.prefix(2000)
        let odd = start.count { $0 == "\u{FFFD}" || ($0.value < 32 && !"\t\n\r".unicodeScalars.contains($0)) }
        if odd * 20 > start.count { return "binary data (\(what)), not shown" }
        let plain = text.filter { !$0.isWhitespace && $0 != "\"" }
        if plain.count >= 64, Data(base64Encoded: plain) != nil { return "base64 text (\(what)), not shown" }
        return nil
    }

    var shown: String {
        if let missing { return missing }
        let masked = Masking.body(text!), short = shorten(masked)
        return "\n" + short + (short == masked ? "" : "\n[`path` reads one part of it]")
            + (isCut ? "\n[SCOUT kept only the start of this body]" : "")
    }

    func value(at path: String) throws -> String {
        if let missing { throw MCPToolError(message: "`path` can't be read, the body is: \(missing)") }
        do { return shorten(try JSONPath.get(Masking.body(text!), path)) } catch let e as MCPToolError where isCut {
            throw MCPToolError(message: e.message + ". SCOUT kept only the start of this body.")
        }
    }
}

// MARK: - HAR

private extension ToolContext {
    func exportHAR(to path: String, _ args: MCPArguments) async throws -> String {
        let file = try fullPath(path, for: "file", like: "/Users/me/Desktop/app.har")
        let taken = MCPToolError(message: "\(file) already exists — give another name")
        guard !FileManager.default.fileExists(atPath: file) else { throw taken }
        var (sim, query) = try await query(args)
        query["limit"] = "100"
        var ids: [Int] = [], page: LogPage<Row>
        repeat {
            page = try await scout.get("/api/net", query, as: LogPage<Row>.self)
            ids += page.items.map(\.id)
            query["before"] = ids.last.map(String.init)
        } while page.more && !page.items.isEmpty
        guard !ids.isEmpty else { throw MCPToolError(message: "No requests on \(sim.label) match, so no file was made — see list_requests") }
        let har = try Masking.har(try await scout.data("POST", "/api/har", body: try JSONEncoder().encode(HARRequest(ids: ids))))
        // SCOUT drops the oldest requests, also since they were listed.
        struct File: Decodable { struct Log: Decodable { struct Entry: Decodable {}; var entries: [Entry] }; var log: Log }
        let count = try JSONDecoder().decode(File.self, from: har).log.entries.count, dropped = ids.count - count
        guard count > 0 else { throw MCPToolError(message: "SCOUT has dropped these requests by now, so no file was made — see list_requests") }
        do { try har.write(to: URL(fileURLWithPath: file), options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists { throw taken } catch {
            throw MCPToolError(message: "Couldn't write \(file): \(error.localizedDescription)")
        }
        return "Wrote \(count) request\(count == 1 ? "" : "s") of \(sim.label) to \(file), secrets masked."
            + (dropped > 0 ? " \(dropped) more \(dropped == 1 ? "was" : "were") dropped from SCOUT's list meanwhile." : "")
    }
}

// MARK: - Storage

private extension PrefEntry {
    var maskedKey: String { oneLine(Masking.body(key)) }
    var maskedValue: String {
        if Masking.hides(key) { return Masking.mark }
        return (value ?? json).map(Masking.body) ?? "\(size ?? 0) bytes of data"
    }
    /// In a list, where one value must not hide the others.
    var brief: String { oneLine(maskedValue.count <= 300 ? maskedValue : maskedValue.prefix(300) + "… [cut]") }
    var name: String { "\(maskedKey) (\(type.rawValue))" }

    /// This entry with `text` as its value, read as SCOUT will when it writes. Throws what SCOUT would refuse.
    func with(_ text: String) throws -> PrefEntry {
        // Only the type of the old value counts.
        let like: Any = switch type {
        case .string: ""
        case .integer: 0
        case .real: 0.5
        case .bool: true
        case .date: Date()
        case .data: Data("[]".utf8)
        case .array: [Any]()
        case .dict: [String: Any]()
        }
        do {
            guard editable else { throw PrefsError.notEditable(key) }
            let old = try PropertyListSerialization.data(fromPropertyList: [key: like], format: .xml, options: 0)
            return try PrefsCodec.entries(fromPlist: PrefsCodec.apply(PrefChange(set: [key: text], delete: []), toPlist: old))[0]
        } catch let e as PrefsError {
            throw MCPToolError(message: "\(e.description), so nothing was changed — read_storage shows its type and value")
        }
    }
}

/// Two values in brief: from shortly before they differ when that is far in, or they could look the same.
private func brief(_ a: String, _ b: String) -> (String, String) {
    let same = zip(a, b).prefix { $0 == $1 }.count
    let start = same > 200 && a != b ? same - 100 : 0
    func part(_ s: String) -> String {
        (start > 0 ? "[cut] …" : "") + oneLine(String(s.dropFirst(start).prefix(300))) + (s.count > start + 300 ? "… [cut]" : "")
    }
    return (part(a), part(b))
}

private extension ToolContext {
    typealias Storage = (sim: Simulator, app: String, file: PrefFileItem, others: [PrefFileItem], entries: [PrefEntry], query: [String: String?])

    func storage(_ args: MCPArguments) async throws -> Storage {
        let app = try args.string("app"), sim = try await scout.simulator(try? args.string("simulator"))
        var query: [String: String?] = ["udid": sim.udid, "bundleId": app]
        let files = try await scout.get("/api/prefs/files", query, as: Items<PrefFileItem>.self).items
            .map { PrefFileItem(id: $0.id, label: oneLine($0.label)) }
        let wanted = (try? args.string("file")) ?? "app:\(app).plist"
        guard let file = files.first(where: { $0.id == wanted }) ?? files.first(where: { $0.label == wanted }) else {
            throw MCPToolError(message: "\(app) has no preferences file “\(wanted)”; it has: " + files.map(\.label).joined(separator: ", "))
        }
        query["file"] = file.id
        let entries = try await scout.get("/api/prefs", query, as: Items<PrefEntry>.self).items
        return (sim, app, file, files.filter { $0.id != file.id }, entries, query)
    }

    func readStorage(_ args: MCPArguments) async throws -> String {
        let s = try await storage(args)
        if let key = try? args.string("key") {
            guard let entry = s.entries.first(where: { $0.key == key }) else {
                throw MCPToolError(message: shorten("\(s.file.label) has no key “\(key)”; it has: "
                    + s.entries.map(\.maskedKey).joined(separator: ", "), limit: 2000))
            }
            return "\(entry.name)\nValue:\n" + shorten(entry.maskedValue)
        }
        let title = "\(s.file.label) of \(s.app) on \(s.sim.label)"
        return shorten((s.others.isEmpty ? "" : "Other files, for `file`: \(s.others.map(\.label).joined(separator: ", "))\n\n")
            + (s.entries.isEmpty ? "\(title) is empty." : "\(title):\n" + s.entries.map { "\($0.name): \($0.brief)" }.joined(separator: "\n")))
    }

    func writeStorage(_ args: MCPArguments) async throws -> String {
        let change = PrefChange(set: (try? args.map("set")) ?? [:], delete: Set((try? args.strings("delete")) ?? []).sorted())
        guard !change.set.isEmpty || !change.delete.isEmpty else { throw MCPToolError(message: "Give `set`, `delete` or both") }
        guard !(change.set.flatMap { [$0.key, $0.value] } + change.delete).contains(where: { $0.contains(Masking.mark) }) else {
            throw MCPToolError(message: "\(Masking.mark) stands for a hidden value and can't be written — ask the person for the real one")
        }
        if let key = change.delete.first(where: { change.set[$0] != nil }) {
            throw MCPToolError(message: "“\(key)” is in both `set` and `delete` — give it in one of them")
        }
        let s = try await storage(args)
        try await scout.checkNotPlaying(on: s.sim)
        func entry(_ key: String) throws -> PrefEntry {
            guard let e = s.entries.first(where: { $0.key == key }) else {
                throw MCPToolError(message: "\(s.file.label) has no key “\(key)”, and only existing keys can be changed — see read_storage")
            }
            return e
        }
        let lines = try change.set.sorted { $0.key < $1.key }.map { key, value in
            let old = try entry(key), (from, to) = brief(old.maskedValue, try old.with(value).maskedValue)
            return "Change `\(old.maskedKey)` from \(from) to \(to)"
        } + change.delete.map { let old = try entry($0); return "Delete `\(old.maskedKey)`, now \(old.brief)" }

        // Holds both whole and unmasked: the code must not allow a change that only looks the same. The app may save its
        // other keys meanwhile.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let named = s.entries.filter { change.set[$0.key] != nil || change.delete.contains($0.key) }
        let details = String(decoding: try encoder.encode(change) + encoder.encode(named), as: UTF8.self)
        let impact = "In \(s.file.label) of \(s.app) on \(s.sim.label):\n" + lines.joined(separator: "\n")
            + "\nThe app is closed for this if it runs."
        if let ask = await confirmations.check(tool: "write_storage", target: [s.sim.udid, s.app, s.file.id, details].joined(separator: "\n"),
                                               impact: impact, code: try? args.string("code")) { return ask }
        // SCOUT closes it to write in any case, but refuses this during a recording.
        let wasRunning = try await scout.terminate(s.app, on: s.sim)
        await opening.drop()
        _ = try await scout.data("PUT", "/api/prefs", query: s.query, body: try encoder.encode(change))
        return "Saved \(lines.count) change\(lines.count == 1 ? "" : "s") in \(s.file.label) of \(s.app) on \(s.sim.label)."
            + (wasRunning ? " The app was closed for it; open_app opens it again." : "")
    }
}

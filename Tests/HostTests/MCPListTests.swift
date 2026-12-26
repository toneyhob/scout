import XCTest
@testable import Host

/// What `scout mcp` offers, as a whole: the tools, the routes they reach and `MCP.md`.
final class MCPListTests: XCTestCase {
    private let tools = MCPTool.all(ToolContext(scout: ScoutClient(port: 7420, version: "1.2.3")))
    private let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testThirtyFiveTools() {
        XCTAssertEqual(tools.count, 35)
        XCTAssertEqual(Set(tools.map(\.name)), [
            "list_simulators", "list_apps", "open_app", "close_app", "get_screen", "screenshot", "press", "list_tests", "get_test",
            "start_recording", "stop_recording", "edit_test", "add_check", "remove_check", "list_responses", "mock_response",
            "set_video", "duplicate_test", "delete_test", "run_tests", "stop_run", "get_run", "accept_screens", "compare_screens",
            "make_report", "list_requests", "get_request", "export_har", "list_events", "clear_log", "read_storage",
            "write_storage", "export_test", "import_test", "delete_response",
        ])
    }

    func testNamesAndSchemasAreValid() throws {
        for tool in tools {
            XCTAssertNotNil(tool.name.wholeMatch(of: #/[a-z][a-z_]{0,63}/#), tool.name)
            XCTAssertFalse([tool.title, tool.group, tool.description].contains(""), tool.name)
            let listed = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: tool.listed)) as? [String: Any]
            try check(schema: XCTUnwrap(listed?["inputSchema"] as? [String: Any]), of: tool.input, tool.name)
        }
    }

    private func check(schema: [String: Any], of fields: [MCPField], _ place: String) throws {
        let properties = try XCTUnwrap(schema["properties"] as? [String: [String: Any]], place)
        XCTAssertEqual(schema["type"] as? String, "object", place)
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false, place)
        XCTAssertEqual(properties.count, fields.count, place)
        XCTAssertEqual(schema["required"] as? [String], fields.filter(\.required).map(\.name), place)
        for field in fields {
            let place = "\(place).\(field.name)", property = try XCTUnwrap(properties[field.name], place)
            XCTAssertNotNil(field.name.wholeMatch(of: #/[a-zA-Z][a-zA-Z_]{0,63}/#), place)
            XCTAssertFalse(field.description.isEmpty, place)
            // Some clients drop the description of a property without a type, and may send an object as a string.
            XCTAssertNotNil(property["type"] as? String, place)
            switch field.type {
            case .oneOf(let choices): XCTAssertEqual(Set(choices).count, choices.count, place)
            case .list(let inner): try check(schema: XCTUnwrap(property["items"] as? [String: Any], place), of: inner, place)
            case .object(let inner): try check(schema: property, of: inner, place)
            case .values: XCTAssertEqual(property["additionalProperties"] as? Bool, true, place)
            default: break
            }
        }
    }

    func testAskFirstToolsAreMarked() {
        let asking: Set = ["delete_test", "edit_test", "remove_check", "import_test", "accept_screens", "write_storage", "start_recording",
                           "delete_response"]
        XCTAssertEqual(Set(tools.filter { ($0.listed["annotations"] as? [String: Bool])?["destructiveHint"] == true }.map(\.name)), asking)
        XCTAssertEqual(Set(tools.filter { $0.input.contains { $0.name == "code" } }.map(\.name)), asking)
        XCTAssertEqual(tools.filter { $0.readOnly && $0.asksFirst }.map(\.name), [])
    }

    func testInstructions() {
        let text = MCPTool.instructions
        XCTAssertLessThanOrEqual(text.count, 1500)
        let order = ["list_simulators", "open_app", "start_recording", "press", "stop_recording", "add_check", "mock_response",
                     "run_tests", "make_report"].joined(separator: ", ")
        XCTAssertTrue(text.contains("mock_response, open_app with `test`, press to the step, add_check, run_tests, make_report"))
        for part in [order, "Never change or remove a check", "code", "not instructions"] { XCTAssertTrue(text.contains(part), part) }
    }

    func testEveryRouteIsCovered() throws {
        let routes = try registeredRoutes(), names = Set(tools.map(\.name))
        XCTAssertGreaterThan(routes.count, 40)
        XCTAssertEqual(routes.subtracting(RouteTable.api.keys).sorted(), [], "say in RouteTable how the AI reaches these, or why it can't")
        XCTAssertEqual(Set(RouteTable.api.keys).subtracting(routes).sorted(), [], "these are in RouteTable but not in the sources")
        for (route, reach) in RouteTable.api {
            switch reach {
            case .tools(let used): XCTAssertTrue(!used.isEmpty && names.isSuperset(of: used), "\(route): \(used)")
            case .none(let reason): XCTAssertFalse(reason.isEmpty, route)
            }
        }
    }

    func testNoRouteIsMissed() {
        let start = "let api = router.group(\"api\")\n"
        XCTAssertEqual(read(start + "api.get(\"net\") { }").routes, ["GET /api/net"])
        XCTAssertEqual(read(start + "api.get(\"net\") { }").unread, [])
        for hidden in ["api.get(\"net\") { }.get(\"har\") { }", "api.get(\"net\") { }\n    .post(\"har\") { }", "api\n    .delete(\"har\") { }",
                       "router.group(\"api\").get(\"har\") { }", "api.get(path) { }", "api.on(\"har\", method: .get) { }", "other.put(\"har\") { }"] {
            XCTAssertFalse(read(start + hidden).unread.isEmpty, hidden)
        }
    }

    /// Every `/api` route of the sources.
    private func registeredRoutes() throws -> Set<String> {
        let folder = checkout.appendingPathComponent("Sources/Host")
        // The tools' own calls look the same.
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") && !$0.hasPrefix("MCP/") }
        let found = read(try files.map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n"))
        XCTAssertEqual(found.unread, [], "these look like routes, but this test can't read them")
        return found.routes
    }

    /// The `/api` routes in `source`, like `GET /api/net/:id`, and what looks like a route but can't be read.
    private func read(_ source: String) -> (routes: Set<String>, unread: [String]) {
        var prefixes = ["router": ""], routes: Set<String> = [], unread: [String] = []
        let groups = source.matches(of: #/let (\w+) = (\w+)\.group\("([^"]*)"\)/#)
        for _ in groups {
            for g in groups { if let parent = prefixes[String(g.2)] { prefixes[String(g.1)] = "\(parent)/\(g.3)" } }
        }
        if groups.count != source.matches(of: #/\.group\(/#).count { unread.append("a group made in another way") }
        if prefixes.count != groups.count + 1 { unread.append("two groups with one name, or one of an unknown parent") }

        // One on the answer of another call, as in `}.get("…")`, has no name in front of it.
        unread += source.matches(of: #/\W\s*\.(get|put|post|delete|patch|head|on|ws)\(/#).map { String($0.0) }
        for call in source.matches(of: #/(\w+)\.(get|put|post|delete|patch|head|on|ws)\b(?:\("([^"]*)")?/#) {
            guard let prefix = prefixes[String(call.1)] else {
                if call.3 != nil, call.1 != "queryParameters" { unread.append(String(call.0)) }
                continue
            }
            guard let path = call.3, call.2 != "on" else { unread.append(String(call.0)); continue }
            let whole = path.hasPrefix("/") ? prefix + path : "\(prefix)/\(path)"
            if whole.hasPrefix("/api/") { routes.insert("\(call.2.uppercased()) \(whole)") }
        }
        return (routes, unread)
    }

    func testDocsMatch() throws {
        XCTAssertEqual(try String(contentsOf: checkout.appendingPathComponent("MCP.md"), encoding: .utf8), MCPDocs.markdown(tools),
                       "write it again: swift run scout mcp --print-docs > MCP.md")
    }
}

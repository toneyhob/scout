/// How an AI reaches everything the page can do. A test fails when a route of SCOUT's API is missing here.
enum RouteTable {
    enum Reach {
        /// The tools that use it.
        case tools([String])
        /// Why there is none.
        case none(String)
    }

    static let api: [String: Reach] = [
        "GET /api/version": .none("scout mcp asks this by itself before each call, to find SCOUT and its version."),
        "GET /api/simulators": .tools(["list_simulators"]),
        "GET /api/simulators/:udid/apps": .tools(["list_apps"]),
        "GET /api/simulators/:udid/status": .tools(["close_app"]),
        "GET /api/builds": .tools(["list_apps"]),
        "POST /api/launch": .tools(["open_app"]),
        "POST /api/terminate": .tools(["close_app"]),

        "GET /api/live": .tools(["open_app"]),
        "POST /api/live/start": .tools(["open_app"]),
        "POST /api/live/press": .tools(["press"]),
        "GET /api/live/screen": .tools(["get_screen"]),
        "GET /api/live/screenshot": .tools(["screenshot"]),
        "POST /api/live/stop": .tools(["close_app"]),

        "GET /api/net": .tools(["list_requests"]),
        "GET /api/net/:id": .tools(["get_request"]),
        "POST /api/net/clear": .tools(["clear_log"]),
        "POST /api/har": .tools(["export_har"]),
        "GET /api/analytics": .tools(["list_events"]),
        "POST /api/analytics/clear": .tools(["clear_log"]),
        "GET /api/prefs/files": .tools(["read_storage"]),
        "GET /api/prefs": .tools(["read_storage"]),
        "PUT /api/prefs": .tools(["write_storage"]),

        "GET /api/tests": .tools(["list_tests"]),
        "POST /api/tests": .tools(["start_recording"]),
        "GET /api/tests/:bundleId/:id": .tools(["get_test"]),
        "PUT /api/tests/:bundleId/:id": .tools(["edit_test", "add_check", "remove_check", "set_video", "mock_response"]),
        "DELETE /api/tests/:bundleId/:id": .tools(["delete_test"]),
        "POST /api/tests/:bundleId/:id/duplicate": .tools(["duplicate_test"]),
        "GET /api/tests/:bundleId/:id/export": .tools(["export_test"]),
        "POST /api/tests/import": .tools(["import_test"]),
        "POST /api/tests/import/:token": .tools(["import_test"]),
        "DELETE /api/tests/import/:token": .tools(["import_test"]),
        "GET /api/tests/:bundleId/:id/steps/:stepId/screen": .tools(["get_test", "add_check"]),
        "GET /api/tests/:bundleId/:id/steps/:stepId": .none("The recorded picture of a step, for the page; get_test answers the step's texts."),
        "POST /api/record/start": .tools(["start_recording"]),
        "POST /api/record/stop": .tools(["stop_recording"]),

        "GET /api/tests/:bundleId/:id/data": .tools(["list_responses"]),
        "GET /api/tests/:bundleId/:id/data/:entryId": .tools(["list_responses"]),
        "PUT /api/tests/:bundleId/:id/data/:entryId": .tools(["mock_response"]),
        "POST /api/tests/:bundleId/:id/data/:entryId/restore": .tools(["mock_response"]),
        "DELETE /api/tests/:bundleId/:id/data/:entryId":
            .none("No tool deletes a single recorded answer; that is done on the page. mock_response can switch its endpoint to the real API."),
        "GET /api/tests/:bundleId/:id/background":
            .none("Which requests the app makes on its own, by SCOUT's guess. No tool shows or changes that; it is done on the page."),

        "POST /api/run/start": .tools(["run_tests"]),
        "GET /api/run": .tools(["get_run"]),
        "POST /api/run/stop": .tools(["stop_run"]),
        "GET /api/tests/:bundleId/:id/runs": .tools(["get_run"]),
        "GET /api/tests/:bundleId/:id/runs/:runId": .tools(["get_run"]),
        "GET /api/tests/:bundleId/:id/runs/:runId/steps/:stepId":
            .none("The picture of a played step, for the page; get_run answers the result as text."),
        "GET /api/tests/:bundleId/:id/runs/:runId/steps/:stepId/overlay":
            .none("The marks over a changed picture, for the page; get_run says in words what changed and where."),
        "GET /api/tests/:bundleId/:id/baselines":
            .none("Tells the page which screens have a baseline; get_run says which played screens have none."),
        "GET /api/tests/:bundleId/:id/baselines/:key/:stepId":
            .none("The picture of a baseline, for the page; accept_screens only reads it to notice that it changed."),
        "POST /api/tests/:bundleId/:id/runs/:runId/accept": .tools(["accept_screens"]),
        "POST /api/tests/:bundleId/:id/runs/:runId/compare": .tools(["compare_screens"]),
        "POST /api/reports": .tools(["make_report"]),
        "GET /api/reports/:id": .none("The page's download of a report; make_report answers where the file is."),

        "POST /api/probe/ping": .none("Only for the developers of SCOUT, to try the connection to the app."),
        "POST /api/probe/cmd": .none("Only for the developers of SCOUT, to send the app's connection a command."),
    ]
}

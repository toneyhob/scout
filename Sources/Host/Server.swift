import Foundation
import Hummingbird
import HummingbirdWebSocket
import Shared

struct ServerOptions {
    var port: Int = 7420
    var webDir: String = "web/dist"
    /// Holds tvos/ScoutProbe.dylib and ios/ScoutProbe.dylib (scripts/build-probe.sh).
    var probeDir: String = "build"
    var buildRoots: [String] = []
    var logPath: String?
}

struct Items<T: Codable & Sendable>: ResponseEncodable {
    var items: [T]
}

struct LaunchRequest: Decodable {
    var udid: String
    var bundleId: String?
    var appPath: String?
    var clear: Bool?
    var firebaseDebug: Bool?
}

struct LaunchResult: ResponseEncodable {
    var bundleId: String
    var pid: Int?
}

struct AppStatus: ResponseEncodable {
    var booted: Bool
    var running: Bool
    var pid: Int?
    var probeConnected: Bool
}

struct ProbeCommandRequest: Decodable { var udid: String; var bundleId: String; var type: String? }
struct ClearRequest: Decodable { var udid: String? }
struct HARRequest: Decodable { var ids: [Int]; var mask: Bool? }

extension Detail: ResponseEncodable {}

/// Host server (Hummingbird, 127.0.0.1 only): serves the Web UI, the REST API,
/// `/ws/probe` for Probes inside apps and `/ws/ui` for browsers.
enum Server {
    static func run(_ opt: ServerOptions) async throws {
        let hub = Hub(logPath: opt.logPath)
        let firebaseLog = FirebaseLog(hub: hub)
        let probeDir = URL(fileURLWithPath: opt.probeDir).standardizedFileURL
        /// The probe built for the simulator's platform; a dylib loads only on its own platform.
        @Sendable func probePath(runtime: String) -> String? {
            let platform = runtime.hasPrefix("tvOS") ? "tvos" : runtime.hasPrefix("iOS") ? "ios" : nil
            return platform.map { probeDir.appendingPathComponent("\($0)/ScoutProbe.dylib").path }
        }
        let router = Router(context: BasicWebSocketRequestContext.self)
        router.add(middleware: FileMiddleware(opt.webDir, searchForIndexHtml: true))

        // MARK: WebSockets
        router.ws("/ws/probe") { _, _ in .upgrade() } onUpgrade: { inbound, outbound, _ in
            let (conn, commands) = await hub.probeConnected()
            defer { Task { await hub.probeDisconnected(conn) } }
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for try await message in inbound.messages(maxSize: 16 << 20) {
                        if case .text(let text) = message { await hub.probeMessage(conn, text: text) }
                    }
                }
                group.addTask { for await text in commands { try await outbound.write(.text(text)) } }
                try await group.next()
                group.cancelAll()
            }
        }
        router.ws("/ws/ui") { _, _ in .upgrade() } onUpgrade: { inbound, outbound, _ in
            let (id, stream) = await hub.addClient()
            defer { Task { await hub.removeClient(id) } }
            // Drain inbound so close frames are processed; the UI only sends over REST.
            // Both sides end before the handler returns: after it, the WebSocket library reads
            // inbound itself to finish the close handshake, and a reader still waiting here
            // made NIO trap on shutdown (so FirebaseLog.stopAll never ran).
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { for try await _ in inbound {} }
                group.addTask { for await text in stream { try await outbound.write(.text(text)) } }
                try await group.next()
                group.cancelAll()
            }
        }

        // MARK: Simulators / apps (F-SIM-01..03, F-SIM-12)
        let api = router.group("api")
        api.get("simulators") { _, _ in Items(items: try await Simctl.devices()) }
        api.get("simulators/:udid/apps") { _, ctx in
            Items(items: try await Simctl.installedApps(try ctx.parameters.require("udid")))
        }
        api.get("simulators/:udid/status") { req, ctx in
            let udid = try ctx.parameters.require("udid")
            let bundleId = req.uri.queryParameters.get("bundleId")
            let booted = try await Simctl.devices().first { $0.udid == udid }?.state == "Booted"
            let pid = booted && bundleId != nil ? await Simctl.runningPid(udid, bundleId: bundleId!) : nil
            let probe = await hub.isConnected(udid: udid, bundleId: bundleId)
            return AppStatus(booted: booted, running: pid != nil, pid: pid, probeConnected: probe != nil)
        }
        api.get("builds") { _, _ in Items(items: Simctl.findBuilds(in: opt.buildRoots)) }
        api.post("launch") { req, ctx in
            let r = try await req.decode(as: LaunchRequest.self, context: ctx)
            guard let sim = try await Simctl.devices().first(where: { $0.udid == r.udid }) else {
                throw HTTPError(.badRequest, message: "ไม่พบ Simulator นี้")
            }
            guard let probe = probePath(runtime: sim.runtime) else {
                throw HTTPError(.badRequest, message: "SCOUT รองรับเฉพาะ tvOS และ iOS Simulator (เครื่องนี้เป็น \(sim.runtime))")
            }
            guard FileManager.default.fileExists(atPath: probe) else {
                throw HTTPError(.internalServerError, message: "ไม่พบ ScoutProbe.dylib ที่ \(probe) — รัน scripts/build-probe.sh")
            }
            var bundleId = r.bundleId
            try await Simctl.boot(r.udid)
            await Simctl.showWindow(r.udid)
            if let path = r.appPath, !path.isEmpty {
                guard let info = Simctl.appInfo(at: path) else {
                    throw HTTPError(.badRequest, message: "ไม่ใช่ไฟล์ .app ที่ถูกต้อง: \(path)")
                }
                try await Simctl.simctl(["install", r.udid, path])
                bundleId = info.bundleId
            }
            guard let bundleId else { throw HTTPError(.badRequest, message: "ต้องระบุแอป") }
            if r.clear ?? false {
                await hub.clear(udid: r.udid)
                await hub.clearAnalytics(udid: r.udid)
            }
            _ = try? await Simctl.simctl(["terminate", r.udid, bundleId])
            var args = ["launch", r.udid, bundleId]
            // Debug mode sticks across launches until the app is started with -FIRDebugDisabled,
            // so an unticked launch turns it off explicitly.
            args.append(r.firebaseDebug ?? false ? "-FIRAnalyticsDebugEnabled" : "-FIRDebugDisabled")
            let out = try await Simctl.simctl(args, env: [
                "SIMCTL_CHILD_DYLD_INSERT_LIBRARIES": probe,
                "SIMCTL_CHILD_SCOUT_HOST_PORT": String(opt.port),
            ])
            // "com.example.app: 1234"
            let pid = out.split(separator: ":").last.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            // Automatic Firebase events (session_start, user_engagement) never pass the hook;
            // with debug mode on, the SDK logs them, so read that log for this run.
            if r.firebaseDebug ?? false, let pid {
                await firebaseLog.start(udid: r.udid, bundleId: bundleId, pid: pid)
            } else {
                await firebaseLog.stop(udid: r.udid)
            }
            return LaunchResult(bundleId: bundleId, pid: pid)
        }
        api.post("terminate") { req, ctx in
            let r = try await req.decode(as: LaunchRequest.self, context: ctx)
            try await Simctl.simctl(["terminate", r.udid, r.bundleId ?? ""])
            return HTTPResponse.Status.noContent
        }

        // Debug route for the command channel.
        api.post("probe/ping") { req, ctx in
            let r = try await req.decode(as: ProbeCommandRequest.self, context: ctx)
            guard await hub.send(udid: r.udid, bundleId: r.bundleId, type: "cmd.ping") else {
                throw HTTPError(.notFound, message: "แอปยังไม่เชื่อมต่อ")
            }
            return HTTPResponse.Status.noContent
        }

        // Debug route: send any `cmd.*` message to the probe, e.g. {"type":"cmd.record.start"}.
        api.post("probe/cmd") { req, ctx in
            let r = try await req.decode(as: ProbeCommandRequest.self, context: ctx)
            guard let type = r.type, type.hasPrefix("cmd."),
                  await hub.send(udid: r.udid, bundleId: r.bundleId, type: type) else {
                throw HTTPError(.notFound, message: "แอปยังไม่เชื่อมต่อ")
            }
            return HTTPResponse.Status.noContent
        }

        // MARK: Network (F-NET-09/10/18)
        api.get("net/:id") { _, ctx in
            guard let d = await hub.detail(try ctx.parameters.require("id", as: Int.self)) else {
                throw HTTPError(.notFound, message: "รายการนี้ถูกลบออกจาก buffer แล้ว")
            }
            return d
        }
        api.post("net/clear") { req, ctx in
            let r = try await req.decode(as: ClearRequest.self, context: ctx)
            await hub.clear(udid: r.udid)
            return HTTPResponse.Status.noContent
        }
        // MARK: Firebase events (Goal 2)
        api.post("analytics/clear") { req, ctx in
            let r = try await req.decode(as: ClearRequest.self, context: ctx)
            await hub.clearAnalytics(udid: r.udid)
            return HTTPResponse.Status.noContent
        }
        api.post("har") { req, ctx in
            let r = try await req.decode(as: HARRequest.self, context: ctx)
            let har = HAR.build(await hub.details(r.ids), mask: r.mask ?? true)
            var headers = HTTPFields()
            headers[.contentType] = "application/json"
            headers[.contentDisposition] = "attachment; filename=\"scout.har\""
            return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: har)))
        }

        let app = Application(
            router: router,
            // Default maxFrameSize is 16 KB; probe batches carry JSON bodies (up to 1 MB each)
            // and UI snapshots carry 1000 rows, so frames are much larger.
            server: .http1WebSocketUpgrade(webSocketRouter: router, configuration: .init(maxFrameSize: 64 << 20)),
            configuration: .init(address: .hostname("127.0.0.1", port: opt.port))
        )
        print("[host] SCOUT at http://127.0.0.1:\(opt.port)  (probes: \(probeDir.path)/{tvos,ios})")
        try await app.runService()
        await firebaseLog.stopAll()
    }
}

/// HAR 1.2 export of the given rows (F-NET-18); sensitive headers masked by default.
enum HAR {
    static func build(_ details: [Detail], mask: Bool) -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func headers(_ h: [String: String]) -> [[String: Any]] {
            Masking.headers(h, mask: mask).sorted { $0.key < $1.key }.map { ["name": $0.key, "value": $0.value] }
        }
        let entries: [[String: Any]] = details.map { d in
            let r = d.row
            let query = URLComponents(string: r.url ?? "")?.queryItems?.map { ["name": $0.name, "value": $0.value ?? ""] } ?? []
            var request: [String: Any] = [
                "method": r.method ?? "GET", "url": r.url ?? "", "httpVersion": "HTTP/1.1",
                "headers": headers(d.reqHeaders), "queryString": query, "cookies": [],
                "headersSize": -1, "bodySize": r.bytesOut ?? 0,
            ]
            if let body = d.reqBody {
                request["postData"] = ["mimeType": d.reqHeaders.first { $0.key.lowercased() == "content-type" }?.value ?? "", "text": body]
            }
            var content: [String: Any] = ["size": r.bytesIn ?? 0, "mimeType": r.mime ?? ""]
            if let body = d.respBody { content["text"] = body }
            return [
                "startedDateTime": iso.string(from: Date(timeIntervalSince1970: r.ts)),
                "time": r.durationMs ?? 0,
                "request": request,
                "response": [
                    "status": r.status ?? 0, "statusText": r.error ?? "", "httpVersion": "HTTP/1.1",
                    "headers": headers(d.respHeaders), "cookies": [], "content": content,
                    "redirectURL": "", "headersSize": -1, "bodySize": r.bytesIn ?? -1,
                ] as [String: Any],
                "cache": [:] as [String: Any],
                "timings": ["send": 0, "wait": r.durationMs ?? 0, "receive": 0],
            ]
        }
        let har: [String: Any] = ["log": [
            "version": "1.2", "creator": ["name": "SCOUT", "version": "0.1"], "entries": entries,
        ] as [String: Any]]
        return (try? JSONSerialization.data(withJSONObject: har, options: [.prettyPrinted])) ?? Data()
    }
}

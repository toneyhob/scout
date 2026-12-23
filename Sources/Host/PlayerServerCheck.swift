import Foundation
import Hummingbird
import UITest

/// `scout player-server <port> <clip folder>`, for scripts/player-sample.sh: the real `PlayerServer` without the rest of
/// SCOUT, so nothing saved is opened. Each line of input is a test's player settings and starts a launch; output is
/// one JSON object per line: `base` of that launch, every `request`, and every load `answered`.
enum PlayerServerCheck {
    private struct Line: Encodable {
        var base: String?
        var request: String?
        var sample: String?
        var answered: String?
        var status: Int?

        func write() {
            guard let data = try? JSONEncoder().encode(self) else { return }
            print(String(decoding: data, as: UTF8.self))
        }
    }

    private struct Log<Context: RequestContext>: RouterMiddleware {
        func handle(_ request: Request, context: Context,
                    next: (Request, Context) async throws -> Response) async throws -> Response {
            let response = try await next(request, context)
            Line(request: String(request.uri.path.split(separator: "/").last ?? ""),
                 sample: request.headers.first { $0.name.canonicalName == "x-sample" }?.value,
                 status: response.status.code).write()
            return response
        }
    }

    static func run(port: Int, clipDir: URL) async throws {
        let server = PlayerServer(clipDir: clipDir, port: port, answered: { _, name, status, _ in
            Line(answered: name, status: status).write()
        })
        let router = Router()
        router.add(middleware: Log())
        router.add(middleware: CallerCheck(port: port))
        server.addRoute(to: router)
        let app = Application(router: router, configuration: .init(address: .hostname("127.0.0.1", port: port)))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await app.runService() }
            group.addTask {
                for try await line in FileHandle.standardInput.bytes.lines {
                    let settings = try JSONDecoder().decode(PlayerSettings.self, from: Data(line.utf8))
                    Line(base: await server.begin(udid: "sample", settings: settings)).write()
                }
            }
            // The script is gone when its end of the pipe is.
            try await group.next()
            group.cancelAll()
        }
    }
}

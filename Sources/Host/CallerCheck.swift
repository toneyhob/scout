import Hummingbird

/// Refuses requests, WebSocket upgrades included, that another site's page makes through the user's browser.
struct CallerCheck<Context: RequestContext>: RouterMiddleware {
    /// The port SCOUT listens on.
    let port: Int

    func handle(_ request: Request, context: Context,
                next: (Request, Context) async throws -> Response) async throws -> Response {
        // DNS rebinding points a site's own name at 127.0.0.1, and its page still sends that name as the host.
        // The probe's WebSocket (Network.framework) sends no port.
        guard let host = request.head.authority?.lowercased(),
              ["127.0.0.1", "localhost"].contains(where: { host == $0 || host == "\($0):\(port)" }) else {
            throw HTTPError(.forbidden, message: "SCOUT only answers at http://127.0.0.1:\(port)")
        }
        // No origin (curl, the probe, the driver) is fine, and so is the page of `npm run dev`: its proxy keeps
        // the origin but not the host.
        if let origin = request.headers[.origin]?.lowercased(),
           origin != "http://\(host)", origin != "http://localhost:5173" {
            throw HTTPError(.forbidden, message: "SCOUT only answers its own page")
        }
        return try await next(request, context)
    }
}

import Foundation
import ObjectiveC
import UITest

/// Adds ScoutURLProtocol to every configuration returned by
/// +[NSURLSessionConfiguration defaultSessionConfiguration] / ephemeralSessionConfiguration.
/// Moya / Alamofire (.af.default) / Apollo build on .default, Kingfisher on .ephemeral.
enum NetworkHook {
    typealias ConfigGetter = @convention(c) (AnyObject, Selector) -> URLSessionConfiguration
    static var originalDefault: ConfigGetter?
    /// Recorded responses of the test being played; set once at start from `SCOUT_DATA`, nil otherwise.
    static var server: DataServer?

    static func install() -> [String: String] {
        var status: [String: String] = [:]
        for name in ["defaultSessionConfiguration", "ephemeralSessionConfiguration"] {
            status["NSURLSessionConfiguration.\(name)"] = swizzle(
                className: "NSURLSessionConfiguration", selector: name, classMethod: true, argCount: 2
            ) { orig in
                let original = unsafeBitCast(orig, to: ConfigGetter.self)
                if name == "defaultSessionConfiguration" { originalDefault = original }
                let sel = NSSelectorFromString(name)
                let block: @convention(block) (AnyObject) -> URLSessionConfiguration = { cls in
                    let config = original(cls, sel)
                    var classes = config.protocolClasses ?? []
                    if !classes.contains(where: { $0 == ScoutURLProtocol.self }) {
                        classes.insert(ScoutURLProtocol.self, at: 0)
                        config.protocolClasses = classes
                    }
                    return config
                }
                return imp_implementationWithBlock(block)
            }
        }
        return status
    }

    /// A configuration without our protocol, for the probe's own forwarding session.
    static func cleanConfiguration() -> URLSessionConfiguration {
        let config: URLSessionConfiguration
        if let originalDefault {
            config = originalDefault(URLSessionConfiguration.self, NSSelectorFromString("defaultSessionConfiguration"))
        } else {
            config = URLSessionConfiguration.default
        }
        config.protocolClasses = config.protocolClasses?.filter { $0 != ScoutURLProtocol.self }
        return config
    }
}

/// Observes a request and forwards it unchanged through an inner URLSession.
/// Read-only: the app gets the same response bytes; we only record metadata
/// (+ JSON bodies up to 1 MB, never image/binary bodies). In a Recorded launch a request that
/// matches the test's data is answered from it instead, without a connection.
final class ScoutURLProtocol: URLProtocol {
    static let handledKey = "ScoutProbeHandled"
    static let bodyCap = 1 << 20
    /// Set once at start from `SCOUT_RECORD_BODIES`: a recording needs JSON bodies whole.
    static var wholeBodies = false
    private static var cap: Int { wholeBodies ? Int.max : bodyCap }

    private var innerTask: URLSessionDataTask?
    private var startedAt = Date()
    private var bytesIn = 0
    private var requestBody: Data?
    private var responseBody = Data()
    private var captureBody = false
    private var response: HTTPURLResponse?
    private var served = false
    /// The app's own request, while SCOUT is asked first (`PlayerSwap.requestURL`).
    private var afterSwap: URLRequest?
    private let reqId = UUID().uuidString

    override class func canInit(with request: URLRequest) -> Bool {
        guard let scheme = request.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return URLProtocol.property(forKey: handledKey, in: request) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let inner = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        URLProtocol.setProperty(true, forKey: Self.handledKey, in: inner)
        // Inside a URLProtocol the body usually arrives as a stream; materialise it
        // once so we can both forward it and record it.
        if let body = inner.httpBody {
            requestBody = body
        } else if let stream = inner.httpBodyStream {
            let body = Self.readAll(stream)
            inner.httpBodyStream = nil
            inner.httpBody = body
            requestBody = body
        }
        startedAt = Date()
        let url = request.url
        Probe.shared.emit("net.start", ["reqId": reqId, "method": request.httpMethod ?? "GET",
                                        "url": url?.absoluteString, "host": url?.host, "path": url?.path])
        IdleTracker.shared.loadStarted(id: reqId, url: url?.absoluteString ?? "", host: url?.host ?? "", path: url?.path ?? "")
        if let url, let hit = NetworkHook.server?.answer(method: request.httpMethod ?? "GET", url: url.absoluteString,
                                                         body: requestBody) {
            serve(hit, url: url)
            return
        }
        if inner.httpMethod == "GET", let url, let first = PlayerSwap.requestURL(for: url) {
            afterSwap = inner as URLRequest
            // Without the app's headers: SCOUT refuses an `Origin` other than its own.
            innerTask = ForwardingSession.shared.start(URLRequest(url: first), for: self)
            return
        }
        innerTask = ForwardingSession.shared.start(inner as URLRequest, for: self)
    }

    /// The request to go on with when SCOUT lets a stream through (a redirect); nil for a redirect of any other server.
    func takeAfterSwap() -> URLRequest? {
        defer { afterSwap = nil }
        return afterSwap
    }

    /// Answers from recorded data on the loading thread; no connection is opened.
    private func serve(_ hit: ServedEntry, url: URL) {
        guard let resp = HTTPURLResponse(url: url, statusCode: hit.status, httpVersion: "HTTP/1.1", headerFields: hit.headers) else {
            innerTask = ForwardingSession.shared.start(request, for: self)
            return
        }
        served = true
        let body = Data(hit.body.utf8)
        didReceive(resp)
        didReceive(body)
        didComplete(nil)
    }

    override func stopLoading() {
        IdleTracker.shared.loadEnded(id: reqId)
        innerTask?.cancel()
    }

    // MARK: forwarding callbacks (called on ForwardingSession's serial queue)

    func didReceive(_ response: URLResponse) {
        var response = response
        // SCOUT's failure, in the name of the app's server.
        if takeAfterSwap() != nil, let url = request.url, let http = response as? HTTPURLResponse {
            response = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1", headerFields: nil) ?? http
        }
        self.response = response as? HTTPURLResponse
        captureBody = Self.isTextual(response.mimeType)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    func didReceive(_ data: Data) {
        bytesIn += data.count
        if captureBody && responseBody.count < Self.cap {
            responseBody.append(data.prefix(Self.cap - responseBody.count))
        }
        client?.urlProtocol(self, didLoad: data)
    }

    func didComplete(_ error: Error?) {
        if let error {
            client?.urlProtocol(self, didFailWithError: error)
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
        report(error)
    }

    private func report(_ error: Error?) {
        IdleTracker.shared.loadEnded(id: reqId)
        let url = request.url
        let reqType = request.value(forHTTPHeaderField: "Content-Type")
        var data: [String: Any?] = [
            "reqId": reqId,
            "method": request.httpMethod ?? "GET",
            "url": url?.absoluteString,
            "host": url?.host,
            "path": url?.path,
            "status": response?.statusCode,
            "mime": response?.mimeType,
            "startTs": startedAt.timeIntervalSince1970,
            "durationMs": Int(Date().timeIntervalSince(startedAt) * 1000),
            "bytesIn": bytesIn,
            "bytesOut": requestBody?.count ?? 0,
            // Identifies the client library (Alamofire, Apollo, Kingfisher set their own UA).
            "userAgent": request.value(forHTTPHeaderField: "User-Agent"),
            // Raw headers; the Host/Web mask Authorization and cookies by default.
            "reqHeaders": request.allHTTPHeaderFields,
            "respHeaders": response?.allHeaderFields,
            "error": error.map { ($0 as NSError).localizedDescription },
        ]
        if let body = requestBody, Self.isTextual(reqType) {
            data["reqBody"] = String(decoding: body.prefix(Self.cap), as: UTF8.self)
        }
        if captureBody, !responseBody.isEmpty {
            data["respBody"] = String(decoding: responseBody, as: UTF8.self)
            data["respTruncated"] = bytesIn > Self.cap
        }
        if served { data["served"] = true }
        Probe.shared.emit("net.response", data)
    }

    private static func isTextual(_ mime: String?) -> Bool {
        guard let mime = mime?.lowercased() else { return false }
        return mime.contains("json") || mime.contains("graphql")
    }

    private static func readAll(_ stream: InputStream) -> Data {
        var data = Data()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

/// One shared URLSession (without ScoutURLProtocol) that performs the real loads
/// and routes delegate callbacks back to the owning protocol instance.
final class ForwardingSession: NSObject, URLSessionDataDelegate {
    static let shared = ForwardingSession()

    private let lock = NSLock()
    private var owners: [Int: ScoutURLProtocol] = [:]
    private lazy var session: URLSession = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "scout.probe.forwarding"
        return URLSession(configuration: NetworkHook.cleanConfiguration(), delegate: self, delegateQueue: q)
    }()

    func start(_ request: URLRequest, for owner: ScoutURLProtocol) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        lock.lock(); owners[task.taskIdentifier] = owner; lock.unlock()
        task.resume()
        return task
    }

    private func owner(_ task: URLSessionTask, remove: Bool = false) -> ScoutURLProtocol? {
        lock.lock(); defer { lock.unlock() }
        return remove ? owners.removeValue(forKey: task.taskIdentifier) : owners[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        owner(dataTask)?.didReceive(response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        owner(dataTask)?.didReceive(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        owner(task, remove: true)?.didComplete(error)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(owner(task)?.takeAfterSwap() ?? request)
    }
    // Redirects are followed inside the forwarding session (default behaviour);
    // the app sees the final response. Auth challenges use default handling.
}

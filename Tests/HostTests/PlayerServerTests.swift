import Hummingbird
import UITest
import XCTest
@testable import Host

final class PlayerServerTests: XCTestCase {
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [String] = []
        var all: [String] { lock.withLock { _all } }
        func add(_ s: String) { lock.withLock { _all.append(s) } }
    }

    private var root: URL!
    private var clip: URL!
    private var answers: Answers!
    private var clock: Clock!
    private var server: PlayerServer!
    private let stream = "https://example.com/video/main.m3u8?token=secret&x=%2Fa"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("player-\(UUID().uuidString)")
        clip = root.appendingPathComponent("clip")
        try FileManager.default.createDirectory(at: clip, withIntermediateDirectories: true)
        for (name, text) in [("master.m3u8", "#EXTM3U"), ("v360.m3u8", "#EXTM3U 360"), ("v360-0.m4s", "0123456789")] {
            try Data(text.utf8).write(to: clip.appendingPathComponent(name))
        }
        try Data("private".utf8).write(to: root.appendingPathComponent("test.json"))
        answers = Answers()
        clock = Clock(100)
        server = makeServer(port: 7421)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func makeServer(port: Int) -> PlayerServer {
        let answers = answers!, clock = clock!
        return PlayerServer(clipDir: clip, port: port, now: { clock.value },
                            answered: { udid, name, status, other in
                                answers.add(["\(udid) \(name) \(status)", other].compactMap { $0 }.joined(separator: " → "))
                            })
    }

    private func encoded(_ url: String) -> String {
        Data(url.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func begin(_ settings: PlayerSettings, udid: String = "U") async throws -> String {
        let base = await server.begin(udid: udid, settings: settings)
        let token = try XCTUnwrap(base.components(separatedBy: "/").last)
        XCTAssertEqual(base, "http://127.0.0.1:7421/player/\(token)")
        return token
    }

    private func load(_ token: String, n: String = "1", original: String? = nil, session: String? = nil) async -> PlayerServer.Answer {
        await server.answer(token: token, n: n, path: "master.m3u8", original: original ?? encoded(stream), session: session)
    }

    private func isMaster(_ answer: PlayerServer.Answer, file: StaticString = #filePath, line: UInt = #line) {
        guard case .file(let url) = answer else { return XCTFail("\(answer)", file: file, line: line) }
        XCTAssertEqual(try? Data(contentsOf: url), Data("#EXTM3U".utf8), file: file, line: line)
    }

    // MARK: - Failing

    func testFailsFirstLoads() async throws {
        let token = try await begin(PlayerSettings(video: .scout, fail: .init(status: 404, loads: 2)))
        let first = await load(token, n: "1"), second = await load(token, n: "2"), third = await load(token, n: "1")
        XCTAssertEqual([first, second], [.status(404), .status(404)])
        isMaster(third)
    }

    func testFailsAlways() async throws {
        let token = try await begin(PlayerSettings(video: .scout, fail: .init(status: 404)))
        for _ in 0..<10 {
            let answer = await load(token)
            XCTAssertEqual(answer, .status(404))
        }
    }

    func testOnlyMainPlaylistsCount() async throws {
        let token = try await begin(PlayerSettings(video: .scout, fail: .init(status: 500, loads: 2)))
        var statuses: [PlayerServer.Answer] = []
        for _ in 0..<2 {
            statuses.append(await load(token))
            for path in ["v360.m3u8", "v360-0.m4s", "v360-0.m4s"] {
                let answer = await server.answer(token: token, n: "1", path: path, original: nil, session: nil)
                XCTAssertEqual(answer, .file(clip.appendingPathComponent(path).resolvingSymlinksInPath()))
            }
        }
        XCTAssertEqual(statuses, [.status(500), .status(500)])
        isMaster(await load(token))
        XCTAssertEqual(answers.all.count, 3)
    }

    // MARK: - AVPlayer asks again after a 403

    private func forbidden(_ loads: Int?) async throws -> String {
        try await begin(PlayerSettings(video: .scout, fail: .init(status: 403, loads: loads)))
    }

    func testARepeatedForbiddenRequestIsTheSameLoad() async throws {
        let token = try await forbidden(1)
        let first = await load(token, session: "A")
        clock.value += 1
        let again = await load(token, session: "A")
        XCTAssertEqual([first, again], [.status(403), .status(403)])
        XCTAssertEqual(answers.all, ["U example.com/main.m3u8 403"])
        isMaster(await load(token, session: "A"))
    }

    func testAThirdForbiddenRequestIsANewLoad() async throws {
        let token = try await forbidden(nil)
        for _ in 0..<3 { _ = await load(token, session: "A") }
        XCTAssertEqual(answers.all.count, 2)
    }

    func testTheSameSessionLaterIsANewLoad() async throws {
        let token = try await forbidden(1)
        _ = await load(token, session: "A")
        clock.value += 1.01
        isMaster(await load(token, session: "A"))
    }

    func testAnotherOrNoSessionIsANewLoad() async throws {
        for (first, second) in [("A", "B"), ("A", nil), (nil, "A"), (nil, nil)] as [(String?, String?)] {
            let token = try await forbidden(1)
            _ = await load(token, session: first)
            isMaster(await load(token, session: second))
        }
    }

    func testOtherStatusesCountEveryTime() async throws {
        for status in [404, 500, 503] {
            let token = try await begin(PlayerSettings(video: .scout, fail: .init(status: status, loads: 2)))
            let first = await load(token, session: "A"), second = await load(token, session: "A")
            XCTAssertEqual([first, second], [.status(status), .status(status)])
            isMaster(await load(token, session: "A"))
        }
    }

    func testForbiddenTwiceThenTheClip() async throws {
        let token = try await forbidden(2)
        var failed: [PlayerServer.Answer] = []
        for _ in 0..<4 { failed.append(await load(token, session: "A")) }
        XCTAssertEqual(failed, Array(repeating: .status(403), count: 4))
        isMaster(await load(token, session: "A"))
        XCTAssertEqual(answers.all.map { $0.suffix(3) }, ["403", "403", "200"])
    }

    // MARK: - Which video

    func testAppVideoRedirectsToTheOriginal() async throws {
        let token = try await begin(PlayerSettings(video: .app, fail: .init(status: 500, loads: 1)))
        let first = await load(token), second = await load(token)
        XCTAssertEqual([first, second], [.status(500), .redirect(stream + "#scout")])
        let fragment = await load(token, original: encoded("http://example.com/a.m3u8?b=c#d"))
        XCTAssertEqual(fragment, .redirect("http://example.com/a.m3u8?b=c#scout"))
    }

    func testCustomURL() async throws {
        let url = "https://me:secret@example.com/video/other.m3u8?k=1"
        let token = try await begin(PlayerSettings(video: .url, url: url, fail: .init(status: 404, loads: 1)))
        _ = await load(token)
        let answer = await load(token)
        XCTAssertEqual(answer, .redirect(url + "#scout"))
        XCTAssertEqual(answers.all, ["U example.com/main.m3u8 404", "U example.com/main.m3u8 302 → example.com/other.m3u8"])
    }

    func testABadOriginalIsNotFound() async throws {
        let token = try await begin(PlayerSettings(video: .app, fail: .init(status: 500, loads: 1)))
        for bad in [encoded("file:///etc/hosts"), encoded("skd://example.com/a.m3u8"), encoded("a.m3u8"), "%%%", ""] {
            let answer = await load(token, original: bad)
            XCTAssertEqual(answer, .status(404), bad)
        }
        let missing = await server.answer(token: token, n: "1", path: "master.m3u8", original: nil, session: nil)
        XCTAssertEqual(missing, .status(404))
        XCTAssertEqual(answers.all, [])
        let first = await load(token)
        XCTAssertEqual(first, .status(500), "a bad request used up the failing load")
    }

    // MARK: - Tokens, files, reports

    func testTokens() async throws {
        let settings = PlayerSettings(video: .scout, fail: .init(status: 500, loads: 1))
        let old = try await begin(settings), other = try await begin(settings, udid: "V")
        let unknown = await load("nope"), first = await load(old)
        XCTAssertEqual([unknown, first], [.status(404), .status(500)])
        let new = try await begin(settings)
        XCTAssertNotEqual(old, new)
        XCTAssertEqual(new.count, 32)
        let stale = await load(old), again = await load(new), elsewhere = await load(other)
        let file = await server.answer(token: old, n: "1", path: "v360.m3u8", original: nil, session: nil)
        XCTAssertEqual([stale, again, elsewhere, file], [.status(404), .status(500), .status(500), .status(404)])
    }

    func testNoEscape() async throws {
        let outside = root.appendingPathComponent("test.json")
        try FileManager.default.createSymbolicLink(at: clip.appendingPathComponent("link.json"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: clip.appendingPathComponent("up"), withDestinationURL: root)
        let token = try await begin(PlayerSettings(video: .scout))
        for path in ["../test.json", "../../test.json", "%2e%2e/test.json", outside.path, "link.json", "up/test.json", "", ".", "none.m4s"] {
            let answer = await server.answer(token: token, n: "1", path: path, original: nil, session: nil)
            XCTAssertEqual(answer, .status(404), path)
        }
    }

    func testAnswersAreReported() async throws {
        let token = try await begin(PlayerSettings(video: .scout, fail: .init(status: 503, loads: 1)))
        _ = await load(token)
        _ = await load(token)
        XCTAssertEqual(answers.all, ["U example.com/main.m3u8 503", "U example.com/main.m3u8 200"])
    }

    // MARK: - The route

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private func get(_ url: String, method: String = "GET", _ headers: [String: String] = [:]) async throws -> (HTTPURLResponse, String) {
        var request = URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: request, delegate: NoRedirect())
        return (response as! HTTPURLResponse, String(decoding: data, as: UTF8.self))
    }

    func testRoute() async throws {
        let port = try CallerCheckTests.freePort()
        server = makeServer(port: port)
        let router = Router()
        router.add(middleware: CallerCheck(port: port))
        server.addRoute(to: router)
        let (started, start) = AsyncStream<Void>.makeStream()
        let app = Application(router: router, configuration: .init(address: .hostname("127.0.0.1", port: port)),
                              onServerRunning: { _ in start.yield() })
        let running = Task {
            defer { start.finish() }
            try await app.runService(gracefulShutdownSignals: [])
        }
        defer { running.cancel() }
        var up = false
        for await _ in started { up = true; break }
        guard up else {
            try await running.value
            return XCTFail("the server didn't start")
        }

        var base = await server.begin(udid: "U", settings: PlayerSettings(video: .scout, fail: .init(status: 403, loads: 1)))
        var master = base + "/1/master.m3u8?u=" + encoded(stream)
        for _ in 0..<2 {
            let (failed, _) = try await get(master, ["X-Playback-Session-Id": "A"])
            XCTAssertEqual(failed.statusCode, 403)
        }
        XCTAssertEqual(answers.all.count, 1)
        let (playlist, text) = try await get(master, ["X-Playback-Session-Id": "A"])
        XCTAssertEqual(playlist.statusCode, 200)
        XCTAssertEqual(text, "#EXTM3U")
        XCTAssertEqual(playlist.value(forHTTPHeaderField: "Content-Type"), "application/vnd.apple.mpegurl")
        XCTAssertEqual(playlist.value(forHTTPHeaderField: "Cache-Control"), "no-store")

        let segment = base + "/1/v360-0.m4s"
        for (range, status, body, content) in [
            ("bytes=2-4", 206, "234", "bytes 2-4/10"), ("bytes=7-", 206, "789", "bytes 7-9/10"),
            ("bytes=-2", 206, "89", "bytes 8-9/10"), ("bytes=5-99", 206, "56789", "bytes 5-9/10"),
            ("bytes=10-", 416, "", "bytes */10"), ("bytes=4-2", 200, "0123456789", nil), ("lines=1-2", 200, "0123456789", nil),
        ] as [(String, Int, String, String?)] {
            let (part, text) = try await get(segment, ["Range": range])
            XCTAssertEqual(part.statusCode, status, range)
            XCTAssertEqual(text, body, range)
            XCTAssertEqual(part.value(forHTTPHeaderField: "Content-Range"), content, range)
        }
        let (whole, _) = try await get(segment)
        XCTAssertEqual(whole.statusCode, 200)
        XCTAssertEqual(whole.value(forHTTPHeaderField: "Content-Type"), "video/mp4")

        let (escape, _) = try await get(base + "/1/%2e%2e/test.json")
        XCTAssertEqual(escape.statusCode, 404)
        let (post, _) = try await get(master, method: "POST")
        XCTAssertTrue([404, 405].contains(post.statusCode))
        let (foreign, _) = try await get(master, ["Origin": "https://example.com"])
        XCTAssertEqual(foreign.statusCode, 403)

        base = await server.begin(udid: "U", settings: PlayerSettings(video: .url, url: "https://example.com/b.m3u8"))
        master = base + "/1/master.m3u8?u=" + encoded(stream)
        let (redirect, _) = try await get(master)
        XCTAssertEqual(redirect.statusCode, 302)
        XCTAssertEqual(redirect.value(forHTTPHeaderField: "Location"), "https://example.com/b.m3u8#scout")
    }
}

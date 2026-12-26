import Foundation
import Hummingbird
import UITest

/// The HTTP side of `LiveSession`.

struct LiveStartRequest: Decodable { var udid: String; var bundleId: String; var testId: String?; var firebaseDebug: Bool? }
struct LivePressRequest: Decodable { var key: String }

/// Maps the session's errors to HTTP answers.
func mapLiveError<T>(_ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch let e as LiveError {
        throw HTTPError(e == .remoteGone ? .badGateway : .conflict, message: e.message)
    } catch RunnerError.busy {
        throw HTTPError(.conflict, message: "A test is playing — stop it first")
    } catch is CocoaError {
        throw HTTPError(.badGateway, message: "Couldn't take a screenshot of the Simulator")
    }
}

/// `runtime` answers a Simulator's runtime ("tvOS 27.0"); nil when there is no such Simulator.
func startLive(_ r: LiveStartRequest, live: LiveSession, store: TestStore, runtime: (String) async throws -> String?,
               isRecording: () async -> Bool, isPlaying: () async -> Bool) async throws -> LiveState {
    let test = try await mapTestError { try r.testId.map { try store.load(bundleId: r.bundleId, id: $0) } }
    guard let runtime = try await runtime(r.udid) else {
        throw HTTPError(.badRequest, message: "Couldn't find this Simulator")
    }
    guard runtime.hasPrefix("tvOS") else { throw HTTPError(.badRequest, message: "The remote works on tvOS only") }
    // Last: opening relaunches the app.
    if await isRecording() { throw HTTPError(.conflict, message: "Recording in progress — stop recording first") }
    if await isPlaying() { throw HTTPError(.conflict, message: "A test is playing — stop it first") }
    return try await mapLiveError {
        do {
            try await live.open(udid: r.udid, bundleId: r.bundleId, test: test, firebaseDebug: r.firebaseDebug ?? false)
        } catch where !(error is LiveError) {
            throw HTTPError(.internalServerError, message: Runner.dataNotWritten)
        }
        return await live.state
    }
}

func pressLive(_ key: String, live: LiveSession) async throws -> LiveScreen {
    guard let key = RemoteKey(rawValue: key) else {
        throw HTTPError(.badRequest, message: "Unknown key — use up, down, left, right, select, menu or playPause")
    }
    return try await mapLiveError { try await live.press(key) }
}

func liveScreenshot(_ live: LiveSession) async throws -> Response {
    let data = try await mapLiveError { try await live.screenshot() }
    var headers = HTTPFields()
    headers[.contentType] = "image/jpeg"
    return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: data)))
}

/// A replay and a recording open the app too, so they wait until the session has.
func checkNotOpening(_ live: LiveSession) async throws {
    try await mapLiveError { if await live.state.status == .starting { throw LiveError.starting } }
}

/// Opens the app with no live press landing in it. A build has its own bundle id, whatever the request says.
func launchApp(_ r: LaunchRequest, live: LiveSession,
               launch: (LaunchRequest) async throws -> LaunchResult) async throws -> LaunchResult {
    let build = r.appPath.flatMap { $0.isEmpty ? nil : $0 }
    if let bundleId = build.map({ Simctl.appInfo(at: $0)?.bundleId }) ?? r.bundleId {
        try await mapLiveError { try await live.willLaunch(udid: r.udid, bundleId: bundleId) }
    }
    let launched = try await launch(r)
    await live.appLaunched(udid: r.udid, bundleId: launched.bundleId)
    return launched
}

/// The served file of a recording that keeps the test's mocked answers on; nil when the test mocks nothing.
func keptMocks(_ test: UITestCase, store: TestStore) throws -> URL? {
    guard test.settings?.mockEndpoints.isEmpty == false else { return nil }
    let file: URL?
    do { file = try store.writeServed(test) } catch {
        throw HTTPError(.internalServerError, message: Runner.dataNotWritten)
    }
    guard let file else { throw HTTPError(.conflict, message: Runner.noMockData) }
    return file
}

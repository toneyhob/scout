import Foundation
import Hummingbird
import os
import UITest

/// The HTTP side of `LiveSession`.

struct LiveStartRequest: Codable { var udid: String; var bundleId: String; var testId: String?; var firebaseDebug: Bool? }
struct LivePressRequest: Codable { var key: String }

/// Why nothing may open or close an app now.
enum Busy {
    static let recording = "Recording in progress — stop recording first"
    static let playing = "A test is playing — stop it first"
}

/// An AI can't see that a person records or that a test plays, so it may not restart or close an app under them.
/// The page shows both, and may.
func checkIdle(_ by: ChangeAuthor, udid: String, isRecording: Bool, playing: RunProgress?) throws {
    guard by == .ai else { return }
    if isRecording { throw HTTPError(.conflict, message: Busy.recording) }
    if playing?.udid == udid { throw HTTPError(.conflict, message: Busy.playing) }
}

/// Maps a command that failed to an answer that says why.
func mapCommandError<T>(_ body: () async throws -> T) async throws -> T {
    do { return try await body() } catch let e as CommandError { throw HTTPError(.badGateway, message: e.description) }
}

/// Maps the session's errors to HTTP answers.
func mapLiveError<T>(_ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch let e as LiveError {
        throw HTTPError(e == .remoteGone ? .badGateway : .conflict, message: e.message)
    } catch RunnerError.busy {
        throw HTTPError(.conflict, message: Busy.playing)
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
    if await isRecording() { throw HTTPError(.conflict, message: Busy.recording) }
    if await isPlaying() { throw HTTPError(.conflict, message: Busy.playing) }
    return try await mapLiveError {
        do {
            try await live.open(udid: r.udid, bundleId: r.bundleId, test: test, firebaseDebug: r.firebaseDebug ?? false)
        } catch where !(error is LiveError) {
            throw HTTPError(.internalServerError, message: Runner.servedMessage(error))
        }
        return await live.state
    }
}

/// Ends the message of a press that failed after its key was sent.
let keyWasSent = ". The key was sent before this"

func pressLive(_ key: String, live: LiveSession) async throws -> LiveScreen {
    guard let key = RemoteKey(rawValue: key) else {
        throw HTTPError(.badRequest, message: "Unknown key — use up, down, left, right, select, menu or playPause")
    }
    let sent = OSAllocatedUnfairLock(initialState: false)
    do {
        return try await mapLiveError { try await live.press(key) { sent.withLock { $0 = true } } }
    } catch let e as HTTPError where sent.withLock({ $0 }) {
        throw HTTPError(e.status, message: (e.body ?? "") + keyWasSent)
    }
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
    // Without an id the launcher refuses the request.
    guard let bundleId = build.map({ Simctl.appInfo(at: $0)?.bundleId }) ?? r.bundleId else { return try await launch(r) }
    let opening = try await mapLiveError { try await live.willLaunch(udid: r.udid, bundleId: bundleId) }
    do {
        let launched = try await launch(r)
        await live.launchEnded(opening, opened: true)
        return launched
    } catch {
        await live.launchEnded(opening, opened: false)
        throw error
    }
}

/// Records from the app's start, with no live press landing in it. `record` opens the app with the closure it gets.
func recordApp(_ r: RecordStartRequest, live: LiveSession,
               record: (@Sendable (PlayerSettings?) async throws -> Void) async throws -> Void,
               launch: @escaping @Sendable (PlayerSettings?) async throws -> Void) async throws {
    // Before the page shows a recording; `willLaunch` decides.
    try await mapLiveError { try await live.checkAnswered(udid: r.udid) }
    let opening = OSAllocatedUnfairLock<LiveLaunch?>(initialState: nil)
    do {
        try await record { player in
            let l = try await mapLiveError { try await live.willLaunch(udid: r.udid, bundleId: r.bundleId) }
            opening.withLock { $0 = l }
            do { try await launch(player) } catch { throw LaunchFailed(underlying: error) }
        }
    } catch {
        if let l = opening.withLock({ $0 }) { await live.launchEnded(l, opened: false) }
        throw error
    }
    if let l = opening.withLock({ $0 }) { await live.recordingBegan(l, testId: r.keepMocks == true ? r.testId : nil) }
}

/// Plays the steps before the ones to record, then `takeOver` records. nil when the lead-in was stopped.
func reRecordApp(_ r: RecordStartRequest, live: LiveSession, lead: () async throws -> TestRun,
                 takeOver: (TestRun) async throws -> Void) async throws -> TestRun? {
    let opening = try await mapLiveError { try await live.willLaunch(udid: r.udid, bundleId: r.bundleId) }
    do {
        let run = try await lead()
        if run.status == .stopped {
            await live.launchEnded(opening, opened: false)
            return nil
        }
        if run.status == .error { throw HTTPError(.badGateway, message: run.error ?? "Couldn't play before recording") }
        try await takeOver(run)
        await live.recordingBegan(opening, testId: r.keepMocks == true ? r.testId : nil)
        return run
    } catch {
        await live.launchEnded(opening, opened: false)
        throw error
    }
}

/// The served file of a recording that keeps the test's mocked answers on; nil when the test mocks nothing.
func keptMocks(_ test: UITestCase, store: TestStore) throws -> URL? {
    guard test.settings?.mockEndpoints.isEmpty == false else { return nil }
    let file: URL?
    do { file = try store.writeServed(test) } catch {
        throw HTTPError(.internalServerError, message: Runner.servedMessage(error))
    }
    guard let file else { throw HTTPError(.conflict, message: Runner.noMockData) }
    return file
}

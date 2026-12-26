import Foundation
import Hummingbird
import HummingbirdWebSocket
import Shared
import UITest

struct ServerOptions {
    static let defaultPort = 7420
    var port = defaultPort
    /// Given by main.swift, whose globals exist only when it runs: never in a test.
    var version = "0"
    var webDir: String = "web/dist"
    /// Holds tvos/ScoutProbe.dylib and ios/ScoutProbe.dylib (scripts/build-probe.sh).
    var probeDir: String = "build"
    /// Holds ScoutDriverUITests.swift (the XCUITest source the Host compiles into the runner).
    var driverDir: String = "driver"
    /// Holds SCOUT's own test video, master.m3u8 and its files (scripts/make-player-clip.sh).
    var clipDir = URL(fileURLWithPath: "assets/player-clip")
    var buildRoots: [String] = []
    var logPath: String?
    /// Where SCOUT keeps everything it saves: UI tests, imports and exports, and the driver.
    var testRoot: URL = TestStore.defaultRoot
    /// Where assembled runner apps are cached per Xcode build.
    var driverCache: URL { testRoot.appendingPathComponent("driver") }
    /// Open the web UI in the default browser once the server listens (`scout run` without --no-open).
    var openBrowser = false
    /// End once stdin is closed, even with a request open (`--exit-with-stdin`).
    var exitWithStdin = false

    /// The port after `--port`, or the usual one without it. Nil when it is no port, or given as `--port=<port>`.
    static func port(_ args: [String]) -> Int? {
        if args.contains(where: { $0.hasPrefix("--port=") }) { return nil }
        guard let i = args.firstIndex(of: "--port") else { return defaultPort }
        return args.dropFirst(i + 1).first.flatMap { Int($0) }.flatMap { (1...65535).contains($0) ? $0 : nil }
    }

    /// Reads `--test-root <dir>`. False when the folder is missing or given as `--test-root=<dir>`.
    mutating func readTestRoot(_ args: [String]) -> Bool {
        if args.contains(where: { $0.hasPrefix("--test-root=") }) { return false }
        guard let i = args.firstIndex(of: "--test-root") else { return true }
        guard i + 1 < args.count, !args[i + 1].isEmpty, !args[i + 1].hasPrefix("--") else { return false }
        testRoot = URL(fileURLWithPath: args[i + 1])
        return true
    }
}

struct Items<T: Codable & Sendable>: Codable, ResponseEncodable {
    var items: [T]
}

/// What tells a client that this is SCOUT, and which one.
struct VersionInfo: Codable, Sendable, ResponseEncodable {
    var name = "SCOUT"
    var version: String
}

/// The running queue; `run` is written as null when nothing is playing.
struct RunNow: Codable, ResponseEncodable {
    var run: RunProgress?

    private enum CodingKeys: String, CodingKey { case run }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(run, forKey: .run)
    }
}

struct LaunchRequest: Codable {
    var udid: String
    var bundleId: String?
    var appPath: String?
    var clear: Bool?
    var firebaseDebug: Bool?
    /// Recording: the probe sends API bodies whole.
    var recordBodies: Bool?
    /// Recorded mode: the served file the probe answers from.
    var dataFile: String?
    /// Recording and replay: the video that plays, and whether the probe reads the players. Not in `CodingKeys`, so
    /// the page can't ask for them: an app opened normally is never observed or changed.
    var player: PlayerSettings?
    var readPlayer = false

    private enum CodingKeys: String, CodingKey {
        case udid, bundleId, appPath, clear, firebaseDebug, recordBodies, dataFile
    }
}

extension LaunchRequest {
    init(recording r: RecordStartRequest, player: PlayerSettings?, dataFile: URL? = nil) {
        self.init(udid: r.udid, bundleId: r.bundleId, appPath: nil, clear: false, firebaseDebug: r.firebaseDebug ?? false,
                  recordBodies: true, dataFile: dataFile?.path, player: player, readPlayer: true)
    }
}

struct LaunchResult: ResponseEncodable {
    var bundleId: String
    var pid: Int?
}

struct AppStatus: Codable, ResponseEncodable {
    var booted: Bool
    var running: Bool
    var pid: Int?
    var probeConnected: Bool
}

struct ProbeCommandRequest: Decodable { var udid: String; var bundleId: String; var type: String? }
struct ClearRequest: Codable { var udid: String? }
struct HARRequest: Codable { var ids: [Int]; var mask: Bool? }

struct CreateTestRequest: Decodable { var name: String; var bundleId: String; var udid: String }
struct RecordStartRequest: Decodable {
    var udid: String; var bundleId: String; var testId: String; var firebaseDebug: Bool?
    /// Re-record: play the test up to this step, then record from there.
    var fromStepId: String?
    /// The endpoints the test mocks keep answering from its data.
    var keepMocks: Bool?
}
struct LeadFailedAnswer: ResponseEncodable {
    var leadFailed: String
    /// The first saved step (1-based) the recording replaces.
    var from: Int
}

extension LeadFailedAnswer {
    /// What a re-record answers after its lead-in; nil when the lead-in did not fail.
    /// A lead-in that failed with no failed step stopped on the opening screen's checks.
    init?(lead: TestRun, keep: Int) {
        guard lead.status == .failed else { return nil }
        let at = lead.steps.firstIndex(where: { $0.status == .failed })
            .map { "step \($0 + 1): \(lead.steps[$0].error ?? "")" } ?? "the opening screen: A check failed"
        self.init(leadFailed: at, from: keep + 1)
    }
}
/// When a re-record's take-over captures the opening screen afresh: from step 1 only, whose lead-in has just
/// relaunched the app, from the lead-in's start. Nil for a take-over from a later step, which keeps it.
func openingScreenStart(lead: TestRun, keep: Int) -> Double? {
    keep == 0 ? lead.startedAt : nil
}
struct RunStartRequest: Decodable { var udid: String; var bundleId: String; var testIds: [String]?; var firebaseDebug: Bool? }

/// The app could not be launched for a recording; wraps the launcher's own error.
struct LaunchFailed: Error { var underlying: Error }

extension Detail: ResponseEncodable {}
extension UITestCase: ResponseEncodable {}
extension TestRun: ResponseEncodable {}
extension StepScreen: ResponseEncodable {}
extension RecordedEntry: ResponseEncodable {}

/// The endpoints the recording calls in most of its steps.
struct BackgroundAuto: Codable, Sendable, ResponseEncodable {
    var auto: [String]
}

/// A recorded response without its body, for the data list.
struct DataEntrySummary: Codable, Sendable {
    var id: String
    var step: String?
    var method: String
    var host: String
    var path: String
    var op: String?
    var status: Int
    var edited: Bool
    var size: Int
    /// The recorded answer behind the edit was kept.
    var canRestore: Bool

    init(_ e: RecordedEntry) {
        let c = URLComponents(string: e.url)
        id = e.id; step = e.step; method = e.method; host = c?.host ?? ""; path = c?.path ?? ""
        op = e.op; status = e.status; edited = e.edited; size = e.body.utf8.count
        canRestore = e.original != nil
    }
}
struct EntryEditRequest: Decodable { var status: Int; var body: String }

/// Recorded bodies are kept whole (a homepage can be several MB), past the router's 2 MB default.
let maxEntryEditSize = 64 * 1024 * 1024

func decodeEntryEdit(_ req: Request) async throws -> EntryEditRequest {
    let buffer = try await req.body.collect(upTo: maxEntryEditSize)
    do {
        return try JSONDecoder().decode(EntryEditRequest.self, from: buffer)
    } catch {
        throw HTTPError(.badRequest, message: "Invalid data")
    }
}

/// Maps preferences errors to HTTP answers: bad input is the caller's, anything else is the Host's.
func prefsHTTPError(_ error: Error) -> HTTPError {
    switch error {
    case let e as PrefsError: return HTTPError(.badRequest, message: e.description)
    case PreferencesError.appNotInstalled: return HTTPError(.notFound, message: PreferencesError.appNotInstalled.description)
    case PreferencesError.simulatorNotBooted: return HTTPError(.conflict, message: PreferencesError.simulatorNotBooted.description)
    case let e as PreferencesError: return HTTPError(.badRequest, message: e.description)
    case let e as CommandError: return HTTPError(.internalServerError, message: e.description)
    default: return HTTPError(.internalServerError, message: "Couldn't read the preferences")
    }
}

struct PrefFileItem: Codable, Sendable { var id: String; var label: String }

/// Maps preferences errors to HTTP answers.
func mapPrefsError<T>(_ body: () async throws -> T) async throws -> T {
    do { return try await body() } catch { throw prefsHTTPError(error) }
}

/// Maps store and recorder errors to the HTTP answers of the UI test API.
func mapTestError<T>(_ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch TestStoreError.notFound {
        throw HTTPError(.notFound, message: "Couldn't find this test")
    } catch TestStoreError.invalidId {
        throw HTTPError(.badRequest, message: "Invalid id")
    } catch TestStoreError.dataUnreadable {
        throw HTTPError(.internalServerError, message: Runner.dataNotRead)
    } catch RecorderError.alreadyRecording {
        throw HTTPError(.conflict, message: "Already recording")
    } catch RecorderError.appDidNotConnect {
        throw HTTPError(.gatewayTimeout, message: "The app didn't connect within 15 seconds — try launching it again through SCOUT")
    } catch RecorderError.probeTooOld {
        throw HTTPError(.conflict, message: "The probe in the app is out of date — run scripts/build-probe.sh and launch the app again through SCOUT")
    } catch RecorderError.notRecording {
        throw HTTPError(.conflict, message: "Not recording")
    }
}

/// Gives every check without an id one (`c-` + 8 hex) and rejects a check that cannot run.
/// Never inlined: Swift 6.4's optimizer crashes on the save route (release builds only) when it is.
@inline(never)
func prepareChecks(_ t: inout UITestCase) throws {
    func prepare(_ checks: inout [Check]) throws {
        for j in checks.indices {
            if checks[j].id.isEmpty {
                checks[j].id = "c-" + String(format: "%08x", UInt32.random(in: .min ... .max))
            }
            let c = checks[j]
            if c.kind == .apiCalled, c.api?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                throw HTTPError(.badRequest, message: "Specify the API to check")
            }
            if let invalid = c.validationError { throw HTTPError(.badRequest, message: invalid) }
        }
    }
    try prepare(&t.launchChecks)
    for i in t.steps.indices { try prepare(&t.steps[i].checks) }
}

/// Who a request edits a test for: `X-Scout-Client: mcp` is `.ai`; anything else, or none, is `.page`.
func changeAuthor(_ req: Request) -> ChangeAuthor {
    HTTPFields.Element.Name("X-Scout-Client").flatMap { req.headers[$0] } == "mcp" ? .ai : .page
}

/// SCOUT's refusal to save an edit made from an old copy. `scout mcp` and the page know it by this text.
let testChanged = "This test changed since it was opened"

/// What a saved test's next edit must carry.
struct SavedAt: Codable, ResponseEncodable { var updatedAt: Double }

/// Saves an edited test whole, unless it was edited from another state than the stored one: that would undo what came between.
func putTest(_ t: UITestCase, bundleId: String, id: String, store: TestStore, by: ChangeAuthor,
             checkIdle: (String, String) async throws -> Void) async throws -> SavedAt {
    try await checkIdle(bundleId, id)
    guard t.bundleId == bundleId, t.id == id else {
        throw HTTPError(.badRequest, message: "id doesn't match the URL")
    }
    if let invalid = t.settings?.validationError { throw HTTPError(.badRequest, message: invalid) }
    var t = t
    try prepareChecks(&t)
    return try await mapTestError { [t] in SavedAt(updatedAt: try saveTest(t, store: store, by: by)) }
}

/// Saves an edited test and logs what differs from the one on disk, which must be the one it was edited from.
/// Returns the new `updatedAt`.
@discardableResult
func saveTest(_ t: UITestCase, store: TestStore, by: ChangeAuthor) throws -> Double {
    try TestStore.editLock.withLock {
        let old = try store.load(bundleId: t.bundleId, id: t.id)
        guard old.updatedAt == t.updatedAt else { throw HTTPError(.conflict, message: testChanged) }
        let updatedAt = try store.save(t)
        try store.addChanges(TestChanges.diff(from: old, to: t, at: Date().timeIntervalSince1970, by: by),
                             bundleId: t.bundleId, testId: t.id)
        return updatedAt
    }
}

func isEntryId(_ id: String) -> Bool { id.range(of: "^d-[0-9a-f]{8}$", options: .regularExpression) != nil }

private func entryIndex(_ data: RecordedData, _ entryId: String) throws -> Int {
    guard isEntryId(entryId) else {
        throw HTTPError(.badRequest, message: "Invalid id")
    }
    guard let i = data.entries.firstIndex(where: { $0.id == entryId }) else {
        throw HTTPError(.notFound, message: "Couldn't find this entry")
    }
    return i
}

/// Saves an edited answer, and keeps the recorded one behind the first edit.
func editEntry(store: TestStore, bundleId: String, testId: String, entryId: String, edit: EntryEditRequest,
               by: ChangeAuthor) throws {
    try changeAnswer(store: store, bundleId: bundleId, testId: testId, entryId: entryId, by: by) { e in
        // What an entry edited before SCOUT kept originals holds is not the recorded answer.
        if !e.edited { e.original = .init(status: e.status, body: e.body) }
        e.status = edit.status
        e.body = edit.body
        e.edited = true
    }
}

/// Puts the recorded answer back.
func restoreEntry(store: TestStore, bundleId: String, testId: String, entryId: String, by: ChangeAuthor,
                  checkIdle: (String, String) async throws -> Void) async throws {
    try await checkIdle(bundleId, testId)
    try changeAnswer(store: store, bundleId: bundleId, testId: testId, entryId: entryId, by: by) { e in
        guard e.edited else { throw HTTPError(.conflict, message: "This answer is the recorded one already") }
        guard let original = e.original else {
            throw HTTPError(.conflict, message: "This answer was changed before SCOUT kept originals")
        }
        e.status = original.status
        e.body = original.body
        e.edited = false
        e.original = nil
    }
}

/// The log names the answer's endpoint and statuses, never its body.
private func changeAnswer(store: TestStore, bundleId: String, testId: String, entryId: String, by: ChangeAuthor,
                          _ apply: (inout RecordedEntry) throws -> Void) throws {
    try TestStore.editLock.withLock {
        var data = try store.loadData(bundleId: bundleId, testId: testId)
        let i = try entryIndex(data, entryId)
        let old = data.entries[i]
        try apply(&data.entries[i])
        let new = data.entries[i]
        try store.saveData(data, bundleId: bundleId, testId: testId)
        guard old.status != new.status || old.body != new.body else { return }
        let change = TestChange(at: Date().timeIntervalSince1970, by: by, kind: .answerEdited,
                                subject: Endpoint.key(method: old.method, url: old.url, op: old.op),
                                from: String(old.status), to: String(new.status), weakens: false)
        try store.addChanges([change], bundleId: bundleId, testId: testId)
    }
}

func removeEntry(store: TestStore, bundleId: String, testId: String, entryId: String, by: ChangeAuthor) throws {
    try TestStore.editLock.withLock {
        var data = try store.loadData(bundleId: bundleId, testId: testId)
        let old = data.entries.remove(at: try entryIndex(data, entryId))
        try store.saveData(data, bundleId: bundleId, testId: testId)
        let change = TestChange(at: Date().timeIntervalSince1970, by: by, kind: .answerRemoved,
                                subject: Endpoint.key(method: old.method, url: old.url, op: old.op), weakens: false)
        try store.addChanges([change], bundleId: bundleId, testId: testId)
    }
}

/// Maps run queue errors to the HTTP answers of the run API.
func mapRunError<T>(_ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch RunnerError.busy {
        throw HTTPError(.conflict, message: "Already playing a test")
    } catch RunnerError.notRunning {
        throw HTTPError(.conflict, message: "Not playing")
    }
}

/// Relaunches the app through `Launcher` for a replay and waits for the new run's probe.
/// The stored run of a screen route; 404 when it is gone.
private func storedRun(_ store: TestStore, _ bundleId: String, _ testId: String, _ runId: String) async throws -> TestRun {
    do {
        return try await mapTestError { try store.loadRun(bundleId: bundleId, testId: testId, runId: runId) }
    } catch let e as HTTPError where e.status == .notFound {
        throw HTTPError(.notFound, message: "Couldn't find this run")
    }
}

/// Accepts one screen, or every differing or new one when `stepId` is nil. `queued` is true while the test is playing.
func acceptScreens(store: TestStore, pass: ScreenPass, queued: Bool, bundleId: String, testId: String,
                   runId: String, stepId: String?, by: ChangeAuthor) async throws -> TestRun {
    if queued { throw HTTPError(.conflict, message: "A test is playing — stop it first") }
    let run = try await storedRun(store, bundleId, testId, runId)
    do {
        return try await mapTestError {
            if let stepId { return try await pass.accept(run: run, stepId: stepId, by: by) }
            return try await pass.acceptAll(run: run, by: by)
        }
    } catch ScreenPassError.unknownStep {
        throw HTTPError(.notFound, message: "This step is no longer in the test")
    } catch ScreenPassError.noFrame {
        throw HTTPError(.notFound, message: "This run has no screen image for that step")
    } catch ScreenPassError.videoFillsScreen {
        throw HTTPError(.conflict, message: "The video fills this screen, so it can't be a baseline")
    }
}

/// Runs the screen pass again on a stored run.
func compareScreens(store: TestStore, pass: ScreenPass, queued: Bool, bundleId: String, testId: String,
                    runId: String) async throws -> TestRun {
    if queued { throw HTTPError(.conflict, message: "A test is playing — stop it first") }
    return await pass.compare(try await storedRun(store, bundleId, testId, runId))
}

/// The overlay PNG of one screen of a run; 404 when none was written.
func screenImageData(overlayOf store: TestStore, bundleId: String, testId: String, runId: String,
                     stepId: String) throws -> Data {
    let url = try mapTestErrorSync { try store.runOverlayURL(bundleId: bundleId, testId: testId, runId: runId, stepId: stepId) }
    guard let data = try? Data(contentsOf: url) else { throw HTTPError(.notFound, message: "No overlay for this step") }
    return data
}

/// The baseline PNG of one screen: the explicit baseline for `key`, else the recording frame when it is the implicit one.
func screenImageData(baselineOf store: TestStore, bundleId: String, testId: String, key: String,
                     stepId: String) throws -> Data {
    let notFound = HTTPError(.notFound, message: "No baseline for this step")
    let explicit = try mapTestErrorSync { try store.baselineURL(bundleId: bundleId, testId: testId, key: key, stepId: stepId) }
    if let data = try? Data(contentsOf: explicit) { return data }
    let test = try mapTestErrorSync { try store.load(bundleId: bundleId, id: testId) }
    guard key == store.baselineKey(device: test.device, osVersion: test.osVersion) else { throw notFound }
    let screen = stepId == LaunchScreen.id ? store.launchScreen(bundleId: bundleId, testId: testId)
                                           : try? store.stepScreen(bundleId: bundleId, testId: testId, stepId: stepId)
    guard screen?.settled == true else { throw notFound }
    let frame = try mapTestErrorSync { try store.stepImageURL(bundleId: bundleId, testId: testId, stepId: stepId) }
    guard let data = try? Data(contentsOf: frame) else { throw notFound }
    return data
}

private func mapTestErrorSync<T>(_ body: () throws -> T) throws -> T {
    do { return try body() }
    catch TestStoreError.notFound { throw HTTPError(.notFound, message: "Couldn't find this test") }
    catch TestStoreError.invalidId { throw HTTPError(.badRequest, message: "Invalid id") }
}

private func pngResponse(_ data: Data) -> Response {
    var headers = HTTPFields()
    headers[.contentType] = "image/png"
    return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: data)))
}

/// Screens of a test that have a baseline on the device and OS it was recorded on.
struct ScreenBaselines: Codable, Sendable, ResponseEncodable { var ids: [String] }

struct AcceptRequest: Decodable { var stepId: String? }

/// The step an accept request names; nil (accept all) only for an empty body or one without `stepId`.
/// A body that can't be read, or has any other key, is refused: accepting every screen can't be undone.
func decodeAcceptStep(_ req: Request) async throws -> String? {
    let buffer = try await req.body.collect(upTo: 64 * 1024)
    if buffer.readableBytes == 0 { return nil }
    do {
        let keys = try JSONDecoder().decode([String: JSONValue].self, from: buffer).keys
        guard keys.allSatisfy({ $0 == "stepId" }) else { throw HTTPError(.badRequest, message: "Invalid data") }
        return try JSONDecoder().decode(AcceptRequest.self, from: buffer).stepId
    } catch {
        throw HTTPError(.badRequest, message: "Invalid data")
    }
}

struct LauncherRelauncher: AppRelauncher {
    let hub: Hub
    let launch: @Sendable (LaunchRequest) async throws -> LaunchResult

    func relaunch(udid: String, bundleId: String, firebaseDebug: Bool, dataFile: URL?, recordBodies: Bool,
                  player: PlayerSettings?, readPlayer: Bool) async throws {
        let launched = try await launch(LaunchRequest(udid: udid, bundleId: bundleId, appPath: nil, clear: false,
                                                      firebaseDebug: firebaseDebug, recordBodies: recordBodies,
                                                      dataFile: dataFile?.path, player: player, readPlayer: readPlayer))
        let deadline = ContinuousClock.now + .seconds(15)
        var probe = await hub.replayProbe(udid: udid, bundleId: bundleId)
        // The old run's probe can still be connected for a moment; wait for the new pid.
        while probe == nil || probe?.pid != launched.pid {
            guard ContinuousClock.now < deadline else { throw RunnerError.appDidNotConnect }
            try? await Task.sleep(for: .milliseconds(100))
            probe = await hub.replayProbe(udid: udid, bundleId: bundleId)
        }
        guard probe?.replay == true else { throw RunnerError.probeTooOld }
        _ = await hub.send(udid: udid, bundleId: bundleId, type: "cmd.ax.enable")
        _ = await hub.send(udid: udid, bundleId: bundleId, type: "cmd.watch.start")
    }
}

/// Host server (Hummingbird, 127.0.0.1 only): serves the Web UI, the REST API,
/// `/ws/probe` for Probes inside apps, `/ws/driver` for the XCUITest runner and `/ws/ui` for browsers.
enum Server {
    static func run(_ opt: ServerOptions) async throws {
        let version = opt.version
        let hub = Hub(logPath: opt.logPath)
        let firebaseLog = FirebaseLog(hub: hub)
        let probeDir = URL(fileURLWithPath: opt.probeDir).standardizedFileURL
        /// The probe built for the simulator's platform; a dylib loads only on its own platform.
        @Sendable func probePath(runtime: String) -> String? {
            let platform = runtime.hasPrefix("tvOS") ? "tvos" : runtime.hasPrefix("iOS") ? "ios" : nil
            return platform.map { probeDir.appendingPathComponent("\($0)/ScoutProbe.dylib").path }
        }
        let store = TestStore(root: opt.testRoot)
        let imports = TestImports(store: store)
        imports.reset()
        let reports = Reports(store: store, scoutVersion: version, appName: { udid, bundleId in
            (try? await Simctl.installedApps(udid))?.first { $0.bundleId == bundleId }?.name
        })
        // Recorder changes reach the Hub through one stream, so the Web sees them in order.
        let (recordingChanges, recordingSink) = AsyncStream<RecordingState?>.makeStream()
        let recorder = Recorder(store: store, link: hub, shots: SnapshotScreenshotter(), screens: hub,
                                onChange: { recordingSink.yield($0) })
        await hub.attach(recorder)
        let recordingPump = Task { for await s in recordingChanges { await hub.recordingChanged(s) } }
        defer { recordingPump.cancel() }

        let driver = Driver(
            builder: DriverBuilder(sourceDir: URL(fileURLWithPath: opt.driverDir).standardizedFileURL,
                                   cacheRoot: opt.driverCache, developerDir: "", runner: SystemCommandRunner()),
            spawner: XcodebuildSpawner(), port: opt.port)
        // Like recording changes, run progress reaches the Hub through one stream to keep its order.
        let (runChanges, runSink) = AsyncStream<RunProgress?>.makeStream()
        let pass = ScreenPass(store: store, onRun: { run in await hub.runScreens(run) })
        let playerServer = PlayerServer(clipDir: opt.clipDir, port: opt.port, answered: { udid, name, status, other in
            await hub.playerAnswer(udid: udid, name: name, status: status, other: other, ts: Date().timeIntervalSince1970)
        })
        let preferences = Preferences()
        let launcher = LauncherRelauncher(hub: hub, launch: { r in
            try await Launcher.launch(r, hub: hub, firebaseLog: firebaseLog, probePath: probePath, port: opt.port,
                                      playerServer: playerServer)
        })
        let runner = Runner(
            store: store, signals: hub, launcher: launcher, shots: SnapshotScreenshotter(),
            screens: { runs in for r in runs { _ = await pass.compare(r) } })
        let runPump = Task { for await p in runChanges { await hub.runChanged(p) } }
        defer { runPump.cancel() }
        let (liveChanges, liveSink) = AsyncStream<LiveState>.makeStream()
        // Replays get their driver from it: the open one, or one of their own.
        let live = LiveSession(drivers: SimulatorDriverFactory(driver: driver), launcher: launcher, store: store, signals: hub,
                               shots: SnapshotScreenshotter(), recorder: recorder,
                               isBusy: {
                                   if await recorder.state != nil { return true }
                                   return await runner.progress != nil
                               },
                               onChange: { liveSink.yield($0) })
        let livePump = Task { for await s in liveChanges { await hub.liveChanged(s) } }
        defer { livePump.cancel() }
        /// True when the test is in the running queue.
        @Sendable func isQueued(bundleId: String, id: String) async -> Bool {
            guard let p = await runner.progress else { return false }
            return p.bundleId == bundleId && p.queue.contains(id)
        }
        // Runs saved before SCOUT quit mid-queue still wait for their screen pass; finish them off the request path.
        let resume = Task { await pass.resumePending(skip: { await isQueued(bundleId: $0.bundleId, id: $0.testId) }) }
        defer { resume.cancel() }

        let router = Router(context: BasicWebSocketRequestContext.self)
        // First, so it covers the page, the API and the WebSockets.
        router.add(middleware: CallerCheck(port: opt.port))
        router.add(middleware: FileMiddleware(opt.webDir, searchForIndexHtml: true))

        playerServer.addRoute(to: router)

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

        router.ws("/ws/driver") { _, _ in .upgrade() } onUpgrade: { inbound, outbound, ctx in
            guard let token = ctx.request.uri.queryParameters.get("token"),
                  let frames = await driver.connected(token: token) else { return }
            defer { Task { await driver.disconnected() } }
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for try await message in inbound.messages(maxSize: 1 << 20) {
                        if case .text(let text) = message { await driver.received(text) }
                    }
                }
                group.addTask { for await text in frames { try await outbound.write(.text(text)) } }
                try await group.next()
                group.cancelAll()
            }
        }

        // MARK: Simulators / apps (F-SIM-01..03, F-SIM-12)
        let api = router.group("api")
        api.get("version") { _, _ in VersionInfo(version: version) }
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
        // MARK: Storage
        func prefsTarget(_ req: Request) throws -> (udid: String, bundleId: String) {
            guard let udid = req.uri.queryParameters.get("udid"),
                  let bundleId = req.uri.queryParameters.get("bundleId") else {
                throw HTTPError(.badRequest, message: "A Simulator and an app are required")
            }
            return (udid, bundleId)
        }
        func prefsFile(_ req: Request) throws -> String {
            guard let file = req.uri.queryParameters.get("file") else {
                throw HTTPError(.badRequest, message: "A preferences file is required")
            }
            return file
        }
        api.get("prefs/files") { req, _ in
            let t = try prefsTarget(req)
            return try await mapPrefsError {
                Items(items: try await preferences.files(udid: t.udid, bundleId: t.bundleId)
                    .map { PrefFileItem(id: $0.id, label: $0.label) })
            }
        }
        api.get("prefs") { req, _ in
            let t = try prefsTarget(req), file = try prefsFile(req)
            return try await mapPrefsError {
                Items(items: try await preferences.read(udid: t.udid, bundleId: t.bundleId, fileId: file))
            }
        }
        api.put("prefs") { req, ctx in
            let t = try prefsTarget(req), file = try prefsFile(req)
            let change: PrefChange
            do { change = try await req.decode(as: PrefChange.self, context: ctx) }
            catch { throw HTTPError(.badRequest, message: "Invalid data") }
            return try await mapPrefsError {
                Items(items: try await preferences.write(udid: t.udid, bundleId: t.bundleId, fileId: file, change: change))
            }
        }
        api.post("launch") { req, ctx in
            let r = try await req.decode(as: LaunchRequest.self, context: ctx)
            try checkIdle(changeAuthor(req), udid: r.udid, isRecording: await recorder.state != nil, playing: await runner.progress)
            return try await mapCommandError { try await launchApp(r, live: live, launch: launcher.launch) }
        }
        api.post("terminate") { req, ctx in
            let r = try await req.decode(as: LaunchRequest.self, context: ctx)
            try checkIdle(changeAuthor(req), udid: r.udid, isRecording: await recorder.state != nil, playing: await runner.progress)
            _ = try await mapCommandError { try await Simctl.simctl(["terminate", r.udid, r.bundleId ?? ""]) }
            return HTTPResponse.Status.noContent
        }

        // MARK: UI tests and recording
        api.get("tests") { req, _ in
            guard let bundleId = req.uri.queryParameters.get("bundleId") else {
                throw HTTPError(.badRequest, message: "An app is required")
            }
            return try await mapTestError { Items(items: try store.list(bundleId: bundleId)) }
        }
        api.post("tests") { req, ctx in
            let r = try await req.decode(as: CreateTestRequest.self, context: ctx)
            guard let sim = try await Simctl.devices().first(where: { $0.udid == r.udid }) else {
                throw HTTPError(.badRequest, message: "Couldn't find this Simulator")
            }
            // "tvOS 27.0" → platform "tvOS", osVersion "27.0"
            let parts = sim.runtime.split(separator: " ", maxSplits: 1).map(String.init)
            // The simulator's name, as at run start, so the device check compares like with like.
            return try await mapTestError {
                try store.create(name: r.name, bundleId: r.bundleId, platform: parts.first ?? sim.runtime,
                                 device: sim.name, osVersion: parts.count > 1 ? parts[1] : "")
            }
        }
        api.get("tests/:bundleId/:id") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            return try await mapTestError { try store.load(bundleId: bundleId, id: id) }
        }
        api.get("tests/:bundleId/:id/background") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            return try await mapTestError { BackgroundAuto(auto: store.autoBackground(try store.load(bundleId: bundleId, id: id))) }
        }
        /// Neither a test nor its data can change while the test is recording or queued.
        @Sendable func checkDataIdle(_ bundleId: String, _ id: String) async throws {
            if await recorder.state?.testId == id, await recorder.state?.bundleId == bundleId {
                throw HTTPError(.conflict, message: "This test is being recorded — stop recording first")
            }
            if await isQueued(bundleId: bundleId, id: id) {
                throw HTTPError(.conflict, message: "A test is playing — stop it first")
            }
        }
        api.put("tests/:bundleId/:id") { req, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let t = try await req.decode(as: UITestCase.self, context: ctx)
            return try await putTest(t, bundleId: bundleId, id: id, store: store, by: changeAuthor(req), checkIdle: checkDataIdle)
        }
        api.delete("tests/:bundleId/:id") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            if await recorder.state?.testId == id, await recorder.state?.bundleId == bundleId {
                throw HTTPError(.conflict, message: "This test is being recorded — stop recording first")
            }
            if await isQueued(bundleId: bundleId, id: id) {
                throw HTTPError(.conflict, message: "A test is playing — stop it first")
            }
            try await mapTestError { try store.delete(bundleId: bundleId, id: id) }
            return HTTPResponse.Status.noContent
        }
        // MARK: Export and import
        api.get("tests/:bundleId/:id/export") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            try await checkUnused(bundleId, id, checkIdle: checkDataIdle,
                                  isBusy: { pass.isBusy(bundleId: $0, testId: $1) })
            let test = try await mapTestError { try store.load(bundleId: bundleId, id: id) }
            do {
                let file = try await store.export(bundleId: bundleId, id: id, scoutVersion: version)
                return try fileResponse(file, name: TestArchive.fileName(for: test.name))
            } catch {
                throw transferHTTPError(error)
            }
        }
        api.post("tests/import") { req, _ in
            try await receiveImport(imports, body: req.body, scoutVersion: version)
        }
        api.post("tests/import/:token") { req, ctx in
            let token = try ctx.parameters.require("token")
            let r: ImportRequest
            do { r = try await req.decode(as: ImportRequest.self, context: ctx) }
            catch { throw HTTPError(.badRequest, message: "Invalid data") }
            return try await confirmImport(imports, token: token, mode: r.mode, checkIdle: checkDataIdle,
                                           isBusy: { pass.isBusy(bundleId: $0, testId: $1) })
        }
        api.delete("tests/import/:token") { _, ctx in
            let token = try ctx.parameters.require("token")
            do { try imports.cancel(token: token) } catch { throw transferHTTPError(error) }
            return HTTPResponse.Status.noContent
        }
        api.get("tests/:bundleId/:id/data") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let data = try await mapTestError { () -> RecordedData in
                _ = try store.load(bundleId: bundleId, id: id)
                return try store.loadData(bundleId: bundleId, testId: id)
            }
            return Items(items: data.entries.map(DataEntrySummary.init))
        }
        api.get("tests/:bundleId/:id/data/:entryId") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let data = try await mapTestError { try store.loadData(bundleId: bundleId, testId: id) }
            return data.entries[try entryIndex(data, try ctx.parameters.require("entryId"))]
        }
        api.put("tests/:bundleId/:id/data/:entryId") { req, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let edit = try await decodeEntryEdit(req)
            guard (100...599).contains(edit.status) else {
                throw HTTPError(.badRequest, message: "status must be between 100–599")
            }
            try await checkDataIdle(bundleId, id)
            let entryId = try ctx.parameters.require("entryId")
            try await mapTestError {
                try editEntry(store: store, bundleId: bundleId, testId: id, entryId: entryId, edit: edit, by: changeAuthor(req))
            }
            return HTTPResponse.Status.noContent
        }
        api.post("tests/:bundleId/:id/data/:entryId/restore") { req, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let entryId = try ctx.parameters.require("entryId")
            try await mapTestError {
                try await restoreEntry(store: store, bundleId: bundleId, testId: id, entryId: entryId, by: changeAuthor(req),
                                       checkIdle: checkDataIdle)
            }
            return HTTPResponse.Status.noContent
        }
        api.delete("tests/:bundleId/:id/data/:entryId") { req, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            try await checkDataIdle(bundleId, id)
            let entryId = try ctx.parameters.require("entryId")
            try await mapTestError {
                try removeEntry(store: store, bundleId: bundleId, testId: id, entryId: entryId, by: changeAuthor(req))
            }
            return HTTPResponse.Status.noContent
        }
        api.post("tests/:bundleId/:id/duplicate") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            return try await mapTestError { try store.duplicate(bundleId: bundleId, id: id) }
        }
        api.get("tests/:bundleId/:id/steps/:stepId") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let stepId = try ctx.parameters.require("stepId")
            let url = try await mapTestError { try store.stepImageURL(bundleId: bundleId, testId: id, stepId: stepId) }
            guard let data = try? Data(contentsOf: url) else { throw HTTPError(.notFound, message: "Couldn't find the image for this step") }
            var headers = HTTPFields()
            headers[.contentType] = "image/png"
            return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: data)))
        }
        api.get("tests/:bundleId/:id/steps/:stepId/screen") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let stepId = try ctx.parameters.require("stepId")
            do {
                return try await mapTestError {
                    try store.stepScreen(bundleId: bundleId, testId: id, stepId: stepId)
                }
            } catch let e as HTTPError where e.status == .notFound {
                throw HTTPError(.notFound, message: "No screen data for this step yet")
            }
        }
        api.post("record/start") { req, ctx in
            let r = try await req.decode(as: RecordStartRequest.self, context: ctx)
            if await runner.progress != nil {
                throw HTTPError(.conflict, message: "A test is playing — stop it first")
            }
            let keepMocks = r.keepMocks ?? false
            if let fromStepId = r.fromStepId {
                if await recorder.state != nil { throw HTTPError(.conflict, message: "Already recording") }
                let test = try await mapTestError { try store.load(bundleId: r.bundleId, id: r.testId) }
                guard let k = test.steps.firstIndex(where: { $0.id == fromStepId }) else {
                    throw HTTPError(.badRequest, message: "Couldn't find this step")
                }
                // The replay writes its own; this answers a test without data before anything opens.
                if keepMocks { _ = try keptMocks(test, store: store) }
                guard let sim = try await Simctl.devices().first(where: { $0.udid == r.udid }) else {
                    throw HTTPError(.badRequest, message: "Couldn't find this Simulator")
                }
                let parts = sim.runtime.split(separator: " ", maxSplits: 1).map(String.init)
                try await checkNotOpening(live)
                let played = try await reRecordApp(r, live: live, lead: {
                    try await mapRunError {
                        try await runner.lead(test: test, steps: k, udid: r.udid, device: sim.name,
                                              osVersion: parts.count > 1 ? parts[1] : "",
                                              firebaseDebug: r.firebaseDebug ?? false, drivers: live,
                                              onProgress: { runSink.yield($0) })
                    }
                }, takeOver: { lead in
                    let keep = Runner.keep(after: lead)
                    let launchStart = openingScreenStart(lead: lead, keep: keep)
                    try await mapTestError {
                        try await recorder.takeOver(udid: r.udid, bundleId: r.bundleId, testId: r.testId, keep: keep,
                                                    openingScreen: launchStart != nil, launchStart: launchStart,
                                                    launchSettledAt: launchStart != nil ? lead.launch?.settledAt : nil,
                                                    keepMocks: keepMocks)
                    }
                })
                guard let lead = played else { return Response(status: .noContent) }
                // After a failed lead-in, QA's catch-up presses replace the saved steps from the first one not replayed.
                let keep = Runner.keep(after: lead)
                guard let answer = LeadFailedAnswer(lead: lead, keep: keep) else { return Response(status: .noContent) }
                var headers = HTTPFields()
                headers[.contentType] = "application/json"
                let body = try JSONEncoder().encode(answer)
                return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: body)))
            }
            do {
                try await mapTestError {
                    let test = try store.load(bundleId: r.bundleId, id: r.testId)
                    try await checkNotOpening(live)
                    if keepMocks, await recorder.state != nil { throw RecorderError.alreadyRecording }
                    let dataFile = keepMocks ? try keptMocks(test, store: store) : nil
                    try await recordApp(r, live: live, record: { launch in
                        try await recorder.start(udid: r.udid, bundleId: r.bundleId, testId: r.testId, keepMocks: keepMocks,
                                                 launch: launch)
                    }, launch: { player in
                        _ = try await launcher.launch(LaunchRequest(recording: r, player: player, dataFile: dataFile))
                    })
                }
            } catch let failed as LaunchFailed {
                let detail = (failed.underlying as? HTTPError)?.body ?? String(describing: failed.underlying)
                throw HTTPError(.badGateway, message: "Couldn't open the app — check that it's installed in the Simulator"
                                + (detail.isEmpty ? "" : ": \(detail)"))
            }
            return Response(status: .noContent)
        }
        api.post("record/stop") { req, _ in
            try await mapTestError { try await recorder.stop(by: changeAuthor(req)) }
        }

        // MARK: Replay
        api.post("run/start") { req, ctx in
            let r = try await req.decode(as: RunStartRequest.self, context: ctx)
            if await recorder.state != nil {
                throw HTTPError(.conflict, message: "Recording in progress — stop recording first")
            }
            let tests = try await mapTestError {
                let ids = try r.testIds.flatMap { $0.isEmpty ? nil : $0 } ?? store.list(bundleId: r.bundleId).map(\.id)
                return try ids.map { try store.load(bundleId: r.bundleId, id: $0) }
            }
            guard !tests.isEmpty else { throw HTTPError(.badRequest, message: "This app has no tests yet") }
            guard let sim = try await Simctl.devices().first(where: { $0.udid == r.udid }) else {
                throw HTTPError(.badRequest, message: "Couldn't find this Simulator")
            }
            // "tvOS 27.0" → "27.0"
            let parts = sim.runtime.split(separator: " ", maxSplits: 1).map(String.init)
            try await checkNotOpening(live)
            try await mapRunError {
                try await runner.start(udid: r.udid, bundleId: r.bundleId, tests: tests, device: sim.name,
                                       osVersion: parts.count > 1 ? parts[1] : "",
                                       firebaseDebug: r.firebaseDebug ?? false, drivers: live,
                                       onProgress: { runSink.yield($0) })
            }
            return HTTPResponse.Status.noContent
        }
        api.get("run") { _, _ in RunNow(run: await runner.progress) }
        api.post("run/stop") { _, _ in
            try await mapRunError { try await runner.stop() }
            return HTTPResponse.Status.noContent
        }
        api.get("tests/:bundleId/:id/runs") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            return try await mapTestError { Items(items: try store.listRuns(bundleId: bundleId, testId: id)) }
        }
        api.get("tests/:bundleId/:id/runs/:runId") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let runId = try ctx.parameters.require("runId")
            return try await mapTestError { try store.loadRun(bundleId: bundleId, testId: id, runId: runId) }
        }
        api.get("tests/:bundleId/:id/runs/:runId/steps/:stepId") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let runId = try ctx.parameters.require("runId"), stepId = try ctx.parameters.require("stepId")
            let url = try await mapTestError {
                try store.runImageURL(bundleId: bundleId, testId: id, runId: runId, stepId: stepId)
            }
            guard let data = try? Data(contentsOf: url) else { throw HTTPError(.notFound, message: "Couldn't find the image for this step") }
            var headers = HTTPFields()
            headers[.contentType] = "image/png"
            return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: data)))
        }
        api.get("tests/:bundleId/:id/runs/:runId/steps/:stepId/overlay") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let runId = try ctx.parameters.require("runId"), stepId = try ctx.parameters.require("stepId")
            return pngResponse(try screenImageData(overlayOf: store, bundleId: bundleId, testId: id, runId: runId, stepId: stepId))
        }
        api.get("tests/:bundleId/:id/baselines/:key/:stepId") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let key = try ctx.parameters.require("key"), stepId = try ctx.parameters.require("stepId")
            return pngResponse(try screenImageData(baselineOf: store, bundleId: bundleId, testId: id, key: key, stepId: stepId))
        }
        api.get("tests/:bundleId/:id/baselines") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let test = try await mapTestError { try store.load(bundleId: bundleId, id: id) }
            return ScreenBaselines(ids: pass.screensWithBaseline(test))
        }
        api.post("tests/:bundleId/:id/runs/:runId/accept") { req, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let runId = try ctx.parameters.require("runId")
            // An empty body accepts every differing or new screen.
            let stepId = try await decodeAcceptStep(req)
            return try await acceptScreens(store: store, pass: pass, queued: await isQueued(bundleId: bundleId, id: id),
                                           bundleId: bundleId, testId: id, runId: runId, stepId: stepId,
                                           by: changeAuthor(req))
        }
        api.post("tests/:bundleId/:id/runs/:runId/compare") { _, ctx in
            let bundleId = try ctx.parameters.require("bundleId"), id = try ctx.parameters.require("id")
            let runId = try ctx.parameters.require("runId")
            return try await compareScreens(store: store, pass: pass, queued: await isQueued(bundleId: bundleId, id: id),
                                            bundleId: bundleId, testId: id, runId: runId)
        }

        // MARK: Live control
        api.get("live") { _, _ in await live.state }
        api.post("live/start") { req, ctx in
            let r = try await req.decode(as: LiveStartRequest.self, context: ctx)
            let state = try await startLive(r, live: live, store: store,
                                            runtime: { udid in try await Simctl.devices().first { $0.udid == udid }?.runtime },
                                            isRecording: { await recorder.state != nil },
                                            isPlaying: { await runner.progress != nil })
            return EditedResponse(status: .accepted, response: state)
        }
        api.post("live/press") { req, ctx in
            try await pressLive(try await req.decode(as: LivePressRequest.self, context: ctx).key, live: live)
        }
        api.get("live/screen") { _, _ in try await mapLiveError { try await live.screen() } }
        api.get("live/screenshot") { _, _ in try await liveScreenshot(live) }
        api.post("live/stop") { _, _ in
            await live.close()
            return HTTPResponse.Status.noContent
        }

        // MARK: Reports
        api.post("reports") { req, ctx in
            let r: ReportRequest
            do { r = try await req.decode(as: ReportRequest.self, context: ctx) }
            catch { throw HTTPError(.badRequest, message: "Invalid data") }
            return try await reports.make(r, playing: { await isQueued(bundleId: r.bundleId, id: $0) },
                                          comparing: { pass.isComparing(bundleId: r.bundleId, testId: $0) })
        }
        api.get("reports/:id") { _, ctx in
            let file = try reports.file(id: try ctx.parameters.require("id"))
            return try fileResponse(file, name: file.lastPathComponent.precomposedStringWithCanonicalMapping,
                                    type: "text/html; charset=utf-8", remove: false)
        }

        // Debug route for the command channel.
        api.post("probe/ping") { req, ctx in
            let r = try await req.decode(as: ProbeCommandRequest.self, context: ctx)
            guard await hub.send(udid: r.udid, bundleId: r.bundleId, type: "cmd.ping") else {
                throw HTTPError(.notFound, message: "The app isn't connected yet")
            }
            return HTTPResponse.Status.noContent
        }

        // Debug route: send any `cmd.*` message to the probe, e.g. {"type":"cmd.record.start"}.
        api.post("probe/cmd") { req, ctx in
            let r = try await req.decode(as: ProbeCommandRequest.self, context: ctx)
            guard let type = r.type, type.hasPrefix("cmd."),
                  await hub.send(udid: r.udid, bundleId: r.bundleId, type: type) else {
                throw HTTPError(.notFound, message: "The app isn't connected yet")
            }
            return HTTPResponse.Status.noContent
        }

        // MARK: Network (F-NET-09/10/18)
        api.get("net") { req, _ in try LogQuery(req.uri.queryParameters).rows(await hub.rows) }
        api.get("analytics") { req, _ in try LogQuery(req.uri.queryParameters).events(await hub.events) }
        api.get("net/:id") { _, ctx in
            guard let d = await hub.detail(try ctx.parameters.require("id", as: Int.self)) else {
                throw HTTPError(.notFound, message: "This entry was dropped from the buffer")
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
            configuration: .init(address: .hostname("127.0.0.1", port: opt.port)),
            // Called only once the port is bound, so a port already in use opens nothing.
            onServerRunning: { _ in
                guard opt.openBrowser else { return }
                let open = Process()
                open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                open.arguments = ["http://127.0.0.1:\(opt.port)"]
                do { try open.run() } catch { print("[host] couldn't open the browser: \(error)") }
            }
        )
        print("[host] SCOUT at http://127.0.0.1:\(opt.port)  (probes: \(probeDir.path)/{tvos,ios})")
        if opt.exitWithStdin {
            try await ScoutProcess.untilStdinCloses(first: { await recorder.finish() }) { try await app.runService() }
        } else {
            try await app.runService()
        }
        await firebaseLog.stopAll()
        // So that no start waiting for the driver's stop follows it.
        await live.close()
        await driver.stop()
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

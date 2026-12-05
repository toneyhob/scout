import Foundation
import UITest

protocol ProbeLink: Sendable {
    func send(udid: String, bundleId: String, type: String) async -> Bool
}

protocol Screenshotter: Sendable {
    func capture(udid: String, to url: URL) async throws
}

struct SnapshotScreenshotter: Screenshotter {
    func capture(udid: String, to url: URL) async throws {
        _ = try Snapshot.capture(udid: udid, to: url)
    }
}

struct RecordingState: Codable, Sendable {
    var udid: String
    var bundleId: String
    var testId: String
    var connected: Bool
    var steps: [Step]
}

enum RecorderError: Error { case alreadyRecording, appDidNotConnect, notRecording }

/// Turns probe events into test steps. A step's screenshot is taken once the screen has been
/// quiet for `settle`, and only for the latest step.
actor Recorder {
    private let store: TestStore
    private let link: ProbeLink
    private let shots: Screenshotter
    private let settle: Duration
    private let helloTimeout: Duration
    private let onChange: @Sendable (RecordingState?) -> Void

    private(set) var state: RecordingState?
    private var session = UUID()
    private var helloWaiter: CheckedContinuation<Bool, Never>?
    private var settleTask: Task<Void, Never>?
    private var stopping = false

    init(store: TestStore, link: ProbeLink, shots: Screenshotter,
         settle: Duration = .milliseconds(300), helloTimeout: Duration = .seconds(15),
         onChange: @escaping @Sendable (RecordingState?) -> Void) {
        self.store = store; self.link = link; self.shots = shots
        self.settle = settle; self.helloTimeout = helloTimeout; self.onChange = onChange
    }

    func start(udid: String, bundleId: String, testId: String,
               launch: @Sendable () async throws -> Void) async throws {
        guard state == nil else { throw RecorderError.alreadyRecording }
        let mine = UUID()
        session = mine
        state = RecordingState(udid: udid, bundleId: bundleId, testId: testId, connected: false, steps: [])
        onChange(state)
        do {
            try await launch()
        } catch {
            abort(mine)
            throw error
        }
        guard session == mine, state != nil else { throw RecorderError.appDidNotConnect }
        if state?.connected != true {
            let timeout = helloTimeout
            let timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.helloTimedOut(mine)
            }
            let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                helloWaiter = c
            }
            timer.cancel()
            guard ok, session == mine, state != nil else {
                abort(mine)
                throw RecorderError.appDidNotConnect
            }
        }
    }

    func probeHello(udid: String, bundleId: String) async {
        guard let s = state, s.udid == udid, s.bundleId == bundleId else { return }
        let mine = session
        state?.connected = true
        onChange(state)
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.ax.enable")
        _ = await link.send(udid: udid, bundleId: bundleId, type: "cmd.record.start")
        if session == mine { resumeWaiter(true) }
    }

    func press(udid: String, key: RemoteKey, target: StepTarget?, ts: Double) async {
        guard state?.udid == udid else { return }
        let id = "s-" + String(format: "%08x", UInt32.random(in: .min ... .max))
        state?.steps.append(Step(id: id, action: .press(key), target: target, screenshot: false, ts: ts))
        onChange(state)
        restartSettle()
    }

    func focusChanged(udid: String) async {
        guard let s = state, s.udid == udid, let last = s.steps.last, !last.screenshot else { return }
        restartSettle()
    }

    func stop() async throws -> UITestCase {
        // Claim the session before the first suspension so an overlapping stop() cannot save it twice.
        guard state != nil, !stopping else { throw RecorderError.notRecording }
        stopping = true
        settleTask?.cancel()
        await settleTask?.value
        // A press that arrived during the await may have started a new timer.
        settleTask?.cancel()
        settleTask = nil
        // Re-read: a capture that was in flight may have finished.
        guard let final = state else { throw RecorderError.notRecording }
        resumeWaiter(false)
        state = nil
        stopping = false
        onChange(nil)
        _ = await link.send(udid: final.udid, bundleId: final.bundleId, type: "cmd.record.stop")
        var test = try store.load(bundleId: final.bundleId, id: final.testId)
        test.steps.append(contentsOf: final.steps)
        try store.save(test)
        // Return what is on disk, including the updatedAt that save stamped.
        return try store.load(bundleId: final.bundleId, id: final.testId)
    }

    private func abort(_ mine: UUID) {
        guard session == mine, state != nil else { return }
        settleTask?.cancel()
        settleTask = nil
        helloWaiter = nil
        state = nil
        onChange(nil)
    }

    private func helloTimedOut(_ mine: UUID) {
        if session == mine { resumeWaiter(false) }
    }

    private func resumeWaiter(_ ok: Bool) {
        let w = helloWaiter
        helloWaiter = nil
        w?.resume(returning: ok)
    }

    private func restartSettle() {
        settleTask?.cancel()
        let mine = session
        let delay = settle
        settleTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.captureLatest(mine)
        }
    }

    private func captureLatest(_ mine: UUID) async {
        guard session == mine, let s = state, let step = s.steps.last, !step.screenshot,
              let url = try? store.stepImageURL(bundleId: s.bundleId, testId: s.testId, stepId: step.id)
        else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await shots.capture(udid: s.udid, to: url)
        } catch {
            return
        }
        // A newer press (or a stop) during the capture makes this image stale.
        guard session == mine, let idx = state?.steps.firstIndex(where: { $0.id == step.id }),
              state?.steps.last?.id == step.id else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        state?.steps[idx].screenshot = true
        onChange(state)
    }
}

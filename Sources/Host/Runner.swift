import Foundation
import UITest

protocol ReplayDriver: Sendable {
    func press(_ key: RemoteKey) async throws -> Int
}

/// `Driver` as a `ReplayDriver`, with the driver's default press timeout.
struct DriverReplayAdapter: ReplayDriver {
    let driver: Driver
    func press(_ key: RemoteKey) async throws -> Int { try await driver.press(key) }
}

protocol ReplaySignals: Sendable {
    func inFlight(udid: String, ignoring: [String]) async -> Int
    func lastFocusChange(udid: String) async -> Double?
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot?
    func stepActivity(udid: String, from: Double, to: Double) async -> (requests: [RunRequest], events: [String])
}

extension Hub: ReplaySignals {
    func axSnapshot(udid: String, bundleId: String) async -> AXSnapshot? {
        await axSnapshot(udid: udid, bundleId: bundleId, timeout: .seconds(2))
    }
}

protocol AppRelauncher: Sendable {
    /// Terminates and launches the app through SCOUT. Returns once the new probe said `hello` with `replay`
    /// and has been sent `cmd.ax.enable` and `cmd.watch.start`; throws `.appDidNotConnect` or `.probeTooOld`.
    func relaunch(udid: String, bundleId: String, firebaseDebug: Bool) async throws
}

enum RunnerError: Error { case busy, notRunning, appDidNotConnect, probeTooOld, unsupportedPlatform }

/// Replays a recorded UI test: relaunch, then per step check focus, press, wait to settle and screenshot.
actor Runner {
    private let store: TestStore
    private let signals: ReplaySignals
    private let launcher: AppRelauncher
    private let shots: Screenshotter
    private let now: @Sendable () -> Double

    init(store: TestStore, signals: ReplaySignals, launcher: AppRelauncher, shots: Screenshotter,
         now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 }) {
        self.store = store; self.signals = signals; self.launcher = launcher
        self.shots = shots; self.now = now
    }

    /// Never throws: a run that could not start ends `.error` with its steps still `.pending`. The run is saved at the end.
    func play(test: UITestCase, udid: String, device: String, osVersion: String, firebaseDebug: Bool,
              driver: ReplayDriver, isStopped: @Sendable () async -> Bool,
              onUpdate: @Sendable (TestRun) -> Void) async -> TestRun {
        let s = test.settings ?? TestSettings()
        var run = TestRun(id: store.newRunId(), testId: test.id, bundleId: test.bundleId, udid: udid,
                          device: device, osVersion: osVersion, startedAt: now(), status: .running,
                          steps: test.steps.map { RunStep(stepId: $0.id) })
        guard test.platform == "tvOS" else {
            return finish(&run, .error, error: "เล่นซ้ำรองรับ tvOS ก่อน — iOS ตามมาภายหลัง", onUpdate: onUpdate)
        }
        onUpdate(run)

        do {
            try await launcher.relaunch(udid: udid, bundleId: test.bundleId, firebaseDebug: firebaseDebug)
        } catch {
            return finish(&run, .error, error: Self.launchMessage(error), onUpdate: onUpdate)
        }
        _ = await wait(udid: udid, after: now(), timeout: s.launchTimeout, settings: s)

        for (i, step) in test.steps.enumerated() {
            let stepStart = now()
            if await isStopped() {
                skip(&run, from: i, onUpdate: onUpdate)
                return finish(&run, .stopped, onUpdate: onUpdate)
            }
            run.steps[i].startedAt = stepStart
            await perform(step, into: &run.steps[i], test: test, udid: udid, settings: s, driver: driver)

            if let url = try? store.runImageURL(bundleId: test.bundleId, testId: test.id, runId: run.id, stepId: step.id) {
                run.steps[i].screenshot = await capture(udid: udid, to: url)
            }
            let activity = await signals.stepActivity(udid: udid, from: stepStart, to: now())
            run.steps[i].requests = activity.requests
            run.steps[i].events = activity.events
            run.steps[i].durationMs = Int(((now() - stepStart) * 1000).rounded())
            run.steps[i].status = run.steps[i].error == nil ? .passed : .failed
            onUpdate(run)

            if run.steps[i].status == .failed {
                skip(&run, from: i + 1, onUpdate: onUpdate)
                return finish(&run, .failed, onUpdate: onUpdate)
            }
        }
        return finish(&run, .passed, onUpdate: onUpdate)
    }

    /// Focus check, select gap, press and wait. A failure is left in `result.error`.
    private func perform(_ step: Step, into result: inout RunStep, test: UITestCase, udid: String,
                         settings s: TestSettings, driver: ReplayDriver) async {
        guard case .press(let key) = step.action else { return }

        if let target = step.target {
            let deadline = now() + s.focusRecheck
            var snap: AXSnapshot?
            var actual: StepTarget?
            while true {
                snap = await signals.axSnapshot(udid: udid, bundleId: test.bundleId)
                actual = snap.flatMap { sn in sn.focus.map { AXMatch.target(forFocus: $0, in: sn.nodes) } }
                if let actual, target.sameElement(as: actual) { break }
                if now() >= deadline {
                    result.error = snap == nil ? "อ่านหน้าจอไม่ได้" : "โฟกัสไม่ได้อยู่ที่ที่บันทึกไว้"
                    result.expected = target.describe
                    result.actual = actual?.describe ?? "ไม่มีอะไรถูกโฟกัส"
                    return
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }

        if key == .select, let last = await signals.lastFocusChange(udid: udid) {
            // A loop rather than one sleep: the injected clock decides when the gap has passed.
            while now() - last < s.selectGap {
                try? await Task.sleep(for: .seconds(s.selectGap - (now() - last)))
            }
        }

        do {
            _ = try await driver.press(key)
        } catch {
            result.error = Self.pressMessage(error)
            return
        }
        result.settled = await wait(udid: udid, after: now(), timeout: s.stepTimeout, settings: s)
    }

    /// Polls every 50 ms until nothing counted is in flight and focus has been still for `quiet` since `after`.
    /// False at the timeout.
    private func wait(udid: String, after: Double, timeout: Double, settings s: TestSettings) async -> Bool {
        let deadline = now() + timeout
        while true {
            let busy = await signals.inFlight(udid: udid, ignoring: s.waitIgnore)
            let lastFocus = await signals.lastFocusChange(udid: udid) ?? 0
            if busy == 0, now() - max(lastFocus, after) >= s.quiet { return true }
            if now() >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// True when a non-empty image was written; a failed capture leaves no file.
    private func capture(udid: String, to url: URL) async -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await shots.capture(udid: udid, to: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size == 0 { try? FileManager.default.removeItem(at: url) }
        return size > 0
    }

    private func skip(_ run: inout TestRun, from index: Int, onUpdate: @Sendable (TestRun) -> Void) {
        guard index < run.steps.count else { return }
        for j in index..<run.steps.count { run.steps[j].status = .skipped }
        onUpdate(run)
    }

    private func finish(_ run: inout TestRun, _ status: RunStatus, error: String? = nil,
                        onUpdate: @Sendable (TestRun) -> Void) -> TestRun {
        run.status = status
        run.error = error
        run.finishedAt = now()
        try? store.saveRun(run)
        onUpdate(run)
        return run
    }

    private static func launchMessage(_ error: Error) -> String {
        switch error {
        case RunnerError.appDidNotConnect: return "แอปไม่เชื่อมต่อภายในเวลาที่กำหนด"
        case RunnerError.probeTooOld: return "probe ในแอปเป็นรุ่นเก่า — รัน scripts/build-probe.sh แล้วลองใหม่"
        default: return String(describing: error)
        }
    }

    private static func pressMessage(_ error: Error) -> String {
        switch error {
        // Its message already starts with "กดปุ่มไม่สำเร็จ: ".
        case let e as DriverPressFailed: return e.message
        case let e as DriverError: return "กดปุ่มไม่สำเร็จ: \(e.message)"
        default: return "กดปุ่มไม่สำเร็จ: \(String(describing: error))"
        }
    }
}

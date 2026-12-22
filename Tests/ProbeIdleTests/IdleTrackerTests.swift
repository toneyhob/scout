import Combine
import Foundation
import XCTest
@testable import ProbeIdle

final class IdleTrackerTests: XCTestCase {
    func testOneShotTimerDueWithinHorizonIsPending() {
        let t = IdleTracker(), now = Date()
        // Locals keep the timers alive: the tracker holds weak references (the run loop retains them in the app).
        let soon = Timer(fire: now.addingTimeInterval(0.5), interval: 0, repeats: false) { _ in }
        let later = Timer(fire: now.addingTimeInterval(3), interval: 0, repeats: false) { _ in }
        t.track(soon); t.track(later)
        XCTAssertEqual(t.pendingTimers(now: now, horizon: 1.5), 1)
    }

    func testOneShotTimerMovedLaterStaysPending() {   // hand-rolled debounce: `timer.fireDate = Date() + 0.5`
        let t = IdleTracker(), timer = Timer(timeInterval: 0.5, repeats: false) { _ in }
        t.track(timer)
        timer.fireDate = timer.fireDate.addingTimeInterval(0.3)
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 1)
    }

    func testTrackingTheSameTimerAgainKeepsItsFirstFireDate() {
        let t = IdleTracker(), timer = Timer(timeInterval: 0.5, repeats: true) { _ in }
        t.track(timer)
        timer.fireDate = timer.fireDate.addingTimeInterval(0.5)   // as if it had fired once
        t.track(timer)
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 0)
    }

    func testRepeatingTimerCountsOnlyUntilFirstFire() {
        let t = IdleTracker(); _ = TimerHook.install(t)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in }
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 0)
        timer.invalidate()
    }

    func testTrackPrunesDeadTimersOnceThereAreMany() {   // the probe also runs in sessions that never ask for a report
        let t = IdleTracker()
        // Fired or cancelled timers the app still holds (a freed one may hand its key to the next).
        let done = (0..<1500).map { _ in Timer(timeInterval: 0.5, repeats: false) { _ in } }
        for timer in done { t.track(timer); timer.invalidate() }
        let live = Timer(timeInterval: 0.5, repeats: false) { _ in }
        t.track(live)
        XCTAssertLessThanOrEqual(t.trackedTimers, 1001)
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 1)
    }

    func testInvalidatedTimerIsNotPending() {
        let t = IdleTracker(), timer = Timer(timeInterval: 0.5, repeats: false) { _ in }
        t.track(timer); timer.invalidate()
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 0)
    }

    func testScheduledTimerIsTrackedUntilItFires() {
        let t = IdleTracker(); _ = TimerHook.install(t)
        _ = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in }
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 1)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 0)
    }

    func testTargetSelectorScheduledTimerIsTracked() {
        let t = IdleTracker(); _ = TimerHook.install(t)
        let timer = Timer.scheduledTimer(timeInterval: 0.1, target: self, selector: #selector(noop),
                                         userInfo: nil, repeats: false)
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 1)
        timer.invalidate()
    }

    @objc private func noop() {}

    func testRestartedDebounceCountsOnce() {   // the motivating 500 ms debounce
        let t = IdleTracker(); _ = TimerHook.install(t)
        let subject = PassthroughSubject<Int, Never>()
        var got: [Int] = []
        let c = subject.debounce(for: .milliseconds(500), scheduler: RunLoop.main).sink { got.append($0) }
        subject.send(1); subject.send(2)
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 1)
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(got, [2])
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 0)
        c.cancel()
    }

    func testDispatchQueueDebounceIsAKnownGap() {   // spec §5.1: covered by the stable-frame wait, not the idle report
        let t = IdleTracker(); _ = TimerHook.install(t)
        let subject = PassthroughSubject<Int, Never>()
        let c = subject.debounce(for: .milliseconds(500), scheduler: DispatchQueue.main).sink { _ in }
        subject.send(1)
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 0)
        c.cancel()
    }

    func testLoadsCountImagesButNotMediaAnalyticsAds() {
        let t = IdleTracker()
        t.loadStarted(id: "1", url: "https://img.example.com/a.jpg", host: "img.example.com", path: "/a.jpg")
        t.loadStarted(id: "2", url: "https://api.example.com/graphql", host: "api.example.com", path: "/graphql")
        t.loadStarted(id: "3", url: "https://cdn.example.com/seg.m3u8", host: "cdn.example.com", path: "/seg.m3u8")
        t.loadStarted(id: "4", url: "https://app-measurement.com/a", host: "app-measurement.com", path: "/a")
        XCTAssertEqual(t.loads(), 2)
        t.loadEnded(id: "1"); t.loadEnded(id: "1")
        XCTAssertEqual(t.loads(), 1)
    }

    func testLoadsSkipUrlsContainingAnIgnoredSubstring() {   // the test's waitIgnore, as for the Host's in-flight count
        let t = IdleTracker()
        t.loadStarted(id: "1", url: "https://api.example.com/v1/poll?since=1", host: "api.example.com", path: "/v1/poll")
        t.loadStarted(id: "2", url: "https://api.example.com/v1/home", host: "api.example.com", path: "/v1/home")
        XCTAssertEqual(t.loads(), 2)
        XCTAssertEqual(t.loads(ignoring: ["/poll"]), 1)
        XCTAssertEqual(t.loads(ignoring: ["example.com"]), 0)
    }

    func testInfiniteAnimationCountsOnlyWhileYoung() {
        XCTAssertTrue(IdleTracker.animationCounts(repeatsForever: false, runningFor: 10, horizon: 1.5, activeDuration: 20))
        XCTAssertTrue(IdleTracker.animationCounts(repeatsForever: true, runningFor: 0.5, horizon: 1.5, activeDuration: .infinity))
        XCTAssertFalse(IdleTracker.animationCounts(repeatsForever: true, runningFor: 2, horizon: 1.5, activeDuration: .infinity))
    }

    /// tvOS 26 and later keep animations with an endless duration on the glass of a focused system button.
    /// They never get anywhere, so they move nothing, however young they are.
    func testAnEndlessDurationNeverCounts() {
        let active = IdleTracker.activeDuration(duration: .infinity, repeatCount: 0, repeatDuration: 0, autoreverses: false, speed: 1)
        for age in [0, 0.1, 100] {
            XCTAssertFalse(IdleTracker.animationCounts(repeatsForever: false, runningFor: age, horizon: 1.5, activeDuration: active))
        }
    }

    func testFiniteAnimationStopsCountingOnceEnded() {   // `isRemovedOnCompletion = false` keeps it on the layer
        XCTAssertTrue(IdleTracker.animationCounts(repeatsForever: false, runningFor: 0.2, horizon: 1.5, activeDuration: 0.3))
        XCTAssertFalse(IdleTracker.animationCounts(repeatsForever: false, runningFor: 0.4, horizon: 1.5, activeDuration: 0.3))
    }

    func testActiveDuration() {
        typealias T = IdleTracker
        XCTAssertEqual(T.activeDuration(duration: 0.3, repeatCount: 0, repeatDuration: 0, autoreverses: false, speed: 1), 0.3, accuracy: 1e-9)
        XCTAssertEqual(T.activeDuration(duration: 0.3, repeatCount: 3, repeatDuration: 0, autoreverses: true, speed: 1), 1.8, accuracy: 1e-9)
        XCTAssertEqual(T.activeDuration(duration: 0.3, repeatCount: 0, repeatDuration: 2, autoreverses: false, speed: 2), 1, accuracy: 1e-9)
        // Core Animation plays a zero duration as 0.25 s.
        XCTAssertEqual(T.activeDuration(duration: 0, repeatCount: 0, repeatDuration: 0, autoreverses: false, speed: 1), 0.25, accuracy: 1e-9)
        XCTAssertEqual(T.activeDuration(duration: 0.3, repeatCount: .infinity, repeatDuration: 0, autoreverses: false, speed: 1), .infinity)
    }

    func testInstallReportsStatusAndIsIdempotent() {
        let first = TimerHook.install(IdleTracker())
        XCTAssertEqual(first["NSRunLoop.addTimer:forMode:"], "ok")
        let t = IdleTracker()
        // A second install swizzles nothing: it returns the first status map and only switches the tracker.
        XCTAssertEqual(TimerHook.install(t), first)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in }
        XCTAssertEqual(t.pendingTimers(now: Date(), horizon: 1.5), 1)
        timer.invalidate()
    }
}

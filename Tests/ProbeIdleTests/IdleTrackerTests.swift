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
        t.loadStarted(id: "1", host: "img.example.com", path: "/a.jpg")
        t.loadStarted(id: "2", host: "api.example.com", path: "/graphql")
        t.loadStarted(id: "3", host: "cdn.example.com", path: "/seg.m3u8")
        t.loadStarted(id: "4", host: "app-measurement.com", path: "/a")
        XCTAssertEqual(t.loads, 2)
        t.loadEnded(id: "1"); t.loadEnded(id: "1")
        XCTAssertEqual(t.loads, 1)
    }

    func testInfiniteAnimationCountsOnlyWhileYoung() {
        XCTAssertTrue(IdleTracker.animationCounts(repeatsForever: false, runningFor: 10, horizon: 1.5))
        XCTAssertTrue(IdleTracker.animationCounts(repeatsForever: true, runningFor: 0.5, horizon: 1.5))
        XCTAssertFalse(IdleTracker.animationCounts(repeatsForever: true, runningFor: 2, horizon: 1.5))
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

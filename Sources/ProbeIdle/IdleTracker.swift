import Foundation
import QuartzCore
import UITest

/// What the app is still about to do: timers due soon that have not fired yet, and loads in flight.
/// Hooks write from any thread; the idle report reads on the main thread.
public final class IdleTracker: @unchecked Sendable {
    public static let shared = IdleTracker()

    private struct WeakTimer {
        weak var timer: Timer?
        /// Fire date when tracked; a later one means a repeating timer has fired.
        let firstFire: Date
    }

    private let lock = NSLock()
    private var timers: [ObjectIdentifier: WeakTimer] = [:]
    /// URL of each load in flight, by load id.
    private var inFlight: [String: String] = [:]

    public init() {}

    public func track(_ timer: Timer) {
        lock.lock(); defer { lock.unlock() }
        let key = ObjectIdentifier(timer)
        // Added again (e.g. in another mode): keep the first fire date already recorded.
        if timers[key]?.timer === timer { return }
        // Without reports nothing drops entries; keep the table small.
        if timers.count >= Self.pruneAt { timers = timers.filter { $0.value.timer?.isValid == true } }
        timers[key] = WeakTimer(timer: timer, firstFire: timer.fireDate)
    }

    var trackedTimers: Int {
        lock.lock(); defer { lock.unlock() }
        return timers.count
    }

    private static let pruneAt = 1000

    /// Live, valid timers that have not fired yet and are due by `now + horizon`; overdue ones count too.
    /// Repeating timers count only until their first fire: Combine's `debounce` on a run loop uses
    /// repeating timers it invalidates on restart or after they fire, while a clock stops counting after one tick.
    /// A one-shot timer whose fire date was moved later (a hand-rolled debounce) still counts.
    /// Known gap: a repeating timer re-armed with `setFireDate:` looks fired and stops counting.
    /// Drops dead, invalid and already-fired entries.
    public func pendingTimers(now: Date, horizon: TimeInterval) -> Int {
        lock.lock(); defer { lock.unlock() }
        let limit = now.addingTimeInterval(horizon)
        var count = 0
        for (key, entry) in timers {
            guard let t = entry.timer, t.isValid, t.timeInterval == 0 || t.fireDate <= entry.firstFire else { timers[key] = nil; continue }
            if t.fireDate <= limit { count += 1 }
        }
        return count
    }

    public func loadStarted(id: String, url: String, host: String, path: String) {
        guard !Self.ignoredCategories.contains(Classifier.category(host: host, path: path, mime: nil)) else { return }
        lock.lock(); defer { lock.unlock() }
        inFlight[id] = url
    }

    public func loadEnded(id: String) {
        lock.lock(); defer { lock.unlock() }
        inFlight[id] = nil
    }

    /// In-flight loads that can change the screen: api and images, not media, analytics or ads, nor URLs
    /// containing an `ignoring` substring (the test's `waitIgnore`, as the Host's in-flight count).
    public func loads(ignoring: [String] = []) -> Int {
        lock.lock(); defer { lock.unlock() }
        return inFlight.values.filter { url in !ignoring.contains { url.contains($0) } }.count
    }

    /// Whether an animation still moves something. `runningFor` is nil while its begin time is not filled in yet: a finite
    /// animation was just added. One that repeats forever is then treated as long running, so a spinner never holds the
    /// step until its timeout.
    /// An endless duration on its own never counts: a curve stretched over it never gets anywhere. A group with one can
    /// still move, through its children, which run on their own time.
    public static func isPending(_ animation: CAAnimation, runningFor: TimeInterval?, horizon: TimeInterval) -> Bool {
        if animation.duration == .infinity {
            return ((animation as? CAAnimationGroup)?.animations ?? []).contains { child in
                let begun = runningFor.map { $0 * Double(animation.speed) - child.beginTime }
                return isPending(child, runningFor: begun, horizon: horizon)
            }
        }
        let forever = animation.repeatCount == .infinity || animation.repeatDuration == .infinity
        let active = activeDuration(duration: animation.duration, repeatCount: animation.repeatCount,
                                    repeatDuration: animation.repeatDuration, autoreverses: animation.autoreverses,
                                    speed: animation.speed)
        return animationCounts(repeatsForever: forever, runningFor: runningFor ?? (forever ? .infinity : 0),
                               horizon: horizon, activeDuration: active)
    }

    /// An animation that repeats forever stops counting once it has run longer than `horizon`; a finite one
    /// once it has ended (it stays on the layer with `isRemovedOnCompletion = false`).
    public static func animationCounts(repeatsForever: Bool, runningFor: TimeInterval, horizon: TimeInterval,
                                       activeDuration: TimeInterval) -> Bool {
        if repeatsForever { return runningFor <= horizon }
        return runningFor < activeDuration
    }

    /// How long a Core Animation animation plays, from its timing fields. A zero duration plays as 0.25 s.
    public static func activeDuration(duration: Double, repeatCount: Float, repeatDuration: Double, autoreverses: Bool,
                                      speed: Float) -> TimeInterval {
        let once = duration > 0 ? duration : 0.25
        let total = repeatDuration > 0 ? repeatDuration : once * Double(max(repeatCount, 1))
        return total * (autoreverses ? 2 : 1) / Double(max(speed, .ulpOfOne))
    }

    private static let ignoredCategories: Set<String> = ["media", "analytics", "ads"]
}

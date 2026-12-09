import Foundation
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
    private var inFlight: Set<String> = []

    public init() {}

    public func track(_ timer: Timer) {
        lock.lock(); defer { lock.unlock() }
        let key = ObjectIdentifier(timer)
        // Added again (e.g. in another mode): keep the first fire date already recorded.
        if timers[key]?.timer === timer { return }
        timers[key] = WeakTimer(timer: timer, firstFire: timer.fireDate)
    }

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

    public func loadStarted(id: String, host: String, path: String) {
        guard !Self.ignoredCategories.contains(Classifier.category(host: host, path: path, mime: nil)) else { return }
        lock.lock(); defer { lock.unlock() }
        inFlight.insert(id)
    }

    public func loadEnded(id: String) {
        lock.lock(); defer { lock.unlock() }
        inFlight.remove(id)
    }

    /// In-flight loads that can change the screen: api and images, not media, analytics or ads.
    public var loads: Int {
        lock.lock(); defer { lock.unlock() }
        return inFlight.count
    }

    /// An animation that repeats forever stops counting once it has run longer than `horizon`.
    public static func animationCounts(repeatsForever: Bool, runningFor: TimeInterval, horizon: TimeInterval) -> Bool {
        !(repeatsForever && runningFor > horizon)
    }

    private static let ignoredCategories: Set<String> = ["media", "analytics", "ads"]
}

import Foundation
#if canImport(UIKit)
import QuartzCore
import UIKit

/// The app's pending work for `cmd.idle`: timers, running animations and loads. Main thread only.
enum IdleProbe {
    static func report(horizon: TimeInterval, ignoring: [String]) -> [String: Any] {
        let tracker = IdleTracker.shared
        var animating = 0
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where !window.isHidden {
                animating += animatingLayers(in: window.layer, horizon: horizon)
            }
        }
        return ["timers": tracker.pendingTimers(now: Date(), horizon: horizon),
                "animations": animating,
                "loads": tracker.loads(ignoring: ignoring)]
    }

    private static func animatingLayers(in layer: CALayer, horizon: TimeInterval) -> Int {
        var count = 0
        if let keys = layer.animationKeys(), keys.contains(where: { key in
            guard let animation = layer.animation(forKey: key) else { return false }
            let forever = animation.repeatCount == .infinity || animation.repeatDuration == .infinity
            // A begin time of 0 is not filled in yet: a finite animation was just added. An endless one with no
            // begin time is treated as long running, so a spinner never holds the step until its timeout.
            let runningFor = animation.beginTime > 0 ? layer.convertTime(CACurrentMediaTime(), from: nil) - animation.beginTime
                : (forever ? .infinity : 0)
            let active = IdleTracker.activeDuration(duration: animation.duration, repeatCount: animation.repeatCount,
                                                    repeatDuration: animation.repeatDuration,
                                                    autoreverses: animation.autoreverses, speed: animation.speed)
            return IdleTracker.animationCounts(repeatsForever: forever, runningFor: runningFor, horizon: horizon,
                                               activeDuration: active)
        }) { count += 1 }
        for sub in layer.sublayers ?? [] { count += animatingLayers(in: sub, horizon: horizon) }
        return count
    }
}
#else
enum IdleProbe {
    static func report(horizon: TimeInterval, ignoring: [String]) -> [String: Any] { ["timers": 0, "animations": 0, "loads": 0] }
}
#endif

import Foundation
#if canImport(UIKit)
import QuartzCore
import UIKit

/// The app's pending work for `cmd.idle`: timers, running animations and loads. Main thread only.
enum IdleProbe {
    static func report(horizon: TimeInterval) -> [String: Any] {
        let tracker = IdleTracker.shared
        var animating = 0
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where !window.isHidden {
                animating += animatingLayers(in: window.layer, horizon: horizon)
            }
        }
        return ["timers": tracker.pendingTimers(now: Date(), horizon: horizon),
                "animations": animating,
                "loads": tracker.loads]
    }

    private static func animatingLayers(in layer: CALayer, horizon: TimeInterval) -> Int {
        var count = 0
        if let keys = layer.animationKeys(), keys.contains(where: { key in
            guard let animation = layer.animation(forKey: key) else { return false }
            let runningFor = layer.convertTime(CACurrentMediaTime(), from: nil) - animation.beginTime
            let forever = animation.repeatCount == .infinity || animation.repeatDuration == .infinity
            return IdleTracker.animationCounts(repeatsForever: forever, runningFor: runningFor, horizon: horizon)
        }) { count += 1 }
        for sub in layer.sublayers ?? [] { count += animatingLayers(in: sub, horizon: horizon) }
        return count
    }
}
#else
enum IdleProbe {
    static func report(horizon: TimeInterval) -> [String: Any] { ["timers": 0, "animations": 0, "loads": 0] }
}
#endif

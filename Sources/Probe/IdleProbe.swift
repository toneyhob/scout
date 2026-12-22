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
            let runningFor = animation.beginTime > 0
                ? layer.convertTime(CACurrentMediaTime(), from: nil) - animation.beginTime : nil
            return IdleTracker.isPending(animation, runningFor: runningFor, horizon: horizon)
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

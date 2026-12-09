import Foundation
import ObjectiveC

/// Tracks timers the app adds to the main run loop. Combine's `RunLoop` scheduler goes through
/// `-[NSRunLoop addTimer:forMode:]`; `+[NSTimer scheduledTimer…]` does not, so those are hooked too.
/// Timers made by `DispatchQueue` (and its Combine scheduler) are not seen: the stable-frame wait covers those.
public enum TimerHook {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var tracker: IdleTracker?
    nonisolated(unsafe) private static var status: [String: String]?

    /// Process-global: the swizzles are installed once and route to the tracker passed last.
    public static func install(_ tracker: IdleTracker = .shared) -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        Self.tracker = tracker
        if let status { return status }
        var result: [String: String] = [:]

        result["NSRunLoop.addTimer:forMode:"] = swizzle(
            className: "NSRunLoop", selector: "addTimer:forMode:", classMethod: false, argCount: 4
        ) { orig in
            typealias F = @convention(c) (AnyObject, Selector, Timer, RunLoop.Mode) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("addTimer:forMode:")
            let block: @convention(block) (AnyObject, Timer, RunLoop.Mode) -> Void = { loop, timer, mode in
                if loop === RunLoop.main { current()?.track(timer) }
                original(loop, sel, timer, mode)
            }
            return imp_implementationWithBlock(block)
        }

        result["NSTimer.scheduledTimerWithTimeInterval:repeats:block:"] = swizzle(
            className: "NSTimer", selector: "scheduledTimerWithTimeInterval:repeats:block:", classMethod: true, argCount: 5
        ) { orig in
            typealias F = @convention(c) (AnyObject, Selector, TimeInterval, Bool, AnyObject?) -> Timer
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("scheduledTimerWithTimeInterval:repeats:block:")
            let block: @convention(block) (AnyObject, TimeInterval, Bool, AnyObject?) -> Timer = { cls, interval, repeats, body in
                let timer = original(cls, sel, interval, repeats, body)
                if Thread.isMainThread { current()?.track(timer) }
                return timer
            }
            return imp_implementationWithBlock(block)
        }

        result["NSTimer.scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:"] = swizzle(
            className: "NSTimer", selector: "scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:",
            classMethod: true, argCount: 7
        ) { orig in
            typealias F = @convention(c) (AnyObject, Selector, TimeInterval, AnyObject, Selector, AnyObject?, Bool) -> Timer
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:")
            let block: @convention(block) (AnyObject, TimeInterval, AnyObject, Selector, AnyObject?, Bool) -> Timer = {
                cls, interval, target, action, userInfo, repeats in
                let timer = original(cls, sel, interval, target, action, userInfo, repeats)
                if Thread.isMainThread { current()?.track(timer) }
                return timer
            }
            return imp_implementationWithBlock(block)
        }

        status = result
        return result
    }

    private static func current() -> IdleTracker? {
        lock.lock(); defer { lock.unlock() }
        return tracker
    }
}

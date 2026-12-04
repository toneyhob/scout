import Foundation
import ObjectiveC

/// Read-only hooks on +[FIRAnalytics ...]: record the call, then call the original.
enum FirebaseHook {
    static func install() -> [String: String] {
        var s: [String: String] = [:]
        let cls = "FIRAnalytics"

        s["FIRAnalytics.logEventWithName:parameters:"] = swizzle(
            className: cls, selector: "logEventWithName:parameters:", classMethod: true, argCount: 4
        ) { orig in
            typealias F = @convention(c) (AnyObject, Selector, NSString, NSDictionary?) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("logEventWithName:parameters:")
            let block: @convention(block) (AnyObject, NSString, NSDictionary?) -> Void = { me, name, params in
                Probe.shared.emit("analytics.event", ["sdk": "firebase", "name": name as String, "params": params])
                original(me, sel, name, params)
            }
            return imp_implementationWithBlock(block)
        }

        s["FIRAnalytics.setUserPropertyString:forName:"] = swizzle(
            className: cls, selector: "setUserPropertyString:forName:", classMethod: true, argCount: 4
        ) { orig in
            typealias F = @convention(c) (AnyObject, Selector, NSString?, NSString) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("setUserPropertyString:forName:")
            let block: @convention(block) (AnyObject, NSString?, NSString) -> Void = { me, value, name in
                Probe.shared.emit("analytics.userProperty", ["sdk": "firebase", "name": name as String, "value": value as String?])
                original(me, sel, value, name)
            }
            return imp_implementationWithBlock(block)
        }

        s["FIRAnalytics.setUserID:"] = swizzle(
            className: cls, selector: "setUserID:", classMethod: true, argCount: 3
        ) { orig in
            typealias F = @convention(c) (AnyObject, Selector, NSString?) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("setUserID:")
            let block: @convention(block) (AnyObject, NSString?) -> Void = { me, value in
                Probe.shared.emit("analytics.userId", ["sdk": "firebase", "value": value as String?])
                original(me, sel, value)
            }
            return imp_implementationWithBlock(block)
        }

        s["FIRAnalytics.setDefaultEventParameters:"] = swizzle(
            className: cls, selector: "setDefaultEventParameters:", classMethod: true, argCount: 3
        ) { orig in
            typealias F = @convention(c) (AnyObject, Selector, NSDictionary?) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("setDefaultEventParameters:")
            let block: @convention(block) (AnyObject, NSDictionary?) -> Void = { me, params in
                Probe.shared.emit("analytics.defaultParams", ["sdk": "firebase", "params": params])
                original(me, sel, params)
            }
            return imp_implementationWithBlock(block)
        }

        s["FIRAnalytics.resetAnalyticsData"] = swizzle(
            className: cls, selector: "resetAnalyticsData", classMethod: true, argCount: 2
        ) { orig in
            typealias F = @convention(c) (AnyObject, Selector) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("resetAnalyticsData")
            let block: @convention(block) (AnyObject) -> Void = { me in
                Probe.shared.emit("analytics.reset", ["sdk": "firebase"])
                original(me, sel)
            }
            return imp_implementationWithBlock(block)
        }
        return s
    }
}

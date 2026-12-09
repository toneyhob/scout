import Foundation
import ObjectiveC

private var instanceIdKey: UInt8 = 0

/// Read-only hook on -[UIViewController viewWillAppear:]: reports when a screen starts to
/// appear. Firebase screen_view arrives later, or not at all when the screen name does not
/// change, so this marks where a screen's own requests begin (F-NET-13). Measured on a
/// tvOS streaming app: viewWillAppear came 40-70 ms before each screen's first request.
enum ScreenHook {
    static func install() -> [String: String] {
        let sel = NSSelectorFromString("viewWillAppear:")
        let status = swizzle(className: "UIViewController", selector: "viewWillAppear:", classMethod: false, argCount: 3) { orig in
            typealias F = @convention(c) (AnyObject, Selector, Bool) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let block: @convention(block) (AnyObject, Bool) -> Void = { me, animated in
                let objcName = NSStringFromClass(type(of: me))
                // UIKit's own controllers (navigation, alerts, input) are not screens of the app.
                // SwiftUI apps push generic hosting controllers whose ObjC names start with "_Tt",
                // so only UIKit's prefixes are skipped.
                if !objcName.hasPrefix("UI"), !objcName.hasPrefix("_UI") {
                    Probe.shared.emit("ui.willAppear", ["cls": shortName(me), "route": route(of: me), "vc": instanceId(me)])
                }
                original(me, sel, animated)
            }
            return imp_implementationWithBlock(block)
        }
        return ["UIViewController.viewWillAppear:": status]
    }

    /// An id that stays with one view controller, so SCOUT can recognise a screen coming
    /// back (pop). Kept as an associated object: it dies with the controller, so a new
    /// controller at a reused address gets a new number (the address alone was reused).
    private static var nextId = 0
    private static func instanceId(_ vc: AnyObject) -> String {
        if let id = objc_getAssociatedObject(vc, &instanceIdKey) as? String { return id }
        nextId += 1
        // The pid keeps numbers from different launches of the app apart.
        let id = "\(getpid())-\(nextId)"
        objc_setAssociatedObject(vc, &instanceIdKey, id, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return id
    }

    /// "UIHostingController<ModifiedContent<…>>" → "UIHostingController".
    private static func shortName(_ vc: AnyObject) -> String {
        let full = String(describing: type(of: vc))
        return String(full.prefix { $0 != "<" })
    }

    /// Router-based SwiftUI apps keep the destination on the hosting controller
    /// (e.g. `destination: MainRoutes.contentDetail(…)`); its case name says which screen it is.
    private static func route(of vc: AnyObject) -> String? {
        guard let value = Mirror(reflecting: vc).children.first(where: { $0.label == "destination" })?.value else { return nil }
        let text = String(describing: value)
        let caseName = text.prefix { $0 != "(" }
        return "\(type(of: value)).\(caseName)"
    }
}

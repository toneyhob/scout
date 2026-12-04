import Foundation
import ObjectiveC

/// Read-only hook on -[UIViewController viewWillAppear:]: reports when a screen starts to
/// appear. Firebase screen_view arrives later, or not at all when the screen name does not
/// change, so this marks where a screen's own requests begin (F-NET-13). Measured on the
/// TrueVisions app: viewWillAppear came 40-70 ms before each screen's first request.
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
                    // The instance address lets SCOUT recognise a screen coming back (pop).
                    let vc = String(UInt(bitPattern: Unmanaged.passUnretained(me).toOpaque()), radix: 16)
                    Probe.shared.emit("ui.willAppear", ["cls": shortName(me), "route": route(of: me), "vc": vc])
                }
                original(me, sel, animated)
            }
            return imp_implementationWithBlock(block)
        }
        return ["UIViewController.viewWillAppear:": status]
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

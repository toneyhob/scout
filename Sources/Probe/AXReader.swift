import Foundation
import UITest
import Shared
#if canImport(UIKit)
import UIKit

/// Reads the accessibility tree and the focused frame. Everything here touches UIKit and must run on the main thread.
enum AXReader {
    /// True when the private automation symbols resolve. Nothing is switched on until `enable()` runs.
    static let available: Bool = symbols() != nil

    private static let maxDepth = 80
    private static let maxVisited = 5000

    /// Turns on the accessibility machinery so apps that build their tree lazily expose labels.
    /// Returns false (never crashes) when the private symbols are missing.
    @discardableResult
    static func enable() -> Bool {
        guard let (setAuto, setApp) = symbols() else { return false }
        setAuto(true)
        setApp(true)
        return true
    }

    private typealias SetFn = @convention(c) (Bool) -> Void

    private static func symbols() -> (SetFn, SetFn)? {
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let setAuto = dlsym(handle, "_AXSSetAutomationEnabled"),
              let setApp = dlsym(handle, "_AXSApplicationAccessibilitySetEnabled")
        else { return nil }
        return (unsafeBitCast(setAuto, to: SetFn.self), unsafeBitCast(setApp, to: SetFn.self))
    }

    static func nodes() -> [AXNode] {
        var out: [AXNode] = []
        var visited = 0
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows where !w.isHidden { visit(w, 0, &out, &visited) }
        }
        return out
    }

    private static func visit(_ o: Any, _ depth: Int, _ out: inout [AXNode], _ visited: inout Int) {
        guard depth <= maxDepth, visited < maxVisited, let obj = o as? NSObject else { return }
        visited += 1
        if obj.isAccessibilityElement {
            out.append(AXNode(label: nonEmpty(obj.accessibilityLabel), value: nonEmpty(obj.accessibilityValue),
                              identifier: identifier(of: obj), traits: obj.accessibilityTraits.rawValue,
                              frame: rect(obj.accessibilityFrame)))
        }
        var kids: [Any] = obj.accessibilityElements ?? []
        if kids.isEmpty {
            let n = obj.accessibilityElementCount()
            if n != NSNotFound, n > 0 {
                for i in 0..<min(n, maxVisited) { if let e = obj.accessibilityElement(at: i) { kids.append(e) } }
            }
        }
        if kids.isEmpty, let v = obj as? UIView { kids = v.subviews }
        for k in kids { visit(k, depth + 1, &out, &visited) }
    }

    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }

    private static func identifier(of o: NSObject) -> String? {
        guard o.responds(to: NSSelectorFromString("accessibilityIdentifier")) else { return nil }
        return nonEmpty(o.value(forKey: "accessibilityIdentifier") as? String)
    }

    private static func rect(_ r: CGRect) -> Rect {
        Rect(x: Double(r.origin.x), y: Double(r.origin.y), w: Double(r.size.width), h: Double(r.size.height))
    }

    /// The focused item's frame in screen coordinates.
    static func focusedFrame() -> Rect? {
        var window: UIWindow?
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            if let w = ws.windows.first(where: { $0.isKeyWindow }) { window = w; break }
        }
        guard let window, let item = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return nil }
        let frame = item.frame
        guard let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return rect(frame) }
        return rect(space.convert(frame, to: window.screen.coordinateSpace))
    }
}
#else
/// UIKit is absent when the package builds for macOS (tests); the probe only runs in simulators.
enum AXReader {
    static var available: Bool { false }
    @discardableResult static func enable() -> Bool { false }
    static func nodes() -> [AXNode] { [] }
    static func focusedFrame() -> Rect? { nil }
}
#endif

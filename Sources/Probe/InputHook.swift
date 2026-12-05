import Foundation
import UITest
import Shared
#if canImport(UIKit)
import UIKit

/// Records tvOS remote presses (with the element that had focus) while `recording` is on.
/// Read-only: the original `sendEvent:` always runs, after the focus and tree have been read.
enum InputHook {
    /// Read and written on the main thread only.
    nonisolated(unsafe) static var recording = false
    /// Replay watches focus without recording presses. Main thread only.
    nonisolated(unsafe) static var watching = false

    static func install() -> [String: String] {
        let status = swizzle(className: "UIApplication", selector: "sendEvent:", classMethod: false, argCount: 3) { orig in
            typealias F = @convention(c) (AnyObject, Selector, UIEvent) -> Void
            let original = unsafeBitCast(orig, to: F.self)
            let sel = NSSelectorFromString("sendEvent:")
            let block: @convention(block) (AnyObject, UIEvent) -> Void = { me, event in
                if recording, let pe = event as? UIPressesEvent { recordPresses(pe) }
                original(me, sel, event)
            }
            return imp_implementationWithBlock(block)
        }
        // Notification names are new in iOS 15 / tvOS 15; the deployment target is 17.
        NotificationCenter.default.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main) { _ in
            guard recording || watching else { return }
            Probe.shared.emit("focus.changed", ["focus": json(AXReader.focusedFrame())])
        }
        return ["UIApplication.sendEvent:": status]
    }

    private static func recordPresses(_ event: UIPressesEvent) {
        for press in event.allPresses where press.phase == .began {
            guard let key = remoteKey(press.type) else { continue }
            let frame = AXReader.focusedFrame()
            let target = frame.map { AXMatch.target(forFocus: $0, in: AXReader.nodes()) }
            Probe.shared.emit("input.press", ["key": key.rawValue, "focus": json(frame), "target": json(target)])
        }
    }

    private static func remoteKey(_ t: UIPress.PressType) -> RemoteKey? {
        switch t {
        case .upArrow: return .up
        case .downArrow: return .down
        case .leftArrow: return .left
        case .rightArrow: return .right
        case .select: return .select
        case .menu: return .menu
        case .playPause: return .playPause
        default: return nil
        }
    }

    /// Encodes through JSONEncoder; on any failure the field is omitted rather than crashing.
    static func json<T: Encodable>(_ value: T?) -> JSONValue? {
        guard let value, let data = try? JSONEncoder().encode(value),
              let any = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return JSONValue(any: any)
    }
}
#else
enum InputHook {
    nonisolated(unsafe) static var recording = false
    nonisolated(unsafe) static var watching = false
    static func install() -> [String: String] { ["UIApplication.sendEvent:": "skipped: no UIKit"] }
    static func json<T: Encodable>(_ value: T?) -> JSONValue? { nil }
}
#endif

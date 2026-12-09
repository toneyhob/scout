import Foundation
import ObjectiveC

/// Replaces a method's IMP after checking that the class and selector exist and
/// that the method has the expected number of arguments (self + _cmd included).
/// Returns a status string instead of throwing: hooks must never crash the app.
public func swizzle(className: String, selector: String, classMethod: Bool, argCount: UInt32,
             make: (IMP) -> IMP) -> String {
    guard let cls = NSClassFromString(className) else { return "skipped: class \(className) not found" }
    guard let target: AnyClass = classMethod ? object_getClass(cls) : cls else { return "skipped: no metaclass" }
    let sel = NSSelectorFromString(selector)
    guard let method = class_getInstanceMethod(target, sel) else { return "skipped: selector not found" }
    let n = method_getNumberOfArguments(method)
    guard n == argCount else { return "skipped: unexpected signature (\(n) args)" }
    let original = method_getImplementation(method)
    method_setImplementation(method, make(original))
    return "ok"
}

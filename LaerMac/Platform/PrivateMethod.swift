import Foundation

/// Decision 0037: a private Apple method is called only when it is there and takes and returns what Laer was written for.
nonisolated enum PrivateMethod {
    /// `encoding` as Objective-C writes it, without the sizes: "v@:" takes nothing and returns nothing. For a class
    /// method, ask the class of the class.
    static func has(_ type: AnyClass?, _ selector: Selector, as encoding: String) -> Bool {
        guard let method = class_getInstanceMethod(type, selector), let found = method_getTypeEncoding(method) else { return false }
        return String(cString: found).filter { !$0.isNumber } == encoding
    }
}

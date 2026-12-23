import AppKit

/// Makes a trackpad pinch in the reader follow the fingers and stay on the text under the pointer.
///
/// AppKit catches a pinch at 100% and at the size that fits the view, and holds the pages there through about 40 steps
/// while the fingers go on (owner, 22 Dec 2026: "zooming would randomly stop even though im still performing the pinching
/// to zoom gesture"). The reader names no such sizes.
///
/// AppKit also zooms about the spot that was under the pointer when the pinch began, wherever that has come to be. The
/// reader centres a page narrower than the view, which moves that spot away, so once the page was wider the text slid
/// sideways from the pointer. The reader hears of each step here, and zooms about the spot under the pointer then.
///
/// Both are private methods of `NSScrollView`, seen on macOS 27.3 and changed for PDFKit's scroll view alone. Without
/// them a pinch works as AppKit has it.
@MainActor
enum ReaderPinch {
    private static let sizes = NSSelectorFromString("_magnificationInflectionPoints")
    private static let step = NSSelectorFromString("_applyMagnificationDelta:centeredAroundContentPoint:")

    static func prepare(_ scroll: NSScrollView) {
        guard let kind = scroll.classForCoder as? NSScrollView.Type, kind != NSScrollView.self else { return }
        if let method = inherited(sizes, by: kind, as: "@@:") {
            let none: @convention(block) (NSScrollView) -> NSArray = { _ in [] }
            class_addMethod(kind, sizes, imp_implementationWithBlock(none), method_getTypeEncoding(method))
        }
        if let method = inherited(step, by: kind, as: "v@:d{CGPoint=dd}") {
            typealias Step = @convention(c) (NSScrollView, Selector, CGFloat, CGPoint) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Step.self)
            let watched: @convention(block) (NSScrollView, CGFloat, CGPoint) -> Void = { scroll, delta, start in
                MainActor.assumeIsolated {
                    guard let reader = scroll.superview as? LaerPDFView else { return original(scroll, step, delta, start) }
                    reader.pinchStep { original(scroll, step, delta, start) }
                }
            }
            class_addMethod(kind, step, imp_implementationWithBlock(watched), method_getTypeEncoding(method))
        }
    }

    /// The method `kind` has from `NSScrollView`, or nil once it has its own or if it is not of the type expected.
    private static func inherited(_ selector: Selector, by kind: NSScrollView.Type, as type: String) -> Method? {
        guard let method = class_getInstanceMethod(kind, selector), method == class_getInstanceMethod(NSScrollView.self, selector),
              let encoding = method_getTypeEncoding(method), String(cString: encoding).filter({ !$0.isNumber }) == type else { return nil }
        return method
    }
}

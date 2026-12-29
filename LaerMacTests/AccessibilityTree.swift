import AppKit
import Testing
import XCTest
import ApplicationServices
@testable import Laer

/// SwiftUI's `NSHostingView` only builds its accessibility children once AppKit has received an
/// accessibility request. On a Mac where an assistive client (a window manager, an automation bridge)
/// queries every new app this happens by itself; on a CI runner nothing does, so every
/// `accessibilityChildren()` stays empty. One read of our own application element is such a request.
/// It is answered inside the process, so it needs no Accessibility permission, and the app's own code
/// is unchanged.
@MainActor
enum AccessibilityTree {
    private static var isActive = false

    /// Makes SwiftUI expose its accessibility tree in the test process. Safe to call repeatedly.
    static func activate() {
        guard !isActive else { return }
        var role: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXRoleAttribute as CFString, &role)
        isActive = true
    }

    /// Every view under `view` and every accessibility element they expose, depth first.
    static func elements(in view: NSView) -> [AnyObject] {
        activate()
        // A subview is also its parent's accessibility child, so the same element is reached from several
        // ancestors. Keep each element once, in reading order, and expand its accessibility children only the
        // first time: a second expansion yields only elements already kept, and on a long course it costs seconds.
        var seen = Set<ObjectIdentifier>()
        var expanded = Set<ObjectIdentifier>()
        var result: [AnyObject] = []
        func keep(_ element: AnyObject) {
            if seen.insert(ObjectIdentifier(element)).inserted { result.append(element) }
        }
        func children(of container: AnyObject) {
            guard expanded.insert(ObjectIdentifier(container)).inserted else { return }
            let direct = (container.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            direct.forEach(keep)
            direct.forEach(children(of:))
        }
        func walk(_ view: NSView) {
            keep(view)
            children(of: view)
            view.subviews.forEach(walk)
        }
        walk(view)
        return result
    }

    /// The first element under `view` that satisfies `match`, found in one pass that visits each element once
    /// and stops at the match, for a spec that polls for one element.
    static func first(in view: NSView, where match: (AnyObject) -> Bool) -> AnyObject? {
        activate()
        var seen = Set<ObjectIdentifier>()
        func visit(_ element: AnyObject) -> AnyObject? {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return nil }
            if match(element) { return element }
            for child in (element.accessibilityChildren?() ?? []) {
                if let found = visit(child as AnyObject) { return found }
            }
            if let view = element as? NSView {
                for sub in view.subviews { if let found = visit(sub) { return found } }
            }
            return nil
        }
        return visit(view)
    }

    /// The first element under `view` with this accessibility identifier.
    static func identified(_ identifier: String, in view: NSView) -> AnyObject? {
        first(in: view) { $0.accessibilityIdentifier?() == identifier }
    }

    /// The text the elements under `view` present: labels, titles and string values (a text view's text).
    /// Reads what is laid out in the view tree, the way VoiceOver would, without recognising pixels.
    static func texts(in view: NSView) -> [String] {
        var texts: [String] = []
        for element in elements(in: view) {
            for text in [label(of: element), title(of: element), text(of: element)] {
                if let text, !text.isEmpty { texts.append(text) }
            }
        }
        return texts
    }

    static func label(of element: AnyObject) -> String? {
        string(#selector(NSAccessibilityProtocol.accessibilityLabel), of: element)
    }

    /// An element's title. A SwiftUI menu button answers with an attributed string, which the typed
    /// `accessibilityTitle()` cannot bridge: it raises an Objective-C exception, and inside an async test that
    /// exception unwinds through Swift's task frames and aborts the test host ("freed pointer was not the last
    /// allocation"). VoiceOver reads the attribute untyped, so the app itself is unaffected.
    static func title(of element: AnyObject) -> String? {
        string(#selector(NSAccessibilityProtocol.accessibilityTitle), of: element)
    }

    /// An element's value when it is text.
    static func text(of element: AnyObject) -> String? {
        string(#selector(NSAccessibilityProtocol.accessibilityValue), of: element)
    }

    /// The object an accessibility getter returns, as text when it is a string or an attributed string.
    private static func string(_ selector: Selector, of element: AnyObject) -> String? {
        guard let object = element as? NSObject, object.responds(to: selector) else { return nil }
        switch object.perform(selector)?.takeUnretainedValue() {
        case let string as String: return string
        case let attributed as NSAttributedString: return attributed.string
        default: return nil
        }
    }
}

/// The scroll bars this Mac would have with a trackpad (overlay) or a mouse (legacy), until the closure returned is
/// called. SwiftUI gives a legacy bar its room after the first layout, so the style must be there before the page is.
@MainActor func preferScrollBars(_ style: NSScroller.Style) throws -> () -> Void {
    let method = try #require(class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)))
    let answer: @convention(block) (AnyObject) -> Int = { _ in style.rawValue }
    let block = imp_implementationWithBlock(answer), original = method_setImplementation(method, block)
    return {
        method_setImplementation(method, original)
        imp_removeBlock(block)
    }
}

/// The test bundle's principal class. XCTest creates it on the main thread when it loads the bundle,
/// before any XCTest or Swift Testing test runs, so every hosted view sees the accessibility tree.
@objc(LaerMacTestsSetup)
final class LaerMacTestsSetup: NSObject {
    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(TestRunCleanup.shared)
        MainActor.assumeIsolated {
            AccessibilityTree.activate()
            DisplaySettings.pinReduceMotion(false)
        }
    }
}

enum StoredPreferences {
    /// The test app, never the real one: its id ends in `.tests` on GitHub and in `.tests-<checkout key>` here, with `-2` and so on
    /// for the extra hosts of a full run.
    static var isTestApp: Bool { Bundle.main.bundleIdentifier?.contains(/\.tests(-[0-9a-f]{10})?(-\d)?$/) == true }
}

/// The Mac's display accessibility settings, pinned for the test process so a spec reads the same on every
/// Mac. Hosted CI images turn Reduce Motion on, which makes every pointer slide snap.
@MainActor
enum DisplaySettings {
    static func pinReduceMotion(_ value: Bool) {
        let getter = #selector(getter: NSWorkspace.accessibilityDisplayShouldReduceMotion)
        guard let method = class_getInstanceMethod(NSWorkspace.self, getter) else { return }
        let answer: @convention(block) (NSWorkspace) -> Bool = { _ in value }
        method_setImplementation(method, imp_implementationWithBlock(answer))
    }
}

import AppKit
import ObjectiveC
import Testing

/// A step of a trackpad pinch as AppKit delivers it, sent straight to a view.
final class PinchEvent: NSEvent {
    private let amount: CGFloat, step: NSEvent.Phase
    init(_ amount: CGFloat, _ step: NSEvent.Phase) {
        self.amount = amount
        self.step = step
        super.init()
    }
    required init?(coder: NSCoder) { nil }
    override var type: NSEvent.EventType { .magnify }
    override var magnification: CGFloat { amount }
    override var phase: NSEvent.Phase { step }
    override var momentumPhase: NSEvent.Phase { [] }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// AppKit pinches about the real pointer, which belongs to whoever is using the Mac. While one is held, AppKit is told
/// the pointer is at a place in a window instead.
@MainActor
enum HeldPointer {
    private static var place: (window: NSWindow, point: CGPoint)?
    private static var original: IMP?

    static func hold(at point: CGPoint, in window: NSWindow) {
        place = (window, point)
        guard original == nil, let method = class_getClassMethod(NSEvent.self, #selector(getter: NSEvent.mouseLocation)) else { return }
        typealias Location = @convention(c) (AnyClass, Selector) -> CGPoint
        let previous = method_getImplementation(method)
        original = previous
        let system = unsafeBitCast(previous, to: Location.self)
        let held: @convention(block) (AnyClass) -> CGPoint = { type in
            guard Thread.isMainThread else { return system(type, #selector(getter: NSEvent.mouseLocation)) }
            let location = MainActor.assumeIsolated { place.map { $0.window.convertPoint(toScreen: $0.point) } }
            return location ?? system(type, #selector(getter: NSEvent.mouseLocation))
        }
        method_setImplementation(method, imp_implementationWithBlock(held))
    }

    static func release() {
        place = nil
        guard let original, let method = class_getClassMethod(NSEvent.self, #selector(getter: NSEvent.mouseLocation)) else { return }
        method_setImplementation(method, original)
        self.original = nil
    }
}

/// A step of a pinch the way the trackpad's own arrive: through the app's event queue, and routed by AppKit to the view
/// it picks. `PinchEvent` goes past that.
@MainActor
func pinchFromTrackpad(_ amount: CGFloat, _ phase: NSEvent.Phase, at place: CGPoint, in window: NSWindow) throws {
    let event = try #require(CGEvent(source: nil))
    event.type = try #require(CGEventType(rawValue: 29))
    func set(_ field: UInt32, _ value: Int64) throws { event.setIntegerValueField(try #require(CGEventField(rawValue: field)), value: value) }
    // A zoom gesture, its phase, and the window it is over.
    try set(110, 8)
    try set(132, phase == .began ? 1 : phase == .changed ? 2 : 4)
    for field: UInt32 in [51, 91, 92] { try set(field, Int64(window.windowNumber)) }
    event.setDoubleValueField(try #require(CGEventField(rawValue: 113)), value: amount)
    typealias SetPlace = @convention(c) (CGEvent, CGPoint) -> Void
    let setPlace = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation"))
    // Counted from the window's top.
    unsafeBitCast(setPlace, to: SetPlace.self)(event, CGPoint(x: place.x, y: window.frame.height - place.y))
    NSApp.postEvent(try #require(NSEvent(cgEvent: event)), atStart: true)
    let next = try #require(NSApp.nextEvent(matching: .magnify, until: .distantPast, inMode: .default, dequeue: true))
    try #require(next.window === window && next.locationInWindow == place)
    window.sendEvent(next)
}

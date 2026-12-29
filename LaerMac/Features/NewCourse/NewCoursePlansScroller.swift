import AppKit
import SwiftUI

/// The Plans list in AppKit's own scroll view, the whole list as its one document.
///
/// In SwiftUI's scroll view a step moves every row, so everything in a row that knows where it is (its hover area,
/// tooltip, focus and accessibility) is worked out again: 5 ms a step on an M5 for a course of 80 plans, more than half
/// a frame, and more with other apps at work (owner, 23 Dec 2026: "plans are extremely laggy when scrolling"). Here
/// the rows stay where they are in the document, and only the document moves.
struct NewCoursePlansScroller<Content: View, Top: View>: NSViewRepresentable {
    let positions: NewCoursePlanPositions
    let chrome: NewCoursePlansChrome
    /// The widths of the list's rows.
    let room: NewCoursePlansRoom
    /// All else the content depends on.
    let key: NewCoursePlansListKey
    /// The list shows the plans' column, not a word across its whole width that there is nothing.
    let hasColumn: Bool
    @ViewBuilder let content: Content
    /// What stays put over the list's top.
    @ViewBuilder let top: Top

    func makeNSView(context: Context) -> NewCoursePlansScrollView {
        let view = NewCoursePlansScrollView(positions: positions)
        update(view, context)
        return view
    }

    func updateNSView(_ view: NewCoursePlansScrollView, context: Context) { update(view, context) }

    private func update(_ view: NewCoursePlansScrollView, _ context: Context) {
        // Only the scroll bar stays clear of the head.
        view.scrollerInsets = NSEdgeInsets(top: chrome.inset, left: 0, bottom: 0, right: 0)
        view.chrome = chrome
        // Behind another tab SwiftUI only makes the list clear, and AppKit went on asking its rows for their tooltips.
        let isBehind = !context.environment.courseTabActive
        if view.isHidden != isBehind { view.isHidden = isBehind }
        positions.resize(to: room, redrawsRows: view.isNews(key))
        withTransaction(context.transaction) {
            view.show({ AnyView(content) }, key: key, hasColumn: hasColumn, top: AnyView(top), in: context.environment)
        }
    }
}

/// A list's own surroundings, but for two things: SwiftUI builds what VoiceOver reads once something asks for it, which
/// each hosting view hears for itself; and a legacy vertical scroll bar takes width from the document.
struct NewCoursePlansSurroundings: ViewModifier {
    let environment: EnvironmentValues
    @Environment(\.accessibilityEnabled) private var isAccessible
    @Environment(\.plansScrollerInset) private var scrollerInset

    func body(content: Content) -> some View {
        content
            .environment(\.accessibilityEnabled, isAccessible)
            .environment(\.plansScrollerInset, scrollerInset)
            .environment(\.self, environment)
    }
}

/// Whether an animation plays in one of the list's hosting views.
@MainActor final class NewCoursePlansMotion {
    private var playing: Set<Int> = []
    private var count = 0
    var isPlaying: Bool { !playing.isEmpty }
    var ended: () -> Void = {}

    fileprivate func follow(_ transaction: inout Transaction) {
        guard transaction.animation != nil, !transaction.disablesAnimations else { return }
        count += 1
        let number = count
        playing.insert(number)
        transaction.addAnimationCompletion(criteria: .removed) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.playing.remove(number)
                if !self.isPlaying { self.ended() }
            }
        }
    }
}

extension View {
    /// Tells the hosting view of the animations its content plays.
    func reportsMotion(to motion: NewCoursePlansMotion) -> some View {
        transaction { transaction in MainActor.assumeIsolated { motion.follow(&transaction) } }
    }
}

/// Knows which of the list's hosting views the pointer is in. AppKit tells each of them, but forgets to tell one that a scroll
/// moved away, or that the pointer left fast, that it is gone; and one that reaches in under the head still hears of the pointer
/// there. What was lit in it then stayed lit. The list itself neither moves nor changes size, so it hears of every move and of
/// the pointer leaving, and tells the views that missed it.
@MainActor final class NewCoursePlansPointer: NSResponder {
    protocol Follower: NSView { func pointerLeft(for point: CGPoint) }

    /// Whether something over the list takes the pointer at a place in the window.
    var isCovered: (CGPoint) -> Bool = { _ in false }
    private let followers = NSHashTable<NSView>.weakObjects()

    func entered(_ view: some Follower, at point: CGPoint) {
        followers.add(view)
        moved(to: point)
    }

    func left(_ view: some Follower) { followers.remove(view) }

    /// The pointer is at a place in the window: every view it is not in is told so.
    func moved(to point: CGPoint) {
        guard followers.count > 0 else { return }
        let covered = isCovered(point)
        leave(at: point) { covered || !$0.bounds.contains($0.convert(point, from: nil)) }
    }

    private func leave(at point: CGPoint, where isGone: (NSView) -> Bool) {
        for case let view as any Follower in followers.allObjects where isGone(view) { view.pointerLeft(for: point) }
    }

    override func mouseEntered(with event: NSEvent) { moved(to: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { moved(to: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { leftList(for: event.locationInWindow) }

    func leftList(for point: CGPoint) { leave(at: point) { _ in true } }
}

/// A hosting view whose size is given to it. SwiftUI asks for new constraints at every change in one, though without sizing
/// options it makes none; AppKit passes that on to the views around it, and the list and the whole window were laid out
/// again for each. While an animation plays it is passed on all the same: SwiftUI moves the animation along in that pass, and
/// without it a folded topic's room stayed blank, everything below it drawn where it had been (27 Dec 2026).
///
/// Moving on screen makes a hosting view look again for what is under the pointer, at every step of a scroll. So once drawn
/// it stands as it is while the list only scrolls or is moved back to its place after a step of a resize, and catches up after.
class NewCoursePlansHostingView<Root: View>: NSHostingView<Root>, NewCoursePlansPointer.Follower {
    weak var positions: NewCoursePlanPositions?
    var motion: NewCoursePlansMotion?
    /// It was given something new to show, which does not wait for the scroll to end.
    var hasNews = false
    /// The size it was last laid out at; nil until it has been.
    private(set) var laidSize: CGSize?
    private var isBehind = false
    private var passesOn: Bool { motion?.isPlaying == true }

    required init(rootView: Root) {
        super.init(rootView: rootView)
        sizingOptions = []
        safeAreaRegions = []
    }

    required init?(coder: NSCoder) { nil }

    override var needsUpdateConstraints: Bool {
        get { passesOn ? super.needsUpdateConstraints : false }
        set { if passesOn { super.needsUpdateConstraints = newValue } }
    }

    override func layout() {
        if !hasNews, laidSize == bounds.size, positions?.holdsStill == true, motion?.isPlaying != true {
            isBehind = true
            return
        }
        (hasNews, isBehind, laidSize) = (false, false, bounds.size)
        willLayOut()
        super.layout()
    }

    func willLayOut() {}

    func catchUp() { if isBehind { needsLayout = true } }

    /// SwiftUI looks for what is under the pointer in this view alone, and does not see the head over it.
    private func isCovered(_ event: NSEvent) -> Bool { positions?.pointer.isCovered(event.locationInWindow) == true }

    override func mouseEntered(with event: NSEvent) {
        guard !isCovered(event) else { return }
        positions?.pointer.entered(self, at: event.locationInWindow)
        super.mouseEntered(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isCovered(event) else { return pointerLeft(for: event.locationInWindow) }
        // It may come out from under the head without entering this view anew.
        positions?.pointer.entered(self, at: event.locationInWindow)
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        positions?.pointer.left(self)
        super.mouseExited(with: event)
    }

    func pointerLeft(for point: CGPoint) {
        // SwiftUI heeds only an event of the area it follows the pointer with.
        guard let window, let area = trackingAreas.first(where: { $0.owner === self }), let event = NSEvent.enterExitEvent(
            with: .mouseExited, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: Int(bitPattern: ObjectIdentifier(area)), userData: nil
        ) else { return }
        mouseExited(with: event)
    }
}

/// Next after the list in the responder chain, where AppKit asks who wants a gesture that starts out sideways.
///
/// AppKit scrolls a plain scroll view off the main thread: after a gesture's first event it takes the rest itself, and
/// `HistoryEventMonitor` hears no more of it. It knew a swipe for Back only if that first event was already long enough
/// (29 Dec 2026). A sideways gesture somebody asks for comes to the app whole; every other one scrolls as before.
final class NewCoursePlansSwipes: NSResponder {
    fileprivate weak var list: NSView?

    override var nextResponder: NSResponder? {
        get { list?.superview }
        set {}
    }

    override func wantsScrollEventsForSwipeTracking(on axis: NSEvent.GestureAxis) -> Bool {
        axis == .horizontal && NSEvent.isSwipeTrackingFromScrollEventsEnabled
    }
}

final class NewCoursePlansScrollView: NSScrollView {
    private let swipes = NewCoursePlansSwipes()

    override var nextResponder: NSResponder? {
        get { super.nextResponder }
        set {
            swipes.list = self
            super.nextResponder = newValue == nil ? nil : swipes
        }
    }

    /// The list as wide as the scroll view leaves it, beside a scroll bar that takes room of its own too.
    private struct Document: View {
        let room: Room
        var content = AnyView(EmptyView())
        var environment = EnvironmentValues()
        var scrollerInset: CGFloat = 0
        var hasColumn = false
        var measured: (CGFloat) -> Void = { _ in }

        var body: some View {
            content
                .modifier(NewCoursePlansSurroundings(environment: environment))
                // The rows have widths of their own, so another width or height of the list measures none of them again.
                .fixedSize()
                .modifier(Placed(room: room, scrollerInset: scrollerInset, hasColumn: hasColumn))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured($0) }
                // The view it is drawn in is taller than the list.
                .frame(maxHeight: .infinity, alignment: .top)
                .environment(\.plansScrollerInset, scrollerInset)
        }
    }

    /// The list's own width. Read only where the list is placed: as part of the document, each step of a resize handed every
    /// row its surroundings anew.
    @Observable final class Room { var width: CGFloat = 0 }

    private struct Placed: ViewModifier {
        let room: Room
        let scrollerInset: CGFloat
        let hasColumn: Bool

        /// The pane's own width decides where the column starts, as it does for the headings over the list.
        func body(content: Content) -> some View {
            content
                .padding(.leading, hasColumn ? NewCourseMetrics.Margins.plans(in: room.width + scrollerInset).leading : 0)
                .frame(width: room.width, alignment: .topLeading)
        }
    }

    private final class ListHost: NewCoursePlansHostingView<Document> {
        override func willLayOut() { NewCourseRenders.note(.list) }
    }

    /// What scrolls: exactly as large as the list. The view the list is drawn in reaches below it, so a
    /// plan that grows or shrinks changes this plain view alone. The hosting view's own size, handed on to AppKit, had
    /// the list laid out again for every new height, and with it the whole window.
    private final class DocumentView: NSView {
        override var isFlipped: Bool { true }
    }

    /// The layer over the list's top. Only the cover and the pinned heading take the pointer; the wheel goes on to the list.
    private final class TopLayer: NewCoursePlansHostingView<AnyView> {
        var takesPointer: (CGPoint) -> Bool = { _ in false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            takesPointer(superview.map { convert(point, from: $0) } ?? point) ? super.hitTest(point) : nil
        }
    }

    /// What the list shown now was built from.
    private var key: NewCoursePlansListKey?
    /// The environment which came with the last width. Passing a new one to the list on every
    /// step of a resize makes SwiftUI update the views it hosts in AppKit again.
    private var pendingEnvironment: EnvironmentValues?
    private let room = Room()
    private let host: ListHost
    private let document = DocumentView()
    /// By how much the view the list is drawn in grows at a time.
    private static let heightStep: CGFloat = 8_192
    private let topLayer = TopLayer(rootView: AnyView(EmptyView()))
    /// Of its own, as each row's: the list does not wait for a pinned heading's hover to fade.
    private let topMotion = NewCoursePlansMotion()
    var chrome = NewCoursePlansChrome(place: .belowHead, inset: 0, pinTop: 0) {
        didSet { if chrome != oldValue { tile() } }
    }
    private let positions: NewCoursePlanPositions
    private var movement: NSObjectProtocol?
    /// What waits for the glide under way to end. Counted, so one that was cut short does not end the next.
    private var glide: (number: Int, target: CGFloat, done: () -> Void)?
    var isGliding: Bool { glide != nil }
    private var glides = 0

    init(positions: NewCoursePlanPositions) {
        self.positions = positions
        host = ListHost(rootView: Document(room: room))
        super.init(frame: .zero)
        host.positions = positions
        host.motion = positions.motion
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        autohidesScrollers = true
        host.rootView.measured = { [weak self] in self?.listHeight = $0 }
        document.autoresizesSubviews = false
        document.addSubview(host)
        documentView = document
        topLayer.takesPointer = { [weak self] point in
            guard let self else { return false }
            if point.y < chrome.inset { return true }
            return self.positions.pinned.places.contains { point.y >= $0.top && point.y < $0.top + NewCourseMetrics.topicHeaderHeight }
        }
        topLayer.motion = topMotion
        positions.pointer.isCovered = { [weak self] point in
            guard let self else { return false }
            let place = topLayer.convert(point, from: nil)
            return topLayer.bounds.contains(place) && topLayer.takesPointer(place)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: positions.pointer
        ))
        addSubview(topLayer, positioned: .above, relativeTo: contentView)
        contentView.postsBoundsChangedNotifications = true
        movement = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.moved() }
        }
        positions.scrollView = self
        positions.perform = { [weak self] scroll, animation, done in
            self?.perform(scroll, glides: animation != nil, done: done) ?? done()
        }
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        if let movement { NotificationCenter.default.removeObserver(movement) }
    }

    private var listHeight: CGFloat = 0 { didSet { if listHeight != oldValue { sizeDocument() } } }

    /// The list's width now. The list itself keeps the last one while it is resized (`Room`), as its rows do.
    private var listWidth: CGFloat = 0

    private func takeListWidth() {
        guard room.width != listWidth else { return }
        room.width = listWidth
        hasNews()
        sizeDocument()
    }

    private func sizeDocument() {
        let size = CGSize(width: listWidth, height: listHeight)
        if document.frame.size != size { document.setFrameSize(size) }
        // In a wider list the column starts further in: the view it is drawn in moves there as it is.
        let leading = { NewCourseMetrics.Margins.plans(in: $0 + self.host.rootView.scrollerInset).leading }
        let further = host.rootView.hasColumn ? leading(listWidth) - leading(room.width) : 0
        let scale = window?.backingScaleFactor ?? 2
        let origin = CGPoint(x: (further * scale).rounded() / scale, y: 0)
        if host.frame.origin != origin { host.setFrameOrigin(origin) }
        let steps = max((listHeight / Self.heightStep).rounded(.up), host.frame.height / Self.heightStep)
        let drawn = CGSize(width: room.width, height: steps * Self.heightStep)
        if host.frame.size != drawn { host.setFrameSize(drawn) }
    }

    /// The list came to rest: what changed in it while it scrolled is laid out now.
    func catchUp() {
        if let pendingEnvironment {
            self.pendingEnvironment = nil
            host.rootView.environment = pendingEnvironment
        }
        takeListWidth()
        host.catchUp()
    }

    /// Something changed within the list that does not wait for a scroll to end.
    func hasNews() {
        host.hasNews = true
        host.needsLayout = true
    }

    /// Lays the list out for a change within it, also while it scrolls.
    func layOutChange() {
        hasNews()
        (window?.contentView ?? self).layoutSubtreeIfNeeded()
    }

    /// Lays the list out if it was given something new and has yet to show it.
    func layOutNews() {
        if host.hasNews { (window?.contentView ?? self).layoutSubtreeIfNeeded() }
    }

    /// Whether the rows themselves change with what comes to be shown, not only their widths.
    func isNews(_ key: NewCoursePlansListKey) -> Bool { self.key != nil && key != self.key }

    func show(
        _ content: () -> AnyView, key: NewCoursePlansListKey, hasColumn: Bool, top: AnyView, in environment: EnvironmentValues
    ) {
        let current = host.rootView
        // The page beside the list is built again at each step of a resize. With nothing new for the list, it does not lay
        // the list out at the width it is about to lose; surroundings that did change are taken when the resize is over.
        // A change to the rows themselves never waits for that.
        let isNews = key != self.key || current.hasColumn != hasColumn
            || current.environment.accessibilityVoiceOverEnabled != environment.accessibilityVoiceOverEnabled
            || current.environment.isEnabled != environment.isEnabled
            || current.environment.courseTabActive != environment.courseTabActive
        if isNews {
            host.hasNews = true
            takeListWidth()
        }
        if positions.isChangingWidth, !isNews {
            // The rows take the new width through their slots, and the document through tile().
            pendingEnvironment = environment
        } else {
            pendingEnvironment = nil
            var root = current
            if key != self.key {
                self.key = key
                root.content = content()
            }
            root.environment = environment
            root.hasColumn = hasColumn
            host.rootView = root
        }
        topLayer.rootView = AnyView(top.modifier(NewCoursePlansSurroundings(environment: environment)).reportsMotion(to: topMotion))
    }

    override func tile() {
        super.tile()
        let width = contentView.bounds.width
        let inset = scrollerStyle == .overlay ? 0 : max(bounds.width - width, 0)
        if host.rootView.scrollerInset != inset { host.rootView.scrollerInset = inset }
        if listWidth != width {
            listWidth = width
            // The plans and headings near the window have their new width by now; the list takes it when the resize is over.
            if positions.isChangingWidth { sizeDocument() } else { takeListWidth() }
        }
        // As tall as what it shows, and no taller: the rest of the list is the pointer's.
        topLayer.frame = CGRect(x: contentView.frame.minX, y: 0, width: width, height: min(chrome.layerHeight, bounds.height))
    }

    private func moved() { positions.scrolled(to: contentView.bounds.minY) }

    /// AppKit follows the pointer over no view that is hidden, so nothing else says that it is gone.
    override func viewDidHide() {
        super.viewDidHide()
        if let window { positions.pointer.leftList(for: window.mouseLocationOutsideOfEventStream) }
    }

    /// The list came to rest under a pointer that may not have moved.
    func findPointer() {
        if let window { positions.pointer.moved(to: window.mouseLocationOutsideOfEventStream) }
    }

    /// Rows sliding under a still pointer take nothing from it, and are not searched for what is under it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if positions.isScrolling, let superview, contentView.frame.contains(convert(point, from: superview)),
           verticalScroller?.hitTest(convert(point, from: superview)) == nil { return self }
        return super.hitTest(point)
    }

    // MARK: Jumps

    /// Puts a marker the list has placed on a line below the list's top. One it has not placed yet is left alone: the
    /// jump asks again once it has.
    private func perform(_ scroll: NewCoursePlansTracker.Scroll, glides: Bool, done: @escaping () -> Void) {
        guard let place = positions.offset(ofMarker: scroll.marker) else { return done() }
        layoutSubtreeIfNeeded()
        move(to: place - scroll.line, takes: glides ? Motion.glideSeconds : nil, done: done)
    }

    /// Scrolls to a place in the list, or as near as it goes: at once, or gliding for `seconds`.
    private func move(to y: CGFloat, takes seconds: TimeInterval?, done: @escaping () -> Void = {}) {
        let end = max(document.frame.height - contentView.bounds.height, 0)
        let origin = CGPoint(x: contentView.bounds.minX, y: min(max(y, 0), end))
        guard let seconds, window != nil else {
            stopGliding()
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
            findPointer()
            return done()
        }
        self.glides += 1
        let number = self.glides
        glide = (number, origin.y, done)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            contentView.animator().setBoundsOrigin(origin)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let glide = self.glide, glide.number == number else { return }
                self.glide = nil
                self.reflectScrolledClipView(self.contentView)
                self.findPointer()
                glide.done()
            }
        }
    }

    // MARK: Keys

    /// The keys that scroll any list on the Mac. The keyboard's focus is on the list in SwiftUI, outside this view, so they
    /// are passed on from there. A page is what shows below the head and the pinned heading, less a line or two to read on from.
    func scroll(with key: KeyEquivalent, shift: Bool) -> Bool {
        let page = contentView.bounds.height - chrome.coveredTop - Space.s48
        // Pressed again on the way, it goes on from where the last press was going.
        let y = glide?.target ?? contentView.bounds.minY
        let target: CGFloat
        switch key {
        case .pageDown: target = y + page
        case .pageUp: target = y - page
        case .space: target = shift ? y - page : y + page
        case .home: target = 0
        case .end: target = .greatestFiniteMagnitude
        default: return false
        }
        positions.personScrolled()
        move(to: target, takes: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : 0.2)
        return true
    }

    /// The person took over: the list stays where the glide had brought it.
    func stopGliding() {
        guard glide != nil else { return }
        glide = nil
        let here = contentView.bounds.origin
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            contentView.animator().setBoundsOrigin(here)
        }
    }
}

import AppKit
import PDFKit
import Testing
@testable import Laer

/// Zooming the reader as Preview does: the pages end where the fingers left them, and only a scroll shows the scroll bar
/// (owner, 22 Dec 2026: "everytime i zoom it jiggles"; "when i zoom the scrolling indicator flickers").
///
/// One at a time: they share the pointer `HeldPointer` holds.
@Suite(.serialized)
@MainActor
struct ReaderPinchTests {
    struct Pinch: Sendable, CustomTestStringConvertible {
        let name: String
        var landscape = false, pages = 6
        /// The page in view, and how far down it from its top.
        var page = 2, down: CGFloat = 200
        let scale: CGFloat
        var pointer = CGPoint(x: 560, y: 330)
        let steps: [CGFloat]
        var testDescription: String { name }
    }

    /// Small uneven steps, as a trackpad sends them.
    private nonisolated static func noisy(_ sign: CGFloat, _ count: Int) -> [CGFloat] {
        (0..<count).map { sign * [0.004, 0.021, 0.002, 0.03, 0.013, 0.008, 0.026][$0 % 7] }
    }

    nonisolated static let pinches: [Pinch] = [
        Pinch(name: "in from a page narrower than the view", scale: 0.7, steps: noisy(1, 60)),
        Pinch(name: "out from a page wider than the view", scale: 3.2, steps: noisy(-1, 35)),
        Pinch(name: "in from a narrow page to one much wider than the view", scale: 0.7, steps: noisy(1, 100)),
        Pinch(name: "out to a narrow page and in again", scale: 2.4, pointer: CGPoint(x: 700, y: 500), steps: noisy(-1, 80) + noisy(1, 90)),
        Pinch(name: "out past the fitted width", landscape: true, scale: 2.1, steps: noisy(-1, 80)),
        Pinch(name: "in and out again", scale: 1.7, steps: noisy(1, 14) + noisy(-1, 30) + noisy(1, 11)),
        Pinch(name: "out with the pointer at the left edge", scale: 3, pointer: CGPoint(x: 12, y: 700), steps: noisy(-1, 30)),
        Pinch(name: "in with the pointer at the right edge", landscape: true, scale: 1.3, pointer: CGPoint(x: 885, y: 20), steps: noisy(1, 50)),
        Pinch(name: "out from the first page", page: 0, down: 0, scale: 2.6, steps: noisy(-1, 25)),
        Pinch(name: "in from the first page", page: 0, down: 0, scale: 0.8, pointer: CGPoint(x: 300, y: 600), steps: noisy(1, 60)),
        Pinch(name: "out from the last page", page: 5, down: 600, scale: 2.6, steps: noisy(-1, 25)),
        Pinch(name: "out from a document's only page", pages: 1, page: 0, down: 0, scale: 1.9, steps: noisy(-1, 60)),
        Pinch(name: "in from an only page shorter than the view", landscape: true, pages: 1, page: 0, down: 0, scale: 0.6, steps: noisy(1, 25)),
    ]

    /// AppKit lets a pinch pull the pages past their limits and slides them back once it ends. Each step keeps to the
    /// limits, and within them to the pointer.
    @Test(arguments: pinches)
    func aPinchLeavesThePagesWhereItsLastStepPutThem(_ pinch: Pinch) async throws {
        try await withReader(landscape: pinch.landscape, pages: pinch.pages, scale: pinch.scale) { pdf, scroll, window in
            let clip = scroll.contentView
            let page = try #require(pdf.document?.page(at: pinch.page))
            pdf.go(to: PDFDestination(page: page, at: CGPoint(x: 150, y: page.bounds(for: .cropBox).maxY - pinch.down)))
            HeldPointer.hold(at: pinch.pointer, in: window)
            defer { HeldPointer.release() }

            scroll.magnify(with: PinchEvent(0, .began))
            var slips: [String] = []
            for (index, step) in pinch.steps.enumerated() {
                let place = pdf.convert(pinch.pointer, from: nil)
                let under = try #require(pdf.page(for: place, nearest: true)), spot = pdf.convert(place, to: under)
                scroll.magnify(with: PinchEvent(step, .changed))
                let bounds = clip.bounds, limit = clip.constrainBoundsRect(bounds).origin
                if abs(limit.x - bounds.minX) > 0.01 || abs(limit.y - bounds.minY) > 0.01 { slips.append("step \(index) is past the limit") }
                // Text that left the pointer did so because the pages could go no further that way.
                let moved = clip.convert(pdf.convert(spot, from: under), from: pdf), pointer = clip.convert(place, from: pdf)
                let wanted = clip.constrainBoundsRect(bounds.offsetBy(dx: moved.x - pointer.x, dy: moved.y - pointer.y)).origin
                let off = hypot(wanted.x - bounds.minX, wanted.y - bounds.minY) * pdf.scaleFactor
                if off > 0.5 { slips.append("step \(index) left the pointer by \(off)pt") }
            }
            #expect(slips.isEmpty)
            let last = clip.bounds, scale = pdf.scaleFactor
            try await ended(scroll) { scroll.magnify(with: PinchEvent(0, .ended)) }
            try #require(pdf.scaleFactor == scale, "The pinch ended at \(scale), which sticks to \(pdf.scaleFactor), so this shows nothing")
            // AppKit still rests the pages on a whole pixel.
            #expect(hypot(clip.bounds.minX - last.minX, clip.bounds.minY - last.minY) * scale < 0.5,
                    "The pages slid from \(last.origin) to \(clip.bounds.origin) after the pinch")
        }
    }

    /// The pages follow the fingers all the way. AppKit catches a pinch at 100% and at the size that fits the view, where
    /// it swallowed most of 40 steps in a row (owner, 22 Dec 2026: "zooming would randomly stop even though im still
    /// performing the pinching to zoom gesture").
    @Test(arguments: [(0.6, 0.018), (3.4, -0.018)])
    func aPinchZoomsByEveryStep(from scale: CGFloat, by step: CGFloat) async throws {
        try await withReader(landscape: false, scale: scale) { pdf, scroll, window in
            HeldPointer.hold(at: CGPoint(x: 450, y: 330), in: window)
            defer { HeldPointer.release() }
            scroll.magnify(with: PinchEvent(0, .began))
            var caught: [String] = []
            for _ in 0..<90 {
                let before = scroll.magnification
                scroll.magnify(with: PinchEvent(step, .changed))
                if abs(scroll.magnification / before - 1 - step) > 0.001 { caught.append(String(format: "%.3f", before)) }
            }
            #expect(caught.isEmpty, "\(caught.count) of 90 steps were held back, at \(caught.first ?? "") to \(caught.last ?? "")")
            let last = pdf.scaleFactor
            try await ended(scroll) { scroll.magnify(with: PinchEvent(0, .ended)) }
            #expect(abs(pdf.scaleFactor - last) < 0.001, "The pinch ended at \(last) and went on to \(pdf.scaleFactor)")
        }
    }

    /// AppKit sends a whole pinch to the view it began on. That was the page under the pointer, and a page that left the
    /// screen on the way took the rest of the pinch with it (owner, 22 Dec 2026: "zooming would randomly stop even though
    /// im still performing the pinching to zoom gesture").
    /// Out and in again near the end of a document does that: held at the end, the pages bring another one under the
    /// pointer on the way out, and that is the one the way in stays with.
    @Test func aPinchGoesOnWhenThePageItBeganOnLeaves() async throws {
        let pointer = CGPoint(x: 450, y: 600)
        try await withReader(landscape: false, scale: 1.6) { pdf, scroll, window in
            // AppKit routes gestures only to a window that is in, which can be far off the screens.
            window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            let pages = try #require(pdf.documentView)
            pdf.go(to: try #require(pdf.document?.page(at: 5)))
            pdf.layoutSubtreeIfNeeded()
            HeldPointer.hold(at: pointer, in: window)
            defer { HeldPointer.release() }
            let began = try #require(pages.hitTest(scroll.contentView.convert(pointer, from: nil)))
            try #require(String(describing: type(of: began)) == "PDFPageView", "The pinch begins on \(began), not on a page")

            try pinchFromTrackpad(0, .began, at: pointer, in: window)
            var lost: [Int] = []
            for step in 0..<200 {
                if step == 150, began.window != nil {
                    // PDFKit takes a page off once it is out of sight, but when it gets to it.
                    try #require(!began.convert(began.bounds, to: scroll).intersects(scroll.bounds), "The page is still in sight, so this shows nothing")
                    began.removeFromSuperview()
                }
                let scale = scroll.magnification, amount = step < 70 ? -0.018 : 0.018
                try pinchFromTrackpad(amount, .changed, at: pointer, in: window)
                if (scroll.magnification - scale) * amount <= 0 { lost.append(step) }
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(lost.isEmpty, "\(lost.count) steps from \(lost.first ?? -1) on did not zoom")
            try await ended(scroll) { try? pinchFromTrackpad(0, .ended, at: pointer, in: window) }
        }
    }

    /// The room above the first page is the zoom's own after a double tap too, which posts no scale change; it kept the
    /// old zoom's until the next one, with the page resting that much too low.
    @Test func aDoubleTapGivesTheFirstPageItsRoomAtTheNewZoom() async throws {
        try await withReader(landscape: false, scale: nil) { pdf, scroll, window in
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            let first = try #require(pdf.document?.page(at: 0))
            pdf.go(to: first)
            HeldPointer.hold(at: CGPoint(x: 430, y: 420), in: window)
            defer { HeldPointer.release() }
            // Into the text under the fingers, then back to the fitted width.
            for _ in 0..<2 {
                let before = pdf.scaleFactor
                scroll.smartMagnify(with: DoubleTap(in: window, at: CGPoint(x: 430, y: 420)))
                var last = before, still = 0
                for _ in 0..<300 where still < 5 {
                    try await Task.sleep(for: .milliseconds(20))
                    still = pdf.scaleFactor == last && last != before ? still + 1 : 0
                    last = pdf.scaleFactor
                }
                try #require(still == 5)
                let rest = ReaderFocusChrome.pageInset(atScale: pdf.scaleFactor)
                #expect(abs(scroll.contentInsets.top - rest) < 0.5, "At \(pdf.scaleFactor) the room is \(scroll.contentInsets.top), not \(rest)")
                let top = pdf.bounds.height - pdf.convert(first.bounds(for: .cropBox), from: first).maxY
                #expect(top < rest + 1, "The first page's edge is \(top)pt down; its rest is \(rest)")
            }
        }
    }

    @Test func onlyAScrollShowsTheScrollBar() async throws {
        try await withReader(landscape: false, scale: 1.5) { pdf, scroll, window in
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            scroll.scrollerStyle = .overlay
            @MainActor func strength() throws -> CGFloat {
                try #require(scroll.verticalScroller?.value(forKey: "overlayScrollerKnobAlpha") as? CGFloat)
            }
            @MainActor func fingers(_ phase: NSEvent.Phase, moved: Int32 = 0) throws {
                let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: moved, wheel2: 0, wheel3: 0))
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase == .mayBegin ? 128 : phase == .began ? 1 : phase == .changed ? 2 : 4)
                // The reader hears it as NSApp does, on its way to the scroll view.
                pdf.scrollBar?.hear(phase)
                scroll.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
            }
            for _ in 0..<100 where try strength() > 0 { try await Task.sleep(for: .milliseconds(20)) }
            try #require(try strength() == 0)
            HeldPointer.hold(at: CGPoint(x: 400, y: 300), in: window)
            defer { HeldPointer.release() }

            // Two fingers come to rest, then pinch.
            var shown: [CGFloat] = []
            try fingers(.mayBegin)
            shown.append(try strength())
            scroll.magnify(with: PinchEvent(0, .began))
            for step in Self.noisy(1, 12) + Self.noisy(-1, 12) {
                scroll.magnify(with: PinchEvent(step, .changed))
                shown.append(try strength())
            }
            try await ended(scroll) { scroll.magnify(with: PinchEvent(0, .ended)) }
            shown.append(try strength())
            // Nobody zooms again in the same pass of the run loop that ends the pinch.
            try await Task.sleep(for: .milliseconds(20))
            shown.append(try strength())
            pdf.zoomIn(nil)
            shown.append(try strength())
            #expect(shown.allSatisfy { $0 == 0 }, "The scroll bar showed while zooming: \(shown)")

            try fingers(.began, moved: -4)
            try fingers(.changed, moved: -20)
            for _ in 0..<50 where try strength() == 0 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(try strength() > 0, "Scrolling after a zoom does not show the scroll bar")
            try fingers(.ended)

            // Scroll bars set to always show stay as they are.
            scroll.scrollerStyle = .legacy
            pdf.zoomOut(nil)
            #expect(pdf.scrollBar?.isHidden == false)
        }
    }

    /// Fingers that rest without moving ask for the scroll bar, and a zoom with no end of its own lets go of it.
    @Test(.timeLimit(.minutes(1))) func theScrollBarComesBackAfterARestOrAZoom() async throws {
        try await withReader(landscape: false, scale: 1.5) { pdf, scroll, window in
            window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            scroll.scrollerStyle = .overlay
            let bar = try #require(pdf.scrollBar)
            bar.restDelay = .milliseconds(10)
            bar.zoomDelay = .milliseconds(10)
            @MainActor func strength() -> CGFloat { scroll.verticalScroller?.value(forKey: "overlayScrollerKnobAlpha") as? CGFloat ?? 0 }
            while strength() > 0 || bar.isHidden { try await Task.sleep(for: .milliseconds(10)) }

            pdf.zoomIn(nil)
            #expect(bar.isHidden)
            while bar.isHidden { try await Task.sleep(for: .milliseconds(5)) }

            bar.hear(.mayBegin)
            #expect(bar.isHidden && strength() == 0)
            while bar.isHidden || strength() == 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// Drawing the pages under focus mode's title again took longer than a frame at every step.
    @Test func zoomingAndScrollingLeaveTheTitleFadeToTheWindowServer() async throws {
        try await withReader(landscape: false, scale: 1.6) { pdf, scroll, window in
            pdf.titleFadeHeight = ReaderFocusChrome.titleFadeDepth
            pdf.go(to: PDFDestination(page: try #require(pdf.document?.page(at: 2)), at: CGPoint(x: 0, y: 400)))
            let fade = try #require(pdf.titleFade)
            try #require(fade.strength == 1 && !fade.isHidden)
            HeldPointer.hold(at: CGPoint(x: 400, y: 300), in: window)
            defer { HeldPointer.release() }
            window.displayIfNeeded()
            let drawn = fade.drawCount
            scroll.magnify(with: PinchEvent(0, .began))
            for step in Self.noisy(1, 10) {
                scroll.magnify(with: PinchEvent(step, .changed))
                window.displayIfNeeded()
            }
            try await ended(scroll) { scroll.magnify(with: PinchEvent(0, .ended)) }
            for _ in 0..<10 {
                scroll.contentView.scroll(to: CGPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY + 9))
                scroll.reflectScrolledClipView(scroll.contentView)
                window.displayIfNeeded()
            }
            #expect(fade.drawCount == drawn)
        }
    }

    /// Marks are placed by one transform a page instead of asking PDFKit about each.
    @Test(arguments: [0, 90, 270])
    func marksSitWherePDFKitPutsThem(rotation: Int) async throws {
        try await withReader(landscape: false, scale: 1.37) { pdf, _, _ in
            let page = try #require(pdf.document?.page(at: 1))
            page.rotation = rotation
            pdf.layoutDocumentView()
            pdf.go(to: page)
            let mark = CGRect(x: 48, y: 317, width: 211, height: 12), place = mark.applying(pdf.transform(from: page))
            let theirs = pdf.convert(mark, from: page).standardized
            #expect(abs(place.minX - theirs.minX) < 0.05 && abs(place.maxX - theirs.maxX) < 0.05
                && abs(place.minY - theirs.minY) < 0.05 && abs(place.maxY - theirs.maxY) < 0.05, "\(place) for \(theirs)")
        }
    }

    /// A reader as focus mode sets it up, in a window of its own. No scale fits the page to the width.
    private func withReader(landscape: Bool, pages: Int = 6, scale: CGFloat?, _ body: (LaerPDFView, NSScrollView, NSWindow) async throws -> Void) async throws {
        let frame = CGRect(x: 0, y: 0, width: 900, height: 720)
        let controller = PDFController(fileId: "pinch-\(UUID())"), pdf = controller.view
        pdf.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pdf
        defer { window.contentView = nil }
        let url = try writeFindFixturePDF(pages: pages, landscape: landscape)
        defer { try? FileManager.default.removeItem(at: url) }
        await controller.load(url)
        pdf.pageBreakMargins = NSEdgeInsets(top: 0, left: 0, bottom: ReaderFocusChrome.pageBreakMargin, right: 0)
        pdf.layoutDocumentView()
        if let scale { pdf.scaleFactor = scale }
        pdf.topInsetAtScale = ReaderFocusChrome.pageInset(atScale:)
        pdf.topContentInset = ReaderFocusChrome.pageInset(atScale: pdf.scaleFactor)
        pdf.layoutSubtreeIfNeeded()
        try await body(pdf, try #require(pdf.documentScrollView), window)
    }

    /// Runs what ends a zoom, and waits for AppKit to say it is over.
    private func ended(_ scroll: NSScrollView, _ end: () -> Void) async throws {
        var isOver = false
        let observer = NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll, queue: nil) { _ in
            MainActor.assumeIsolated { isOver = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        end()
        for _ in 0..<300 where !isOver { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isOver)
    }
}

/// Two fingers tapped twice on the trackpad.
private final class DoubleTap: NSEvent {
    private weak var target: NSWindow?
    private let place: CGPoint
    init(in window: NSWindow, at place: CGPoint) {
        target = window
        self.place = place
        super.init()
    }
    required init?(coder: NSCoder) { nil }
    override var type: NSEvent.EventType { .smartMagnify }
    override var window: NSWindow? { target }
    override var locationInWindow: NSPoint { place }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

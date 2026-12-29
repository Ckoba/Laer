import AppKit
import SwiftUI
import Testing
@testable import Laer

/// Hiding the sidebar and entering focus mode lay the PDF out once and then only move the picture of it.
@MainActor
@Suite(.serialized) struct SidebarFocusSlideTests {
    private static let sidebar = "showsSidebar"

    @Test func aSlideLaysTheReaderOutOnceAndMovesItInstead() async throws {
        try await withReader { model, preferences, reader in
            @MainActor func measure(_ name: String, slides: Bool = true, _ change: @MainActor () -> Void) async throws {
                let start = reader.place
                let size = reader.pdf.frame.size
                let watch = SizeWatch(reader.pdf)
                change()
                reader.host.layoutSubtreeIfNeeded()
                try #require(reader.pdf.frame.size != size, "\(name) did not change the layout")
                let end = reader.rest(focused: model.reader.isFocused)
                try #require(abs(end - start) > 40)
                // The new layout is in place, so only a slide can still draw the page where it was.
                var path = [reader.place]
                #expect(abs(path[0] - (slides ? start : end)) <= (slides ? Reader.startSlack : 0.5),
                        "\(name) first drew the page at \(path[0]), going from \(start) to \(end)")
                // Two samples on the spot: a page passing through it is somewhere else by the second.
                await waitUntil {
                    path.append(reader.place)
                    return path.suffix(2).allSatisfy { abs($0 - end) < 0.05 }
                }
                watch.stop()
                #expect(path.suffix(2).allSatisfy { abs($0 - end) < 0.05 }, "\(name) ended at \(path.suffix(2)), not \(end)")
                let direction: CGFloat = end > start ? 1 : -1
                #expect(zip(path, path.dropFirst()).allSatisfy { ($1 - $0) * direction >= -0.1 },
                        "\(name) turned back: \(path)")
                #expect(watch.sizes <= 2, "\(name) resized the document \(watch.sizes) times")
            }
            for _ in 0..<3 {
                try await measure("sidebar hide") { preferences.set(false, forKey: Self.sidebar) }
                try await measure("sidebar show") { preferences.set(true, forKey: Self.sidebar) }
                try await measure("focus slide in") { model.reader.setFocused(true, slides: true) }
                try await measure("focus out", slides: false) { model.reader.setFocused(false) }
            }
        }
    }

    /// A slide draws its largest offset in the first layout after the change, so that layout shows whether one began.
    @Test func aSidebarChangeInFocusModeLeavesThePageInPlace() async throws {
        try await withReader { model, preferences, reader in
            @MainActor func expectAtRest(_ name: String) {
                reader.host.layoutSubtreeIfNeeded()
                let rest = reader.rest(focused: model.reader.isFocused)
                #expect(abs(reader.place - rest) < 0.5, "\(name) drew the page at \(reader.place), not \(rest)")
            }
            let besideSidebar = reader.pdf.frame.width
            model.reader.setFocused(true)
            expectAtRest("focus")
            // Under 820 pt the sidebar follows a preference of its own, which starts collapsed.
            for width in [800, 1180] {
                reader.host.window?.setContentSize(CGSize(width: width, height: 760))
                expectAtRest("resize to \(width)")
                #expect(reader.pdf.frame.width == CGFloat(width))
            }
            preferences.set(false, forKey: Self.sidebar)
            expectAtRest("sidebar hide")
            // The sidebar did change, and leaving shows it so without a slide.
            model.reader.setFocused(false)
            expectAtRest("focus out")
            #expect(reader.pdf.frame.width > besideSidebar)

            // Focus mode snaps in while the sidebar is still opening.
            preferences.set(true, forKey: Self.sidebar)
            reader.host.layoutSubtreeIfNeeded()
            try #require(abs(reader.place - reader.rest(focused: false)) > 1)
            model.reader.setFocused(true)
            expectAtRest("focus during a sidebar slide")
        }
    }

    /// The button's shortcut went on running the action the button was first drawn with: it hid the sidebar and never
    /// brought it back. The window is then narrowed, where each screen has a choice of its own, and Home left for Messages.
    @Test func theSidebarShortcutWorksBothWaysOnEveryScreen() async throws {
        try await withReader { model, _, reader in
            let window = try #require(reader.host.window)
            @MainActor func label() -> String? {
                reader.host.layoutSubtreeIfNeeded()
                return AccessibilityTree.identified("topbar.sidebar", in: reader.host)
                    .flatMap { AccessibilityTree.label(of: $0) }
            }
            @MainActor func press() throws {
                let event = try NSEvent.key("\u{13}", 1, [.control, .command], base: "s", in: window)
                #expect(window.performKeyEquivalent(with: event))
            }
            @MainActor func expectToggles(_ place: String, from first: String, to second: String) async throws {
                await waitUntil { label() == first }
                try #require(label() == first, "\(place) starts with \(label() ?? "no button")")
                for (index, expected) in [second, first, second, first].enumerated() {
                    try press()
                    await waitUntil(timeout: .seconds(1)) { label() == expected }
                    #expect(label() == expected, "\(place), press \(index + 1)")
                }
            }
            try await expectToggles("wide Home", from: "Hide sidebar", to: "Show sidebar")
            window.setContentSize(CGSize(width: 800, height: 760))
            try await expectToggles("narrow Home", from: "Show sidebar", to: "Hide sidebar")
            model.navigation.show(.messages)
            try await expectToggles("narrow Messages", from: "Show sidebar", to: "Hide sidebar")
            window.setContentSize(CGSize(width: 1180, height: 760))
            try await expectToggles("wide Messages", from: "Hide sidebar", to: "Show sidebar")
        }
    }

    /// A press on a file tab moved the whole window when the pointer moved. The title bar beside the tabs still moves it.
    @Test func onlyEmptyTitleBarSpaceMovesTheWindow() async throws {
        try await withReader { model, _, reader in
            for name in ["file-7", "file-6", "file-5", "file-4", "file-3"] {
                model.reader.closeTab(try #require(model.reader.tabs.first { $0.id == name }))
            }
            await reader.settle()
            let window = try #require(reader.host.window)
            @MainActor func frame(_ label: String) throws -> CGRect {
                let element = try #require(AccessibilityTree.first(in: reader.host) {
                    $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0) == label
                }, "\(label)")
                return window.convertFromScreen(try #require(element.accessibilityFrame?()))
            }
            @MainActor func hit(_ point: CGPoint) throws -> NSView {
                try #require(reader.host.hitTest(reader.host.superview?.convert(point, from: nil) ?? point))
            }
            for tab in ["File 0.pdf", "File 1.pdf", "File 2.pdf"] {
                let place = try frame(tab)
                for x in [place.minX + 2, place.midX, place.maxX - 12] {
                    let view = try hit(CGPoint(x: x, y: place.midY))
                    #expect(!view.mouseDownCanMoveWindow && !(view is TitleBarArea.AreaView), "\(tab) at \(x): \(type(of: view))")
                }
            }
            let add = try frame("New tab"), refresh = try frame("Refresh")
            try #require(refresh.minX - add.maxX > 20)
            #expect(try hit(CGPoint(x: (add.maxX + refresh.minX) / 2, y: add.midY)) is TitleBarArea.AreaView)

            // macOS asks the window, not the view, when a drag starts in the title bar.
            let strip = try #require(reader.host.views(TitleBarScrollingTabs.TabScrollView.self).first)
            @MainActor func pointer(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
            }
            #expect(window.isMovable)
            strip.mouseEntered(with: try pointer(.mouseEntered))
            #expect(!window.isMovable, "a drag that starts on a tab moves the window")
            strip.mouseExited(with: try pointer(.mouseExited))
            #expect(window.isMovable)

            // The tabs still take their clicks.
            @MainActor func click(_ point: CGPoint) throws {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(try NSEvent.mouse(type, at: point, in: window))
                }
            }
            let first = try frame("File 0.pdf")
            try click(CGPoint(x: first.minX + 20, y: first.midY))
            // The tab in front shows its ×.
            await waitUntil {
                reader.host.layoutSubtreeIfNeeded()
                return AccessibilityTree.first(in: reader.host) { AccessibilityTree.label(of: $0) == "Close File 0.pdf" } != nil
            }
            #expect(model.reader.item?.id == "file-0")
            let close = try frame("Close File 0.pdf")
            try click(CGPoint(x: close.midX, y: close.midY))
            await waitUntil { model.reader.tabs.count == 2 }
            #expect(model.reader.tabs.map(\.id) == ["file-1", "file-2"])
        }
    }

    /// Both changes open the sidebar, which would move the slide's start further off: the page would turn back.
    @Test func aSidebarChangeDuringTheFocusSlideLeavesItOnItsWay() async throws {
        try await withReader { model, preferences, reader in
            @MainActor func resize(_ width: CGFloat) {
                reader.host.window?.setContentSize(CGSize(width: width, height: 760))
            }
            /// How far the page is drawn from its place in the full window.
            @MainActor func focusOffset() -> CGFloat {
                reader.host.layoutSubtreeIfNeeded()
                return reader.place - reader.rest(focused: true)
            }
            model.reader.isFull = true
            await reader.settle()
            let besideSidebar = reader.pdf.frame.width

            @MainActor func measure(
                _ name: String, collapse: @MainActor () -> Void, expand: @MainActor () -> Void
            ) async throws {
                collapse()
                await reader.settle()
                try #require(reader.pdf.frame.width != besideSidebar)
                model.reader.setFocused(true, slides: true)
                var path = [focusOffset()]
                try #require(path[0] > 10, "\(name): focus mode did not slide")
                expand()
                await waitUntil {
                    path.append(focusOffset())
                    return path.suffix(2).allSatisfy { abs($0) < 0.05 }
                }
                #expect(path.suffix(2).allSatisfy { abs($0) < 0.05 }, "\(name) ended \(path.suffix(2)) off")
                #expect(zip(path, path.dropFirst()).allSatisfy { $1 <= $0 + 0.1 }, "\(name) turned back: \(path)")

                // Leaving shows the changed sidebar at once, and the next slide starts beside it.
                model.reader.setFocused(false)
                reader.host.layoutSubtreeIfNeeded()
                let rest = reader.rest(focused: false)
                #expect(abs(reader.place - rest) < 0.5, "\(name): left to \(reader.place), not \(rest)")
                #expect(reader.pdf.frame.width == besideSidebar)
                model.reader.setFocused(true, slides: true)
                reader.host.layoutSubtreeIfNeeded()
                #expect(abs(reader.place - rest) <= Reader.startSlack, "\(name): next slide began at \(reader.place), not \(rest)")
                model.reader.setFocused(false)
            }
            try await measure("sidebar show") { preferences.set(false, forKey: Self.sidebar) } expand: {
                preferences.set(true, forKey: Self.sidebar)
            }
            // Under 820 pt the sidebar is collapsed by a preference of its own.
            try await measure("resize") { resize(800) } expand: { resize(1180) }
        }
    }

    /// Dragging fixes the reader's share of the split. The page must
    /// still finish the slide it is on instead of jumping to its end.
    @Test(arguments: [true, false]) func grabbingTheDividerDuringASidebarSlideKeepsThePageOnItsWay(opens: Bool) async throws {
        try await withReader { model, preferences, reader in
            @MainActor func offset() -> CGFloat {
                reader.host.layoutSubtreeIfNeeded()
                return abs(reader.place - reader.rest(focused: false))
            }
            preferences.set(!opens, forKey: Self.sidebar)
            await reader.settle()
            preferences.set(opens, forKey: Self.sidebar)
            let start = offset()
            try #require(start > 40)
            // What the divider's first change does.
            let panel = reader.pdf.frame.width + Space.s12 * 2
            model.reader.share = (panel - 1) / reader.split(beside: opens)
            let grabbed = offset()
            #expect(grabbed > 1, "The page went from \(start) to \(grabbed) off its place")
            var path = [grabbed]
            await waitUntil {
                path.append(offset())
                return path.suffix(2).allSatisfy { $0 < 0.05 }
            }
            #expect(path.suffix(2).allSatisfy { $0 < 0.05 }, "The slide ended \(path.suffix(2)) off")
            #expect(zip(path, path.dropFirst()).allSatisfy { $1 <= $0 + 0.1 }, "The page turned back: \(path)")
        }
    }

    /// The file tabs start where the reader does. With the divider grabbed during a slide and the sidebar turned back, they
    /// jumped to where the reader would have been without the grab.
    @Test(arguments: [true, false]) func theFileTabsStayWithTheReaderAsTheSidebarTurnsBack(opens: Bool) async throws {
        try await withReader { model, preferences, reader in
            // How far the tabs are drawn from the reader's edge. The page is centred, so it goes half as far as the edge.
            @MainActor func gap() throws -> CGFloat {
                reader.host.layoutSubtreeIfNeeded()
                let tabs = try #require(reader.first(TitleBarScrollingTabs.TabScrollView.self) { _ in true })
                let page = reader.place - reader.rest(focused: false)
                let edge = reader.host.bounds.maxX - Size.frameEdge - (reader.pdf.frame.width + Space.s12 * 2) + 2 * page
                return tabs.convert(tabs.bounds, to: nil).minX - edge
            }
            preferences.set(!opens, forKey: Self.sidebar)
            await reader.settle()
            let rest = try gap()
            preferences.set(opens, forKey: Self.sidebar)
            var gaps = [try gap()]
            try #require(abs(reader.place - reader.rest(focused: false)) > 40)
            // What the divider's first change does.
            model.reader.share = (reader.pdf.frame.width + Space.s12 * 2 - 1) / reader.split(beside: opens)
            gaps.append(try gap())
            preferences.set(!opens, forKey: Self.sidebar)
            gaps.append(try gap())
            for _ in 0..<4 { try await Task.sleep(for: .milliseconds(10)); gaps.append(try gap()) }
            await reader.settle()
            gaps.append(try gap())
            #expect(gaps.allSatisfy { abs($0 - rest) < 1.5 }, "the tabs were \(gaps) from the reader's edge, \(rest) at rest")
        }
    }

    @MainActor @Observable final class Frame {
        var layout: ReaderSweepLayout
        var slide: SidebarSlide
        init(_ layout: ReaderSweepLayout, _ slide: SidebarSlide) { (self.layout, self.slide) = (layout, slide) }
    }

    private struct FrameHost: View {
        let frame: Frame
        var body: some View {
            SidebarSplit(width: frame.layout.sidebarWidth, expandedWidth: 220, sweep: frame.layout, slide: frame.slide,
                         focus: ReaderFocusSlide(), fill: .white) {
                Color.clear
            } panel: { layout in
                ViewerSplit(sweep: layout, slide: frame.slide) { Color.clear }
            }
        }
    }

    /// The sidebar turned back part of the way, with the divider grabbed or not. A dragged reader keeps its
    /// share, and its page goes on from where it is drawn. The slide is held at one frame.
    @Test(arguments: [true, false], [true, false])
    func thePageStaysWhereItIsDrawnAsTheSidebarTurnsBack(opens: Bool, grabsDivider: Bool) async throws {
        let widths: ClosedRange<CGFloat> = 56...220
        func layout(_ isExpanded: Bool, share: CGFloat? = nil) -> ReaderSweepLayout {
            ReaderSweepLayout(windowWidth: 1180 - Size.frameEdge, sidebarWidth: isExpanded ? widths.upperBound : widths.lowerBound,
                              preferredReaderShare: share, progress: 0)
        }
        let rest = SidebarChange.following(nil, isExpanded: !opens, resting: layout(!opens), widths: widths)
        let change = SidebarChange.following(rest, isExpanded: opens, resting: layout(opens), widths: widths)
        func held(_ change: SidebarChange, at place: CGFloat) -> SidebarSlide {
            var slide = change.slide(widths: widths)
            slide.sample = opens ? 0.3 : 0.7
            slide.readerSample = place
            return slide
        }
        let place = rest.readerPlace + 0.3 * (change.readerPlace - rest.readerPlace)
        let frame = Frame(layout(opens), held(change, at: place))
        try await withReader(showing: { FrameHost(frame: frame) }) { _, _, reader in
            reader.host.layoutSubtreeIfNeeded()
            let drawn = reader.place
            try #require(abs(drawn - reader.rest(focused: false)) > 20)
            let share = grabsDivider ? layout(opens).readerWidth / (1180 - Size.frameEdge - layout(opens).sidebarWidth) : nil
            frame.layout = layout(opens, share: share)
            reader.host.layoutSubtreeIfNeeded()
            #expect(abs(reader.place - drawn) < 0.5, "Grabbing the divider took the page from \(drawn) to \(reader.place)")

            let back = SidebarChange.following(change, isExpanded: !opens, resting: layout(!opens, share: share), widths: widths)
            frame.layout = back.layout
            frame.slide = held(back, at: place)
            reader.host.layoutSubtreeIfNeeded()
            #expect(abs(reader.place - drawn) < 0.5, "Turning back took the page from \(drawn) to \(reader.place)")

            frame.slide = back.slide(widths: widths)
            await reader.settle()
            #expect(abs(reader.place - reader.rest(focused: false)) < 0.05, "The page came to rest at \(reader.place)")
        }
    }

    /// The page's view reaches further down while the sidebar closes. That must not move the end of the document.
    @Test func scrollingToTheEndWhileTheSidebarClosesReachesTheEnd() async throws {
        try await withReader { _, preferences, reader in
            let height = reader.pdf.frame.height
            preferences.set(false, forKey: Self.sidebar)
            reader.host.layoutSubtreeIfNeeded()
            try #require(reader.pdf.frame.height > height + 1, "The page's view did not reach further down")
            let clip = try #require(reader.pdf.documentScrollView?.contentView)
            let document = try #require(reader.pdf.documentView)
            @MainActor func scrollToEnd() -> CGFloat {
                let end = document.isFlipped ? document.frame.maxY : -document.frame.height
                clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: CGPoint(x: clip.bounds.minX, y: end), size: clip.bounds.size)).origin)
                reader.pdf.documentScrollView?.reflectScrolledClipView(clip)
                return clip.bounds.minY
            }
            _ = scrollToEnd()
            await waitUntil { abs(reader.pdf.frame.height - height) < 0.5 }
            try #require(abs(reader.pdf.frame.height - height) < 0.5)
            let place = clip.bounds.minY
            let end = scrollToEnd()
            #expect(abs(place - end) < 1, "The page rested at \(place), not at its end \(end)")

            // Anywhere else the pages stay where they were as the view gets its own height back.
            preferences.set(true, forKey: Self.sidebar)
            await reader.settle()
            preferences.set(false, forKey: Self.sidebar)
            reader.host.layoutSubtreeIfNeeded()
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: end / 2))
            reader.pdf.documentScrollView?.reflectScrolledClipView(clip)
            let middle = clip.bounds.minY
            await waitUntil { abs(reader.pdf.frame.height - height) < 0.5 }
            #expect(abs(clip.bounds.minY - middle) < 0.5, "The page went from \(middle) to \(clip.bounds.minY)")
        }
    }

    /// Everything at the window's right side belongs to that edge: the sidebar moves only the reader's leading edge.
    @Test func theReadersRightSideStaysStillWhileTheSidebarSlides() async throws {
        try await withReader { _, preferences, reader in
            let strip = try #require(reader.first(NSScrollView.self) { $0.className.contains("TabScrollView") })
            @MainActor func drawn(_ view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }
            for opens in [false, true] {
                let oldPage = reader.drawn, oldTabs = drawn(strip)
                preferences.set(opens, forKey: Self.sidebar)
                reader.host.layoutSubtreeIfNeeded()
                // Its first frame looks like the last one before it.
                #expect(abs(reader.drawn.width - oldPage.width) < 1.5, "Opening \(opens): the page changed size at once")
                #expect(abs(reader.drawn.minX - oldPage.minX) < 1.5, "Opening \(opens): the page jumped")
                #expect(abs(drawn(strip).minX - oldTabs.minX) < 1.5, "Opening \(opens): the tabs jumped")
                #expect(reader.drawn.minY < oldPage.minY + 1.5, "Opening \(opens): the page ended above the reader's bottom edge")
                var pageEdges: [CGFloat] = [], tabEdges: [CGFloat] = []
                await waitUntil {
                    pageEdges.append(reader.drawn.maxX)
                    tabEdges.append(drawn(strip).maxX)
                    return abs(reader.place - reader.rest(focused: false)) < 0.05
                }
                #expect(pageEdges.allSatisfy { abs($0 - oldPage.maxX) < 0.5 }, "Opening \(opens): \(pageEdges)")
                #expect(tabEdges.allSatisfy { abs($0 - oldTabs.maxX) < 0.5 }, "Opening \(opens): \(tabEdges)")
                await waitUntil { abs(reader.drawn.minY - oldPage.minY) < 0.5 }
                #expect(abs(reader.drawn.minY - oldPage.minY) < 0.5, "Opening \(opens): the page kept its extra height")
            }
        }
    }

    @MainActor @Observable final class WidthFrame {
        var slide = SidebarSlide(panelTravel: 164, sample: 0)
        @ObservationIgnored var widths: [CGFloat] = []
    }

    /// Apart from its host, whose body runs for every sample: a reader made again there counted as changed, or not, by chance.
    private struct WidthPage: View {
        let frame: WidthFrame
        var body: some View {
            GeometryReader { proxy in
                let _ = frame.widths.append(proxy.size.width)
                Color.clear
            }
        }
    }

    private struct WidthHost: View {
        let frame: WidthFrame
        let scale: CGFloat
        var body: some View {
            WidthPage(frame: frame)
                .detailWidthSlide(frame.slide, width: 500, travel: -164)
                .environment(\.displayScale, scale)
        }
    }

    /// The end of the slide took about as many samples as its way, and the page was laid out again for each, though none
    /// moved its edge by a pixel. On an ordinary screen and a Retina one, whichever this Mac has.
    @Test(arguments: [1, 2] as [CGFloat]) func thePageIsNotLaidOutAgainForLessThanAPixel(scale: CGFloat) throws {
        let frame = WidthFrame()
        let host = NSHostingView(rootView: WidthHost(frame: frame, scale: scale))
        let window = unshownWindow(host, 700, 100, .borderless)
        defer { window.contentView = nil; window.close() }
        @MainActor func widths(at samples: [CGFloat]) -> [CGFloat] {
            frame.widths = []
            for sample in samples {
                frame.slide.sample = sample
                host.layoutSubtreeIfNeeded()
            }
            return frame.widths
        }
        // On the way it is as wide as the room between the edges, to the nearest pixel.
        for sample: CGFloat in [0.25, 0.5, 0.75] {
            let width = try #require(widths(at: [sample]).last)
            #expect(abs(width - (500 + 164 * (1 - sample))) <= 0.5 / scale + 0.001, "at \(sample) the page was \(width) wide")
        }
        // The last sample that is still a pixel out, so that the page has its settled width to go to.
        #expect(widths(at: [1 - 0.75 / scale / 164]).last == 500 + 1 / scale)
        let tail = widths(at: (1...20).map { 1 - 0.0004 / CGFloat($0) } + [1])
        #expect(Set(tail) == [500], "the page was laid out at \(tail)")
        #expect(tail.count <= 2, "the page was laid out \(tail.count) times at its settled width")
    }

    /// Sample both directions at the same visible widths, including frames near either end.
    private func splitImage(
        opening: Bool, sample: CGFloat, @ViewBuilder sidebar: () -> some View
    ) throws -> NSBitmapImageRep {
        let compact: CGFloat = 56
        let expanded: CGFloat = 220
        let slot = opening ? expanded : compact
        let sweep = ReaderSweepLayout(windowWidth: 600, sidebarWidth: slot, preferredReaderShare: 320 / (600 - slot), progress: 0)
        let slide = SidebarSlide(isExpanded: opening, panelTravel: expanded - compact, sample: sample)
        let column = sidebar()
        let split = SidebarSplit(width: slot, expandedWidth: expanded, sweep: sweep, slide: slide,
                                 focus: ReaderFocusSlide(), fill: .white) {
            column
        } panel: { _ in
            Color.white
        }
        .frame(width: 600 + Size.frameEdge, height: 100 + Size.frameEdge)
        let image = try #require(ImageRenderer(content: split).cgImage)
        return NSBitmapImageRep(cgImage: image)
    }

    @Test func sidebarSlideKeepsBothRightCornersAndTheWindowGutterStill() throws {
        func edge(_ opening: Bool, _ sample: CGFloat) throws -> [CGFloat] {
            let pixels = try splitImage(opening: opening, sample: sample) { Color.clear }
            return try [1, 50, 98].flatMap { y in
                try (580..<608).map { x in try #require(pixels.colorAt(x: x, y: y)).alphaComponent }
            }
        }
        let resting = try edge(false, 0)
        for opening in [true, false] {
            for sample: CGFloat in [0.1, 0.5, 0.9] {
                let frame = try edge(opening, sample)
                #expect(frame == resting, "Opening \(opening), expansion \(sample)")
            }
        }
    }

    /// The course's head takes a wider arrangement as the sidebar closes. Its new controls slide as well.
    @Test func aControlPutInAsTheSlideStartsStillFollowsTheTrailingEdge() async throws {
        let state = HeadState()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 100), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.02
        let host = NSHostingView(rootView: HeadFixture(state: state))
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        @MainActor func edge(_ name: String) -> CGFloat? {
            @MainActor func find(_ view: NSView) -> NSView? {
                view.identifier?.rawValue == name ? view : view.subviews.lazy.compactMap(find).first
            }
            return find(host).map { $0.convert($0.bounds, to: nil).maxX }
        }
        host.layoutSubtreeIfNeeded()
        #expect(edge("narrow") == 200)
        state.isExpanded = false
        await waitUntil { edge("wide") != nil }
        let first = try #require(edge("wide"))
        #expect(first < 290, "The new control began at \(first), its settled place")
        var path = [first]
        await waitUntil {
            edge("wide").map { path.append($0) }
            return path.last.map { abs($0 - 300) < 0.05 } ?? false
        }
        #expect(zip(path, path.dropFirst()).allSatisfy { $1 >= $0 - 0.05 }, "The control turned back: \(path)")
        #expect(edge("wide").map { abs($0 - 300) < 0.05 } == true)
    }

    @MainActor @Observable final class HeadState { var isExpanded = true }

    private struct HeadFixture: View {
        let state: HeadState
        var body: some View {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if state.isExpanded { Marker(name: "narrow").frame(width: 20, height: 20) }
                else { Marker(name: "wide").frame(width: 20, height: 20) }
            }
            .detailWidthSlide(SidebarSlide(isExpanded: state.isExpanded), width: state.isExpanded ? 200 : 300, travel: -100)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private struct Marker: NSViewRepresentable {
        let name: String
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = NSUserInterfaceItemIdentifier(name)
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    @Test func sidebarClipsOpaqueLabelsInsideTheMovingRow() throws {
        for opening in [true, false] {
            for sample: CGFloat in [0.1, 0.5, 0.9] {
                let pixels = try splitImage(opening: opening, sample: sample) {
                    SidebarRowLabel(showsLabel: opening) { Color.clear } label: { Color.white.frame(width: 180) }
                        .padding(.horizontal, Space.s16)
                        .frame(maxHeight: .infinity)
                }
                let boundary = Int((56 + sample * 164).rounded())
                let inset = try #require(pixels.colorAt(x: boundary - 8, y: 50))
                #expect(inset.alphaComponent == 0)
                let label = try #require(pixels.colorAt(x: boundary - 19, y: 50))
                #expect(label.alphaComponent == 1)
            }
        }
    }

    /// The drawn page keeps moving between two readings, so this one compares the offsets at one fixed sample.
    @Test func aSidebarSlideUnderWayGoesOnBeneathFocusModeOnlyWhenThatSlidesToo() {
        let slide = SidebarSlide(isExpanded: false, panelTravel: 160, readerTravel: 100)
        func offsets(_ slide: SidebarSlide) -> [CGFloat] {
            [slide.panelTravel, slide.readerTravel].map {
                RenderSlide(progress: 0.5, target: slide.progress, travel: $0).offset
            }
        }
        #expect(offsets(slide) == [80, 50])
        #expect(offsets(slide.during(ReaderFocusSlide(isFocused: true, slides: true))) == [80, 50])
        #expect(offsets(slide.during(ReaderFocusSlide(isFocused: true))) == [0, 0])
    }

    /// The open document in its window.
    @MainActor private struct Reader {
        /// Focus mode's slide starts from the middle of the whole window, the panel ends at the frame's edge.
        static let startSlack = Size.frameEdge / 2 + 0.5

        let host: NSView
        let pdf: LaerPDFView

        func first<V: NSView>(_ type: V.Type, where matches: @escaping (V) -> Bool) -> V? {
            func search(_ view: NSView) -> V? {
                if let view = view as? V, matches(view) { return view }
                return view.subviews.lazy.compactMap(search).first
            }
            return search(host)
        }

        /// The middle of the page as drawn now.
        var place: CGFloat { drawn.midX }

        /// Where the page's view is drawn in the window, with the scale of its picture.
        var drawn: CGRect {
            guard let container = pdf.superview, let layer = container.layer else { return pdf.convert(pdf.bounds, to: nil) }
            let anchor = CGPoint(x: container.bounds.width * layer.anchorPoint.x, y: container.bounds.height * layer.anchorPoint.y)
            let picture = pdf.frame.offsetBy(dx: -anchor.x, dy: -anchor.y)
                .applying(CATransform3DGetAffineTransform(layer.sublayerTransform))
                .offsetBy(dx: anchor.x, dy: anchor.y)
            return container.convert(picture, to: nil)
        }

        /// The window less the sidebar, open or not (56 pt: with its symbols alone).
        func split(beside isOpen: Bool) -> CGFloat { host.bounds.width - Size.frameEdge - (isOpen ? Size.sidebar : 56) }

        /// Where the current layout puts it once nothing slides.
        func rest(focused: Bool) -> CGFloat {
            focused ? host.bounds.midX : host.bounds.maxX - Size.frameEdge - Space.s12 - pdf.frame.width / 2
        }

        /// Waits for the page to rest beside the sidebar.
        func settle() async {
            host.layoutSubtreeIfNeeded()
            await waitUntil { abs(place - rest(focused: false)) < 0.05 }
        }
    }

    private func withReader(_ body: @MainActor (AppModel, UserDefaults, Reader) async throws -> Void) async throws {
        try await withReader(showing: { MainView() }, body)
    }

    private func withReader(
        showing content: @MainActor () -> some View, _ body: @MainActor (AppModel, UserDefaults, Reader) async throws -> Void
    ) async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF(pages: 6)
            defer { try? FileManager.default.removeItem(at: url) }
            let (preferences, suite) = try makeTestDefaults("LaerReaderSlide")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: Self.sidebar)
            preferences.set(220.0, forKey: "sidebarWidth")
            for index in 0..<8 {
                model.reader.item = ViewerItem(id: "file-\(index)", title: "File \(index).pdf", fileURL: url)
            }
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
            let host = NSHostingView(rootView: content().environment(model).environment(model.navigation).environment(Updater())
                .defaultAppStorage(preferences))
            window.contentView = host
            window.orderBack(nil)
            defer { window.contentView = nil; window.close() }
            @MainActor func shown() -> LaerPDFView? {
                host.views(LaerPDFView.self).first { $0.document?.pageCount == 6 && !$0.isHiddenOrHasHiddenAncestor }
            }
            await waitUntil { shown() != nil }
            let reader = Reader(host: host, pdf: try #require(shown()))
            await reader.settle()
            try await body(model, preferences, reader)
        }
    }
}

/// Counts the sizes a view is laid out at.
@MainActor
private final class SizeWatch {
    private(set) var sizes = 0
    private var last: CGSize
    private var token: NSObjectProtocol?

    init(_ view: NSView) {
        last = view.frame.size
        view.postsFrameChangedNotifications = true
        token = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: view, queue: nil
        ) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, let size = view?.frame.size, size != self.last else { return }
                self.last = size
                self.sizes += 1
            }
        }
    }

    func stop() { token.map(NotificationCenter.default.removeObserver) }
}

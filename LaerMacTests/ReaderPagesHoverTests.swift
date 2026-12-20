import CoreGraphics
import Foundation
import Testing
@testable import Laer

/// Pure-logic specs for the reader Pages hover target and pointer-intent detection,
/// driven by recorded pointer samples with injected timestamps (no real clock).
@MainActor
struct ReaderPagesHoverTests {
    // 5-page document in a 600×700 panel with topInset 56:
    // trackTop = 64, trackBottom = 692, trackMidY = 378, ticks height = 26pt (y ∈ [365, 391]).
    // With 10pt margin, closed target y ∈ [355, 401], trailing x ∈ [578, 600].
    private let tickCenterY: CGFloat = 378
    private let trailingInside = CGPoint(x: 590, y: 378)

    private func hover(isCurrent: Bool = true, pageCount: Int = 5, matchingPages: Set<Int> = [],
                       side: ReaderPagesSide = .trailing,
                       target: ReaderPagesHover.ClosedTarget = .ticks) -> ReaderPagesHover {
        let hover = ReaderPagesHover()
        hover.config = .init(isCurrent: isCurrent, isLocked: false, showsPages: false, topInset: 56,
                             frame: CGRect(x: 0, y: 0, width: 600, height: 700),
                             ticks: PageTicksLayout(pageCount: pageCount, currentPage: 0, matchingPages: matchingPages),
                             side: side, target: target)
        return hover
    }

    @Test func slowApproachOpensImmediately() {
        let tab = hover()
        // Deliberate ~200 pt/s approach at a steady pace into the trailing ticks.
        #expect(tab.action(at: CGPoint(x: 566, y: tickCenterY), at: 1.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 571, y: tickCenterY), at: 1.02, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 575, y: tickCenterY), at: 1.04, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 579, y: tickCenterY), at: 1.06, isOpen: false, closeScheduled: false) == .open)
    }

    @Test func fastPassThroughNeverOpens() {
        let tab = hover()
        // Sweeping across Laer's right edge at ~1800 pt/s toward an adjacent window.
        #expect(tab.action(at: CGPoint(x: 520, y: tickCenterY), at: 2.000, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 550, y: tickCenterY), at: 2.016, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 585, y: tickCenterY), at: 2.032, isOpen: false, closeScheduled: false) == .scheduleOpen)
        // Pointer exits the window before the dwell completes.
        #expect(tab.pointerExited(isOpen: false, closeScheduled: false) == .cancelOpen)
        #expect(tab.dwellFired(at: nil, now: 2.2, isOpen: false) == .none)
    }

    @Test func acceleratingPointerDoesNotOpenImmediately() {
        let tab = hover()
        // Still below maxImmediateSpeed (260 pt/s) on entry, but accelerating strongly (+4500 pt/s²).
        #expect(tab.action(at: CGPoint(x: 570.0, y: tickCenterY), at: 3.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 571.6, y: tickCenterY), at: 3.02, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 574.6, y: tickCenterY), at: 3.04, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 579.4, y: tickCenterY), at: 3.06, isOpen: false, closeScheduled: false) == .scheduleOpen)
    }

    @Test func fastThenStopInsideOpensAfterDwell() {
        let tab = hover()
        // Whip quickly onto the ticks and stop there.
        #expect(tab.action(at: CGPoint(x: 500, y: tickCenterY), at: 4.000, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 550, y: tickCenterY), at: 4.016, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: trailingInside, at: 4.032, isOpen: false, closeScheduled: false) == .scheduleOpen)
        // A stale timer firing before the dwell time has passed since the last sample does nothing.
        #expect(tab.dwellFired(at: trailingInside, now: 4.080, isOpen: false) == .none)
        // No sample for the dwell time while the pointer is still on the ticks: it rested, so it opens.
        #expect(tab.dwellFired(at: trailingInside, now: 4.032 + ReaderPagesHover.Thresholds.dwellDelay, isOpen: false) == .open)
    }

    @Test func aFastSweepAlongTheRailNeverOpensWhileItKeepsMoving() {
        let tab = hover(pageCount: 30)
        // About 1,000 pt/s down the tick column, well past the dwell time inside the target.
        let target = tab.closedTargetRegion
        var y = target.minY + 4
        var time = 13.000
        while y < target.maxY - 4 {
            let action = tab.action(at: CGPoint(x: 590, y: y), at: time, isOpen: false, closeScheduled: false)
            #expect(action != .open, "opened at t=\(time - 13) while moving")
            y += 16
            time += 0.016
        }
    }

    @Test func dwellDoesNotOpenIfPointerAlreadyLeftTarget() {
        let tab = hover()
        #expect(tab.action(at: CGPoint(x: 520, y: tickCenterY), at: 5.000, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: trailingInside, at: 5.016, isOpen: false, closeScheduled: false) == .scheduleOpen)
        // Dwell timer fires after the pointer already crossed out of the window.
        #expect(tab.dwellFired(at: CGPoint(x: 615, y: tickCenterY), now: 5.2, isOpen: false) == .none)
    }

    @Test func pointAboveOrBelowTickColumnDoesNothing() {
        let tab = hover(pageCount: 5)
        let above = CGPoint(x: 590, y: 325) // 40pt above the top tick (y = 365)
        let below = CGPoint(x: 590, y: 431) // 40pt below the bottom tick (y = 391)

        #expect(tab.action(at: CGPoint(x: 575, y: above.y), at: 6.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: above, at: 6.05, isOpen: false, closeScheduled: false) == .none)

        #expect(tab.action(at: CGPoint(x: 575, y: below.y), at: 7.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: below, at: 7.05, isOpen: false, closeScheduled: false) == .none)
    }

    @Test func targetScalesWithPageCountAndEmptyDocumentHasNoTarget() {
        let shortDoc = hover(pageCount: 3)
        let longDoc = hover(pageCount: 30)
        let emptyDoc = hover(pageCount: 0)

        #expect(emptyDoc.closedTargetRegion.isNull)
        #expect(longDoc.closedTargetRegion.height > shortDoc.closedTargetRegion.height + 100)
    }

    @Test func theTargetCoversTheWholeDrawnRailIncludingTallMatchTicks() {
        // A find match in every tick group: each tick is 3pt tall, so the rail is 30 × 3 + 29 × 5 = 235pt.
        let tab = hover(pageCount: 60, matchingPages: Set(0..<60))
        let layout = tab.config.ticks
        #expect(layout.columnHeight == 235)
        let target = tab.closedTargetRegion
        let railTop = 378 - layout.columnHeight / 2
        let railBottom = 378 + layout.columnHeight / 2
        #expect(target.minY <= railTop, "top tick is outside the target")
        #expect(target.maxY >= railBottom, "bottom tick is outside the target")
        // A slow approach onto the outermost blue ticks opens it.
        #expect(tab.action(at: CGPoint(x: 577, y: railTop + 1), at: 14.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 581, y: railTop + 1), at: 14.04, isOpen: false, closeScheduled: false) == .open)
    }

    @Test func theClassicInterfaceKeepsItsWholeEdgeStripSinceItHasNoPagesButton() {
        let tab = hover(pageCount: 12, target: .fullEdge)
        let strip = tab.closedTargetRegion
        #expect(strip.maxX == 600 && strip.minY == 56 && strip.maxY == 700)
        // Near the top of the edge, far from where ticks would be: a slow approach opens it.
        #expect(tab.action(at: CGPoint(x: 570, y: 90), at: 15.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 578, y: 90), at: 15.04, isOpen: false, closeScheduled: false) == .open)
        // A fast pass through the strip still never opens it.
        let fast = hover(pageCount: 12, target: .fullEdge)
        #expect(fast.action(at: CGPoint(x: 500, y: 90), at: 16.000, isOpen: false, closeScheduled: false) == .none)
        #expect(fast.action(at: CGPoint(x: 590, y: 90), at: 16.016, isOpen: false, closeScheduled: false) == .scheduleOpen)
    }

    @Test func leadingSideMirrorsAndExcludesResizeDivider() {
        let tab = hover(pageCount: 5, side: .leading)
        let target = tab.closedTargetRegion
        let openRegion = tab.openTargetRegion

        #expect(target.minX == ReaderPagesHover.Thresholds.leadingResizeExclusion)
        #expect(openRegion.minX == ReaderPagesHover.Thresholds.leadingResizeExclusion)

        // Points inside the 10pt leading resize divider never trigger the drawer.
        #expect(tab.action(at: CGPoint(x: 12, y: tickCenterY), at: 8.00, isOpen: false, closeScheduled: false) == .scheduleOpen)
        #expect(tab.action(at: CGPoint(x: 5, y: tickCenterY), at: 8.05, isOpen: false, closeScheduled: false) == .cancelOpen)
        #expect(tab.action(at: CGPoint(x: 9, y: tickCenterY), at: 8.10, isOpen: false, closeScheduled: false) == .none)

        // Slow approach from the document onto the leading ticks opens immediately.
        tab.reset()
        #expect(tab.action(at: CGPoint(x: 42, y: tickCenterY), at: 9.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 37, y: tickCenterY), at: 9.02, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 33, y: tickCenterY), at: 9.04, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 29, y: tickCenterY), at: 9.06, isOpen: false, closeScheduled: false) == .open)
    }

    @Test func aTabOpenedInTheBackgroundOpensPagesOnceItIsCurrent() {
        let tab = hover(isCurrent: false)
        #expect(tab.action(at: CGPoint(x: 575, y: tickCenterY), at: 10.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: trailingInside, at: 10.05, isOpen: false, closeScheduled: false) == .none)
        tab.config.isCurrent = true
        #expect(tab.action(at: CGPoint(x: 575, y: tickCenterY), at: 10.10, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 579, y: tickCenterY), at: 10.12, isOpen: false, closeScheduled: false) == .open)
    }

    @Test func aHiddenTabIgnoresThePointer() {
        let tab = hover(isCurrent: false)
        #expect(tab.action(at: trailingInside, at: 11.00, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 10, y: tickCenterY), at: 11.05, isOpen: false, closeScheduled: false) == .none)
    }

    @Test func leavingTheOpenDrawerSchedulesACloseAndReturningKeepsItOpen() {
        let tab = hover()
        #expect(tab.action(at: CGPoint(x: 10, y: tickCenterY), at: 12.00, isOpen: true, closeScheduled: false) == .scheduleClose)
        #expect(tab.action(at: CGPoint(x: 10, y: tickCenterY), at: 12.02, isOpen: true, closeScheduled: true) == .none)
        // Anywhere inside the open drawer height keeps it open (even above the ticks).
        #expect(tab.action(at: CGPoint(x: 500, y: 120), at: 12.04, isOpen: true, closeScheduled: true) == .keepOpen)
        #expect(tab.pointerExited(isOpen: true, closeScheduled: false) == .scheduleClose)
    }
}

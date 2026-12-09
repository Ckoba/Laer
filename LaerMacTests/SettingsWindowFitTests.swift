import AppKit
import Testing
@testable import Laer

@MainActor
struct SettingsWindowFitTests {
    private let screen = NSRect(x: 0, y: 25, width: 1440, height: 850)

    /// A window near the bottom of the screen grows downwards from its top edge: the new frame must be moved
    /// back up so every control stays on the display.
    @Test(arguments: [
        // (window origin y, height, new height, expected origin y)
        (35.0, 300.0, 540.0, 25.0),   // 10 pt above the bottom edge, taller pane: shifts up to the edge
        (400.0, 300.0, 340.0, 360.0), // room below: the top edge stays put
        (400.0, 300.0, 200.0, 500.0), // shrinking holds the top edge too
        (35.0, 300.0, 1000.0, -125.0) // taller than the screen: the top stays visible, the overflow falls below
    ])
    func resizedWindowStaysOnItsScreen(originY: CGFloat, height: CGFloat, newHeight: CGFloat, expectedY: CGFloat) {
        let frame = NSRect(x: 300, y: originY, width: 560, height: height)
        let next = SettingsWindowFit.frame(resizing: frame, toHeight: newHeight, within: screen)
        #expect(next.minY == expectedY)
        #expect(next.height == newHeight)
        #expect(next.minX == frame.minX && next.width == frame.width)
        if newHeight <= screen.height { #expect(screen.contains(next)) }
    }

    @Test func aWindowWithNoScreenKeepsItsTopEdge() {
        let frame = NSRect(x: 0, y: 100, width: 560, height: 300)
        #expect(SettingsWindowFit.frame(resizing: frame, toHeight: 400, within: nil).maxY == frame.maxY)
    }

    @Test func fitMovesAWindowNearTheBottomOntoTheScreen() throws {
        let window = NSWindow(contentRect: NSRect(x: 300, y: 35, width: 560, height: 300),
                              styleMask: .titled, backing: .buffered, defer: false)
        let fit = SettingsWindowFit()
        var placed: [NSRect] = []
        fit.visibleFrame = { _ in screen }
        fit.place = { _, frame, _ in placed.append(frame) }
        fit.attach(window)
        fit.fit(toContentHeight: 600)
        let placement = try #require(placed.last)
        #expect(screen.contains(placement), "\(placement)")
    }

    /// After a pointer click the window eases to the loading pane's height and again to the height the late
    /// content brings; a change after that window, or after a keyboard switch, snaps.
    @Test func aLateHeightChangeShortlyAfterAPointerSwitchAlsoEases() {
        let window = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 560, height: 300),
                              styleMask: .titled, backing: .buffered, defer: false)
        var instant = Date(timeIntervalSinceReferenceDate: 1000)
        var eased: [Bool] = []
        let fit = SettingsWindowFit()
        fit.now = { instant }
        fit.visibleFrame = { _ in nil }
        fit.place = { window, frame, animate in
            eased.append(animate)
            window.setFrame(frame, display: false)
        }
        fit.attach(window)
        fit.fit(toContentHeight: 300)
        fit.fit(toContentHeight: 240)
        #expect(eased == [false], "the first layouts snap")

        fit.animatesFit = true
        instant += 0.05
        fit.fit(toContentHeight: 200)
        instant += SettingsWindowFit.easeWindow - 0.1
        fit.fit(toContentHeight: 330)
        #expect(eased == [false, true, true])

        instant += 1
        fit.fit(toContentHeight: 280)
        #expect(eased == [false, true, true, false])

        fit.animatesFit = false
        fit.fit(toContentHeight: 250)
        #expect(eased.last == false)
    }
}

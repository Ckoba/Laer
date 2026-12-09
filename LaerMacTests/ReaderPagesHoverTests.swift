import CoreGraphics
import Testing
@testable import Laer

/// The Pages strip on the PDF panel's trailing edge opens on hover. A tab opened in the background
/// must follow the live state, not the state it had when its pointer monitor was installed.
@MainActor
struct ReaderPagesHoverTests {
    private let inside = CGPoint(x: 590, y: 300)

    private func hover(isCurrent: Bool) -> ReaderPagesHover {
        let hover = ReaderPagesHover()
        hover.config = .init(isCurrent: isCurrent, isLocked: false, showsPages: false, topInset: 56,
                             frame: CGRect(x: 0, y: 0, width: 600, height: 700))
        return hover
    }

    @Test func aTabOpenedInTheBackgroundOpensPagesOnceItIsCurrent() {
        let tab = hover(isCurrent: false)
        #expect(tab.action(at: inside, isOpen: false, closeScheduled: false) == .none)
        tab.config.isCurrent = true
        #expect(tab.action(at: inside, isOpen: false, closeScheduled: false) == .open)
    }

    @Test func aHiddenTabIgnoresThePointer() {
        let tab = hover(isCurrent: false)
        #expect(tab.action(at: inside, isOpen: false, closeScheduled: false) == .none)
        #expect(tab.action(at: CGPoint(x: 10, y: 300), isOpen: false, closeScheduled: false) == .none)
    }

    @Test func leavingTheStripSchedulesAClose() {
        let tab = hover(isCurrent: true)
        #expect(tab.action(at: CGPoint(x: 10, y: 300), isOpen: true, closeScheduled: false) == .scheduleClose)
        #expect(tab.action(at: CGPoint(x: 10, y: 300), isOpen: true, closeScheduled: true) == .none)
        #expect(tab.action(at: inside, isOpen: true, closeScheduled: true) == .keepOpen)
    }
}

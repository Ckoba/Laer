import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

extension ReaderSweepLayout {
    /// As a reader of this width, whose share of the split was dragged in a window of this width.
    static func share(of width: CGFloat, inWindow window: CGFloat, sidebar: CGFloat = Size.sidebar) -> CGFloat {
        width / (window - sidebar)
    }
}

extension ReaderTabs {
    /// The reader as wide as after a drag in Laer's own window, with the sidebar open.
    func drag(to width: CGFloat, inWindow window: CGFloat) {
        share = ReaderSweepLayout.share(of: width, inWindow: window - Size.frameEdge)
    }
}

@MainActor @Observable
private final class SlideDriver {
    var progress: CGFloat = 0
    var sidebarWidth: CGFloat = 220
    var courseWidth: CGFloat = -1
}

private struct SlideHost: View {
    let driver: SlideDriver
    let model: AppModel

    var body: some View {
        let windowWidth: CGFloat = 1180
        let layout = ReaderSweepLayout(
            windowWidth: windowWidth, sidebarWidth: driver.sidebarWidth, preferredReaderShare: ReaderSweepLayout.share(of: 500, inWindow: windowWidth), progress: driver.progress
        )
        ViewerSplit(sweep: layout) {
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { driver.courseWidth = $0 }
        }
        .frame(width: windowWidth - driver.sidebarWidth, height: 400)
        .environment(model)
        .environment(model.navigation)
    }
}

@MainActor
struct ReaderMaximizeTests {
    /// Collapsing the sidebar while the reader slides must not reflow the course frame by frame
    /// (docs/ui-redesign.md); it lays out at one width for the whole slide, then follows the sidebar again.
    @Test func togglingTheSidebarMidSlideKeepsTheCourseLayoutWidth() async throws {
        try await withTestModel { model in
            model.reader.item = ViewerItem(id: "slide", title: "Notes.pdf", fileURL: nil)
            model.reader.share = ReaderSweepLayout.share(of: 500, inWindow: 1180)
            let driver = SlideDriver()
            let host = NSHostingView(rootView: SlideHost(driver: driver, model: model))
            let window = unshownWindow(host, 1180, 400, .borderless, deferred: true)
            defer { window.contentView = nil }

            @MainActor func settle() async throws {
                try await host.layOut(3, every: 30)
            }
            try await settle()
            // 1180 - 220 sidebar - 500 reader.
            #expect(abs(driver.courseWidth - 460) < 1, "Course at rest: \(driver.courseWidth)")

            driver.progress = 0.3
            try await settle()
            #expect(abs(driver.courseWidth - 460) < 1, "Course at the start of the slide: \(driver.courseWidth)")

            driver.sidebarWidth = 56
            try await settle()
            #expect(abs(driver.courseWidth - 460) < 1, "Course after the sidebar collapsed mid-slide: \(driver.courseWidth)")
            driver.progress = 0.7
            try await settle()
            #expect(abs(driver.courseWidth - 460) < 1, "Course later in the slide: \(driver.courseWidth)")

            driver.progress = 0
            try await settle()
            // 1180 - 56 sidebar, of which the reader keeps the share it had.
            #expect(abs(driver.courseWidth - 1124 * 460 / 960) < 1, "Course follows the sidebar again at rest: \(driver.courseWidth)")
        }
    }
}

private struct FocusHost: View {
    let model: AppModel
    @State private var query = ""

    var body: some View {
        let layout = ReaderSweepLayout(
            windowWidth: 1180, sidebarWidth: 220, preferredReaderShare: 500.0 / 960, progress: model.reader.isFull ? 1 : 0
        )
        ViewerSplit(sweep: layout) {
            TextField("Search plans", text: $query).padding()
        }
        .frame(width: 960, height: 400)
        .environment(model)
        .environment(model.navigation)
    }
}

@MainActor
struct ReaderMaximizeFocusTests {
    /// The course is hidden while the reader is maximised, so typing must not go to its fields. Focus moves to
    /// the document, and comes back to the field on restore if it is still in the reader.
    @Test func maximisingMovesFocusOutOfTheHiddenCourseAndRestoreReturnsIt() async throws {
        try await withTestModel { model in
            let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
            try readerFindFixture().write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            model.reader.item = ViewerItem(id: "focus", title: "Notes.pdf", fileURL: url)
            model.reader.share = ReaderSweepLayout.share(of: 500, inWindow: 960)
            let host = NSHostingView(rootView: FocusHost(model: model))
            let window = unshownWindow(host, 960, 400)
            defer { window.contentView = nil }

            @MainActor func settle(until condition: () -> Bool = { true }) async throws {
                for _ in 0..<40 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(30))
                    if condition() { break }
                }
                host.layoutSubtreeIfNeeded()
            }
            @MainActor func pdfView() -> LaerPDFView? { host.views(LaerPDFView.self).first }
            @MainActor func field() -> NSTextField? { host.views(NSTextField.self).first { $0.isEditable } }
            /// The field editor stands in for its text field while it is edited.
            @MainActor func focusedField() -> NSTextField? { (window.firstResponder as? NSTextView)?.delegate as? NSTextField }

            // The document can take the focus only once it is open, which is when the reader offers Find.
            @MainActor func offersFind() -> Bool {
                AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0) == "Find in document" } != nil
            }
            try await settle { pdfView() != nil && field() != nil && offersFind() }
            try #require(offersFind(), "The document never opened")
            let search = try #require(field())
            #expect(window.makeFirstResponder(search))
            #expect(focusedField() === search)

            model.reader.isFull = true
            try await settle { window.firstResponder === pdfView() }
            #expect(focusedField() == nil, "Typing would still edit the hidden Plans search field")
            let document = try #require(pdfView())
            #expect(window.firstResponder === document, "Focus should be on the document: \(String(describing: window.firstResponder))")

            model.reader.isFull = false
            try await settle { focusedField() === search }
            #expect(focusedField() === search, "Restore returns focus to the field: \(String(describing: window.firstResponder))")
        }
    }
}

struct ReaderSweepLayoutTests {
    /// Home's column with nothing to show (no saved week) closes beside the reader, which takes the whole content
    /// area (council round 5c: the column was ~85% blank). A width chosen by dragging still wins and reopens it.
    @Test func anEmptyCourseColumnClosesBesideTheReader() {
        for window in [640.0, 900, 1180, 1440] as [CGFloat] {
            let empty = ReaderSweepLayout(windowWidth: window, sidebarWidth: 220, preferredReaderShare: nil, progress: 0,
                                          detailIsEmpty: true)
            #expect(empty.detailWidth == 0, "window \(window)")
            #expect(empty.readerWidth == window - 220, "window \(window)")
            #expect(empty.closesDetail)
        }
        let dragged = ReaderSweepLayout(windowWidth: 1180, sidebarWidth: 220, preferredReaderShare: 400.0 / 960, progress: 0,
                                        detailIsEmpty: true)
        #expect(dragged.readerWidth == 400)
        #expect(!dragged.closesDetail)
        let usual = ReaderSweepLayout(windowWidth: 1180, sidebarWidth: 220, preferredReaderShare: nil, progress: 0)
        #expect(!usual.closesDetail && usual.detailWidth > 0)
    }

    /// Owner, 29 Dec 2026: half stays half as the window grows or the sidebar goes, within the limits, which take nothing from
    /// the share for when there is room again.
    @Test func aDraggedShareHoldsAtEveryWidth() {
        func reader(_ window: CGFloat, sidebar: CGFloat, share: CGFloat?) -> CGFloat {
            ReaderSweepLayout(windowWidth: window, sidebarWidth: sidebar, preferredReaderShare: share, progress: 0).readerWidth
        }
        #expect(reader(1220, sidebar: 220, share: 0.5) == 500 && reader(2020, sidebar: 220, share: 0.5) == 900)
        #expect(reader(1220, sidebar: 20, share: 0.5) == 600)
        #expect(reader(1220, sidebar: 220, share: nil) == 620)
        #expect(reader(720, sidebar: 220, share: 0.4) == 320, "the least a file has")
        #expect(reader(720, sidebar: 220, share: 0.9) == 320, "the least the course has, then the file's")
        #expect(reader(1220, sidebar: 220, share: 0.9) == 800, "the least the course has")
    }

    /// Whichever way the window is arranged, the session notice's Sign in is offered in exactly one place.
    @Test func theSessionCueHasOnePlaceInEachState() {
        typealias Cue = SessionCue
        #expect(Cue.place(full: false, focused: false, detailClosed: false) == .coursePane)
        #expect(Cue.place(full: false, focused: false, detailClosed: true) == .readerPanel)
        #expect(Cue.place(full: true, focused: false, detailClosed: false) == .sidebar)
        // Expanding with the column already closed keeps the cue where it is, so the page never jumps.
        #expect(Cue.place(full: true, focused: false, detailClosed: true) == .readerPanel)
        #expect(Cue.place(full: false, focused: true, detailClosed: true) == nil)
        #expect(Cue.place(full: true, focused: true, detailClosed: false) == nil)
    }

    /// In a narrow split, an empty column never leaves the reader narrower than the usual split would (seat 2,
    /// round 5b: at 640 pt the reader shrank from 62% to 55%).
    @Test func anEmptyCourseColumnNeverNarrowsTheReader() {
        for window in [640.0, 760, 900, 1180, 1440] as [CGFloat] {
            let usual = ReaderSweepLayout(windowWidth: window, sidebarWidth: 0, preferredReaderShare: nil, progress: 0)
            let empty = ReaderSweepLayout(windowWidth: window, sidebarWidth: 0, preferredReaderShare: nil, progress: 0,
                                          detailIsEmpty: true)
            #expect(empty.readerWidth >= usual.readerWidth, "window \(window)")
        }
    }
}

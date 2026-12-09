import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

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
            windowWidth: windowWidth, sidebarWidth: driver.sidebarWidth, preferredReaderWidth: 500, progress: driver.progress
        )
        ViewerSplit(sweep: layout, dragStartWidth: .constant(nil), onToggleFull: {}) {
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
            model.viewerItem = ViewerItem(id: "slide", title: "Notes.pdf", fileURL: nil)
            model.viewerWidth = 500
            let driver = SlideDriver()
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 400),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            let host = NSHostingView(rootView: SlideHost(driver: driver, model: model))
            window.contentView = host
            defer { window.contentView = nil }

            @MainActor func settle() async throws {
                for _ in 0..<3 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(30))
                }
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
            #expect(abs(driver.courseWidth - 624) < 1, "Course follows the sidebar again at rest: \(driver.courseWidth)")
        }
    }
}

private struct FocusHost: View {
    let model: AppModel
    @State private var query = ""

    var body: some View {
        let layout = ReaderSweepLayout(
            windowWidth: 1180, sidebarWidth: 220, preferredReaderWidth: 500, progress: model.viewerIsFull ? 1 : 0
        )
        ViewerSplit(sweep: layout, dragStartWidth: .constant(nil), onToggleFull: {}) {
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
            model.viewerItem = ViewerItem(id: "focus", title: "Notes.pdf", fileURL: url)
            model.viewerWidth = 500
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 960, height: 400),
                                  styleMask: .titled, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: FocusHost(model: model))
            window.contentView = host
            defer { window.contentView = nil }

            @MainActor func settle(until condition: () -> Bool = { true }) async throws {
                for _ in 0..<40 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(30))
                    if condition() { break }
                }
                host.layoutSubtreeIfNeeded()
            }
            func descendants(of view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants(of:)) }
            func pdfView() -> LaerPDFView? { descendants(of: host).compactMap { $0 as? LaerPDFView }.first }
            func field() -> NSTextField? { descendants(of: host).compactMap { $0 as? NSTextField }.first { $0.isEditable } }
            /// The field editor stands in for its text field while it is edited.
            func focusedField() -> NSTextField? { (window.firstResponder as? NSTextView)?.delegate as? NSTextField }

            try await settle { pdfView() != nil && field() != nil }
            let search = try #require(field())
            #expect(window.makeFirstResponder(search))
            #expect(focusedField() === search)

            model.viewerIsFull = true
            try await settle()
            #expect(focusedField() == nil, "Typing would still edit the hidden Plans search field")
            let document = try #require(pdfView())
            #expect(window.firstResponder === document, "Focus should be on the document: \(String(describing: window.firstResponder))")

            model.viewerIsFull = false
            try await settle()
            #expect(focusedField() === search, "Restore returns focus to the field: \(String(describing: window.firstResponder))")
        }
    }
}

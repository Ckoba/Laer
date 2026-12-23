import AppKit
import PDFKit
import SwiftUI
import Testing
@testable import Laer

/// Expanding the reader makes the viewer bigger; it does not zoom the page to the new width (ui-redesign.md, Reader).
@MainActor
struct ReaderExpandZoomTests {
    @MainActor
    private struct Reader {
        let model: AppModel
        let window: NSWindow
        let host: NSHostingView<AnyView>
        let pdf: LaerPDFView

        func settle(_ milliseconds: Int = 250) async throws {
            for _ in 0..<(milliseconds / 10) {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            host.layoutSubtreeIfNeeded()
        }
    }

    private func pdfView(in view: NSView) -> LaerPDFView? {
        if let pdf = view as? LaerPDFView { return pdf }
        return view.subviews.lazy.compactMap { pdfView(in: $0) }.first
    }

    private func withReader(_ body: (Reader) async throws -> Void) async throws {
        try await withTestModel { model in
            let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
            try readerFindFixture(pages: 6).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            model.viewerItem = ViewerItem(id: "reader-expand", title: "Field notes.pdf", fileURL: url)

            let root = AnyView(MainView().environment(model).environment(Updater()))
            let host = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: .borderless, backing: .buffered, defer: true
            )
            window.contentView = host
            defer { window.contentView = nil }

            var found: LaerPDFView?
            for _ in 0..<300 {
                host.layoutSubtreeIfNeeded()
                found = pdfView(in: host)
                if let found, found.document != nil, found.window != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let pdf = try #require(found)
            #expect(pdf.document != nil, "The fixture should open")
            let reader = Reader(model: model, window: window, host: host, pdf: pdf)
            try await reader.settle()
            try await body(reader)
        }
    }

    @Test func expandingAFitToWidthPageKeepsItsSize() async throws {
        try await withReader { reader in
            let narrow = reader.pdf.scaleFactor
            let width = reader.pdf.bounds.width
            #expect(narrow > 0)

            reader.model.viewerIsFull = true
            try await reader.settle()
            #expect(reader.pdf.bounds.width > width + 100, "Expanding should widen the viewer")
            #expect(abs(reader.pdf.scaleFactor - narrow) < 0.001)

            reader.model.viewerIsFull = false
            try await reader.settle()
            #expect(abs(reader.pdf.bounds.width - width) < 1)
            #expect(abs(reader.pdf.scaleFactor - narrow) < 0.001)

            // Back in the split the page fits its pane again.
            reader.window.setContentSize(CGSize(width: 1000, height: 800))
            try await reader.settle()
            #expect(reader.pdf.scaleFactor < narrow - 0.01)
        }
    }

    @Test func expandingAHandZoomedPageKeepsItsSize() async throws {
        try await withReader { reader in
            reader.pdf.scaleFactor = 0.6
            try await reader.settle()
            let zoomed = reader.pdf.scaleFactor

            reader.model.viewerIsFull = true
            try await reader.settle()
            #expect(abs(reader.pdf.scaleFactor - zoomed) < 0.001)

            reader.model.viewerIsFull = false
            try await reader.settle()
            #expect(abs(reader.pdf.scaleFactor - zoomed) < 0.001)
        }
    }

    @Test func expandingKeepsTheReadingPosition() async throws {
        try await withReader { reader in
            let document = try #require(reader.pdf.document)
            reader.pdf.go(to: try #require(document.page(at: 3)))
            try await reader.settle()
            let page = document.index(for: try #require(reader.pdf.currentPage))

            reader.model.viewerIsFull = true
            try await reader.settle()
            #expect(document.index(for: try #require(reader.pdf.currentPage)) == page)
        }
    }

    @Test func keysFollowTheTabThatIsShown() async throws {
        try await withReader { reader in
            let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
            try readerFindFixture(pages: 2).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(reader.window.makeFirstResponder(reader.pdf))
            reader.model.viewerItem = ViewerItem(id: "reader-second", title: "Second.pdf", fileURL: url)
            for _ in 0..<200 where reader.window.firstResponder === reader.pdf { try await reader.settle(10) }
            let shown = try #require(reader.window.firstResponder as? LaerPDFView)
            #expect(shown.document?.documentURL == url)

            reader.model.showTab(number: 1)
            for _ in 0..<200 where reader.window.firstResponder === shown { try await reader.settle(10) }
            #expect(reader.window.firstResponder === reader.pdf)
        }
    }

    @Test func backReturnsToThePageAJumpLeft() async throws {
        try await withReader { reader in
            let document = try #require(reader.pdf.document)
            let controller = try #require(document.documentURL.flatMap(PDFControllers.controller(for:)))
            @MainActor func page() -> Int { reader.pdf.currentPage.map(document.index(for:)) ?? -1 }
            @MainActor func jump(to index: Int) async throws {
                reader.model.navigation.leavesPage(in: controller, for: index)
                reader.pdf.go(to: try #require(document.page(at: index)))
                for _ in 0..<100 where page() != index { try await reader.settle(10) }
                #expect(page() == index)
            }
            try await jump(to: 4)
            try await jump(to: 2)
            for expected in [4, 0] {
                reader.model.navigation.goBack()
                for _ in 0..<100 where page() != expected { try await reader.settle(10) }
                #expect(page() == expected)
            }
        }
    }

    @Test func resizingTheWindowStillRefitsAFitToWidthPage() async throws {
        try await withReader { reader in
            let before = reader.pdf.scaleFactor
            reader.window.setContentSize(CGSize(width: 1600, height: 800))
            try await reader.settle()
            #expect(reader.pdf.scaleFactor > before + 0.01)
        }
    }
}

import AppKit
import Foundation
import PDFKit
import Testing
@testable import Laer

@MainActor
struct ReaderOutlineTests {
    @Test func redesignedPDFContextMenuUsesOneClockwiseActionPerScope() throws {
        let view = LaerPDFView()
        view.usesRedesignedRotationMenu = true
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        let menu = try #require(view.menu(for: event))
        let titles = menu.items.map(\.title).filter { $0.contains("Rotat") }
        #expect(titles == ["Rotate", "Rotate All", "Reset Rotation"])
    }

    /// A reader PDF hands only web and mail links to the system; other schemes and local paths stay put.
    @Test func pdfLinksLeaveTheReaderOnlyForWebAndMail() throws {
        let view = LaerPDFView()
        #expect(view.delegate === view.linkPolicy)
        let opens = try ["https://example.com/a", "HTTP://example.com", "mailto:someone@example.com",
                         "file:///Applications/Calculator.app", "smb://example.com/share", "x-other-app://run",
                         "https://user:secret@example.com", "javascript:alert(1)"]
            .map { try #require(URL(string: $0)) }
            .map(ReaderPDFLinkPolicy.opensExternally)
        #expect(opens == [true, true, true, false, false, false, false, false])
    }

    /// A course page on the left and a PDF in the side reader: Find follows the pane last clicked or focused,
    /// and falls back to the other pane when the owner offers no Find.
    @Test func findGoesToThePaneLastClickedOrFocused() {
        let frames: [(pane: FindPane, frame: CGRect)] = [
            (.page, CGRect(x: 0, y: 0, width: 600, height: 800)),
            (.reader, CGRect(x: 600, y: 0, width: 500, height: 800))
        ]
        #expect(FindPaneTracker.pane(at: CGPoint(x: 300, y: 400), in: frames) == .page)
        #expect(FindPaneTracker.pane(at: CGPoint(x: 900, y: 400), in: frames) == .reader)
        #expect(FindPaneTracker.pane(at: CGPoint(x: 1200, y: 400), in: frames) == nil)
        let nested = frames + [(.reader, CGRect(x: 100, y: 100, width: 200, height: 200))]
        #expect(FindPaneTracker.pane(at: CGPoint(x: 150, y: 150), in: nested) == .reader)

        #expect(FindPaneTracker.pick(owner: .page, reader: "pdf", page: "page") == "page")
        #expect(FindPaneTracker.pick(owner: .reader, reader: "pdf", page: "page") == "pdf")
        #expect(FindPaneTracker.pick(owner: .page, reader: "pdf", page: nil) == "pdf")
    }

    @Test func outlineKeepsDocumentOrderAndUsesInternalDestinations() throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let first = try #require(document.page(at: 0))
        let second = try #require(document.page(at: 1))
        let root = PDFOutline()
        let section = PDFOutline()
        section.label = "Field notes"
        section.destination = PDFDestination(page: first, at: .zero)
        let subsection = PDFOutline()
        subsection.label = "Evening tide"
        subsection.action = PDFActionGoTo(destination: PDFDestination(page: second, at: .zero))
        section.insertChild(subsection, at: 0)
        let external = PDFOutline()
        external.label = "Website"
        external.action = PDFActionURL(url: try #require(URL(string: "https://example.itslearning.com/resource")))
        root.insertChild(section, at: 0)
        root.insertChild(external, at: 1)
        document.outlineRoot = root

        let entries = ReaderOutlineEntry.entries(in: document)
        #expect(entries.map(\.title) == ["Field notes", "Evening tide"])
        #expect(entries.map(\.page) == [0, 1])
        #expect(entries.map(\.depth) == [0, 1])
    }
}

@MainActor
struct ReaderPageChangeTests {
    @Test func aPageTurnPublishesOnceAndNeverRebuildsTheOutline() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try readerFindFixture(pages: 3).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = PDFController(fileId: "outline-cache-\(UUID())")
        await controller.load(url)
        let document = try #require(controller.view.document)
        let root = PDFOutline()
        let chapter = PDFOutline()
        chapter.label = "Field notes"
        chapter.destination = PDFDestination(page: try #require(document.page(at: 1)), at: .zero)
        root.insertChild(chapter, at: 0)
        document.outlineRoot = root

        #expect(controller.outlineEntries.count == 1)
        let builds = controller.outlineBuildCount
        var publishes = 0
        let subscription = controller.objectWillChange.sink { publishes += 1 }
        defer { subscription.cancel() }

        // The same page again publishes nothing.
        NotificationCenter.default.post(name: .PDFViewPageChanged, object: controller.view)
        NotificationCenter.default.post(name: .PDFViewPageChanged, object: controller.view)
        try await Task.sleep(for: .milliseconds(20))
        #expect(publishes == 0)

        controller.go(toPage: 1)
        try await Task.sleep(for: .milliseconds(20))
        NotificationCenter.default.post(name: .PDFViewPageChanged, object: controller.view)
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.pageIndex == 1)
        #expect(publishes == 1)
        #expect(controller.outlineEntries.count == 1)
        #expect(controller.outlineBuildCount == builds)
    }
}
